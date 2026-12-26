package wire

import (
	"errors"
	"net/url"
	"strconv"
	"strings"
)

func ValidNodeName(value string) bool {
	if value == "" || strings.TrimSpace(value) != value || len([]rune(value)) > 80 {
		return false
	}
	return strings.IndexFunc(value, func(character rune) bool { return character < 32 || character == 127 }) < 0
}

func NormalizeOrigin(value string) (string, error) {
	parsed, err := url.Parse(strings.TrimSpace(value))
	if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" || (parsed.EscapedPath() != "" && parsed.EscapedPath() != "/") {
		return "", errors.New("origin must be an HTTPS origin")
	}
	if portText := parsed.Port(); portText != "" {
		port, portErr := strconv.Atoi(portText)
		if portErr != nil || port < 1 || port > 65535 {
			return "", errors.New("origin must use a valid port")
		}
	}
	return "https://" + parsed.Host, nil
}
