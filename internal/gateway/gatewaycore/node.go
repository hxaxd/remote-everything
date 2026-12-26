package gatewaycore

import "errors"

func DeliverNode(gatewayRoot string, state State, node Node, bootstrapDir string) (State, error) {
	return deliver(gatewayRoot, state, node, bootstrapDir, false)
}

func DeliverRotatedNode(gatewayRoot string, state State, node Node, bootstrapDir string) (State, error) {
	return deliver(gatewayRoot, state, node, bootstrapDir, true)
}

func deliver(gatewayRoot string, state State, node Node, bootstrapDir string, rotateToken bool) (State, error) {
	if !validToken.MatchString(node.ID) {
		return State{}, errors.New("invalid node id")
	}
	added, err := state.AddNode(node)
	if err != nil {
		return State{}, err
	}
	identity := Identity{InstallationID: state.InstallationID}
	if rotateToken {
		if identity.ControlToken, err = ReplaceNodeToken(gatewayRoot, node.ID); err != nil {
			return State{}, err
		}
		if err := identity.ReplaceBundle(bootstrapDir); err != nil {
			return State{}, err
		}
		return added, nil
	}
	if identity.ControlToken, err = EnsureNodeToken(gatewayRoot, node.ID); err != nil {
		return State{}, err
	}
	if err := identity.WriteBundle(bootstrapDir); err != nil {
		return State{}, err
	}
	return added, nil
}
