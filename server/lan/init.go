package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/hxaxd/remote-everything/internal/backplane/tunnelbootstrap"
	"github.com/hxaxd/remote-everything/internal/gateway/devicecore"
	"github.com/hxaxd/remote-everything/internal/gateway/entrance"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/infra/jsonfile"
	"github.com/hxaxd/remote-everything/internal/infra/netaddr"
	"github.com/hxaxd/remote-everything/internal/infra/secret"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

var (
	validDNSName            = regexp.MustCompile(`^[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$`)
	validSHA256             = regexp.MustCompile(`^[a-f0-9]{64}$`)
	validLANCertificateFile = regexp.MustCompile(`^lan-server-[a-f0-9]{64}\.crt\.pem$`)
	validLANKeyFile         = regexp.MustCompile(`^lan-server-[a-f0-9]{64}\.key\.pem$`)
)

const (
	listenerName   = "lan"
	listenerPort   = 58626
	lanStateFile   = "lan.json"
	nodeTunnelHost = tunnelbootstrap.NodeTunnelHost
	nodeTunnelPort = tunnelbootstrap.NodeTunnelPort
)

type lanState struct {
	gatewaycore.State
	LAN              lanCertificate   `json:"lan"`
	Applications     []lanApplication `json:"applications"`
	ApplicationsHost string           `json:"applications_host"`
	RequireApproval  bool             `json:"require_approval,omitempty"`
}

// Persist the port because browser storage belongs to the application’s origin.
type lanApplication struct {
	NodeID string `json:"node_id"`
	AppID  string `json:"app_id"`
	Port   int    `json:"port"`
}

func validPort(port int) bool {
	return port >= 1024 && port <= 65535
}

type lanCertificate struct {
	CertificateFingerprint string `json:"certificate_fingerprint"`
	CertificateFile        string `json:"certificate_file"`
	PrivateKeyFile         string `json:"private_key_file"`
}

func validLANHost(host string) bool {
	if host == "" {
		return false
	}
	ip := net.ParseIP(host)
	return (ip != nil && ip.To4() != nil) || (ip == nil && validDNSName.MatchString(host))
}

func (state lanState) host() (string, error) {
	parsed, err := url.Parse(state.Origin)
	if err != nil || parsed.Hostname() == "" {
		return "", errors.New("invalid LAN state")
	}
	return parsed.Hostname(), nil
}

func (state lanState) listener() (string, error) {
	return state.Address(listenerName)
}

func (state lanState) applicationsHost() (string, error) {
	if state.ApplicationsHost != "" {
		return state.ApplicationsHost, nil
	}
	listenAddress, err := state.listener()
	if err != nil {
		return "", err
	}
	host, _, err := net.SplitHostPort(listenAddress)
	if err != nil {
		return "", errors.New("invalid LAN state")
	}
	return host, nil
}

func (state *lanState) ensureFRPS() error {
	for _, l := range state.Listeners {
		if l.Name == "frps" {
			return nil
		}
	}
	address, err := state.AllocateNodeAddress("0.0.0.0", tunnelbootstrap.FRPSPort)
	if err != nil {
		return err
	}
	state.Listeners = append(state.Listeners, gatewaycore.Listener{Name: "frps", Address: address})
	return state.Validate()
}

func (state lanState) save(root string) error {
	return jsonfile.Write(filepath.Join(root, lanStateFile), state, 0o600)
}

func (state lanState) validate() error {
	listenAddress, err := state.listener()
	if err != nil {
		return errors.New("invalid LAN state")
	}
	host, err := state.host()
	if err != nil {
		return err
	}
	_, port, _ := net.SplitHostPort(listenAddress)
	expectedOrigin := "https://" + net.JoinHostPort(host, port)
	expectedCertificate := "lan-server-" + state.LAN.CertificateFingerprint + ".crt.pem"
	expectedKey := "lan-server-" + state.LAN.CertificateFingerprint + ".key.pem"
	if !validLANHost(host) ||
		(state.ApplicationsHost != "" && !netaddr.ValidListenHost(state.ApplicationsHost)) ||
		!validSHA256.MatchString(state.LAN.CertificateFingerprint) ||
		state.Origin != expectedOrigin ||
		state.LAN.CertificateFile != expectedCertificate || state.LAN.PrivateKeyFile != expectedKey ||
		!validLANCertificateFile.MatchString(state.LAN.CertificateFile) || !validLANKeyFile.MatchString(state.LAN.PrivateKeyFile) {
		return errors.New("invalid LAN state")
	}
	seenApplications := map[string]bool{}
	seenApplicationPorts := map[int]bool{}
	for _, application := range state.Applications {
		if !validSHA256.MatchString(application.NodeID) || !wire.ValidAppID(application.AppID) || !validPort(application.Port) ||
			seenApplications[application.key()] || seenApplicationPorts[application.Port] {
			return errors.New("invalid LAN state")
		}
		if _, ok := state.FindNode(application.NodeID); !ok {
			return errors.New("invalid LAN state")
		}
		seenApplications[application.key()] = true
		seenApplicationPorts[application.Port] = true
	}
	return nil
}

type lanInitResult struct {
	OK                     bool   `json:"ok"`
	InstallationID         string `json:"installation_id"`
	ListenAddress          string `json:"listen_address"`
	Origin                 string `json:"origin"`
	CertificateFingerprint string `json:"certificate_fingerprint"`
	PublicKeyPin           string `json:"public_key_pin"`
	ApplicationsHost       string `json:"applications_host"`
	RequireApproval        bool   `json:"require_approval,omitempty"`
	FRPSListen             string `json:"frps_listen,omitempty"`
	FRPSTokenFile          string `json:"frps_token_file,omitempty"`
	TunnelCAFile           string `json:"tunnel_ca_file,omitempty"`
	TunnelServerCertFile   string `json:"tunnel_server_certificate_file,omitempty"`
	TunnelServerKeyFile    string `json:"tunnel_server_key_file,omitempty"`
	TunnelServerName       string `json:"tunnel_server_name,omitempty"`
}

func withLANTunnel(result lanInitResult, root string, state lanState) lanInitResult {
	if address, err := state.Address("frps"); err == nil {
		result.FRPSListen = address
		result.FRPSTokenFile = filepath.Join(root, tunnelbootstrap.FRPSTokenName)
		result.TunnelCAFile = filepath.Join(root, tunnelbootstrap.TunnelCACertName)
		result.TunnelServerCertFile = filepath.Join(root, tunnelbootstrap.TunnelServerCertName)
		result.TunnelServerKeyFile = filepath.Join(root, tunnelbootstrap.TunnelServerKeyName)
		result.TunnelServerName = tunnelbootstrap.TunnelServerName
	}
	return result
}

func writeNewFile(path string, contents []byte, mode os.FileMode) error {
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	if _, err := file.Write(contents); err != nil {
		_ = file.Close()
		_ = os.Remove(path)
		return err
	}
	if err := file.Sync(); err != nil {
		_ = file.Close()
		_ = os.Remove(path)
		return err
	}
	return file.Close()
}

func parseLANCertificate(certificateFile, keyFile, host string) (*x509.Certificate, error) {
	pair, err := tls.LoadX509KeyPair(certificateFile, keyFile)
	if err != nil || len(pair.Certificate) == 0 {
		return nil, errors.New("invalid LAN TLS material")
	}
	certificate, err := x509.ParseCertificate(pair.Certificate[0])
	if err != nil {
		return nil, err
	}
	if err := certificate.VerifyHostname(host); err != nil {
		return nil, errors.New("LAN certificate does not cover the requested host")
	}
	if time.Now().Before(certificate.NotBefore) || time.Now().After(certificate.NotAfter) {
		return nil, errors.New("LAN certificate is not currently valid")
	}
	return certificate, nil
}

func generateLANCertificate(host string, validDays int) (*x509.Certificate, []byte, []byte, error) {
	privateKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, nil, err
	}
	serial, err := secret.Serial()
	if err != nil {
		return nil, nil, nil, err
	}
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber: serial, Subject: pkix.Name{CommonName: "Remote Everything LAN"},
		NotBefore: now.Add(-5 * time.Minute), NotAfter: now.Add(time.Duration(validDays) * 24 * time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, BasicConstraintsValid: true,
	}
	ip := net.ParseIP(host)
	if ip != nil {
		template.IPAddresses = []net.IP{ip}
	} else {
		template.DNSNames = []string{host}
	}
	certificateDER, err := x509.CreateCertificate(rand.Reader, template, template, &privateKey.PublicKey, privateKey)
	if err != nil {
		return nil, nil, nil, err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(privateKey)
	if err != nil {
		return nil, nil, nil, err
	}
	certificate, err := x509.ParseCertificate(certificateDER)
	if err != nil {
		return nil, nil, nil, err
	}
	return certificate,
		pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: certificateDER}),
		pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}), nil
}

func runLANNode(parts []string, output io.Writer) error {
	return entrance.RunNode(parts, openLANNodes, output)
}

func runLANTunnelRenew(parts []string, output io.Writer) error {
	return entrance.RunTunnelRenew(parts, openLANNodes, output)
}

func repairLANPorts(root string) (lanInitResult, error) {
	state, err := loadLANState(root)
	if err != nil {
		return lanInitResult{}, err
	}
	certificate, err := loadLANCertificate(root, state)
	if err != nil {
		return lanInitResult{}, err
	}
	preferred := map[string]int{listenerName: listenerPort}
	if _, err := state.Address("frps"); err == nil {
		preferred["frps"] = tunnelbootstrap.FRPSPort
	}
	repairedShared, err := state.State.Repair(preferred)
	if err != nil {
		return lanInitResult{}, err
	}
	state.State = repairedShared
	listenAddress, err := state.listener()
	if err != nil {
		return lanInitResult{}, err
	}
	_, port, _ := net.SplitHostPort(listenAddress)
	host, err := state.host()
	if err != nil {
		return lanInitResult{}, err
	}
	state.Origin = "https://" + net.JoinHostPort(host, port)
	if err := state.save(root); err != nil {
		return lanInitResult{}, err
	}
	return withLANTunnel(lanInitResult{
		OK: true, InstallationID: state.InstallationID, ListenAddress: listenAddress,
		Origin: state.Origin, CertificateFingerprint: state.LAN.CertificateFingerprint,
		PublicKeyPin:     devicecore.PublicKeyPin(certificate),
		ApplicationsHost: state.ApplicationsHost,
		RequireApproval:  state.RequireApproval,
	}, root, state), nil
}

func loadLANState(root string) (lanState, error) {
	if !filepath.IsAbs(root) {
		return lanState{}, errors.New("state path must be absolute")
	}
	root = filepath.Clean(root)
	var state lanState
	if err := jsonfile.Read(filepath.Join(root, lanStateFile), &state); err != nil {
		return lanState{}, err
	}
	if err := state.Validate(); err != nil {
		return lanState{}, err
	}
	if err := state.validate(); err != nil {
		return lanState{}, err
	}
	return state, nil
}

func lanCertificateNames(fingerprint string) (string, string) {
	return "lan-server-" + fingerprint + ".crt.pem", "lan-server-" + fingerprint + ".key.pem"
}

func writeLANCertificatePair(root string, certificate *x509.Certificate, certificatePEM, keyPEM []byte) (string, string, error) {
	fingerprint := devicecore.CertificateFingerprint(certificate)
	certificateName, keyName := lanCertificateNames(fingerprint)
	certificatePath := filepath.Join(root, certificateName)
	keyPath := filepath.Join(root, keyName)
	if err := writeNewFile(keyPath, keyPEM, 0o600); err != nil {
		return "", "", err
	}
	if err := writeNewFile(certificatePath, certificatePEM, 0o644); err != nil {
		_ = os.Remove(keyPath)
		return "", "", err
	}
	return certificateName, keyName, nil
}

func loadLANCertificate(root string, state lanState) (*x509.Certificate, error) {
	host, err := state.host()
	if err != nil {
		return nil, err
	}
	certificate, err := parseLANCertificate(filepath.Join(root, state.LAN.CertificateFile), filepath.Join(root, state.LAN.PrivateKeyFile), host)
	if err != nil {
		return nil, err
	}
	if devicecore.CertificateFingerprint(certificate) != state.LAN.CertificateFingerprint {
		return nil, errors.New("LAN certificate fingerprint does not match state")
	}
	return certificate, nil
}

type lanInitConfig struct {
	requireApproval bool
	tunnel          bool
}

type LANInitOption func(*lanInitConfig)

func WithRequireApproval(require bool) LANInitOption {
	return func(c *lanInitConfig) { c.requireApproval = require }
}

func WithTunnel(tunnel bool) LANInitOption {
	return func(c *lanInitConfig) { c.tunnel = tunnel }
}

func reconcileLANState(root, host, applicationsHost, installationID, fingerprint, certificateFile, keyFile string, requireApproval, tunnel bool) (lanState, error) {
	state, err := loadLANState(root)
	if errors.Is(err, os.ErrNotExist) {
		preferences := []gatewaycore.ListenerPreference{
			{Name: listenerName, Host: "0.0.0.0", PreferredPort: listenerPort},
		}
		if tunnel {
			preferences = append(preferences, gatewaycore.ListenerPreference{
				Name: "frps", Host: "0.0.0.0", PreferredPort: 58630,
			})
		}
		listeners, allocateErr := gatewaycore.AllocateListeners(preferences)
		if allocateErr != nil {
			return lanState{}, allocateErr
		}
		listenAddress, addressErr := gatewaycore.State{Listeners: listeners}.Address(listenerName)
		if addressErr != nil {
			return lanState{}, addressErr
		}
		_, port, _ := net.SplitHostPort(listenAddress)
		shared, stateErr := gatewaycore.NewState(installationID, "https://"+net.JoinHostPort(host, port), listeners)
		if stateErr != nil {
			return lanState{}, stateErr
		}
		state = lanState{
			State: shared,
			LAN: lanCertificate{
				CertificateFingerprint: fingerprint, CertificateFile: certificateFile, PrivateKeyFile: keyFile,
			},
			Applications:    []lanApplication{},
			RequireApproval: requireApproval,
		}
	} else if err != nil {
		return lanState{}, err
	} else if existingHost, hostErr := state.host(); hostErr != nil || existingHost != host || state.LAN.CertificateFingerprint != fingerprint || state.LAN.CertificateFile != certificateFile || state.LAN.PrivateKeyFile != keyFile {
		return lanState{}, errors.New("existing LAN state does not match host or certificate")
	} else {
		state.RequireApproval = requireApproval
		if tunnel {
			if err := state.ensureFRPS(); err != nil {
				return lanState{}, err
			}
		}
	}
	state.ApplicationsHost = applicationsHost
	if _, err := state.Address("frps"); err == nil {
		material, err := tunnelbootstrap.EnsureGatewayMaterial(root, installationID)
		if err != nil {
			return lanState{}, err
		}
		if _, err := tunnelbootstrap.EnsureServerMaterial(material); err != nil {
			return lanState{}, err
		}
	}
	if err := jsonfile.Write(filepath.Join(root, lanStateFile), state, 0o600); err != nil {
		return lanState{}, err
	}
	return state, nil
}

func initializeLAN(root, host, applicationsHost string, validDays int, opts ...LANInitOption) (lanInitResult, error) {
	config := lanInitConfig{}
	for _, opt := range opts {
		opt(&config)
	}
	host = strings.TrimSpace(host)
	applicationsHost = strings.TrimSpace(applicationsHost)
	if !validLANHost(host) {
		return lanInitResult{}, errors.New("invalid LAN host")
	}
	if applicationsHost != "" && !netaddr.ValidListenHost(applicationsHost) {
		return lanInitResult{}, errors.New("invalid applications host")
	}
	if validDays < 1 || validDays > 3650 {
		return lanInitResult{}, errors.New("valid-days must be between 1 and 3650")
	}
	if !filepath.IsAbs(root) {
		return lanInitResult{}, errors.New("state path must be absolute")
	}
	if err := os.MkdirAll(filepath.Clean(root), 0o700); err != nil {
		return lanInitResult{}, err
	}
	existing, stateErr := loadLANState(root)
	installationID := ""
	if stateErr == nil {
		existingHost, hostErr := existing.host()
		if hostErr != nil || existingHost != host {
			return lanInitResult{}, errors.New("existing LAN state serves another host")
		}
		installationID = existing.InstallationID
	} else if errors.Is(stateErr, os.ErrNotExist) {
		var secretErr error
		if installationID, secretErr = secret.Hex(32); secretErr != nil {
			return lanInitResult{}, secretErr
		}
	} else {
		return lanInitResult{}, stateErr
	}

	var err error
	var certificate *x509.Certificate
	var certificateFile, keyFile string
	createdCertificate := false
	if stateErr == nil {
		certificate, err = loadLANCertificate(root, existing)
		certificateFile, keyFile = existing.LAN.CertificateFile, existing.LAN.PrivateKeyFile
	} else {
		var certificatePEM, keyPEM []byte
		certificate, certificatePEM, keyPEM, err = generateLANCertificate(host, validDays)
		if err == nil {
			certificateFile, keyFile, err = writeLANCertificatePair(root, certificate, certificatePEM, keyPEM)
			createdCertificate = err == nil
		}
	}
	if err != nil {
		return lanInitResult{}, err
	}
	fingerprint := devicecore.CertificateFingerprint(certificate)
	state, err := reconcileLANState(root, host, applicationsHost, installationID, fingerprint, certificateFile, keyFile, config.requireApproval, config.tunnel)
	if err != nil {
		if createdCertificate {
			_ = os.Remove(filepath.Join(root, certificateFile))
			_ = os.Remove(filepath.Join(root, keyFile))
		}
		return lanInitResult{}, err
	}
	listenAddress, err := state.listener()
	if err != nil {
		return lanInitResult{}, err
	}
	applicationsListen, err := state.applicationsHost()
	if err != nil {
		return lanInitResult{}, err
	}
	return withLANTunnel(lanInitResult{
		OK: true, InstallationID: state.InstallationID, ListenAddress: listenAddress, Origin: state.Origin,
		CertificateFingerprint: state.LAN.CertificateFingerprint, PublicKeyPin: devicecore.PublicKeyPin(certificate),
		ApplicationsHost: applicationsListen,
		RequireApproval:  state.RequireApproval,
	}, root, state), nil
}

type lanNodes struct {
	root  string
	state lanState
}

func openLANNodes(root string) (entrance.NodeShape, error) {
	return &lanNodes{root: root}, nil
}

func (nodes *lanNodes) State() (gatewaycore.State, error) {
	state, err := loadLANState(nodes.root)
	if err != nil {
		return gatewaycore.State{}, err
	}
	nodes.state = state
	return state.State, nil
}

func (nodes *lanNodes) Save(state gatewaycore.State) error {
	nodes.state.State = state
	return nodes.state.save(nodes.root)
}

func (nodes *lanNodes) Trust() (*devicecore.Trust, error) {
	state, err := loadLANState(nodes.root)
	if err != nil {
		return nil, err
	}
	gateway, err := gatewaycore.New(state.State, nodes.root)
	if err != nil {
		return nil, err
	}
	return openLANTrust(nodes.root, state, gateway)
}

func (nodes *lanNodes) PlaceNode(nodeID, address string) (gatewaycore.State, entrance.Placement, error) {
	if address != "" {
		if !netaddr.ValidUnicast(address) {
			return gatewaycore.State{}, entrance.Placement{}, errors.New("invalid node address")
		}
		return nodes.state.State, entrance.Placement{Address: address}, nil
	}
	if err := nodes.state.ensureFRPS(); err != nil {
		return gatewaycore.State{}, entrance.Placement{}, err
	}
	material, err := tunnelbootstrap.EnsureGatewayMaterial(nodes.root, nodes.state.InstallationID)
	if err != nil {
		return gatewaycore.State{}, entrance.Placement{}, err
	}
	if _, err := tunnelbootstrap.EnsureServerMaterial(material); err != nil {
		return gatewaycore.State{}, entrance.Placement{}, err
	}
	where := ""
	if existing, ok := nodes.state.FindNode(nodeID); ok {
		where = existing.Address
	} else if where, err = nodes.state.AllocateNodeAddress(nodeTunnelHost, nodeTunnelPort); err != nil {
		return gatewaycore.State{}, entrance.Placement{}, err
	}
	return nodes.state.State, entrance.Placement{Address: where, Tunnel: &material}, nil
}

func (nodes *lanNodes) TookNodeAway(nodeID string) error {
	nodes.state.Applications = withoutApplicationsOf(nodes.state.Applications, nodeID)
	return nil
}

func (nodes *lanNodes) TunnelMaterial() (tunnelbootstrap.GatewayMaterial, error) {
	state, err := loadLANState(nodes.root)
	if err != nil {
		return tunnelbootstrap.GatewayMaterial{}, err
	}
	if _, err := state.Address("frps"); err != nil {
		return tunnelbootstrap.GatewayMaterial{}, errors.New("this entrance has no tunnel")
	}
	return tunnelbootstrap.EnsureGatewayMaterial(nodes.root, state.InstallationID)
}

func addLANNode(root, name, nodeID, nodeAddress, link, bootstrapDir string) (entrance.NodeResult, error) {
	return entrance.AddNode(&lanNodes{root: root}, root, name, nodeID, nodeAddress, link, bootstrapDir)
}

func removeLANNode(root, nodeValue string) (entrance.NodeRemoveResult, error) {
	return entrance.RemoveNode(&lanNodes{root: root}, root, nodeValue)
}

func renewLANNodeToken(root, nodeValue, bootstrapDir string) (entrance.TokenRenewResult, error) {
	return entrance.RenewNodeToken(&lanNodes{root: root}, root, nodeValue, bootstrapDir)
}

func renewLANTunnelIdentity(root, nodeBootstrap string) (entrance.TunnelRenewResult, error) {
	return entrance.RenewTunnelIdentity(&lanNodes{root: root}, root, nodeBootstrap)
}

// Renewing the pinned certificate requires a new invitation on each paired device.
func renewLANCertificate(root string, validDays int) (lanInitResult, error) {
	if validDays < 1 || validDays > 3650 {
		return lanInitResult{}, errors.New("invalid LAN certificate renewal arguments")
	}
	state, err := loadLANState(root)
	if err != nil {
		return lanInitResult{}, err
	}
	host, err := state.host()
	if err != nil {
		return lanInitResult{}, err
	}
	certificate, certificatePEM, keyPEM, err := generateLANCertificate(host, validDays)
	if err != nil {
		return lanInitResult{}, err
	}
	fingerprint := devicecore.CertificateFingerprint(certificate)
	keyPin := devicecore.PublicKeyPin(certificate)
	certificateFile, keyFile, err := writeLANCertificatePair(root, certificate, certificatePEM, keyPEM)
	if err != nil {
		return lanInitResult{}, err
	}
	oldCertificateFile, oldKeyFile := state.LAN.CertificateFile, state.LAN.PrivateKeyFile
	state.LAN.CertificateFingerprint = fingerprint
	state.LAN.CertificateFile = certificateFile
	state.LAN.PrivateKeyFile = keyFile
	if err := state.save(root); err != nil {
		_ = os.Remove(filepath.Join(root, certificateFile))
		_ = os.Remove(filepath.Join(root, keyFile))
		return lanInitResult{}, err
	}
	_ = os.Remove(filepath.Join(root, oldCertificateFile))
	_ = os.Remove(filepath.Join(root, oldKeyFile))
	listenAddress, err := state.listener()
	if err != nil {
		return lanInitResult{}, err
	}
	return withLANTunnel(lanInitResult{
		OK: true, InstallationID: state.InstallationID, ListenAddress: listenAddress, Origin: state.Origin,
		CertificateFingerprint: fingerprint, PublicKeyPin: keyPin,
	}, root, state), nil
}

func runLANInit(parts []string, output io.Writer) error {
	flags := flag.NewFlagSet("init", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	state := flags.String("state", "", "")
	host := flags.String("host", "", "")
	applicationsHost := flags.String("applications-host", "", "")
	validDays := flags.Int("valid-days", 825, "")
	requireApproval := flags.Bool("require-approval", false, "")
	tunnel := flags.Bool("tunnel", false, "")
	if flags.Parse(parts) != nil || flags.NArg() != 0 {
		return errors.New("invalid init arguments")
	}
	opts := []LANInitOption{WithRequireApproval(*requireApproval)}
	if *tunnel {
		opts = append(opts, WithTunnel(true))
	}
	result, err := initializeLAN(*state, *host, *applicationsHost, *validDays, opts...)
	if err != nil {
		return err
	}
	return json.NewEncoder(output).Encode(result)
}
