package main

import (
	"bytes"
	"encoding/json"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/hxaxd/remote-everything/internal/gateway/entrance"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/node/nodecore"
)

func entryNames(t *testing.T, directory string) []string {
	t.Helper()
	entries, err := os.ReadDir(directory)
	if err != nil {
		t.Fatal(err)
	}
	names := make([]string, 0, len(entries))
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	sort.Strings(names)
	return names
}

func TestInitializeLAN(t *testing.T) {
	root := filepath.Join(t.TempDir(), "lan-state")
	first, err := initializeLAN(root, "127.0.0.1", "", 30)
	if err != nil {
		t.Fatal(err)
	}
	origin, parseErr := url.Parse(first.Origin)
	if !first.OK || parseErr != nil || origin.Scheme != "https" || origin.Hostname() != "127.0.0.1" || origin.Port() == "" || len(first.CertificateFingerprint) != 64 || len(first.InstallationID) != 64 {
		t.Fatalf("unexpected init result: %+v", first)
	}
	initial, err := loadLANState(root)
	if err != nil {
		t.Fatal(err)
	}
	if len(initial.Nodes) != 0 {
		t.Fatalf("init recorded nodes: %+v", initial.Nodes)
	}
	if initial.InstallationID != first.InstallationID {
		t.Fatalf("entrance state lost its identity: %+v", initial)
	}
	if address, err := initial.Address("lan"); err != nil || address != first.ListenAddress {
		t.Fatalf("entrance state does not carry its listener by name: %q %v", address, err)
	}
	want := []string{"lan.json", initial.LAN.CertificateFile, initial.LAN.PrivateKeyFile}
	sort.Strings(want)
	if entries := entryNames(t, root); !sameNames(entries, want) {
		t.Fatalf("entrance root holds %v, want %v", entries, want)
	}
	if _, err := openLANService(root); err != nil {
		t.Fatalf("an initialized empty entrance did not open: %v", err)
	}
	second, err := initializeLAN(root, "127.0.0.1", "", 30)
	if err != nil || second.CertificateFingerprint != first.CertificateFingerprint {
		t.Fatalf("init is not idempotent: %+v %v", second, err)
	}
	if _, err := initializeLAN(root, "localhost", "", 30); err == nil {
		t.Fatal("accepted an existing certificate for a different host")
	}
	if _, err := initializeLAN(root, "::1", "", 30); err == nil {
		t.Fatal("accepted an IPv6 host while the LAN service is IPv4-only")
	}
}

func TestAddLANNodeRecordsAndDeliversOneNode(t *testing.T) {
	nodeRoot := t.TempDir()
	node, err := nodecore.Initialize(nodeRoot, "127.0.0.1")
	if err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	if _, err := initializeLAN(root, "127.0.0.1", "", 30); err != nil {
		t.Fatal(err)
	}
	bootstrapDir := filepath.Join(t.TempDir(), "bootstrap")
	added, err := addLANNode(root, "Desk", node.NodeID, node.ListenAddress, "", bootstrapDir)
	if err != nil {
		t.Fatal(err)
	}
	if !added.OK || added.NodeID != node.NodeID || added.NodeName != "Desk" || added.NodeAddress != node.ListenAddress || added.NodeBootstrap != filepath.Clean(bootstrapDir) || !added.RestartRequired {
		t.Fatalf("unexpected node result: %+v", added)
	}
	state, err := loadLANState(root)
	if err != nil || len(state.Nodes) != 1 || state.Nodes[0].ID != node.NodeID || state.Nodes[0].Address != node.ListenAddress {
		t.Fatalf("the entrance did not record where its node is: %+v %v", state.Nodes, err)
	}
	if state, err := nodecore.LoadState(nodeRoot); err != nil || len(state.Bindings) != 0 {
		t.Fatalf("the entrance reached into the node state: %+v %v", state.Bindings, err)
	}
	if _, err := nodecore.AddBinding(nodeRoot, bootstrapDir); err != nil {
		t.Fatal(err)
	}
	nodeState, err := nodecore.LoadState(nodeRoot)
	if err != nil || len(nodeState.Bindings) != 1 || nodeState.Bindings[0].InstallationID != state.InstallationID {
		t.Fatalf("node did not import the entrance binding: %+v %v", nodeState.Bindings, err)
	}
	token, err := gatewaycore.ReadNodeToken(root, node.NodeID)
	if err != nil {
		t.Fatal(err)
	}
	delivered, err := os.ReadFile(nodeState.Bindings[0].ControlTokenFile)
	if err != nil || strings.TrimSpace(string(delivered)) != token {
		t.Fatalf("the node does not hold this node's control token: %v", err)
	}
	if entries := entryNames(t, filepath.Join(nodeRoot, "bindings", state.InstallationID)); len(entries) != 1 || entries[0] != "control-token" {
		t.Fatalf("node binding holds %v, want only control-token", entries)
	}
	held, err := net.Listen("tcp4", node.ListenAddress)
	if err != nil {
		t.Fatal(err)
	}
	defer held.Close()
	other := filepath.Join(t.TempDir(), "node")
	otherNode, err := nodecore.Initialize(other, "127.0.0.1")
	if err != nil {
		t.Fatal(err)
	}
	if otherNode.ListenAddress == node.ListenAddress {
		t.Fatalf("the second node was given the first one's address %s", otherNode.ListenAddress)
	}
	if _, err := addLANNode(root, "Laptop", otherNode.NodeID, otherNode.ListenAddress, "", filepath.Join(t.TempDir(), "bootstrap")); err != nil {
		t.Fatal(err)
	}
	otherToken, err := gatewaycore.ReadNodeToken(root, otherNode.NodeID)
	if err != nil || otherToken == token {
		t.Fatalf("the second node got %q, %v", otherToken, err)
	}
	if _, err := addLANNode(root, "Desk", node.NodeID, "0.0.0.0:58627", "", filepath.Join(t.TempDir(), "bootstrap")); err == nil {
		t.Fatal("an unspecified node address was recorded")
	}
	if _, err := addLANNode(root, "Desk", node.NodeID, "10.0.0.1", "", filepath.Join(t.TempDir(), "bootstrap")); err == nil {
		t.Fatal("a node address without a port was recorded")
	}
	moved, err := addLANNode(root, "Desk", node.NodeID, "10.0.0.1:58627", "", filepath.Join(t.TempDir(), "bootstrap"))
	if err != nil {
		t.Fatal(err)
	}
	if moved.NodeAddress != "10.0.0.1:58627" {
		t.Fatalf("moving a node answered %+v", moved)
	}
	state, err = loadLANState(root)
	if err != nil || len(state.Nodes) != 2 || state.Nodes[0].Address != "10.0.0.1:58627" || state.Nodes[1].ID != otherNode.NodeID {
		t.Fatalf("moving a node changed the list: %+v %v", state.Nodes, err)
	}
	service, err := openLANService(root)
	if err != nil {
		t.Fatal(err)
	}
	if len(service.State().Nodes) != 2 {
		t.Fatalf("the entrance serves %+v", service.State().Nodes)
	}
}

func TestLANRenewalAndRepairKeepTheNodes(t *testing.T) {
	nodeRoot := t.TempDir()
	node, err := nodecore.Initialize(nodeRoot, "127.0.0.1")
	if err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	first, err := initializeLAN(root, "127.0.0.1", "", 30)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := addLANNode(root, "Desk", node.NodeID, node.ListenAddress, "", filepath.Join(t.TempDir(), "bootstrap")); err != nil {
		t.Fatal(err)
	}
	beforeRenewal, err := loadLANState(root)
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{beforeRenewal.LAN.CertificateFile, beforeRenewal.LAN.PrivateKeyFile} {
		if _, err := os.Stat(filepath.Join(root, name)); err != nil {
			t.Fatalf("referenced TLS file %q is unavailable: %v", name, err)
		}
	}
	repaired, err := repairLANPorts(root)
	if err != nil || repaired.InstallationID != first.InstallationID || repaired.CertificateFingerprint != first.CertificateFingerprint {
		t.Fatalf("unexpected port repair: %+v %v", repaired, err)
	}
	repairedOrigin, _ := url.Parse(repaired.Origin)
	if repairedOrigin.Port() == "" || repaired.ListenAddress != "0.0.0.0:"+repairedOrigin.Port() {
		t.Fatalf("repaired origin does not match listen address: %+v", repaired)
	}
	if state, err := loadLANState(root); err != nil || len(state.Nodes) != 1 || state.Nodes[0].Address != node.ListenAddress {
		t.Fatalf("repairing ports moved a node: %+v %v", state.Nodes, err)
	}
	renewed, err := renewLANCertificate(root, 60)
	if err != nil {
		t.Fatal(err)
	}
	if renewed.InstallationID != first.InstallationID || renewed.Origin != repaired.Origin || renewed.CertificateFingerprint == first.CertificateFingerprint || renewed.PublicKeyPin == first.PublicKeyPin {
		t.Fatalf("LAN renewal changed installation or did not rotate trust: %+v", renewed)
	}
	afterRenewal, err := loadLANState(root)
	if err != nil {
		t.Fatal(err)
	}
	if afterRenewal.LAN.CertificateFile == beforeRenewal.LAN.CertificateFile || afterRenewal.LAN.PrivateKeyFile == beforeRenewal.LAN.PrivateKeyFile {
		t.Fatal("renewal did not switch the state pointer to a new TLS identity")
	}
	if len(afterRenewal.Nodes) != 1 || afterRenewal.Nodes[0].Address != node.ListenAddress {
		t.Fatalf("renewal lost the node: %+v", afterRenewal.Nodes)
	}
	for _, name := range []string{afterRenewal.LAN.CertificateFile, afterRenewal.LAN.PrivateKeyFile} {
		if _, err := os.Stat(filepath.Join(root, name)); err != nil {
			t.Fatalf("renewed TLS file %q is unavailable: %v", name, err)
		}
	}
	for _, name := range []string{beforeRenewal.LAN.CertificateFile, beforeRenewal.LAN.PrivateKeyFile} {
		if _, err := os.Stat(filepath.Join(root, name)); !os.IsNotExist(err) {
			t.Fatalf("retired TLS file %q still exists or could not be checked: %v", name, err)
		}
	}
	current, err := initializeLAN(root, "127.0.0.1", "", 60)
	if err != nil || current.CertificateFingerprint != renewed.CertificateFingerprint {
		t.Fatalf("renewed LAN certificate is not current: %+v %v", current, err)
	}
}

func TestRemoveLANNodeForgetsTheNodeEntirely(t *testing.T) {
	root := t.TempDir()
	if _, err := initializeLAN(root, "127.0.0.1", "", 30); err != nil {
		t.Fatal(err)
	}
	ids := []string{}
	addresses := map[string]bool{}
	var held []net.Listener
	defer func() {
		for _, listener := range held {
			listener.Close()
		}
	}()
	for index, nodeRoot := range []string{t.TempDir(), t.TempDir()} {
		node, err := nodecore.Initialize(nodeRoot, "127.0.0.1")
		if err != nil {
			t.Fatal(err)
		}
		listener, err := net.Listen("tcp4", node.ListenAddress)
		if err != nil {
			t.Fatal(err)
		}
		held = append(held, listener)
		if addresses[node.ListenAddress] {
			t.Fatalf("two nodes were given the same address %s", node.ListenAddress)
		}
		addresses[node.ListenAddress] = true
		ids = append(ids, node.NodeID)
		if _, err := addLANNode(root, []string{"Desk", "Laptop"}[index], node.NodeID, node.ListenAddress, "", filepath.Join(t.TempDir(), "bootstrap")); err != nil {
			t.Fatal(err)
		}
	}
	removed, err := removeLANNode(root, "Desk")
	if err != nil {
		t.Fatal(err)
	}
	if !removed.OK || removed.NodeID != ids[0] || removed.NodeName != "Desk" || !removed.RestartRequired {
		t.Fatalf("unexpected removal result: %+v", removed)
	}
	if _, err := os.Stat(gatewaycore.NodeTokenPath(root, ids[0])); !os.IsNotExist(err) {
		t.Fatalf("the removed node's control token is still there: %v", err)
	}
	if _, err := os.Stat(gatewaycore.NodeTokenPath(root, ids[1])); err != nil {
		t.Fatalf("removing one node took another's token: %v", err)
	}
	state, err := loadLANState(root)
	if err != nil || len(state.Nodes) != 1 || state.Nodes[0].ID != ids[1] {
		t.Fatalf("the removed state is %+v (%v)", state.Nodes, err)
	}
	if _, err := openLANService(root); err != nil {
		t.Fatalf("the entrance no longer opens: %v", err)
	}
	if _, err := removeLANNode(root, "Desk"); err == nil {
		t.Fatal("removing a node this entrance does not serve was accepted")
	}
	if _, err := removeLANNode(root, ids[1]); err != nil {
		t.Fatal(err)
	}
	if _, err := openLANService(root); err != nil {
		t.Fatalf("an entrance did not open after removing its last node: %v", err)
	}
}

func TestRenewLANNodeTokenReplacesTheTokenAndDeliversIt(t *testing.T) {
	root := t.TempDir()
	if _, err := initializeLAN(root, "127.0.0.1", "", 30); err != nil {
		t.Fatal(err)
	}
	node, err := nodecore.Initialize(t.TempDir(), "127.0.0.1")
	if err != nil {
		t.Fatal(err)
	}
	bootstrapDir := filepath.Join(t.TempDir(), "bootstrap")
	if _, err := addLANNode(root, "Desk", node.NodeID, node.ListenAddress, "", bootstrapDir); err != nil {
		t.Fatal(err)
	}
	before, err := gatewaycore.ReadNodeToken(root, node.NodeID)
	if err != nil {
		t.Fatal(err)
	}
	result, err := renewLANNodeToken(root, "Desk", bootstrapDir)
	if err != nil {
		t.Fatal(err)
	}
	if !result.OK || result.NodeID != node.NodeID || result.NodeName != "Desk" || result.NodeAddress != node.ListenAddress || !result.RestartRequired {
		t.Fatalf("unexpected renewal result: %+v", result)
	}
	after, err := gatewaycore.ReadNodeToken(root, node.NodeID)
	if err != nil || after == before {
		t.Fatalf("the control token was not replaced: %v", err)
	}
	delivered, err := os.ReadFile(filepath.Join(bootstrapDir, "control-token"))
	if err != nil || strings.TrimSpace(string(delivered)) != after {
		t.Fatalf("the bundle does not carry the new token: %v", err)
	}
	state, err := loadLANState(root)
	if err != nil || len(state.Nodes) != 1 || state.Nodes[0].ID != node.NodeID || state.Nodes[0].Name != "Desk" {
		t.Fatalf("replacing a token changed the state: %+v (%v)", state.Nodes, err)
	}
	if _, err := renewLANNodeToken(root, strings.Repeat("33", 32), filepath.Join(t.TempDir(), "bootstrap")); err == nil {
		t.Fatal("a token was replaced for a node this entrance does not serve")
	}
}

func TestLANNodeCommandsTakeTheirArguments(t *testing.T) {
	root := t.TempDir()
	if _, err := initializeLAN(root, "127.0.0.1", "", 30); err != nil {
		t.Fatal(err)
	}
	node, err := nodecore.Initialize(t.TempDir(), "127.0.0.1")
	if err != nil {
		t.Fatal(err)
	}
	bootstrap := filepath.Join(t.TempDir(), "bootstrap")
	run := func(args ...string) string {
		t.Helper()
		var out bytes.Buffer
		if err := runLANNode(args, &out); err != nil {
			t.Fatalf("node %v: %v", args, err)
		}
		return out.String()
	}
	run("add", "--state", root, "--name", "Desk", "--node-id", node.NodeID, "--node-address", node.ListenAddress, "--node-bootstrap", bootstrap)
	if listed := run("list", "--state", root); !strings.Contains(listed, node.NodeID) {
		t.Fatalf("node list is %s", listed)
	}
	if renewed := run("token", "renew", "--state", root, "--node", "Desk", "--node-bootstrap", bootstrap); !strings.Contains(renewed, `"restart_required":true`) {
		t.Fatalf("node token renew is %s", renewed)
	}
	if removed := run("remove", "--state", root, "--node", "Desk"); !strings.Contains(removed, node.NodeID) {
		t.Fatalf("node remove is %s", removed)
	}
	for _, args := range [][]string{
		{"remove", "--state", root, "--node", "Desk", "--name", "Desk"},
		{"token", "renew", "--state", root, "--node", "Desk"},
		{"destroy", "--state", root},
	} {
		var out bytes.Buffer
		if err := runLANNode(args, &out); err == nil {
			t.Fatalf("node %v was accepted", args)
		}
	}
}

func sameNames(got, want []string) bool {
	if len(got) != len(want) {
		return false
	}
	for index := range got {
		if got[index] != want[index] {
			return false
		}
	}
	return true
}

func TestLANApplicationsListenWhereTheEntranceWasTold(t *testing.T) {
	root := t.TempDir()
	result, err := initializeLAN(root, "127.0.0.1", "0.0.0.0", 30)
	if err != nil {
		t.Fatal(err)
	}
	if result.ApplicationsHost != "0.0.0.0" {
		t.Fatalf("an entrance told to serve its applications on every interface reports %q", result.ApplicationsHost)
	}
	state, err := loadLANState(root)
	if err != nil {
		t.Fatal(err)
	}
	if state.ApplicationsHost != "0.0.0.0" {
		t.Fatalf("the recorded applications address is %q", state.ApplicationsHost)
	}

	silent := t.TempDir()
	result, err = initializeLAN(silent, "127.0.0.1", "", 30)
	if err != nil {
		t.Fatal(err)
	}
	if result.ApplicationsHost != "0.0.0.0" {
		t.Fatalf("an entrance told nothing serves its applications on %q", result.ApplicationsHost)
	}
	state, err = loadLANState(silent)
	if err != nil {
		t.Fatal(err)
	}
	if state.ApplicationsHost != "" {
		t.Fatalf("an entrance told nothing recorded %q", state.ApplicationsHost)
	}
	if host, err := state.applicationsHost(); err != nil || host != "0.0.0.0" {
		t.Fatalf("an entrance told nothing serves its applications on %q (%v)", host, err)
	}

	refused := t.TempDir()
	if _, err := initializeLAN(refused, "127.0.0.1", "gateway.example.com", 30); err == nil {
		t.Fatal("a name was accepted as the address applications listen on")
	}
}

func TestLANInitOptions_RequireApprovalAndTunnel(t *testing.T) {
	root := t.TempDir()
	res, err := initializeLAN(root, "127.0.0.1", "", 30, WithRequireApproval(true), WithTunnel(true))
	if err != nil {
		t.Fatal(err)
	}
	if !res.RequireApproval {
		t.Fatal("expected RequireApproval to be true")
	}
	if res.FRPSListen == "" || res.FRPSTokenFile == "" || res.TunnelCAFile == "" || res.TunnelServerCertFile == "" || res.TunnelServerKeyFile == "" || res.TunnelServerName == "" {
		t.Fatalf("expected tunnel files to be populated: %+v", res)
	}
	if _, err := os.Stat(res.FRPSTokenFile); err != nil {
		t.Fatalf("FRPS token file not written: %v", err)
	}
	if _, err := os.Stat(res.TunnelCAFile); err != nil {
		t.Fatalf("Tunnel CA file not written: %v", err)
	}
	serverBefore, err := os.ReadFile(res.TunnelServerCertFile)
	if err != nil {
		t.Fatal(err)
	}
	renewed, err := renewLANTunnelServer(root)
	if err != nil {
		t.Fatal(err)
	}
	serverAfter, err := os.ReadFile(renewed.CertificateFile)
	if err != nil || bytes.Equal(serverBefore, serverAfter) {
		t.Fatalf("server renewal did not rotate the tunnel leaf: %v", err)
	}
	if renewed.CAFile != res.TunnelCAFile {
		t.Fatal("renewal changed tunnel authority")
	}
	stateAfter, err := loadLANState(root)
	if err != nil || stateAfter.LAN.CertificateFingerprint != res.CertificateFingerprint {
		t.Fatalf("FRPS renewal changed the mobile entrance certificate: %v", err)
	}

	rootCLI := t.TempDir()
	var out bytes.Buffer
	if err := runLANInit([]string{"--state", rootCLI, "--host", "127.0.0.1", "--require-approval", "--tunnel"}, &out); err != nil {
		t.Fatalf("runLANInit failed: %v", err)
	}
	var cliRes lanInitResult
	if err := json.Unmarshal(out.Bytes(), &cliRes); err != nil {
		t.Fatal(err)
	}
	if !cliRes.RequireApproval || cliRes.FRPSListen == "" {
		t.Fatalf("CLI result did not reflect flags: %+v", cliRes)
	}
	again, err := initializeLAN(root, "127.0.0.1", "", 30)
	if err != nil || again.RequireApproval {
		t.Fatalf("re-running init left the approval policy on: %+v %v", again, err)
	}
	if state, err := loadLANState(root); err != nil || len(state.Listeners) != 2 {
		t.Fatalf("re-running init without the tunnel took its listener away: %+v %v", state.Listeners, err)
	}
}

func TestLANTunnelNodeAddAndRenew(t *testing.T) {
	root := t.TempDir()
	if _, err := initializeLAN(root, "127.0.0.1", "", 30, WithTunnel(true)); err != nil {
		t.Fatal(err)
	}
	nodeID := strings.Repeat("a", 64)
	bootstrapDir := filepath.Join(t.TempDir(), "bootstrap")
	nodeRes, err := addLANNode(root, "TunnelDesk", nodeID, "", "", bootstrapDir)
	if err != nil {
		t.Fatal(err)
	}
	if !nodeRes.OK || !strings.HasPrefix(nodeRes.NodeAddress, "127.0.0.1:") {
		t.Fatalf("unexpected nodeRes: %+v", nodeRes)
	}
	if nodeRes.TunnelMaterialDir == "" || nodeRes.TunnelClientFingerprint == "" {
		t.Fatalf("expected tunnel material in result: %+v", nodeRes)
	}
	for _, file := range []string{"bootstrap.json", "control-token"} {
		if _, err := os.Stat(filepath.Join(bootstrapDir, file)); err != nil {
			t.Fatalf("missing expected bootstrap file %q: %v", file, err)
		}
	}
	for _, file := range []string{"tunnel-client.crt.pem", "tunnel-client.key.pem", "frps-token", "tunnel-ca.crt.pem"} {
		if _, err := os.Stat(filepath.Join(nodeRes.TunnelMaterialDir, file)); err != nil {
			t.Fatalf("missing expected tunnel material file %q: %v", file, err)
		}
	}

	renewRes, err := renewLANTunnelIdentity(root, bootstrapDir)
	if err != nil {
		t.Fatal(err)
	}
	if !renewRes.OK || renewRes.TunnelClientFingerprint == nodeRes.TunnelClientFingerprint {
		t.Fatalf("expected renewed fingerprint: %+v", renewRes)
	}

	var cliOut bytes.Buffer
	nodeID2 := strings.Repeat("b", 64)
	bootstrapDir2 := filepath.Join(t.TempDir(), "bootstrap2")
	if err := runLANNode([]string{"add", "--state", root, "--name", "Desk2", "--node-id", nodeID2, "--node-bootstrap", bootstrapDir2}, &cliOut); err != nil {
		t.Fatalf("runLANNode without address failed: %v", err)
	}
	var cliNodeRes entrance.NodeResult
	if err := json.Unmarshal(cliOut.Bytes(), &cliNodeRes); err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(cliNodeRes.NodeAddress, "127.0.0.1:") || cliNodeRes.NodeAddress == nodeRes.NodeAddress {
		t.Fatalf("expected distinct loopback address, got %q (first was %q)", cliNodeRes.NodeAddress, nodeRes.NodeAddress)
	}

	var renewOut bytes.Buffer
	if err := runLANTunnelRenew([]string{"--state", root, "--node-bootstrap", bootstrapDir2}, &renewOut); err != nil {
		t.Fatalf("runLANTunnelRenew failed: %v", err)
	}
	var cliRenewRes entrance.TunnelRenewResult
	if err := json.Unmarshal(renewOut.Bytes(), &cliRenewRes); err != nil {
		t.Fatal(err)
	}
	if !cliRenewRes.OK || cliRenewRes.TunnelClientFingerprint == "" {
		t.Fatalf("unexpected cli renew result: %+v", cliRenewRes)
	}
}

func TestLANNodeLinkFollowsTheOperatorsWord(t *testing.T) {
	root := filepath.Join(t.TempDir(), "lan-state")
	if _, err := initializeLAN(root, "192.168.1.6", "", 30); err != nil {
		t.Fatalf("init: %v", err)
	}
	node, err := nodecore.Initialize(t.TempDir(), "127.0.0.1")
	if err != nil {
		t.Fatalf("node init: %v", err)
	}

	direct, err := addLANNode(root, "Desk", node.NodeID, node.ListenAddress, "", filepath.Join(t.TempDir(), "bootstrap"))
	if err != nil {
		t.Fatalf("direct node: %v", err)
	}
	if direct.NodeLink != gatewaycore.NodeLinkLocal {
		t.Fatalf("a node the entrance dials directly is %q", direct.NodeLink)
	}

	tunnelled, err := addLANNode(root, "Desk", node.NodeID, "", "", filepath.Join(t.TempDir(), "bootstrap"))
	if err != nil {
		t.Fatalf("tunnelled node: %v", err)
	}
	if tunnelled.NodeLink != gatewaycore.NodeLinkTunnel {
		t.Fatalf("a node the entrance carries over its tunnel is %q", tunnelled.NodeLink)
	}

	declared, err := addLANNode(root, "Desk", node.NodeID, node.ListenAddress, "tunnel", filepath.Join(t.TempDir(), "bootstrap"))
	if err != nil {
		t.Fatalf("declared node: %v", err)
	}
	if declared.NodeLink != gatewaycore.NodeLinkTunnel {
		t.Fatalf("the operator said tunnel and the entrance recorded %q", declared.NodeLink)
	}

	if _, err := addLANNode(root, "Desk", node.NodeID, node.ListenAddress, "maybe", filepath.Join(t.TempDir(), "bootstrap")); err == nil {
		t.Fatal("a link outside the vocabulary was accepted")
	}
	state, err := loadLANState(root)
	if err != nil {
		t.Fatalf("state: %v", err)
	}
	if len(state.Nodes) != 1 || state.Nodes[0].Link != gatewaycore.NodeLinkTunnel {
		t.Fatalf("the record kept %+v", state.Nodes)
	}
}
