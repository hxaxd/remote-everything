package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/hxaxd/remote-everything/internal/backplane/proxysecurity"
)

func browserClient(t *testing.T, pinned *x509.Certificate) *http.Client {
	t.Helper()
	tlsConfig := &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: x509.NewCertPool()}
	tlsConfig.RootCAs.AddCert(pinned)
	return &http.Client{
		Transport:     &http.Transport{TLSClientConfig: tlsConfig},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		Timeout:       5 * time.Second,
	}
}

func refused(t *testing.T, response *http.Response, body []byte) {
	t.Helper()
	if response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("status = %d (body: %s); want %d", response.StatusCode, body, http.StatusUnauthorized)
	}
	if contentType := response.Header.Get("Content-Type"); !strings.HasPrefix(contentType, "application/json") {
		t.Fatalf("Content-Type = %q; want a refusal rather than a page", contentType)
	}
	var refusal struct {
		OK   bool   `json:"ok"`
		Code string `json:"code"`
	}
	if json.Unmarshal(body, &refusal) != nil || refusal.Code != "unauthorized" {
		t.Fatalf("body = %q; want the unauthorized refusal", body)
	}
}

func TestLANEntranceServesNoWebClient(t *testing.T) {
	harness := startLANEntrance(t)
	client := browserClient(t, harness.pinned)
	paths := []string{"/", "/index.html", "/style.css", "/app.js", "/favicon.ico", "/web/", "/web/app.js", "/web/icon.svg"}
	for _, path := range paths {
		response, err := client.Get(harness.origin + path)
		if err != nil {
			t.Fatalf("GET %s: %v", path, err)
		}
		body, _ := io.ReadAll(response.Body)
		response.Body.Close()
		if response.StatusCode != http.StatusUnauthorized {
			t.Fatalf("GET %s status = %d (body: %s); want %d", path, response.StatusCode, body, http.StatusUnauthorized)
		}
		if len(response.Cookies()) != 0 {
			t.Fatalf("GET %s handed out a cookie: %+v", path, response.Cookies())
		}
		if strings.Contains(string(body), "<!DOCTYPE") || strings.Contains(string(body), "Remote Everything") {
			t.Fatalf("GET %s served a page: %s", path, body)
		}
	}
}

func TestLANEntranceRefusesWebPairing(t *testing.T) {
	harness := startLANEntrance(t)
	client := browserClient(t, harness.pinned)
	paths := []string{
		"/__remote_everything_web_pair",
		"/__remote_everything_web_activate",
		"/__remote_everything_web_unlock",
		"/__remote_everything_web_lock",
		"/__remote_everything_web_logout",
	}
	for _, path := range paths {
		response, err := client.Post(harness.origin+path, "application/json", strings.NewReader(`{"client_id":"a1b2c3","device_name":"Browser"}`))
		if err != nil {
			t.Fatalf("POST %s: %v", path, err)
		}
		body, _ := io.ReadAll(response.Body)
		response.Body.Close()
		refused(t, response, body)
	}
}

func TestLANEntranceDoesNotAdmitAWebCookie(t *testing.T) {
	harness := startLANEntrance(t)
	client := browserClient(t, harness.pinned)
	names := []string{proxysecurity.HostWebSessionCookieName, proxysecurity.WebSessionCookieName}
	for _, name := range names {
		request, err := http.NewRequest(http.MethodGet, harness.origin+"/__remote_everything/nodes", nil)
		if err != nil {
			t.Fatal(err)
		}
		request.AddCookie(&http.Cookie{Name: name, Value: strings.Repeat("a", 64)})
		response, err := client.Do(request)
		if err != nil {
			t.Fatalf("GET /__remote_everything/nodes with %s: %v", name, err)
		}
		body, _ := io.ReadAll(response.Body)
		response.Body.Close()
		refused(t, response, body)
	}
}
