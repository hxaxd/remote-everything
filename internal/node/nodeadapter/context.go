package nodeadapter

import (
	"net/http"
	"strings"

	"github.com/dop251/goja"
)

func (a *Adapter) stateObject() *goja.Object {
	obj := a.vm.NewObject()
	obj.Set("get", func(key string) string { return a.state[key] })
	obj.Set("set", func(key, value string) { a.state[key] = value })
	return obj
}

func (a *Adapter) reqObject(req *http.Request) *goja.Object {
	obj := a.vm.NewObject()
	obj.Set("setQuery", func(key, value string) {
		q := req.URL.Query()
		q.Set(key, value)
		req.URL.RawQuery = q.Encode()
	})
	obj.Set("setHeader", func(key, value string) {
		// Go sends the upstream Host from Request.Host, independently of Header.
		if strings.EqualFold(key, "Host") {
			req.Host = value
			return
		}
		req.Header.Set(key, value)
	})
	obj.Set("delHeader", req.Header.Del)
	obj.Set("getHeader", req.Header.Get)
	obj.Set("getQuery", func(key string) string { return req.URL.Query().Get(key) })
	obj.Set("getPath", func() string { return req.URL.Path })
	return obj
}

func (a *Adapter) respObject(resp *http.Response) *goja.Object {
	obj := a.vm.NewObject()
	obj.Set("setHeader", resp.Header.Set)
	obj.Set("delHeader", resp.Header.Del)
	obj.Set("getHeader", resp.Header.Get)
	obj.Set("setStatus", func(code int) { resp.StatusCode = code })
	return obj
}
