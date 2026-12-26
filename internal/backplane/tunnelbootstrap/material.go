package tunnelbootstrap

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/hxaxd/remote-everything/internal/infra/atomicfile"
	"github.com/hxaxd/remote-everything/internal/infra/secret"
)

const (
	FRPSTokenName        = "frps-token"
	TunnelCACertName     = "tunnel-ca.crt.pem"
	TunnelCAKeyName      = "tunnel-ca.key.pem"
	TunnelClientCertName = "tunnel-client.crt.pem"
	TunnelClientKeyName  = "tunnel-client.key.pem"
	TunnelServerCertName = "tunnel-server.crt.pem"
	TunnelServerKeyName  = "tunnel-server.key.pem"
	// TunnelServerName identifies the certificate even when the endpoint is an IP address.
	TunnelServerName  = "remote-everything-frps"
	TunnelMaterialDir = "frpc"
)

const (
	NodeTunnelHost = "127.0.0.1"
	NodeTunnelPort = 58628
)

const FRPSPort = 58630

var hex64 = regexp.MustCompile(`^[a-f0-9]{64}$`)

type GatewayMaterial struct {
	InstallationID string
	FRPSToken      string
	FRPSTokenFile  string
	CACertificate  *x509.Certificate
	CAKey          *ecdsa.PrivateKey
	CACertFile     string
	CAKeyFile      string
}

type TunnelMaterial struct {
	Directory       string
	TokenFile       string
	CertificateFile string
	KeyFile         string
	Fingerprint     string
	CACertFile      string
}

func parseCertificate(contents []byte) (*x509.Certificate, error) {
	block, rest := pem.Decode(contents)
	if block == nil || block.Type != "CERTIFICATE" || len(rest) != 0 {
		return nil, errors.New("invalid PEM certificate")
	}
	return x509.ParseCertificate(block.Bytes)
}

func parsePrivateKey(contents []byte) (*ecdsa.PrivateKey, error) {
	block, rest := pem.Decode(contents)
	if block == nil || block.Type != "PRIVATE KEY" || len(rest) != 0 {
		return nil, errors.New("invalid PEM private key")
	}
	key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	ecdsaKey, ok := key.(*ecdsa.PrivateKey)
	if !ok {
		return nil, errors.New("private key is not ECDSA")
	}
	return ecdsaKey, nil
}

func publicKeysMatch(certificate *x509.Certificate, key *ecdsa.PrivateKey) bool {
	public, ok := certificate.PublicKey.(*ecdsa.PublicKey)
	if !ok {
		return false
	}
	certificateKey, certificateErr := public.Bytes()
	privateKey, privateErr := key.PublicKey.Bytes()
	return certificateErr == nil && privateErr == nil && bytes.Equal(certificateKey, privateKey)
}

func validateTunnelCA(certificate *x509.Certificate, installationID string) error {
	now := time.Now()
	expectedName := "Remote Everything Tunnel " + installationID
	if !certificate.IsCA || !certificate.BasicConstraintsValid || certificate.Subject.CommonName != expectedName ||
		!bytes.Equal(certificate.RawSubject, certificate.RawIssuer) ||
		now.Before(certificate.NotBefore) || now.After(certificate.NotAfter) ||
		certificate.KeyUsage&x509.KeyUsageCertSign == 0 || !certificate.MaxPathLenZero {
		return errors.New("invalid tunnel CA")
	}
	if err := certificate.CheckSignatureFrom(certificate); err != nil {
		return errors.New("invalid tunnel CA self-signature")
	}
	return nil
}

func writePrivateKey(path string, key *ecdsa.PrivateKey) error {
	contents, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return err
	}
	return atomicfile.Write(path, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: contents}), 0o600)
}

func ensureToken(path string) (string, error) {
	contents, err := os.ReadFile(path)
	if err == nil {
		value := strings.TrimRight(string(contents), "\r\n")
		if !hex64.MatchString(value) {
			return "", errors.New("invalid existing FRPS token")
		}
		return value, nil
	}
	if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	value, err := secret.Hex(32)
	if err != nil {
		return "", err
	}
	return value, atomicfile.Write(path, []byte(value+"\n"), 0o600)
}

// EnsureGatewayMaterial creates missing tunnel credentials and validates existing ones.
func EnsureGatewayMaterial(root, installationID string) (GatewayMaterial, error) {
	if !filepath.IsAbs(root) || !hex64.MatchString(installationID) {
		return GatewayMaterial{}, errors.New("invalid gateway bootstrap input")
	}
	root = filepath.Clean(root)
	if err := os.MkdirAll(root, 0o700); err != nil {
		return GatewayMaterial{}, err
	}
	material := GatewayMaterial{
		InstallationID: installationID,
		FRPSTokenFile:  filepath.Join(root, FRPSTokenName),
		CACertFile:     filepath.Join(root, TunnelCACertName),
		CAKeyFile:      filepath.Join(root, TunnelCAKeyName),
	}
	var err error
	material.FRPSToken, err = ensureToken(material.FRPSTokenFile)
	if err != nil {
		return GatewayMaterial{}, err
	}
	certPEM, certErr := os.ReadFile(material.CACertFile)
	keyPEM, keyErr := os.ReadFile(material.CAKeyFile)
	if certErr == nil || keyErr == nil {
		if certErr != nil || keyErr != nil {
			return GatewayMaterial{}, errors.New("incomplete tunnel CA material")
		}
		material.CACertificate, err = parseCertificate(certPEM)
		if err != nil {
			return GatewayMaterial{}, err
		}
		material.CAKey, err = parsePrivateKey(keyPEM)
		if err != nil {
			return GatewayMaterial{}, err
		}
		if validateTunnelCA(material.CACertificate, installationID) != nil || !publicKeysMatch(material.CACertificate, material.CAKey) {
			return GatewayMaterial{}, errors.New("tunnel CA does not match installation")
		}
		return material, nil
	}
	if !errors.Is(certErr, os.ErrNotExist) || !errors.Is(keyErr, os.ErrNotExist) {
		return GatewayMaterial{}, errors.New("cannot read tunnel CA material")
	}
	material.CAKey, err = ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return GatewayMaterial{}, err
	}
	serial, err := secret.Serial()
	if err != nil {
		return GatewayMaterial{}, err
	}
	now := time.Now().UTC()
	template := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: "Remote Everything Tunnel " + installationID},
		NotBefore:    now.Add(-5 * time.Minute), NotAfter: now.AddDate(10, 0, 0),
		IsCA: true, BasicConstraintsValid: true, MaxPathLen: 0, MaxPathLenZero: true,
		KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &material.CAKey.PublicKey, material.CAKey)
	if err != nil {
		return GatewayMaterial{}, err
	}
	material.CACertificate, err = x509.ParseCertificate(der)
	if err != nil {
		return GatewayMaterial{}, err
	}
	if err := writePrivateKey(material.CAKeyFile, material.CAKey); err != nil {
		return GatewayMaterial{}, err
	}
	if err := atomicfile.Write(material.CACertFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644); err != nil {
		return GatewayMaterial{}, err
	}
	return material, nil
}

func tunnelMaterialDirectory(bootstrapDir string, material GatewayMaterial) (string, error) {
	if !filepath.IsAbs(bootstrapDir) {
		return "", errors.New("bootstrap path must be absolute")
	}
	if !hex64.MatchString(material.InstallationID) || !hex64.MatchString(material.FRPSToken) {
		return "", errors.New("invalid tunnel material identity")
	}
	if material.CACertificate == nil || material.CAKey == nil {
		return "", errors.New("tunnel CA is required to issue a client identity")
	}
	directory := filepath.Join(filepath.Clean(bootstrapDir), TunnelMaterialDir)
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return "", err
	}
	return directory, nil
}

func tunnelMaterialPaths(directory string) TunnelMaterial {
	return TunnelMaterial{
		Directory:       directory,
		TokenFile:       filepath.Join(directory, FRPSTokenName),
		CertificateFile: filepath.Join(directory, TunnelClientCertName),
		KeyFile:         filepath.Join(directory, TunnelClientKeyName),
		CACertFile:      filepath.Join(directory, TunnelCACertName),
	}
}

func writeAgentTrust(delivered TunnelMaterial, material GatewayMaterial) error {
	if err := atomicfile.Write(delivered.TokenFile, []byte(material.FRPSToken+"\n"), 0o600); err != nil {
		return err
	}
	return atomicfile.Write(delivered.CACertFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: material.CACertificate.Raw}), 0o644)
}

func validTunnelClient(certificate *x509.Certificate, material GatewayMaterial, now time.Time) bool {
	if certificate.IsCA || certificate.Subject.CommonName != "remote-everything-tunnel-"+material.InstallationID ||
		certificate.KeyUsage&x509.KeyUsageDigitalSignature == 0 ||
		now.Before(certificate.NotBefore) || now.After(certificate.NotAfter) {
		return false
	}
	roots := x509.NewCertPool()
	roots.AddCert(material.CACertificate)
	_, err := certificate.Verify(x509.VerifyOptions{Roots: roots, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth}})
	return err == nil
}

// EnsureTunnelMaterial reuses an existing client identity so running agents can still authenticate.
func EnsureTunnelMaterial(bootstrapDir string, material GatewayMaterial) (TunnelMaterial, error) {
	directory, err := tunnelMaterialDirectory(bootstrapDir, material)
	if err != nil {
		return TunnelMaterial{}, err
	}
	delivered := tunnelMaterialPaths(directory)
	if err := writeAgentTrust(delivered, material); err != nil {
		return TunnelMaterial{}, err
	}
	certPEM, certErr := os.ReadFile(delivered.CertificateFile)
	keyPEM, keyErr := os.ReadFile(delivered.KeyFile)
	if certErr == nil || keyErr == nil {
		if certErr != nil || keyErr != nil {
			return TunnelMaterial{}, errors.New("incomplete tunnel client identity")
		}
		certificate, err := parseCertificate(certPEM)
		if err != nil {
			return TunnelMaterial{}, err
		}
		key, err := parsePrivateKey(keyPEM)
		if err != nil {
			return TunnelMaterial{}, err
		}
		if !publicKeysMatch(certificate, key) || !validTunnelClient(certificate, material, time.Now()) {
			return TunnelMaterial{}, errors.New("tunnel client identity does not match the tunnel CA")
		}
		delivered.Fingerprint = fingerprint(certificate.Raw)
		return delivered, nil
	}
	if !errors.Is(certErr, os.ErrNotExist) || !errors.Is(keyErr, os.ErrNotExist) {
		return TunnelMaterial{}, errors.New("cannot read tunnel client identity")
	}
	return RenewTunnelMaterial(bootstrapDir, material)
}

// RenewTunnelMaterial issues a new client identity under the same CA. The old certificate remains valid.
func RenewTunnelMaterial(bootstrapDir string, material GatewayMaterial) (TunnelMaterial, error) {
	directory, err := tunnelMaterialDirectory(bootstrapDir, material)
	if err != nil {
		return TunnelMaterial{}, err
	}
	delivered := tunnelMaterialPaths(directory)
	if err := writeAgentTrust(delivered, material); err != nil {
		return TunnelMaterial{}, err
	}
	clientKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return TunnelMaterial{}, err
	}
	serial, err := secret.Serial()
	if err != nil {
		return TunnelMaterial{}, err
	}
	now := time.Now().UTC()
	template := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: "remote-everything-tunnel-" + material.InstallationID},
		NotBefore:    now.Add(-5 * time.Minute), NotAfter: now.AddDate(1, 0, 0),
		KeyUsage:    x509.KeyUsageDigitalSignature,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, material.CACertificate, &clientKey.PublicKey, material.CAKey)
	if err != nil {
		return TunnelMaterial{}, err
	}
	delivered.Fingerprint = fingerprint(der)
	if err := atomicfile.Write(delivered.CertificateFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644); err != nil {
		return TunnelMaterial{}, err
	}
	if err := writePrivateKey(delivered.KeyFile, clientKey); err != nil {
		return TunnelMaterial{}, err
	}
	return delivered, nil
}

func fingerprint(certificateDER []byte) string {
	value := sha256.Sum256(certificateDER)
	return hex.EncodeToString(value[:])
}
