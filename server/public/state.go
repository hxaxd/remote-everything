package main

import (
	"errors"
	"path/filepath"

	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
	"github.com/hxaxd/remote-everything/internal/infra/netaddr"
)

type publicPaths struct {
	root      string
	stateFile string
}

func newPublicPaths(root string) (publicPaths, error) {
	if !filepath.IsAbs(root) {
		return publicPaths{}, errors.New("state path must be absolute")
	}
	root = filepath.Clean(root)
	return publicPaths{root: root, stateFile: filepath.Join(root, "server.json")}, nil
}

func (paths publicPaths) loadState() (gatewaycore.State, error) {
	state, err := gatewaycore.LoadState(paths.stateFile)
	if err != nil {
		return gatewaycore.State{}, err
	}
	for _, name := range listenerNames() {
		address, err := state.Address(name)
		if err != nil || !netaddr.ValidLoopback(address) {
			return gatewaycore.State{}, errors.New("invalid public server state")
		}
	}
	for _, node := range state.Nodes {
		if !netaddr.ValidLoopback(node.Address) {
			return gatewaycore.State{}, errors.New("invalid public server state")
		}
	}
	return state, nil
}
