package devicecore

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sync"
	"time"

	"github.com/hxaxd/remote-everything/internal/backplane/proxysecurity"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/infra/atomicfile"
	"github.com/hxaxd/remote-everything/internal/infra/secret"
)

var validHex64 = regexp.MustCompile(`^[a-f0-9]{64}$`)

const clientFingerprintHeader = proxysecurity.ClientFingerprintHeader

type errorResponse struct {
	OK   bool   `json:"ok"`
	Code string `json:"code"`
}

func errorBody(code string) errorResponse {
	return errorResponse{OK: false, Code: code}
}

const (
	issuerKeyName  = "device-issuer.key.pem"
	issuerCertName = "device-issuer.crt.pem"
	devicesDirName = "devices"
	invitesDirName = "invites"
)

type Node interface {
	ServeNode(nodeID string, writer http.ResponseWriter, request *http.Request)
	ServeApplication(nodeID, appID string, writer http.ResponseWriter, request *http.Request)
	ConnectedList(nodeID string) (json.RawMessage, bool)
	Nodes() []gatewaycore.Node
}

type Config struct {
	Root                string
	InstallationID      string
	Origin              string
	Certificate         *x509.Certificate
	ApproveOnRedemption bool
	Node                Node
	// Revoked also fires on renewal so sessions using the previous credential terminate.
	Revoked func(fingerprint string) error
	Log     func(component, level, message string, keyValues ...string)
	Audit   func(message string, keyValues ...string)
}

type Trust struct {
	root                string
	installationID      string
	origin              string
	certificate         *x509.Certificate
	issuer              *x509.Certificate
	approveOnRedemption bool
	devicesDir          string
	invitesDir          string
	issuerKeyFile       string
	issuerCertFile      string
	node                Node
	revoked             func(fingerprint string) error
	log                 func(component, level, message string, keyValues ...string)
	audit               func(message string, keyValues ...string)
	pairLock            sync.Mutex
	pairFailureDelay    time.Duration
	pairLimiter         *rateLimiter
	statusLimiter       *rateLimiter
}

func Open(config Config) (*Trust, error) {
	if config.Root == "" || !filepath.IsAbs(config.Root) || config.InstallationID == "" || config.Origin == "" || config.Node == nil {
		return nil, errors.New("invalid device trust configuration")
	}
	root := filepath.Clean(config.Root)
	trust := &Trust{
		root:                root,
		installationID:      config.InstallationID,
		origin:              config.Origin,
		certificate:         config.Certificate,
		approveOnRedemption: config.ApproveOnRedemption,
		devicesDir:          filepath.Join(root, devicesDirName),
		invitesDir:          filepath.Join(root, invitesDirName),
		issuerKeyFile:       filepath.Join(root, issuerKeyName),
		issuerCertFile:      filepath.Join(root, issuerCertName),
		node:                config.Node,
		revoked:             config.Revoked,
		log:                 config.Log,
		audit:               config.Audit,
		pairFailureDelay:    350 * time.Millisecond,
		pairLimiter:         newPairRateLimiter(),
		statusLimiter:       newStatusRateLimiter(),
	}
	if trust.log == nil {
		trust.log = func(string, string, string, ...string) {}
	}
	if trust.audit == nil {
		trust.audit = func(string, ...string) {}
	}
	if trust.revoked == nil {
		trust.revoked = func(string) error { return nil }
	}
	for _, directory := range []string{trust.devicesDir, trust.invitesDir} {
		if err := os.MkdirAll(directory, 0o700); err != nil {
			return nil, err
		}
	}
	issuer, err := EnsureIssuer(root)
	if err != nil {
		return nil, err
	}
	trust.issuer = issuer
	if err := trust.cleanupExpiredState(); err != nil {
		return nil, err
	}
	return trust, nil
}

func (service *Trust) revokeDevice(fingerprint string) {
	if err := service.revoked(fingerprint); err != nil {
		service.log("gateway", "warn", "state kept for a revoked device could not be cleared", "fingerprint", fingerprint, "code", err.Error())
	}
}

func (service *Trust) PairHandler() http.Handler {
	return http.HandlerFunc(service.pairHTTPHandler)
}

// Pairing shares the listener but must be reachable before a device has a credential.
func (service *Trust) ServeHTTP(writer http.ResponseWriter, request *http.Request) {
	if rawRequestPath(request) == pairRequestPath {
		service.pairHTTPHandler(writer, request)
		return
	}
	service.statusHTTPHandler(writer, request)
}

// WithClientFingerprint replaces any client-provided value with the certificate verified at this entrance.
func WithClientFingerprint(next http.Handler) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		request.Header.Del(clientFingerprintHeader)
		if request.TLS != nil {
			for _, chain := range request.TLS.VerifiedChains {
				if len(chain) == 0 {
					continue
				}
				request.Header.Set(clientFingerprintHeader, CertificateFingerprint(chain[0]))
				break
			}
		}
		next.ServeHTTP(writer, request)
	})
}

func (service *Trust) Issuer() *x509.Certificate {
	return service.issuer
}

func IssuerCertPath(root string) string {
	return filepath.Join(filepath.Clean(root), issuerCertName)
}

func EnsureIssuer(root string) (*x509.Certificate, error) {
	root = filepath.Clean(root)
	keyFile := filepath.Join(root, issuerKeyName)
	certFile := filepath.Join(root, issuerCertName)
	keyExists := false
	if _, err := os.Stat(keyFile); err == nil {
		keyExists = true
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	certExists := false
	if _, err := os.Stat(certFile); err == nil {
		certExists = true
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if keyExists || certExists {
		if !keyExists || !certExists {
			return nil, errors.New("incomplete device issuer material")
		}
		_, certificate, err := loadIssuer(root)
		return certificate, err
	}
	privateKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	serial, err := secret.Serial()
	if err != nil {
		return nil, err
	}
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber: serial, Subject: pkix.Name{CommonName: "Remote Everything Device Issuer"},
		NotBefore: now.Add(-5 * time.Minute), NotAfter: now.Add(3650 * 24 * time.Hour),
		IsCA: true, BasicConstraintsValid: true, MaxPathLen: 0, MaxPathLenZero: true,
		KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
	}
	certificateDER, err := x509.CreateCertificate(rand.Reader, template, template, &privateKey.PublicKey, privateKey)
	if err != nil {
		return nil, err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(privateKey)
	if err != nil {
		return nil, err
	}
	if err := atomicfile.Write(keyFile, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}), 0o600); err != nil {
		return nil, err
	}
	if err := atomicfile.Write(certFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: certificateDER}), 0o644); err != nil {
		return nil, err
	}
	_, certificate, err := loadIssuer(root)
	return certificate, err
}

func loadIssuer(root string) (*ecdsa.PrivateKey, *x509.Certificate, error) {
	keyPEM, err := os.ReadFile(filepath.Join(filepath.Clean(root), issuerKeyName))
	if err != nil {
		return nil, nil, err
	}
	keyBlock, rest := pem.Decode(keyPEM)
	if keyBlock == nil || len(rest) != 0 || keyBlock.Type != "PRIVATE KEY" {
		return nil, nil, errors.New("invalid issuer private key")
	}
	parsedKey, err := x509.ParsePKCS8PrivateKey(keyBlock.Bytes)
	if err != nil {
		return nil, nil, err
	}
	privateKey, ok := parsedKey.(*ecdsa.PrivateKey)
	if !ok || privateKey.Curve == nil {
		return nil, nil, errors.New("invalid issuer private key")
	}
	certPEM, err := os.ReadFile(filepath.Join(filepath.Clean(root), issuerCertName))
	if err != nil {
		return nil, nil, err
	}
	certBlock, rest := pem.Decode(certPEM)
	if certBlock == nil || len(rest) != 0 || certBlock.Type != "CERTIFICATE" {
		return nil, nil, errors.New("invalid issuer certificate")
	}
	certificate, err := x509.ParseCertificate(certBlock.Bytes)
	if err != nil {
		return nil, nil, err
	}
	if err := validateIssuer(certificate, privateKey); err != nil {
		return nil, nil, err
	}
	return privateKey, certificate, nil
}

func validateIssuer(certificate *x509.Certificate, privateKey *ecdsa.PrivateKey) error {
	issuerPublicKey, ok := certificate.PublicKey.(*ecdsa.PublicKey)
	now := time.Now()
	if !ok || !certificate.IsCA || !certificate.BasicConstraintsValid || !certificate.MaxPathLenZero || certificate.KeyUsage&x509.KeyUsageCertSign == 0 || !issuerPublicKey.Equal(&privateKey.PublicKey) ||
		certificate.Subject.CommonName != "Remote Everything Device Issuer" || certificate.Subject.String() != certificate.Issuer.String() ||
		now.Before(certificate.NotBefore) || now.After(certificate.NotAfter) || certificate.CheckSignatureFrom(certificate) != nil {
		return errors.New("issuer key and certificate do not match")
	}
	return nil
}

func (service *Trust) RunCLI(parts []string, output io.Writer) error {
	return service.runDeviceCLI(parts, output)
}
