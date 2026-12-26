package nodecore

import (
	"html"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"

	"github.com/hxaxd/remote-everything/internal/backplane/proxysecurity"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

func (node *Node) selectedApplication(request *http.Request) (AppDefinition, error) {
	cookie, err := request.Cookie(proxysecurity.RoutingCookieName)
	if err != nil || !wire.ValidAppID(cookie.Value) {
		return AppDefinition{}, os.ErrNotExist
	}
	app, err := node.findApp(cookie.Value)
	if err != nil {
		return AppDefinition{}, err
	}
	if !node.isEnabled(app.ID) && probeOpen(probeAddress(app)) {
		return AppDefinition{}, os.ErrNotExist
	}
	return app, nil
}

func removeRoutingCookie(request *http.Request) {
	values := make([]string, 0)
	for _, cookie := range request.Cookies() {
		if cookie.Name != proxysecurity.RoutingCookieName {
			values = append(values, cookie.Name+"="+cookie.Value)
		}
	}
	request.Header.Del("Cookie")
	if len(values) > 0 {
		request.Header.Set("Cookie", strings.Join(values, "; "))
	}
}

func gatewayMessage(writer http.ResponseWriter, status int, title, detail string) {
	title = html.EscapeString(title)
	detail = html.EscapeString(detail)
	body := "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta name=\"color-scheme\" content=\"dark light\"><title>" + title + "</title><body><p>" + title + "</p><p>" + detail + "</p></body></html>"
	writer.Header().Set("Content-Type", "text/html; charset=utf-8")
	writer.Header().Set("Cache-Control", "no-store")
	writer.WriteHeader(status)
	_, _ = writer.Write([]byte(body))
}

func (node *Node) gatewayHandler(writer http.ResponseWriter, request *http.Request) {
	if request.URL.Path == proxysecurity.ControlPath {
		node.localControlHandler(writer, request)
		return
	}
	app, err := node.selectedApplication(request)
	if err != nil {
		gatewayMessage(writer, http.StatusOK, "尚未选择远程应用", "请从远程万物手机客户端的应用目录进入。")
		return
	}
	target, _ := url.Parse(app.ProxyURL)
	removeRoutingCookie(request)
	proxysecurity.StripInternalHeaders(request.Header)
	inboundHost := request.Host
	node.processesMu.RLock()
	process := node.processes[app.ID]
	node.processesMu.RUnlock()
	proxy := &httputil.ReverseProxy{
		Rewrite: func(proxyRequest *httputil.ProxyRequest) {
			proxyRequest.SetURL(target)
			proxyRequest.Out.Host = inboundHost
			if process != nil {
				process.adapter.OnRequest(proxyRequest.Out, app.ID)
			}
		},
	}
	if process != nil {
		proxy.ModifyResponse = func(resp *http.Response) error {
			process.adapter.OnResponse(resp, app.ID)
			return nil
		}
	}
	proxy.ErrorHandler = func(responseWriter http.ResponseWriter, _ *http.Request, _ error) {
		gatewayMessage(responseWriter, http.StatusBadGateway, app.Name+" 尚未运行", "请返回应用目录启动它，然后重新进入。")
	}
	proxy.ServeHTTP(writer, request)
}
