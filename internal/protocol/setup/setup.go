package setup

import (
	"errors"
	"net/url"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/hxaxd/remote-everything/internal/infra/atomicfile"
	"github.com/hxaxd/remote-everything/internal/protocol/wire"
	qrcode "github.com/skip2/go-qrcode"
)

var (
	hex64               = regexp.MustCompile(`^[a-f0-9]{64}$`)
	invitationPattern   = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)
	publicKeyPinPattern = regexp.MustCompile(`^[A-Za-z0-9+/]{43}=$`)
)

func Build(nodeID, nodeName, origin, invitation, certificateFingerprint, publicKeyPin string) (string, error) {
	if !hex64.MatchString(nodeID) {
		return "", errors.New("invalid node id")
	}
	nodeName = strings.TrimSpace(nodeName)
	if !wire.ValidNodeName(nodeName) {
		return "", errors.New("invalid node name")
	}
	normalizedOrigin, err := wire.NormalizeOrigin(origin)
	if err != nil {
		return "", err
	}
	if !invitationPattern.MatchString(invitation) {
		return "", errors.New("invalid setup invitation")
	}
	values := url.Values{
		"node":       {nodeID},
		"node_name":  {nodeName},
		"origin":     {normalizedOrigin},
		"invitation": {invitation},
	}
	if certificateFingerprint != "" || publicKeyPin != "" {
		if !hex64.MatchString(certificateFingerprint) || !publicKeyPinPattern.MatchString(publicKeyPin) {
			return "", errors.New("invalid setup certificate pins")
		}
		values.Set("fingerprint", certificateFingerprint)
		values.Set("public_key_pin", publicKeyPin)
	}
	return (&url.URL{Scheme: "remote-everything", Host: "setup", RawQuery: values.Encode()}).String(), nil
}

func WriteQR(path, payload string) error {
	if path == "" {
		return nil
	}
	if !filepath.IsAbs(path) {
		return errors.New("QR path must be absolute")
	}
	image, err := qrcode.Encode(payload, qrcode.Medium, 512)
	if err != nil {
		return err
	}
	return atomicfile.Write(filepath.Clean(path), image, 0o600)
}
