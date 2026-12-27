package nodeadapter_test

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hxaxd/remote-everything/internal/node/nodeadapter"
)

func testLog(format string, args ...any) {}

func TestRequestWaitsForTheAdapterToFinishStarting(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		a := nodeadapter.New(`
function onStart() {
    if (__stdout.indexOf("ready") < 0) return false;
    __state.set("status", "active");
}
function onRequest() { __req.setHeader("X-Status", __state.get("status")); }
`, testLog)
		if a.OnStart([]byte("loading"), 8080, "editor") {
			t.Fatal("adapter reported ready during startup")
		}
		req := httptest.NewRequest("GET", "/", nil)
		finished := make(chan struct{})
		go func() {
			a.OnRequest(req, "editor")
			close(finished)
		}()
		synctest.Wait()
		select {
		case <-finished:
			t.Fatal("request was forwarded before the adapter was ready")
		default:
		}
		if !a.OnStart([]byte("ready"), 8080, "editor") {
			t.Fatal("new startup output must release the pending request")
		}
		<-finished
		if req.Header.Get("X-Status") != "active" {
			t.Fatal("the first request did not see the initialized state")
		}
		if !a.OnStart(nil, 8080, "editor") {
			t.Fatal("a completed startup must stay ready")
		}
	})
}

func TestAdapterEmptySourceUnavailable(t *testing.T) {
	a := nodeadapter.New("", testLog)
	if !a.Unavailable() {
		t.Fatal("empty source should be unavailable")
	}
	a.OnStart(nil, 8080, "test")
	req := httptest.NewRequest("GET", "http://127.0.0.1:8080/", nil)
	a.OnRequest(req, "test")
	a.OnStop("test")
}

func TestAdapterSyntaxErrorUnavailable(t *testing.T) {
	a := nodeadapter.New("function(){", testLog)
	if !a.Unavailable() {
		t.Fatal("syntax error should be unavailable")
	}
	a.OnStart(nil, 8080, "test")
}

func TestAdapterHookEffectsAndAbsentHooks(t *testing.T) {
	full := `
function onStart() { __state.set("token", "abc"); }
function onRequest() { __req.setQuery("token", __state.get("token")); }
function onResponse() { __resp.setHeader("X-Test", __resp.getHeader("Location")); }
function onStop() { throw new Error("stop observed for " + __appId); }
`
	var log strings.Builder
	a := nodeadapter.New(full, func(format string, args ...any) { fmt.Fprintf(&log, format, args...) })
	if a.Unavailable() {
		t.Fatal("valid source should not be unavailable")
	}
	a.OnStart([]byte{}, 8080, "test")
	req := httptest.NewRequest("GET", "http://127.0.0.1:8080/", nil)
	a.OnRequest(req, "test")
	resp := &http.Response{Header: http.Header{"Location": []string{"/docs"}}}
	a.OnResponse(resp, "test")
	a.OnStop("test")
	if req.URL.Query().Get("token") != "abc" {
		t.Fatalf("onRequest had no effect: %q", req.URL.RawQuery)
	}
	if resp.Header.Get("X-Test") != "/docs" {
		t.Fatal("onResponse had no effect")
	}
	if !strings.Contains(log.String(), "stop observed for test") {
		t.Fatal("onStop had no effect")
	}

	partial := `function onStart() { __state.set("only", "start"); }`
	b := nodeadapter.New(partial, testLog)
	b.OnStart([]byte{}, 8080, "test")
	partialReq := httptest.NewRequest("GET", "http://127.0.0.1:8080/keep?q=1", nil)
	b.OnRequest(partialReq, "test")
	partialResp := &http.Response{Header: http.Header{}}
	b.OnResponse(partialResp, "test")
	b.OnStop("test")
	if partialReq.URL.RawQuery != "q=1" || len(partialResp.Header) != 0 {
		t.Fatalf("absent hooks should be skipped: query=%q headers=%v", partialReq.URL.RawQuery, partialResp.Header)
	}
}

func TestAdapterOnStartErrorDoesNotStallRequests(t *testing.T) {
	src := `
function onStart() { throw new Error("boom"); }
function onRequest() { __req.setQuery("ran", "yes"); }
`
	a := nodeadapter.New(src, testLog)
	a.OnStart([]byte{}, 8080, "test")

	req := httptest.NewRequest("GET", "http://127.0.0.1:8080/", nil)
	started := time.Now()
	a.OnRequest(req, "test")
	if elapsed := time.Since(started); elapsed > time.Second {
		t.Fatalf("request waited %s after a failed onStart", elapsed)
	}
	if req.URL.Query().Get("ran") != "yes" {
		t.Fatal("the adapter should stay active after a failed onStart")
	}
}

func TestAdapterOnRequestErrorLeavesRequestUntouched(t *testing.T) {
	src := `
function onStart() {}
function onRequest() { throw new Error("boom"); }
`
	a := nodeadapter.New(src, testLog)
	a.OnStart([]byte{}, 8080, "test")

	req := httptest.NewRequest("GET", "http://127.0.0.1:8080/path?keep=1", nil)
	a.OnRequest(req, "test")
	if req.URL.RawQuery != "keep=1" {
		t.Fatalf("a throwing onRequest should leave the request untouched, got %q", req.URL.RawQuery)
	}
}

func TestAdapterSetHeaderHostReachesTheUpstream(t *testing.T) {
	a := nodeadapter.New(`function onRequest() { __req.setHeader("Host", "editor.example.test"); }`, testLog)
	if a.Unavailable() {
		t.Fatal("valid source should not be unavailable")
	}
	a.OnStart([]byte{}, 8080, "test")
	req := httptest.NewRequest("GET", "http://192.168.1.6:6312/api/status", nil)
	req.Host = "192.168.1.6:6312"
	a.OnRequest(req, "test")
	if req.Host != "editor.example.test" {
		t.Fatalf("the upstream would still be asked in the name %q", req.Host)
	}
}

func TestAdapterLeavesHostAloneByDefault(t *testing.T) {
	a := nodeadapter.New(`function onRequest() { __req.setHeader("X-Test", "1"); }`, testLog)
	a.OnStart([]byte{}, 8080, "test")
	req := httptest.NewRequest("GET", "http://192.168.1.6:6312/", nil)
	req.Host = "192.168.1.6:6312"
	a.OnRequest(req, "test")
	if req.Host != "192.168.1.6:6312" {
		t.Fatalf("the entrance's Host was rewritten to %q", req.Host)
	}
	if req.Header.Get("X-Test") != "1" {
		t.Fatal("an ordinary header was not set")
	}
}
