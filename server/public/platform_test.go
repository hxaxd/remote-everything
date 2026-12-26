package main

import "testing"

func TestThePublicGatewayOnlyRunsOnLinux(t *testing.T) {
	if err := requireLinux("linux"); err != nil {
		t.Fatalf("Linux was refused: %v", err)
	}
	for _, goos := range []string{"windows", "darwin", "freebsd"} {
		if err := requireLinux(goos); err == nil {
			t.Fatalf("%s was accepted", goos)
		}
	}
}
