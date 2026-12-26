package devicecore

import (
	"encoding/json"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"

	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/infra/netaddr"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

const TLSAskPath = "/__remote_everything_tls_ask"

func (service *Trust) AppHandler(nodeID, appID string) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		record, ok := service.authorizedDevice(request)
		if !ok || !slices.Contains(record.Nodes, nodeID) {
			gatewaycore.WriteJSON(writer, http.StatusUnauthorized, gatewaycore.Error("unauthorized"))
			return
		}
		service.node.ServeApplication(nodeID, appID, writer, request)
	})
}

func (service *Trust) applicationDomain() string {
	parsed, err := url.Parse(service.origin)
	if err != nil {
		return ""
	}
	return strings.ToLower(parsed.Hostname())
}

// Authorize certificate issuance only for a host reported by a connected node.
func (service *Trust) answerTLSPermission(writer http.ResponseWriter, request *http.Request) {
	host, _, err := net.SplitHostPort(request.RemoteAddr)
	if request.Method != http.MethodGet || err != nil || !netaddr.ValidLoopbackHost(host) ||
		!service.applicationHostIsServed(request.URL.Query().Get("domain")) {
		gatewaycore.WriteJSON(writer, http.StatusForbidden, gatewaycore.Error("forbidden"))
		return
	}
	gatewaycore.WriteJSON(writer, http.StatusOK, map[string]bool{"ok": true})
}

func (service *Trust) applicationHostIsServed(host string) bool {
	prefix, appID, ok := gatewaycore.ParseAppHost(host, service.applicationDomain())
	if !ok {
		return false
	}
	node, ok := gatewaycore.NodeByPrefix(service.node.Nodes(), prefix)
	if !ok {
		return false
	}
	apps, connected := service.node.ConnectedList(node.ID)
	if !connected {
		return false
	}
	var catalog wire.Catalog
	if json.Unmarshal(apps, &catalog) != nil {
		return false
	}
	for _, app := range catalog.Apps {
		if app.ID == appID {
			return true
		}
	}
	return false
}
