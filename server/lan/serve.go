package main

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"path/filepath"
	"strconv"
	"sync"

	"github.com/hxaxd/remote-everything/internal/gateway/devicecore"
	"github.com/hxaxd/remote-everything/internal/gateway/entrance"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/infra/logline"
	"github.com/hxaxd/remote-everything/internal/infra/netaddr"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

const applicationHost = "0.0.0.0"

type lanService struct {
	root  string
	state lanState
	trust *devicecore.Trust

	applications   map[string]lanApplication
	applicationsMu sync.Mutex
}

func openLANTrust(root string, state lanState, gateway *gatewaycore.Gateway) (*devicecore.Trust, error) {
	certificate, err := loadLANCertificate(root, state)
	if err != nil {
		return nil, err
	}
	return devicecore.Open(devicecore.Config{
		Root: root, InstallationID: state.InstallationID, Origin: state.Origin,
		Certificate: certificate, ApproveOnRedemption: !state.RequireApproval, Node: gateway,
		Log: logline.Log, Audit: logline.Audit,
	})
}

func openLANService(root string) (*lanService, error) {
	state, err := loadLANState(root)
	if err != nil {
		return nil, err
	}
	gateway, err := gatewaycore.New(state.State, root)
	if err != nil {
		return nil, err
	}
	trust, err := openLANTrust(root, state, gateway)
	if err != nil {
		return nil, err
	}
	service := &lanService{root: root, state: state, applications: map[string]lanApplication{}}
	for _, application := range state.Applications {
		service.applications[application.key()] = application
	}
	gateway.SetAppAddressing(service)
	service.trust = trust

	return service, nil
}

func (service *lanService) State() gatewaycore.State {
	return service.state.State
}

func (service *lanService) Trust() *devicecore.Trust {
	return service.trust
}

func (service *lanService) Surfaces() ([]entrance.Surface, error) {
	listenAddress, err := service.state.listener()
	if err != nil {
		return nil, errors.New("LAN state is missing its listener")
	}
	configuration, err := service.tls()
	if err != nil {
		return nil, err
	}
	server := gatewaycore.NewServer(listenAddress, devicecore.WithClientFingerprint(service.trust))
	server.TLSConfig = configuration
	surfaces := []entrance.Surface{{
		Address: listenAddress,
		Bind:    func(listener net.Listener) error { return server.ServeTLS(listener, "", "") },
	}}
	return append(surfaces, service.applicationSurfaces(configuration)...), nil
}

// Restore each saved origin independently. A port claimed while offline is reassigned on next open.
func (service *lanService) applicationSurfaces(configuration *tls.Config) []entrance.Surface {
	service.applicationsMu.Lock()
	defer service.applicationsMu.Unlock()
	host, err := service.state.applicationsHost()
	if err != nil {
		logline.Log("gateway", "error", "the address this entrance serves applications on is unreadable", "code", err.Error())
		return nil
	}
	surfaces := make([]entrance.Surface, 0, len(service.state.Applications))
	kept := make([]lanApplication, 0, len(service.state.Applications))
	for _, application := range service.state.Applications {
		address := application.address(host)
		listener, err := net.Listen("tcp4", address)
		if err != nil {
			logline.Log("gateway", "warn", "an application's address is taken; it will be served at a new origin when it is opened again",
				"node_id", application.NodeID, "app_id", application.AppID, "address", address)
			delete(service.applications, application.key())
			continue
		}
		kept = append(kept, application)
		surfaces = append(surfaces, service.applicationSurface(application, address, configuration, listener))
	}
	if len(kept) != len(service.state.Applications) {
		service.state.Applications = kept
		if err := service.state.save(service.root); err != nil {
			logline.Log("gateway", "error", "the dropped application origins could not be written down", "code", err.Error())
		}
	}
	return surfaces
}

func (service *lanService) applicationSurface(application lanApplication, address string, configuration *tls.Config, listener net.Listener) entrance.Surface {
	appHandler := devicecore.WithClientFingerprint(service.trust.AppHandler(application.NodeID, application.AppID))
	server := gatewaycore.NewServer(address, appHandler)
	server.TLSConfig = configuration
	return entrance.Surface{
		Address:  address,
		Listener: listener,
		Bind:     func(listener net.Listener) error { return server.ServeTLS(listener, "", "") },
	}
}

// Bind the application listener before handing its origin to the client.
func (service *lanService) Origin(nodeID, appID string) (string, error) {
	if !validSHA256.MatchString(nodeID) || !wire.ValidAppID(appID) {
		return "", errors.New("invalid application")
	}
	if _, ok := service.state.FindNode(nodeID); !ok {
		return "", errors.New("this entrance serves no such node")
	}
	host, err := service.state.host()
	if err != nil {
		return "", err
	}
	service.applicationsMu.Lock()
	defer service.applicationsMu.Unlock()
	application, ok := service.applications[applicationKey(nodeID, appID)]
	if !ok {
		if application, err = service.startApplication(nodeID, appID); err != nil {
			return "", err
		}
	}
	return application.origin(host), nil
}

func (service *lanService) startApplication(nodeID, appID string) (lanApplication, error) {
	host, err := service.state.applicationsHost()
	if err != nil {
		return lanApplication{}, err
	}
	address, err := netaddr.Reserve(host)
	if err != nil {
		return lanApplication{}, err
	}
	_, portText, err := net.SplitHostPort(address)
	if err != nil {
		return lanApplication{}, err
	}
	port, err := strconv.Atoi(portText)
	if err != nil || !validPort(port) {
		return lanApplication{}, errors.New("no port available for an application")
	}
	application := lanApplication{NodeID: nodeID, AppID: appID, Port: port}
	configuration, err := service.tls()
	if err != nil {
		return lanApplication{}, err
	}
	listenAddress := application.address(host)
	listener, err := net.Listen("tcp4", listenAddress)
	if err != nil {
		return lanApplication{}, err
	}
	surface := service.applicationSurface(application, listenAddress, configuration, listener)
	previous := service.state.Applications
	service.state.Applications = append(append([]lanApplication{}, previous...), application)
	if err := service.state.save(service.root); err != nil {
		service.state.Applications = previous
		_ = listener.Close()
		return lanApplication{}, err
	}
	service.applications[application.key()] = application
	go func() {
		if err := surface.Bind(listener); err != nil {
			logline.Log("gateway", "error", "an application stopped answering", "node_id", nodeID, "app_id", appID, "code", err.Error())
		}
	}()
	return application, nil
}

func (service *lanService) tls() (*tls.Config, error) {
	certificatePair, err := tls.LoadX509KeyPair(
		filepath.Join(service.root, service.state.LAN.CertificateFile),
		filepath.Join(service.root, service.state.LAN.PrivateKeyFile),
	)
	if err != nil {
		return nil, errors.New("LAN TLS material unavailable")
	}
	deviceIssuers := x509.NewCertPool()
	deviceIssuers.AddCert(service.trust.Issuer())
	return &tls.Config{
		MinVersion:   tls.VersionTLS12,
		Certificates: []tls.Certificate{certificatePair},
		ClientAuth:   tls.VerifyClientCertIfGiven,
		ClientCAs:    deviceIssuers,
	}, nil
}

func applicationKey(nodeID, appID string) string {
	return nodeID + "/" + appID
}

func (application lanApplication) key() string {
	return applicationKey(application.NodeID, application.AppID)
}

func (application lanApplication) address(host string) string {
	return net.JoinHostPort(host, strconv.Itoa(application.Port))
}

func (application lanApplication) origin(host string) string {
	return "https://" + net.JoinHostPort(host, strconv.Itoa(application.Port))
}

func withoutApplicationsOf(applications []lanApplication, nodeID string) []lanApplication {
	kept := make([]lanApplication, 0, len(applications))
	for _, application := range applications {
		if application.NodeID != nodeID {
			kept = append(kept, application)
		}
	}
	return kept
}
