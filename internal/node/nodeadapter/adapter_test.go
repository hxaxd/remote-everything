package nodeadapter_test

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hxaxd/remote-everything/internal/node/nodeadapter"
)

func testLog(format string, args ...any) {}

func TestDSHWaitsForTheCurrentLaunchTokenAndStopsRedirectingOnceSignedIn(t *testing.T) {
	source, err := os.ReadFile("../../../apps/dsh/adapter.js")
	if err != nil {
		t.Fatal(err)
	}
	synctest.Test(t, func(t *testing.T) {
		a := nodeadapter.New(strings.ReplaceAll(string(source), "{{TRUSTED_HOST}}", "dsh.example.test"), testLog)
		if a.OnStart([]byte("loading plugins\n"), 8080, "dsh") {
			t.Fatal("startup must wait for the authentication token")
		}
		req := httptest.NewRequest("GET", "http://127.0.0.1:8080/", nil)
		req.Header.Set("Origin", "https://lan.example.test")
		req.Header.Set("Referer", "https://lan.example.test/files?q=1")
		finished := make(chan struct{})
		go func() {
			a.OnRequest(req, "dsh")
			close(finished)
		}()
		synctest.Wait()
		select {
		case <-finished:
			t.Fatal("request escaped before the application printed its token")
		default:
		}
		if !a.OnStart([]byte("loading plugins\ndsh web: http://127.0.0.1:8080/?token=fresh-token\n"), 8080, "dsh") {
			t.Fatal("later output must complete startup")
		}
		<-finished
		if req.Header.Get("Origin") != "https://dsh.example.test" || req.Header.Get("Referer") != "https://dsh.example.test/files?q=1" {
			t.Fatal("the gateway host and path must reach DSH under its trusted origin")
		}
		if req.URL.Query().Get("token") != "fresh-token" || req.Host != "dsh.example.test" {
			t.Fatal("the first request must use the current launch credential and trusted host")
		}
		if !a.OnStart([]byte("token=other"), 8080, "dsh") {
			t.Fatal("completed startup must keep its original state")
		}
		stale := httptest.NewRequest("GET", "http://127.0.0.1:8080/", nil)
		stale.Header.Set("Cookie", "dsh-auth-previous=old-session")
		a.OnRequest(stale, "dsh")
		if stale.URL.Query().Get("token") != "fresh-token" {
			t.Fatal("a previous process's cookie must not block reauthentication")
		}
		a.OnResponse(&http.Response{Header: http.Header{"Set-Cookie": []string{"dsh-auth-current=session; Path=/; HttpOnly"}}}, "dsh")
		returning := httptest.NewRequest("GET", "http://127.0.0.1:8080/", nil)
		returning.Header.Set("Cookie", "dsh-auth-current=session")
		a.OnRequest(returning, "dsh")
		if returning.URL.Query().Get("token") != "" {
			t.Fatal("authenticated requests must not restart the login redirect")
		}
		stale.URL.RawQuery = ""
		a.OnRequest(stale, "dsh")
		if stale.URL.Query().Get("token") != "fresh-token" {
			t.Fatal("old cookies must remain distinct after the current cookie is learned")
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
	a := nodeadapter.New(`function onRequest() { __req.setHeader("Host", "dsh.example.com"); }`, testLog)
	if a.Unavailable() {
		t.Fatal("valid source should not be unavailable")
	}
	a.OnStart([]byte{}, 8080, "test")
	req := httptest.NewRequest("GET", "http://192.168.1.6:6312/api/checkCleanIp", nil)
	req.Host = "192.168.1.6:6312"
	a.OnRequest(req, "test")
	if req.Host != "dsh.example.com" {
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
