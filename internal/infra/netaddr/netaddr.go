package netaddr

import (
	"errors"
	"net"
	"strconv"
)

const (
	minPort = 1024
	maxPort = 65535
)

func Valid(address, host string) bool {
	addressHost, portText, err := net.SplitHostPort(address)
	if err != nil || addressHost != host {
		return false
	}
	port, err := strconv.Atoi(portText)
	return err == nil && port >= minPort && port <= maxPort
}

func ValidLoopback(address string) bool {
	return Valid(address, "127.0.0.1")
}

func ValidLoopbackHost(host string) bool {
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func ValidUnicastHost(host string) bool {
	ip := net.ParseIP(host)
	return ip != nil && ip.To4() != nil && !ip.IsUnspecified() && !ip.IsMulticast()
}

func ValidUnicast(address string) bool {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return false
	}
	return ValidUnicastHost(host) && Valid(address, host)
}

func ValidListenHost(host string) bool {
	if host == "0.0.0.0" {
		return true
	}
	return ValidUnicastHost(host)
}

func ValidListen(address string) bool {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return false
	}
	if !ValidListenHost(host) {
		return false
	}
	return Valid(address, host)
}

// Reserve tries the preferred ports in order before asking the OS for a free one.
func Reserve(host string, preferred ...int) (string, error) {
	for _, port := range preferred {
		if address, err := probe(host, port); err == nil {
			return address, nil
		}
	}
	address, err := probe(host, 0)
	if err != nil {
		return "", errors.New("no port available on " + host)
	}
	return address, nil
}

func probe(host string, port int) (string, error) {
	listener, err := net.Listen("tcp4", net.JoinHostPort(host, strconv.Itoa(port)))
	if err != nil {
		return "", err
	}
	address := listener.Addr().String()
	if err := listener.Close(); err != nil {
		return "", err
	}
	if !Valid(address, host) {
		return "", errors.New("unusable address " + address)
	}
	return address, nil
}
