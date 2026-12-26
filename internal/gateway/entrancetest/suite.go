package entrancetest

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"software.sslmate.com/src/go-pkcs12"

	"github.com/hxaxd/remote-everything/internal/backplane/proxysecurity"
	"github.com/hxaxd/remote-everything/internal/gateway/devicecore"
	"github.com/hxaxd/remote-everything/internal/gateway/entrance"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
)

const credentialPassword = "credential-password-123"

const AppID = "editor"

const pagePath = "/editor/"

var (
	NodeIDs   = [2]string{strings.Repeat("11", 32), strings.Repeat("22", 32)}
	NodeNames = [2]string{"Desk", "Laptop"}
)

type Harness interface {
	Gateway() entrance.Gateway
	// Dial uses the entrance’s real authentication path. A nil credential models an unpaired client.
	Dial(credential *tls.Certificate, method, path string, header map[string]string, body []byte) (int, string, error)
	Open(credential *tls.Certificate, node gatewaycore.Node, appID string) (int, string, error)
	DialApplication(credential *tls.Certificate, node gatewaycore.Node, appID, method, path string, header map[string]string, body []byte) (int, string, error)
	ApprovesInline() bool
	Approve(fingerprint string) error
	NodeSaw(nodeID string) []string
}

func Run(t *testing.T, harness Harness) {
	t.Helper()
	gateway := harness.Gateway()
	trust := gateway.Trust()
	nodes := gateway.State().Nodes
	if len(nodes) < 2 {
		t.Fatalf("this suite drives a gateway that serves two nodes, and this one serves %d", len(nodes))
	}
	first, second := nodes[0], nodes[1]
	forNode := func(node gatewaycore.Node) map[string]string {
		return map[string]string{proxysecurity.NodeHeader: node.ID}
	}

	t.Run("a device is admitted only once its admission allows it", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))

		if status, _, err := harness.Dial(nil, http.MethodPost, "/__remote_everything_activate", forNode(first), nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("activation without a credential was answered with %d, %v", status, err)
		}
		if !harness.ApprovesInline() {
			if status, body, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(first), nil); err != nil || status != http.StatusUnauthorized {
				t.Fatalf("a device was admitted before it was approved: %d %s %v", status, body, err)
			}
		}
		admit(t, harness, fingerprint, credential, first)

		if status, body, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(first), nil); err != nil || status != http.StatusOK || !connected(t, body) {
			t.Fatalf("the admitted device did not reach the node: %d %s %v", status, body, err)
		}
	})

	t.Run("an admitted device can stop an app, check its state and restart it", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))
		admit(t, harness, fingerprint, credential, first)
		check := func(method, action, want string) {
			t.Helper()
			path := "/__remote_everything/apps/" + AppID + "/" + action
			status, body, err := harness.Dial(credential, method, path, forNode(first), nil)
			if err != nil || status != http.StatusOK {
				t.Fatalf("%s %s: %d %s %v", method, path, status, body, err)
			}
			var result struct {
				OK, Running  bool
				Action, Code string
				App          struct{ ID, Code string }
			}
			if err := json.Unmarshal([]byte(body), &result); err != nil || !result.OK || result.Action != action ||
				result.App.ID != AppID || result.App.Code != want || result.Code != want || result.Running != (want == "ready") {
				t.Fatalf("%s: want %s for %s, got %s", action, want, AppID, body)
			}
		}
		check(http.MethodGet, "status", "ready")
		check(http.MethodPost, "stop", "stopped")
		check(http.MethodGet, "status", "stopped")
		check(http.MethodPost, "start", "ready")
		check(http.MethodGet, "status", "ready")
	})

	t.Run("an application is served at an origin of its own", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))
		admit(t, harness, fingerprint, credential, first)

		status, location, err := harness.Open(credential, first, AppID)
		if err != nil {
			t.Fatal(err)
		}
		if status != http.StatusFound || !isOrigin(location) {
			t.Fatalf("opening %s answered %d %q", AppID, status, location)
		}
		if _, again, err := harness.Open(credential, first, AppID); err != nil || again != location {
			t.Fatalf("opening %s twice moved it: %q then %q (%v)", AppID, location, again, err)
		}
		if status, body, err := harness.DialApplication(credential, first, AppID, http.MethodGet, pagePath, nil, nil); err != nil || status != http.StatusOK {
			t.Fatalf("the application did not answer at its own origin: %d %s %v", status, body, err)
		}
		seen := len(harness.NodeSaw(first.ID))
		if status, body, err := harness.DialApplication(nil, first, AppID, http.MethodGet, pagePath, nil, nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a client with no credential reached an application: %d %s %v", status, body, err)
		}
		if status, body, err := harness.DialApplication(credential, second, AppID, http.MethodGet, pagePath, nil, nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a device reached an application of a node it does not hold: %d %s %v", status, body, err)
		}
		if len(harness.NodeSaw(first.ID)) != seen {
			t.Fatal("an application request that was refused was forwarded to the node")
		}
		for _, refused := range []struct {
			path string
			code int
		}{
			{"/__remote_everything/nodes", http.StatusNotFound},
			{"/__remote_everything/apps", http.StatusNotFound},
			{"/__remote_everything/open/" + AppID, http.StatusNotFound},
			{proxysecurity.ControlPath, http.StatusForbidden},
		} {
			if status, body, err := harness.DialApplication(credential, first, AppID, http.MethodGet, refused.path, nil, nil); err != nil || status != refused.code {
				t.Fatalf("%s on an application origin answered %d %s %v", refused.path, status, body, err)
			}
		}
		if status, body, err := harness.Dial(credential, http.MethodGet, pagePath, forNode(first), nil); err != nil || status != http.StatusNotFound || !strings.Contains(body, `"not_found"`) {
			t.Fatalf("the control origin answered an application path with %d %s %v", status, body, err)
		}
	})

	t.Run("a request the entrance refuses never reaches the node", func(t *testing.T) {
		seen := len(harness.NodeSaw(first.ID))
		for _, path := range []string{"/__remote_everything/apps", pagePath} {
			if status, _, err := harness.Dial(nil, http.MethodGet, path, forNode(first), nil); err != nil || status != http.StatusUnauthorized {
				t.Fatalf("an unpaired client reached %s with %d, %v", path, status, err)
			}
		}
		if status, _, err := harness.DialApplication(nil, first, AppID, http.MethodGet, pagePath, nil, nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("an unpaired client reached an application with %d, %v", status, err)
		}
		if len(harness.NodeSaw(first.ID)) != seen {
			t.Fatal("a refused request was forwarded to the node")
		}
	})

	t.Run("a device cannot name itself", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))
		admit(t, harness, fingerprint, credential, first)
		claim := forNode(first)
		claim[proxysecurity.ClientFingerprintHeader] = fingerprint
		if status, _, err := harness.Dial(nil, http.MethodGet, "/__remote_everything/apps", claim, nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a fingerprint a client claimed for itself was believed: %d %v", status, err)
		}
	})

	t.Run("a certificate this entrance never issued is not a credential", func(t *testing.T) {
		stranger := strangerCredential(t)
		if status, _, err := harness.Dial(stranger, http.MethodGet, "/__remote_everything/apps", forNode(first), nil); err == nil && status != http.StatusUnauthorized {
			t.Fatalf("a certificate this entrance never issued was admitted: %d", status)
		}
	})

	t.Run("an invitation admits one device", func(t *testing.T) {
		invitation := issueInvitation(t, harness, first)
		pair(t, harness, invitation)
		body, _ := json.Marshal(map[string]string{"device_name": "Other Phone", "credential_password": credentialPassword})
		status, _, err := harness.Dial(nil, http.MethodPost, "/__remote_everything_pair", map[string]string{"Authorization": "Invitation " + invitation}, body)
		if err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a spent invitation was answered with %d, %v", status, err)
		}
	})

	t.Run("an invitation opens one node and no other", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, second))
		admit(t, harness, fingerprint, credential, second)
		if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(second), nil); err != nil || status != http.StatusOK {
			t.Fatalf("the node the invitation opened was not reachable: %d %v", status, err)
		}
		seen := len(harness.NodeSaw(first.ID))
		if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(first), nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a device reached a node its invitation did not open: %d %v", status, err)
		}
		if status, _, err := harness.DialApplication(credential, first, AppID, http.MethodGet, pagePath, nil, nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("an application of a node the device does not hold was served: %d %v", status, err)
		}
		if status, _, err := harness.Dial(credential, http.MethodPost, "/__remote_everything/apps/"+AppID+"/stop", forNode(first), nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a device controlled an app outside its node grant: %d %v", status, err)
		}
		if len(harness.NodeSaw(first.ID)) != seen {
			t.Fatal("a refused request was forwarded to the node it was refused for")
		}
	})

	t.Run("a request says which node it is for", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))
		admit(t, harness, fingerprint, credential, first)
		seen := map[string]int{first.ID: len(harness.NodeSaw(first.ID)), second.ID: len(harness.NodeSaw(second.ID))}
		for _, header := range []map[string]string{
			nil,
			{proxysecurity.NodeHeader: strings.Repeat("ee", 32)},
			{proxysecurity.NodeHeader: "Desk"},
		} {
			if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", header, nil); err != nil || status != http.StatusUnauthorized {
				t.Fatalf("a request naming no node of this gateway was answered with %d, %v", status, err)
			}
		}
		for _, node := range nodes {
			if len(harness.NodeSaw(node.ID)) != seen[node.ID] {
				t.Fatalf("node %s answered a request that named no node of it", node.Name)
			}
		}
	})

	t.Run("a node granted to a device is reachable without pairing again", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))
		admit(t, harness, fingerprint, credential, first)
		if listed := nodeList(t, harness, credential, first); len(listed) != 1 || listed[0] != first.Name {
			t.Fatalf("a device holds %v", listed)
		}
		if _, err := runCLI(trust, "grant", "--node", second.ID, fingerprint); err != nil {
			t.Fatal(err)
		}
		if listed := nodeList(t, harness, credential, first); len(listed) != 2 || listed[0] != first.Name || listed[1] != second.Name {
			t.Fatalf("a granted node is not what the device may reach: %v", listed)
		}
		if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(second), nil); err != nil || status != http.StatusOK {
			t.Fatalf("a granted node was not reachable: %d %v", status, err)
		}
		if _, err := runCLI(trust, "revoke", "--node", second.ID, fingerprint); err != nil {
			t.Fatal(err)
		}
		if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(second), nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a withdrawn node was reachable: %d %v", status, err)
		}
		if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(first), nil); err != nil || status != http.StatusOK {
			t.Fatalf("withdrawing one node took another away: %d %v", status, err)
		}
	})

	t.Run("revoking a device stops it", func(t *testing.T) {
		fingerprint, credential := pair(t, harness, issueInvitation(t, harness, first))
		admit(t, harness, fingerprint, credential, first)
		if _, err := runCLI(trust, "revoke", fingerprint); err != nil {
			t.Fatal(err)
		}
		if status, _, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/apps", forNode(first), nil); err != nil || status != http.StatusUnauthorized {
			t.Fatalf("a revoked device was still admitted: %d %v", status, err)
		}
	})

	t.Run("the origin, the listeners and the nodes are what the state recorded", func(t *testing.T) {
		state := gateway.State()
		if state.Origin == "" || len(state.Listeners) == 0 {
			t.Fatalf("the gateway did not record what clients dial it by: %+v", state)
		}
		for _, listener := range state.Listeners {
			if _, err := state.Address(listener.Name); err != nil {
				t.Fatalf("listener %s is not addressable: %v", listener.Name, err)
			}
		}
		for _, node := range state.Nodes {
			if node.ID == "" || node.Name == "" || node.Address == "" {
				t.Fatalf("the gateway did not record a node it serves: %+v", node)
			}
		}
	})
}

func isOrigin(location string) bool {
	parsed, err := url.Parse(location)
	return err == nil && parsed.Scheme == "https" && parsed.Host != "" &&
		(parsed.Path == "" || parsed.Path == "/") && parsed.RawQuery == "" && parsed.Fragment == "" && parsed.User == nil
}

func nodeList(t *testing.T, harness Harness, credential *tls.Certificate, node gatewaycore.Node) []string {
	t.Helper()
	status, body, err := harness.Dial(credential, http.MethodGet, "/__remote_everything/nodes", map[string]string{proxysecurity.NodeHeader: node.ID}, nil)
	if err != nil || status != http.StatusOK {
		t.Fatalf("listing what a device may reach answered %d %s %v", status, body, err)
	}
	var payload struct {
		OK    bool `json:"ok"`
		Nodes []struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		} `json:"nodes"`
	}
	if err := json.Unmarshal([]byte(body), &payload); err != nil {
		t.Fatalf("node list %q: %v", body, err)
	}
	if !payload.OK {
		t.Fatalf("node list is not an answer: %s", body)
	}
	names := make([]string, 0, len(payload.Nodes))
	for _, node := range payload.Nodes {
		names = append(names, node.Name)
	}
	return names
}

func admit(t *testing.T, harness Harness, fingerprint string, credential *tls.Certificate, node gatewaycore.Node) {
	t.Helper()
	header := map[string]string{proxysecurity.NodeHeader: node.ID}
	status, body, err := harness.Dial(credential, http.MethodPost, "/__remote_everything_activate", header, nil)
	if err != nil {
		t.Fatal(err)
	}
	if harness.ApprovesInline() {
		if status != http.StatusOK || !connected(t, body) {
			t.Fatalf("activation was not admitted by the invitation: %d %s", status, body)
		}
		return
	}
	if status != http.StatusAccepted {
		t.Fatalf("activation was not left waiting for the operator: %d %s", status, body)
	}
	if err := harness.Approve(fingerprint); err != nil {
		t.Fatal(err)
	}
	if status, body, err = harness.Dial(credential, http.MethodPost, "/__remote_everything_activate", header, nil); err != nil || status != http.StatusOK {
		t.Fatalf("approval did not admit the device: %d %s %v", status, body, err)
	}
}

func issueInvitation(t *testing.T, harness Harness, node gatewaycore.Node) string {
	t.Helper()
	output, err := runCLI(harness.Gateway().Trust(), "invite", "--name", "Test Phone", "--node", node.ID, "--ttl", "10m")
	if err != nil {
		t.Fatal(err)
	}
	var result struct {
		Invitation string `json:"invitation"`
		SetupURI   string `json:"setup_uri"`
	}
	if err := json.Unmarshal([]byte(output), &result); err != nil {
		t.Fatalf("invitation output %q: %v", output, err)
	}
	if len(result.Invitation) != 43 || result.SetupURI == "" {
		t.Fatalf("the invitation is not deliverable: %q", output)
	}
	uri, err := url.Parse(result.SetupURI)
	if err != nil {
		t.Fatalf("setup URI %q: %v", result.SetupURI, err)
	}
	if uri.Query().Get("node") != node.ID || uri.Query().Get("node_name") != node.Name {
		t.Fatalf("the invitation does not say which node it opens: %s", result.SetupURI)
	}
	return result.Invitation
}

func runCLI(trust *devicecore.Trust, args ...string) (string, error) {
	var buffer bytes.Buffer
	if err := trust.RunCLI(args, &buffer); err != nil {
		return "", err
	}
	return buffer.String(), nil
}

func pair(t *testing.T, harness Harness, invitation string) (string, *tls.Certificate) {
	t.Helper()
	body, err := json.Marshal(map[string]string{"device_name": "Test Phone", "credential_password": credentialPassword})
	if err != nil {
		t.Fatal(err)
	}
	status, contents, err := harness.Dial(nil, http.MethodPost, "/__remote_everything_pair", map[string]string{"Authorization": "Invitation " + invitation}, body)
	if err != nil {
		t.Fatal(err)
	}
	if status != http.StatusOK {
		t.Fatalf("pairing was refused: %d %s", status, contents)
	}
	var result struct {
		CertificateFingerprint string `json:"certificate_fingerprint"`
		CredentialPKCS12       string `json:"credential_pkcs12"`
	}
	if err := json.Unmarshal([]byte(contents), &result); err != nil {
		t.Fatal(err)
	}
	encoded, err := base64.StdEncoding.DecodeString(result.CredentialPKCS12)
	if err != nil {
		t.Fatal(err)
	}
	privateKey, certificate, chain, err := pkcs12.DecodeChain(encoded, credentialPassword)
	if err != nil {
		t.Fatal(err)
	}
	if devicecore.CertificateFingerprint(certificate) != result.CertificateFingerprint {
		t.Fatal("the credential is not the one it was issued under")
	}
	if len(chain) != 1 || !chain[0].Equal(harness.Gateway().Trust().Issuer()) {
		t.Fatal("the credential does not chain to this entrance's device authority")
	}
	key, ok := privateKey.(*ecdsa.PrivateKey)
	if !ok {
		t.Fatal("the device credential is not an ECDSA key")
	}
	return result.CertificateFingerprint, &tls.Certificate{Certificate: [][]byte{certificate.Raw}, PrivateKey: key}
}

func strangerCredential(t *testing.T) *tls.Certificate {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Test Phone"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	return &tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
}

func connected(t *testing.T, body string) bool {
	t.Helper()
	var payload struct {
		OK                bool `json:"ok"`
		ComputerConnected bool `json:"computer_connected"`
	}
	if err := json.Unmarshal([]byte(body), &payload); err != nil {
		t.Fatalf("response %q: %v", body, err)
	}
	return payload.OK && payload.ComputerConnected
}
