package nodecore

import (
	"context"
	"net/http"
	"time"
)

func (node *Node) Serve() error {
	cleanup, err := node.platform.PrepareLifetime()
	if err != nil {
		return err
	}
	defer cleanup()
	state, err := node.currentState()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go node.supervise(ctx)
	server := &http.Server{
		Addr:              state.ListenAddress,
		Handler:           http.HandlerFunc(node.gatewayHandler),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       90 * time.Second,
	}
	return server.ListenAndServe()
}
