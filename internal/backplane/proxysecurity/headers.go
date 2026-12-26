// Package proxysecurity defines the headers and cookies reserved for the gateway.
package proxysecurity

import "net/http"

const RoutingCookieName = "RemoteEverythingApp"

const WebSessionCookieName = "remote_everything_web"

const HostWebSessionCookieName = "__Host-" + WebSessionCookieName

const ControlPath = "/__local_remote_control"

const (
	ClientFingerprintHeader = "X-Remote-Everything-Client-Fingerprint"
	NodeHeader              = "X-Remote-Everything-Node"
)

var internalHeaderNames = [...]string{
	ClientFingerprintHeader,
	NodeHeader,
	"X-Remote-Everything-Web-Token",
	"X-Remote-Everything-Web-Unlock",
	"X-Remote-Everything-Web-Revoke",
	"X-Remote-Everything-Web",
	"X-Remote-Everything-Web-Appearance",
}

func StripInternalHeaders(header http.Header) {
	for _, name := range internalHeaderNames {
		header.Del(name)
	}
}
