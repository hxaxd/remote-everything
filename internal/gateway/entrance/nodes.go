package entrance

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"path/filepath"
	"strings"

	"github.com/hxaxd/remote-everything/internal/backplane/tunnelbootstrap"
	"github.com/hxaxd/remote-everything/internal/gateway/devicecore"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

type NodeResult struct {
	OK                      bool   `json:"ok"`
	State                   string `json:"state"`
	NodeID                  string `json:"node_id"`
	NodeName                string `json:"node_name"`
	NodeAddress             string `json:"node_address"`
	NodeLink                string `json:"node_link"`
	NodeBootstrap           string `json:"node_bootstrap"`
	TunnelMaterialDir       string `json:"tunnel_material_directory,omitempty"`
	TunnelClientFingerprint string `json:"tunnel_client_fingerprint,omitempty"`
	RestartRequired         bool   `json:"restart_required"`
}

type NodeRemoveResult struct {
	OK              bool     `json:"ok"`
	State           string   `json:"state"`
	NodeID          string   `json:"node_id"`
	NodeName        string   `json:"node_name"`
	NodeAddress     string   `json:"node_address"`
	Devices         []string `json:"devices"`
	RestartRequired bool     `json:"restart_required"`
}

type TokenRenewResult struct {
	OK              bool   `json:"ok"`
	State           string `json:"state"`
	NodeID          string `json:"node_id"`
	NodeName        string `json:"node_name"`
	NodeAddress     string `json:"node_address"`
	NodeBootstrap   string `json:"node_bootstrap"`
	RestartRequired bool   `json:"restart_required"`
}

type TunnelRenewResult struct {
	OK                      bool   `json:"ok"`
	InstallationID          string `json:"installation_id"`
	NodeBootstrap           string `json:"node_bootstrap"`
	TunnelCAFile            string `json:"tunnel_ca_file"`
	TunnelMaterialDir       string `json:"tunnel_material_directory"`
	TunnelClientFingerprint string `json:"tunnel_client_fingerprint"`
	TunnelIssuerDN          string `json:"tunnel_issuer_dn"`
}

type Placement struct {
	Address string
	Tunnel  *tunnelbootstrap.GatewayMaterial
}

type NodeShape interface {
	State() (gatewaycore.State, error)
	Save(gatewaycore.State) error
	// Open trust while the node still exists so all device grants can be withdrawn.
	Trust() (*devicecore.Trust, error)
	PlaceNode(nodeID, address string) (gatewaycore.State, Placement, error)
	TookNodeAway(nodeID string) error
	TunnelMaterial() (tunnelbootstrap.GatewayMaterial, error)
}

func AddNode(shape NodeShape, root, name, nodeID, address, link, bootstrapDir string) (NodeResult, error) {
	if !filepath.IsAbs(bootstrapDir) {
		return NodeResult{}, errors.New("node bootstrap path must be absolute")
	}
	nodeID = strings.ToLower(strings.TrimSpace(nodeID))
	name = strings.TrimSpace(name)
	link = strings.ToLower(strings.TrimSpace(link))
	if !wire.ValidNodeName(name) {
		return NodeResult{}, errors.New("invalid node name")
	}
	if link != "" && !gatewaycore.ValidNodeLink(link) {
		return NodeResult{}, errors.New("invalid node link: expected local or tunnel")
	}
	if _, err := shape.State(); err != nil {
		return NodeResult{}, err
	}
	state, placement, err := shape.PlaceNode(nodeID, address)
	if err != nil {
		return NodeResult{}, err
	}
	if link == "" {
		if placement.Tunnel != nil {
			link = gatewaycore.NodeLinkTunnel
		} else {
			link = gatewaycore.NodeLinkLocal
		}
	}
	node := gatewaycore.Node{ID: nodeID, Name: name, Address: placement.Address, Link: link}
	added, err := gatewaycore.DeliverNode(root, state, node, bootstrapDir)
	if err != nil {
		return NodeResult{}, err
	}
	tunnelDir, tunnelFingerprint := "", ""
	if placement.Tunnel != nil {
		tunnel, err := tunnelbootstrap.EnsureTunnelMaterial(bootstrapDir, *placement.Tunnel)
		if err != nil {
			return NodeResult{}, err
		}
		tunnelDir, tunnelFingerprint = tunnel.Directory, tunnel.Fingerprint
	}
	if err := shape.Save(added); err != nil {
		return NodeResult{}, err
	}
	return NodeResult{
		OK: true, State: root, NodeID: nodeID, NodeName: name, NodeAddress: placement.Address, NodeLink: link,
		NodeBootstrap:           filepath.Clean(bootstrapDir),
		TunnelMaterialDir:       tunnelDir,
		TunnelClientFingerprint: tunnelFingerprint,
		RestartRequired:         true,
	}, nil
}

// RemoveNode drops the route before deleting grants and tokens so a partial cleanup cannot restore access.
func RemoveNode(shape NodeShape, root, nodeValue string) (NodeRemoveResult, error) {
	state, err := shape.State()
	if err != nil {
		return NodeRemoveResult{}, err
	}
	node, err := gatewaycore.ResolveNode(state.Nodes, nodeValue)
	if err != nil {
		return NodeRemoveResult{}, err
	}
	trust, err := shape.Trust()
	if err != nil {
		return NodeRemoveResult{}, err
	}
	reduced, err := state.RemoveNode(node.ID)
	if err != nil {
		return NodeRemoveResult{}, err
	}
	if err := shape.TookNodeAway(node.ID); err != nil {
		return NodeRemoveResult{}, err
	}
	if err := shape.Save(reduced); err != nil {
		return NodeRemoveResult{}, err
	}
	devices, err := trust.ForgetNode(node.ID)
	if err != nil {
		return NodeRemoveResult{}, err
	}
	if err := gatewaycore.RemoveNodeToken(root, node.ID); err != nil {
		return NodeRemoveResult{}, fmt.Errorf("the node was removed, but its control token could not be deleted: %w", err)
	}
	return NodeRemoveResult{
		OK: true, State: root, NodeID: node.ID, NodeName: node.Name, NodeAddress: node.Address,
		Devices: devices, RestartRequired: true,
	}, nil
}

// RenewNodeToken replaces only the control token and its handover bundle.
func RenewNodeToken(shape NodeShape, root, nodeValue, bootstrapDir string) (TokenRenewResult, error) {
	if !filepath.IsAbs(bootstrapDir) {
		return TokenRenewResult{}, errors.New("node bootstrap path must be absolute")
	}
	state, err := shape.State()
	if err != nil {
		return TokenRenewResult{}, err
	}
	node, err := gatewaycore.ResolveNode(state.Nodes, nodeValue)
	if err != nil {
		return TokenRenewResult{}, err
	}
	if _, err := gatewaycore.DeliverRotatedNode(root, state, node, bootstrapDir); err != nil {
		return TokenRenewResult{}, err
	}
	return TokenRenewResult{
		OK: true, State: root, NodeID: node.ID, NodeName: node.Name, NodeAddress: node.Address,
		NodeBootstrap: filepath.Clean(bootstrapDir), RestartRequired: true,
	}, nil
}

// RenewTunnelIdentity replaces only the tunnel agent’s credential in the handover bundle.
func RenewTunnelIdentity(shape NodeShape, root, nodeBootstrap string) (TunnelRenewResult, error) {
	if !filepath.IsAbs(nodeBootstrap) {
		return TunnelRenewResult{}, errors.New("node bootstrap path must be absolute")
	}
	state, err := shape.State()
	if err != nil {
		return TunnelRenewResult{}, err
	}
	material, err := shape.TunnelMaterial()
	if err != nil {
		return TunnelRenewResult{}, err
	}
	tunnel, err := tunnelbootstrap.RenewTunnelMaterial(nodeBootstrap, material)
	if err != nil {
		return TunnelRenewResult{}, err
	}
	return TunnelRenewResult{
		OK: true, InstallationID: state.InstallationID,
		NodeBootstrap: filepath.Clean(nodeBootstrap), TunnelCAFile: material.CACertFile,
		TunnelIssuerDN:    material.CACertificate.Subject.String(),
		TunnelMaterialDir: tunnel.Directory, TunnelClientFingerprint: tunnel.Fingerprint,
	}, nil
}

func RunNode(args []string, open func(root string) (NodeShape, error), output io.Writer) error {
	if len(args) == 0 {
		return errors.New("missing node action")
	}
	if len(args) >= 2 && args[0] == "token" && args[1] == "renew" {
		return runNodeTokenRenew(args[2:], open, output)
	}
	flags := flag.NewFlagSet("node "+args[0], flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	state := flags.String("state", "", "")
	name := flags.String("name", "", "")
	nodeID := flags.String("node-id", "", "")
	node := flags.String("node", "", "")
	nodeAddress := flags.String("node-address", "", "")
	nodeLink := flags.String("link", "", "")
	bootstrapDir := flags.String("node-bootstrap", "", "")
	if flags.Parse(args[1:]) != nil || flags.NArg() != 0 {
		return errors.New("invalid node arguments")
	}
	switch args[0] {
	case "add":
		if *name == "" || *nodeID == "" || *bootstrapDir == "" {
			return errors.New("invalid node add arguments")
		}
		shape, err := open(*state)
		if err != nil {
			return err
		}
		result, err := AddNode(shape, *state, *name, *nodeID, *nodeAddress, *nodeLink, *bootstrapDir)
		if err != nil {
			return err
		}
		return json.NewEncoder(output).Encode(result)
	case "list":
		if *name != "" || *nodeID != "" || *node != "" || *nodeAddress != "" || *nodeLink != "" || *bootstrapDir != "" {
			return errors.New("invalid node list arguments")
		}
		shape, err := open(*state)
		if err != nil {
			return err
		}
		state, err := shape.State()
		if err != nil {
			return err
		}
		return json.NewEncoder(output).Encode(state.Nodes)
	case "remove":
		if *node == "" || *name != "" || *nodeID != "" || *nodeAddress != "" || *bootstrapDir != "" {
			return errors.New("invalid node remove arguments")
		}
		shape, err := open(*state)
		if err != nil {
			return err
		}
		result, err := RemoveNode(shape, *state, *node)
		if err != nil {
			return err
		}
		return json.NewEncoder(output).Encode(result)
	default:
		return errors.New("unknown node action")
	}
}

func runNodeTokenRenew(args []string, open func(root string) (NodeShape, error), output io.Writer) error {
	flags := flag.NewFlagSet("node token renew", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	state := flags.String("state", "", "")
	node := flags.String("node", "", "")
	bootstrapDir := flags.String("node-bootstrap", "", "")
	if flags.Parse(args) != nil || flags.NArg() != 0 || *node == "" || *bootstrapDir == "" {
		return errors.New("invalid node token renew arguments")
	}
	shape, err := open(*state)
	if err != nil {
		return err
	}
	result, err := RenewNodeToken(shape, *state, *node, *bootstrapDir)
	if err != nil {
		return err
	}
	return json.NewEncoder(output).Encode(result)
}

func RunTunnelRenew(args []string, open func(root string) (NodeShape, error), output io.Writer) error {
	flags := flag.NewFlagSet("tunnel renew", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	state := flags.String("state", "", "")
	nodeBootstrap := flags.String("node-bootstrap", "", "")
	if flags.Parse(args) != nil || flags.NArg() != 0 || *state == "" || *nodeBootstrap == "" {
		return errors.New("invalid tunnel renew arguments")
	}
	shape, err := open(*state)
	if err != nil {
		return err
	}
	result, err := RenewTunnelIdentity(shape, *state, *nodeBootstrap)
	if err != nil {
		return err
	}
	return json.NewEncoder(output).Encode(result)
}
