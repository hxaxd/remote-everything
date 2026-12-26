package gatewaycore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/hxaxd/remote-everything/internal/backplane/proxysecurity"
	"github.com/hxaxd/remote-everything/internal/client/webloading"
	"github.com/hxaxd/remote-everything/internal/infra/logline"
	"github.com/hxaxd/remote-everything/internal/infra/netaddr"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

var (
	validListenerName = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{0,63}$`)
	validToken        = regexp.MustCompile(`^[a-f0-9]{64}$`)
	validAccent       = regexp.MustCompile(`^#[0-9A-Fa-f]{6}$`)
	appRoute          = regexp.MustCompile(`^/__remote_everything/apps/(` + wire.AppIDPattern + `)/(status|start|stop)$`)
	openRoute         = regexp.MustCompile(`^/__remote_everything/open/(` + wire.AppIDPattern + `)$`)
	validHostLabel    = regexp.MustCompile(`^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$`)
)

const appPrefixLength = 8

type Gateway struct {
	nodes      []Node
	links      map[string]*nodeLink
	addressing AppAddressing
}

type nodeLink struct {
	nodeID      string
	controlURL  string
	token       string
	client      *http.Client
	application *httputil.ReverseProxy
}

func Error(code string) map[string]any {
	return map[string]any{"ok": false, "code": code}
}

func WriteJSON(writer http.ResponseWriter, status int, value any) {
	body, err := json.Marshal(value)
	if err != nil {
		status = http.StatusInternalServerError
		body = []byte(`{"ok":false,"code":"internal_error"}`)
	}
	writer.Header().Set("Content-Type", "application/json; charset=utf-8")
	writer.Header().Set("Content-Length", strconv.Itoa(len(body)))
	writer.Header().Set("Cache-Control", "no-store, max-age=0")
	writer.Header().Set("Pragma", "no-cache")
	writer.Header().Set("X-Content-Type-Options", "nosniff")
	writer.WriteHeader(status)
	_, _ = writer.Write(body)
}

func gatewayOwnedCookie(name string) bool {
	name = strings.TrimSpace(name)
	return name == proxysecurity.RoutingCookieName || name == proxysecurity.WebSessionCookieName || name == proxysecurity.HostWebSessionCookieName
}

func stripGatewaySetCookies(header http.Header) {
	values := header.Values("Set-Cookie")
	header.Del("Set-Cookie")
	for _, value := range values {
		pair := strings.SplitN(value, ";", 2)[0]
		name, _, found := strings.Cut(pair, "=")
		if found && gatewayOwnedCookie(name) {
			continue
		}
		header.Add("Set-Cookie", value)
	}
}

// Discard client-supplied routing and session cookies before adding the trusted route.
func setRoutingCookie(request *http.Request, appID string) {
	kept := make([]string, 0, 4)
	for _, field := range strings.Split(request.Header.Get("Cookie"), ";") {
		field = strings.TrimSpace(field)
		if field == "" {
			continue
		}
		if name, _, found := strings.Cut(field, "="); found && gatewayOwnedCookie(name) {
			continue
		}
		kept = append(kept, field)
	}
	kept = append(kept, proxysecurity.RoutingCookieName+"="+appID)
	request.Header.Set("Cookie", strings.Join(kept, "; "))
}

// AppHost uses a stable <app>.<node prefix>.<domain> so browser storage survives restarts.
func AppHost(nodeID, appID, domain string) (string, error) {
	domain = strings.ToLower(domain)
	if !validToken.MatchString(nodeID) || !wire.ValidAppID(appID) || !validApplicationDomain(domain) {
		return "", errors.New("invalid application host")
	}
	return appID + "." + nodeID[:appPrefixLength] + "." + domain, nil
}

func ParseAppHost(host, domain string) (nodePrefix, appID string, ok bool) {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if name, _, err := net.SplitHostPort(host); err == nil {
		host = name
	}
	domain = strings.ToLower(domain)
	if host == "" || !validApplicationDomain(domain) {
		return "", "", false
	}
	labels := strings.Split(host, ".")
	if len(labels) != len(strings.Split(domain, "."))+2 || !wire.ValidAppID(labels[0]) || !validIDPrefix(labels[1]) || strings.Join(labels[2:], ".") != domain {
		return "", "", false
	}
	return labels[1], labels[0], true
}

func validIDPrefix(label string) bool {
	return len(label) == appPrefixLength && strings.Trim(label, "0123456789abcdef") == ""
}

func validApplicationDomain(domain string) bool {
	if domain == "" || len(domain) > 253 || domain != strings.ToLower(domain) {
		return false
	}
	for _, label := range strings.Split(domain, ".") {
		if !validHostLabel.MatchString(label) {
			return false
		}
	}
	return true
}

type AppAddressing interface {
	Origin(nodeID, appID string) (string, error)
}

type domainAddressing struct {
	domain string
	port   string
}

func addressingFor(origin string) AppAddressing {
	parsed, err := url.Parse(origin)
	if err != nil || parsed.Hostname() == "" {
		return nil
	}
	return domainAddressing{domain: strings.ToLower(parsed.Hostname()), port: parsed.Port()}
}

func (addressing domainAddressing) Origin(nodeID, appID string) (string, error) {
	if !wire.ValidAppID(appID) {
		return "", errors.New("invalid app id")
	}
	host, err := AppHost(nodeID, appID, addressing.domain)
	if err != nil {
		return "", err
	}
	if addressing.port == "" {
		return "https://" + host, nil
	}
	return "https://" + net.JoinHostPort(host, addressing.port), nil
}

func New(state State, gatewayRoot string) (*Gateway, error) {
	if state.Nodes == nil {
		return nil, errors.New("gateway nodes are not recorded")
	}
	gateway := &Gateway{nodes: slices.Clone(state.Nodes), links: map[string]*nodeLink{}, addressing: addressingFor(state.Origin)}
	if gateway.addressing == nil {
		return nil, errors.New("invalid gateway origin")
	}
	for _, node := range gateway.nodes {
		token, err := ReadNodeToken(gatewayRoot, node.ID)
		if err != nil {
			return nil, err
		}
		link, err := newNodeLink(node, token)
		if err != nil {
			return nil, err
		}
		gateway.links[node.ID] = link
	}
	return gateway, nil
}

func (gateway *Gateway) SetApplicationResponsePolicy(policy func(http.Header)) {
	for _, link := range gateway.links {
		link.application.ModifyResponse = func(response *http.Response) error {
			stripGatewaySetCookies(response.Header)
			policy(response.Header)
			return webloading.Apply(response)
		}
	}
}

func (gateway *Gateway) SetAppAddressing(addressing AppAddressing) {
	gateway.addressing = addressing
}

func (gateway *Gateway) applicationOrigin(nodeID, appID string) (string, error) {
	if gateway.addressing == nil {
		return "", errors.New("this gateway addresses no application")
	}
	return gateway.addressing.Origin(nodeID, appID)
}

func newNodeLink(node Node, controlToken string) (*nodeLink, error) {
	target, err := url.Parse("http://" + node.Address)
	if err != nil || target.User != nil || !netaddr.ValidUnicast(target.Host) {
		return nil, errors.New("invalid node address")
	}
	token := strings.TrimSpace(controlToken)
	if !validToken.MatchString(token) {
		return nil, errors.New("invalid control token")
	}
	control := *target
	control.Path = "/__local_remote_control"
	control.RawPath = ""
	control.RawQuery = ""
	proxy := &httputil.ReverseProxy{Rewrite: func(request *httputil.ProxyRequest) {
		// SetURL rewrites Host. Applications may compare it with the public Origin.
		inboundHost := request.In.Host
		request.SetURL(target)
		request.Out.Host = inboundHost
		request.SetXForwarded()
		proxysecurity.StripInternalHeaders(request.Out.Header)
		webloading.Prepare(request.Out)
	}}
	proxy.ModifyResponse = func(response *http.Response) error {
		stripGatewaySetCookies(response.Header)
		return nil
	}
	proxy.ErrorHandler = func(writer http.ResponseWriter, _ *http.Request, _ error) {
		WriteJSON(writer, http.StatusBadGateway, Error("computer_offline"))
	}
	return &nodeLink{
		nodeID: node.ID, controlURL: control.String(), token: token, client: &http.Client{}, application: proxy,
	}, nil
}

func (gateway *Gateway) Nodes() []Node {
	return slices.Clone(gateway.nodes)
}

func (link *nodeLink) invoke(action, id string) json.RawMessage {
	payload, err := json.Marshal(map[string]string{"action": action, "id": id})
	if err != nil {
		return nil
	}
	timeout := 7 * time.Second
	if action == "stop" {
		timeout = 20 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, link.controlURL, bytes.NewReader(payload))
	if err != nil {
		return nil
	}
	request.Header.Set("Authorization", "Bearer "+link.token)
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json")
	response, err := link.client.Do(request)
	if err != nil {
		return nil
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return nil
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil || !json.Valid(body) {
		return nil
	}
	return body
}

func (gateway *Gateway) ConnectedList(nodeID string) (json.RawMessage, bool) {
	link, ok := gateway.links[nodeID]
	if !ok {
		return nil, false
	}
	return link.connectedList()
}

func validCatalog(value wire.Catalog) bool {
	if !value.OK || !value.ComputerConnected || value.Code != "ready" || value.Apps == nil {
		return false
	}
	seen := make(map[string]bool, len(value.Apps))
	for _, app := range value.Apps {
		expected := "stopped"
		if app.Enabled && app.Running {
			expected = "ready"
		} else if app.Enabled {
			expected = "starting"
		} else if app.Running {
			expected = "stopping"
		}
		if !wire.ValidAppID(app.ID) || seen[app.ID] || !validCatalogMetadata(app.Name, 80, false) || !validCatalogMetadata(app.Description, 240, true) || !validCatalogMetadata(app.Icon, 4, true) || !validAccent.MatchString(app.Accent) || (app.LaunchFragment != "" && (!strings.HasPrefix(app.LaunchFragment, "#") || !validCatalogMetadata(app.LaunchFragment, 2048, false))) || !app.ComputerConnected || app.Code != expected {
			return false
		}
		seen[app.ID] = true
	}
	return true
}

func validCatalogMetadata(value string, maximum int, allowEmpty bool) bool {
	if strings.TrimSpace(value) != value || (!allowEmpty && value == "") || len([]rune(value)) > maximum {
		return false
	}
	for _, character := range value {
		if character < 32 || character == 127 {
			return false
		}
	}
	return true
}

func (link *nodeLink) list() json.RawMessage {
	if result, ok := link.connectedList(); ok {
		return result
	}
	encoded, _ := json.Marshal(wire.Catalog{OK: true, ComputerConnected: false, Code: "computer_offline", Apps: []wire.ApplicationState{}})
	return encoded
}

// Clients see an offline node for unreadable catalogs. Keep the cause in the gateway log.
func (link *nodeLink) connectedList() (json.RawMessage, bool) {
	result := link.invoke("list", "")
	if result == nil {
		return nil, false
	}
	var shape wire.Catalog
	decoder := json.NewDecoder(bytes.NewReader(result))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&shape) == nil && decoder.Decode(&struct{}{}) == io.EOF && validCatalog(shape) {
		return result, true
	}
	logline.Log("gateway", "warn", "a node answered a catalog this gateway does not understand", "node_id", link.nodeID)
	return result, false
}

func requestPath(request *http.Request) string {
	path := request.URL.Path
	if path == "" {
		return "/"
	}
	return path
}

func writeRaw(writer http.ResponseWriter, body json.RawMessage) {
	writer.Header().Set("Content-Type", "application/json; charset=utf-8")
	writer.Header().Set("Content-Length", strconv.Itoa(len(body)))
	writer.Header().Set("Cache-Control", "no-store, max-age=0")
	writer.Header().Set("Pragma", "no-cache")
	writer.Header().Set("X-Content-Type-Options", "nosniff")
	writer.WriteHeader(http.StatusOK)
	_, _ = writer.Write(body)
}

// ServeNode uses the authorized node ID even when the request carries a conflicting header.
func (gateway *Gateway) ServeNode(nodeID string, writer http.ResponseWriter, request *http.Request) {
	link, ok := gateway.links[nodeID]
	if !ok {
		WriteJSON(writer, http.StatusNotFound, Error("node_not_found"))
		return
	}
	path := requestPath(request)
	if path == proxysecurity.ControlPath {
		WriteJSON(writer, http.StatusForbidden, Error("forbidden"))
		return
	}
	if path == "/__remote_everything/apps" && request.Method == http.MethodGet {
		writeRaw(writer, link.list())
		return
	}
	if match := appRoute.FindStringSubmatch(path); match != nil {
		action := match[2]
		validMethod := action == "status" && request.Method == http.MethodGet || (action == "start" || action == "stop") && request.Method == http.MethodPost
		if !validMethod {
			WriteJSON(writer, http.StatusNotFound, Error("not_found"))
			return
		}
		result := link.invoke(action, match[1])
		if result == nil {
			WriteJSON(writer, http.StatusOK, wire.Action{OK: false, Action: action, ComputerConnected: false, Code: "computer_offline"})
			return
		}
		writeRaw(writer, result)
		return
	}
	if match := openRoute.FindStringSubmatch(path); match != nil && request.Method == http.MethodGet {
		var shape wire.Catalog
		_ = json.Unmarshal(link.list(), &shape)
		for _, app := range shape.Apps {
			if app.ID == match[1] {
				origin, err := gateway.applicationOrigin(nodeID, app.ID)
				if err != nil {
					logline.Log("gateway", "error", "application origin unavailable", "node_id", nodeID, "app_id", app.ID, "code", err.Error())
					WriteJSON(writer, http.StatusInternalServerError, Error("internal_error"))
					return
				}
				writer.Header().Set("Location", origin+"/")
				writer.Header().Set("Cache-Control", "no-store")
				writer.WriteHeader(http.StatusFound)
				return
			}
		}
		WriteJSON(writer, http.StatusNotFound, Error("app_not_found"))
		return
	}
	WriteJSON(writer, http.StatusNotFound, Error("not_found"))
}

func (gateway *Gateway) ServeApplication(nodeID, appID string, writer http.ResponseWriter, request *http.Request) {
	link, ok := gateway.links[nodeID]
	if !ok {
		WriteJSON(writer, http.StatusNotFound, Error("node_not_found"))
		return
	}
	if !wire.ValidAppID(appID) {
		WriteJSON(writer, http.StatusNotFound, Error("app_not_found"))
		return
	}
	path := requestPath(request)
	if path == proxysecurity.ControlPath {
		WriteJSON(writer, http.StatusForbidden, Error("forbidden"))
		return
	}
	if strings.HasPrefix(path, "/__remote_everything") {
		WriteJSON(writer, http.StatusNotFound, Error("not_found"))
		return
	}
	setRoutingCookie(request, appID)
	link.application.ServeHTTP(writer, request)
}
