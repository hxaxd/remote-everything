package gatewaycore

import (
	"errors"
	"fmt"
	"net"
	"slices"
	"strings"

	"github.com/hxaxd/remote-everything/internal/infra/jsonfile"
	"github.com/hxaxd/remote-everything/internal/infra/netaddr"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

const StateSchema = 1

type Listener struct {
	Name    string `json:"name"`
	Address string `json:"address"`
}

type ListenerPreference struct {
	Name          string
	Host          string
	PreferredPort int
}

// Node.ID survives address changes and renames. Each gateway holds its own token for this node.
type Node struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Address string `json:"address"`
	// With no declared link, clients infer it from the gateway address.
	Link string `json:"link,omitempty"`
}

const (
	NodeLinkLocal  = "local"
	NodeLinkTunnel = "tunnel"
)

func ValidNodeLink(value string) bool {
	return value == NodeLinkLocal || value == NodeLinkTunnel
}

type State struct {
	Schema         int        `json:"schema"`
	InstallationID string     `json:"installation_id"`
	Origin         string     `json:"origin"`
	Listeners      []Listener `json:"listeners"`
	Nodes          []Node     `json:"nodes"`
}

func LoadState(path string) (State, error) {
	var state State
	if err := jsonfile.Read(path, &state); err != nil {
		return State{}, err
	}
	if err := state.Validate(); err != nil {
		return State{}, err
	}
	return state, nil
}

func (state State) Validate() error {
	if state.Schema != StateSchema || !validToken.MatchString(state.InstallationID) || len(state.Listeners) == 0 || state.Nodes == nil {
		return errors.New("invalid gateway state")
	}
	if origin, err := wire.NormalizeOrigin(state.Origin); err != nil || origin != state.Origin {
		return errors.New("invalid gateway state")
	}
	seenNames := map[string]bool{}
	seenAddresses := map[string]bool{}
	for _, listener := range state.Listeners {
		if !validListenerName.MatchString(listener.Name) || seenNames[listener.Name] || !netaddr.ValidListen(listener.Address) || seenAddresses[listener.Address] {
			return errors.New("invalid gateway state")
		}
		seenNames[listener.Name] = true
		seenAddresses[listener.Address] = true
	}
	seenNodes := map[string]bool{}
	seenNodeNames := map[string]bool{}
	for _, node := range state.Nodes {
		if !validToken.MatchString(node.ID) || seenNodes[node.ID] || !wire.ValidNodeName(node.Name) || seenNodeNames[node.Name] ||
			!netaddr.ValidUnicast(node.Address) || seenAddresses[node.Address] {
			return errors.New("invalid gateway state")
		}
		seenNodes[node.ID] = true
		seenNodeNames[node.Name] = true
		seenAddresses[node.Address] = true
	}
	return nil
}

func (state State) Save(path string) error {
	return jsonfile.Write(path, state, 0o600)
}

func (state State) Address(name string) (string, error) {
	for _, listener := range state.Listeners {
		if listener.Name == name {
			return listener.Address, nil
		}
	}
	return "", errors.New("gateway state has no listener named " + name)
}

func (state State) FindNode(id string) (Node, bool) {
	return FindNode(state.Nodes, id)
}

func FindNode(nodes []Node, id string) (Node, bool) {
	for _, node := range nodes {
		if node.ID == id {
			return node, true
		}
	}
	return Node{}, false
}

func NodeByPrefix(nodes []Node, prefix string) (Node, bool) {
	found := Node{}
	matches := 0
	for _, node := range nodes {
		if len(node.ID) > len(prefix) && node.ID[:len(prefix)] == prefix {
			found = node
			matches++
		}
	}
	if matches != 1 {
		return Node{}, false
	}
	return found, true
}

func ResolveNode(nodes []Node, value string) (Node, error) {
	value = strings.TrimSpace(value)
	for _, node := range nodes {
		if node.Name == value {
			return node, nil
		}
	}
	if node, ok := FindNode(nodes, value); ok {
		return node, nil
	}
	return Node{}, fmt.Errorf("this gateway serves no node called %s", value)
}

func (state State) AddNode(node Node) (State, error) {
	nodes := slices.Clone(state.Nodes)
	replaced := false
	for index, existing := range nodes {
		if existing.ID == node.ID {
			nodes[index] = node
			replaced = true
			continue
		}
		if existing.Name == node.Name {
			return State{}, errors.New("another node already has that name")
		}
	}
	if !replaced {
		nodes = append(nodes, node)
	}
	state.Nodes = nodes
	if err := state.Validate(); err != nil {
		return State{}, err
	}
	return state, nil
}

func (state State) RemoveNode(id string) (State, error) {
	nodes := make([]Node, 0, len(state.Nodes))
	found := false
	for _, node := range state.Nodes {
		if node.ID == id {
			found = true
			continue
		}
		nodes = append(nodes, node)
	}
	if !found {
		return State{}, errors.New("this gateway serves no such node")
	}
	state.Nodes = nodes
	if err := state.Validate(); err != nil {
		return State{}, err
	}
	return state, nil
}

func AllocateListeners(preferences []ListenerPreference) ([]Listener, error) {
	listeners := make([]Listener, 0, len(preferences))
	seen := map[string]bool{}
	for _, preference := range preferences {
		address, err := allocateAddress(preference.Host, preference.PreferredPort, seen)
		if err != nil {
			return nil, fmt.Errorf("no address available for the %s listener: %w", preference.Name, err)
		}
		seen[address] = true
		listeners = append(listeners, Listener{Name: preference.Name, Address: address})
	}
	return listeners, nil
}

func (state State) AllocateNodeAddress(host string, preferredPort int) (string, error) {
	addresses, err := allocateAddresses([]string{host}, preferredPort, state.usedAddresses())
	if err != nil {
		return "", err
	}
	return addresses[0], nil
}

func (state State) servedAddresses() map[string]bool {
	seen := make(map[string]bool, len(state.Listeners))
	for _, listener := range state.Listeners {
		seen[listener.Address] = true
	}
	return seen
}

func (state State) usedAddresses() map[string]bool {
	seen := state.servedAddresses()
	for _, node := range state.Nodes {
		seen[node.Address] = true
	}
	return seen
}

func allocateAddresses(hosts []string, preferredPort int, taken map[string]bool) ([]string, error) {
	addresses := make([]string, 0, len(hosts))
	for _, host := range hosts {
		address, err := allocateAddress(host, preferredPort, taken)
		if err != nil {
			return nil, fmt.Errorf("no address available on %s: %w", host, err)
		}
		taken[address] = true
		addresses = append(addresses, address)
	}
	return addresses, nil
}

func allocateAddress(host string, preferredPort int, taken map[string]bool) (string, error) {
	port := preferredPort
	for attempt := 0; attempt < 16; attempt++ {
		address, err := netaddr.Reserve(host, port)
		if err != nil {
			return "", err
		}
		if !taken[address] {
			return address, nil
		}
		port = 0
	}
	return "", errors.New("no port available")
}

func NewState(installationID, origin string, listeners []Listener) (State, error) {
	if !validToken.MatchString(installationID) {
		return State{}, errors.New("invalid gateway identity")
	}
	normalizedOrigin, err := wire.NormalizeOrigin(origin)
	if err != nil {
		return State{}, err
	}
	state := State{Schema: StateSchema, InstallationID: installationID, Origin: normalizedOrigin, Listeners: listeners, Nodes: []Node{}}
	if err := state.Validate(); err != nil {
		return State{}, err
	}
	return state, nil
}

func (state State) Repair(preferred map[string]int) (State, error) {
	preferences := make([]ListenerPreference, 0, len(state.Listeners))
	for _, listener := range state.Listeners {
		host, _, err := net.SplitHostPort(listener.Address)
		if err != nil {
			return State{}, err
		}
		preferences = append(preferences, ListenerPreference{Name: listener.Name, Host: host, PreferredPort: preferred[listener.Name]})
	}
	listeners, err := AllocateListeners(preferences)
	if err != nil {
		return State{}, err
	}
	return State{Schema: state.Schema, InstallationID: state.InstallationID, Origin: state.Origin, Listeners: listeners, Nodes: state.Nodes}, nil
}

// RepairNodePorts applies only to gateways that own the node endpoints, such as tunnel listeners.
func (state State) RepairNodePorts(preferredPort int) (State, error) {
	hosts := make([]string, 0, len(state.Nodes))
	for _, node := range state.Nodes {
		host, _, err := net.SplitHostPort(node.Address)
		if err != nil {
			return State{}, err
		}
		hosts = append(hosts, host)
	}
	addresses, err := allocateAddresses(hosts, preferredPort, state.servedAddresses())
	if err != nil {
		return State{}, err
	}
	repaired := State{Schema: state.Schema, InstallationID: state.InstallationID, Origin: state.Origin, Listeners: state.Listeners, Nodes: make([]Node, 0, len(state.Nodes))}
	for index, node := range state.Nodes {
		node.Address = addresses[index]
		repaired.Nodes = append(repaired.Nodes, node)
	}
	if err := repaired.Validate(); err != nil {
		return State{}, err
	}
	return repaired, nil
}
