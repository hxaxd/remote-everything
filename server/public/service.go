package main

import (
	"net"
	"net/http"
	"net/url"
	"strings"

	"github.com/hxaxd/remote-everything/internal/client/webclient"
	"github.com/hxaxd/remote-everything/internal/gateway/devicecore"
	"github.com/hxaxd/remote-everything/internal/gateway/entrance"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/infra/logline"
)

type publicService struct {
	state      gatewaycore.State
	trust      *devicecore.Trust
	webHandler *webclient.Handler
}

func (service *publicService) State() gatewaycore.State {
	return service.state
}

func (service *publicService) Trust() *devicecore.Trust {
	return service.trust
}

func (service *publicService) Surfaces() ([]entrance.Surface, error) {
	return []entrance.Surface{
		plainSurface(service.listen("status"), service.entranceHandler()),
		plainSurface(service.listen("pairing"), service.trust.PairHandler()),
	}, nil
}

func (service *publicService) entranceHandler() http.Handler {
	domain := strings.ToLower(hostOf(service.state.Origin))
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		host := strings.ToLower(hostOf(request.Host))
		if rawPath(request) == devicecore.TLSAskPath {
			service.trust.ServeHTTP(writer, request)
			return
		}
		if prefix, appID, ok := gatewaycore.ParseAppHost(host, domain); ok {
			if node, found := gatewaycore.NodeByPrefix(service.state.Nodes, prefix); found {
				var appHandler http.Handler = service.trust.AppHandler(node.ID, appID)
				if service.webHandler != nil {
					appHandler = service.webHandler.WithWebSession(appHandler)
				}
				appHandler.ServeHTTP(writer, request)
				return
			}
		}
		if host == domain {
			if service.webHandler != nil && service.webHandler.IsWebClientRequest(request) {
				service.webHandler.ServeHTTP(writer, request)
				return
			}
			var coreHandler http.Handler = service.trust
			if service.webHandler != nil {
				coreHandler = service.webHandler.WithWebSession(coreHandler)
			}
			coreHandler.ServeHTTP(writer, request)
			return
		}
		gatewaycore.WriteJSON(writer, http.StatusNotFound, gatewaycore.Error("not_found"))
	})
}

func hostOf(value string) string {
	if parsed, err := url.Parse(value); err == nil && parsed.Hostname() != "" {
		return parsed.Hostname()
	}
	if host, _, err := net.SplitHostPort(value); err == nil {
		return host
	}
	return value
}

// Use the same undecoded path as the device trust handler.
func rawPath(request *http.Request) string {
	return request.URL.EscapedPath()
}

func plainSurface(address string, handler http.Handler) entrance.Surface {
	server := gatewaycore.NewServer(address, handler)
	return entrance.Surface{
		Address: address,
		Bind:    func(listener net.Listener) error { return server.Serve(listener) },
	}
}

func (service *publicService) listen(name string) string {
	address, err := service.state.Address(name)
	if err != nil {
		panic(err)
	}
	return address
}

func openPublicTrust(root string, state gatewaycore.State, revoked func(fingerprint string) error) (*devicecore.Trust, error) {
	gateway, err := gatewaycore.New(state, root)
	if err != nil {
		return nil, err
	}
	gateway.SetApplicationResponsePolicy(restrictPublicApplicationCookies)
	return devicecore.Open(devicecore.Config{
		Root: root, InstallationID: state.InstallationID, Origin: state.Origin,
		Node: gateway, Revoked: revoked, Log: logline.Log, Audit: logline.Audit,
	})
}

func openPublicService(root string) (*publicService, error) {
	paths, err := newPublicPaths(root)
	if err != nil {
		return nil, err
	}
	state, err := paths.loadState()
	if err != nil {
		return nil, err
	}
	sessionMgr, err := webclient.NewSessionManager(paths.root)
	if err != nil {
		return nil, err
	}
	// Revocation also closes sessions held by this gateway.
	trust, err := openPublicTrust(paths.root, state, sessionMgr.RevokeFingerprint)
	if err != nil {
		return nil, err
	}
	webHandler, err := webclient.NewHandler(trust, sessionMgr)
	if err != nil {
		return nil, err
	}
	return &publicService{state: state, trust: trust, webHandler: webHandler}, nil
}
