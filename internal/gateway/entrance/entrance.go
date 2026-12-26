package entrance

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"net"

	"github.com/hxaxd/remote-everything/internal/infra/logline"

	"github.com/hxaxd/remote-everything/internal/gateway/devicecore"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
)

type Gateway interface {
	State() gatewaycore.State
	Trust() *devicecore.Trust
	Surfaces() ([]Surface, error)
}

type Surface struct {
	Address string
	// Applications may pre-bind a listener so an occupied port affects only that application.
	Listener net.Listener
	Bind     func(listener net.Listener) error
}

// Serve binds all surfaces and returns when any listener stops.
func Serve(gateway Gateway, log func(component, level, message string, keyValues ...string)) error {
	surfaces, err := gateway.Surfaces()
	if err != nil {
		return err
	}
	if len(surfaces) == 0 {
		return errors.New("a gateway serves nothing")
	}
	stopped := make(chan error, len(surfaces))
	for _, surface := range surfaces {
		listener := surface.Listener
		if listener == nil {
			listener, err = net.Listen("tcp", surface.Address)
			if err != nil {
				return err
			}
		}
		go func(surface Surface, listener net.Listener) {
			log("gateway", "info", "listening", "path", surface.Address)
			stopped <- surface.Bind(listener)
		}(surface, listener)
	}
	return <-stopped
}

type Open func(root string) (Gateway, error)

func Run(args []string, open Open, stdout, stderr io.Writer) (bool, int) {
	if len(args) == 0 || (args[0] != "serve" && args[0] != "device") {
		return false, 0
	}
	flags := flag.NewFlagSet(args[0], flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("state", "", "")
	if flags.Parse(args[1:]) != nil {
		return false, 0
	}
	switch {
	case args[0] == "serve" && flags.NArg() == 0:
		gateway, err := open(*root)
		if err != nil {
			fmt.Fprintln(stderr, err)
			return true, 1
		}
		if err := Serve(gateway, logline.Log); err != nil {
			logline.Log("gateway", "error", "server stopped", "code", err.Error())
			return true, 1
		}
		return true, 0
	case args[0] == "device":
		gateway, err := open(*root)
		if err != nil {
			fmt.Fprintln(stderr, err)
			return true, 1
		}
		if err := gateway.Trust().RunCLI(flags.Args(), stdout); err != nil {
			fmt.Fprintln(stderr, err)
			return true, 1
		}
		return true, 0
	}
	return false, 0
}
