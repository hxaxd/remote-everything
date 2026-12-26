package nodeadapter

import (
	"net/http"
	"sync"
	"time"

	"github.com/dop251/goja"
)

const readyTimeout = 5 * time.Second

// A goja runtime and the state shared by its hooks must be accessed under the same lock.
type Adapter struct {
	source     string
	vm         *goja.Runtime
	mu         sync.Mutex
	state      map[string]string
	ready      chan struct{}
	onStart    goja.Callable
	onRequest  goja.Callable
	onResponse goja.Callable
	onStop     goja.Callable
	log        func(string, ...any)
}

func New(source string, log func(string, ...any)) *Adapter {
	a := &Adapter{
		source: source,
		ready:  make(chan struct{}),
		log:    log,
	}
	if source == "" {
		return a
	}
	vm := goja.New()
	_, err := vm.RunString(source)
	if err != nil {
		a.log("adapter load failed: %v", err)
		return a
	}
	a.vm = vm
	a.state = make(map[string]string)
	a.onStart, _ = goja.AssertFunction(vm.Get("onStart"))
	a.onRequest, _ = goja.AssertFunction(vm.Get("onRequest"))
	a.onResponse, _ = goja.AssertFunction(vm.Get("onResponse"))
	a.onStop, _ = goja.AssertFunction(vm.Get("onStop"))
	return a
}

func (a *Adapter) Source() string {
	return a.source
}

// Returning false asks the node to read newer startup output before forwarding requests.
func (a *Adapter) OnStart(stdout []byte, port int, appID string) (ready bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	select {
	case <-a.ready:
		return true
	default:
	}
	ready = true
	defer func() {
		if r := recover(); r != nil {
			a.log("adapter onStart panic: %v", r)
			ready = true
		}
		if ready {
			close(a.ready)
		}
	}()
	if a.onStart == nil {
		return true
	}
	a.vm.Set("__state", a.stateObject())
	a.vm.Set("__stdout", string(stdout))
	a.vm.Set("__appId", appID)
	a.vm.Set("__port", port)
	value, err := a.onStart(goja.Undefined())
	if err != nil {
		a.log("adapter onStart error: %v", err)
		return true
	}
	if complete, ok := value.Export().(bool); ok && !complete {
		return false
	}
	return true
}

func (a *Adapter) OnRequest(req *http.Request, appID string) {
	if a.onRequest == nil {
		return
	}
	select {
	case <-a.ready:
	case <-time.After(readyTimeout):
		a.log("adapter onRequest timed out waiting for onStart (app %s)", appID)
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	defer func() {
		if r := recover(); r != nil {
			a.log("adapter onRequest panic: %v", r)
		}
	}()
	a.vm.Set("__state", a.stateObject())
	a.vm.Set("__appId", appID)
	a.vm.Set("__req", a.reqObject(req))
	if _, err := a.onRequest(goja.Undefined()); err != nil {
		a.log("adapter onRequest error: %v", err)
	}
}

func (a *Adapter) OnResponse(resp *http.Response, appID string) {
	if a.onResponse == nil {
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	defer func() {
		if r := recover(); r != nil {
			a.log("adapter onResponse panic: %v", r)
		}
	}()
	a.vm.Set("__state", a.stateObject())
	a.vm.Set("__appId", appID)
	a.vm.Set("__resp", a.respObject(resp))
	if _, err := a.onResponse(goja.Undefined()); err != nil {
		a.log("adapter onResponse error: %v", err)
	}
}

func (a *Adapter) OnStop(appID string) {
	if a.onStop == nil {
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	defer func() {
		if r := recover(); r != nil {
			a.log("adapter onStop panic: %v", r)
		}
	}()
	a.vm.Set("__state", a.stateObject())
	a.vm.Set("__appId", appID)
	if _, err := a.onStop(goja.Undefined()); err != nil {
		a.log("adapter onStop error: %v", err)
	}
}

func (a *Adapter) Unavailable() bool {
	return a.vm == nil
}
