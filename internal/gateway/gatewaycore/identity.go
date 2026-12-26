package gatewaycore

import (
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hxaxd/remote-everything/internal/backplane/deploymentbootstrap"
	"github.com/hxaxd/remote-everything/internal/infra/atomicfile"
	"github.com/hxaxd/remote-everything/internal/infra/secret"
)

const nodeTokenDirectoryName = "nodes"

func NewServer(address string, handler http.Handler) *http.Server {
	return &http.Server{
		Addr: address, Handler: handler,
		ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 90 * time.Second,
	}
}

type Identity struct {
	InstallationID string
	ControlToken   string
}

func NodeTokenPath(gatewayRoot, nodeID string) string {
	return filepath.Join(filepath.Clean(gatewayRoot), nodeTokenDirectoryName, nodeID)
}

func ReadNodeToken(gatewayRoot, nodeID string) (string, error) {
	if !validToken.MatchString(nodeID) {
		return "", errors.New("invalid node id")
	}
	contents, err := os.ReadFile(NodeTokenPath(gatewayRoot, nodeID))
	if err != nil {
		return "", err
	}
	token := strings.TrimSpace(string(contents))
	if !validToken.MatchString(token) {
		return "", errors.New("invalid control token")
	}
	return token, nil
}

func EnsureNodeToken(gatewayRoot, nodeID string) (string, error) {
	token, err := ReadNodeToken(gatewayRoot, nodeID)
	if err == nil {
		return token, nil
	}
	if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	return ReplaceNodeToken(gatewayRoot, nodeID)
}

func ReplaceNodeToken(gatewayRoot, nodeID string) (string, error) {
	if !validToken.MatchString(nodeID) {
		return "", errors.New("invalid node id")
	}
	token, err := secret.Hex(32)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(NodeTokenPath(gatewayRoot, nodeID)), 0o700); err != nil {
		return "", err
	}
	if err := atomicfile.Write(NodeTokenPath(gatewayRoot, nodeID), []byte(token+"\n"), 0o600); err != nil {
		return "", err
	}
	return token, nil
}

func RemoveNodeToken(gatewayRoot, nodeID string) error {
	if !validToken.MatchString(nodeID) {
		return errors.New("invalid node id")
	}
	if err := os.Remove(NodeTokenPath(gatewayRoot, nodeID)); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

func (identity Identity) WriteBundle(directory string) error {
	return deploymentbootstrap.WriteNodeBundle(directory, identity.InstallationID, identity.ControlToken)
}

func (identity Identity) ReplaceBundle(directory string) error {
	return deploymentbootstrap.ReplaceNodeBundle(directory, identity.InstallationID, identity.ControlToken)
}
