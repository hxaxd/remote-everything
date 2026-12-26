package entrancetest

import (
	"encoding/json"
	"net/http"
	"sync/atomic"

	"github.com/hxaxd/remote-everything/internal/protocol/wire"
)

type EditorNode struct {
	stopped atomic.Bool
}

func (node *EditorNode) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/__local_remote_control" {
		_, _ = w.Write([]byte("Editor"))
		return
	}
	var command struct{ Action, ID string }
	if r.Method != http.MethodPost || json.NewDecoder(r.Body).Decode(&command) != nil ||
		(command.Action != "list" && command.ID != AppID) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	switch command.Action {
	case "stop":
		node.stopped.Store(true)
	case "start":
		node.stopped.Store(false)
	case "status", "list":
	default:
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	running := !node.stopped.Load()
	app := wire.ApplicationState{
		ID: AppID, Name: "Editor", Icon: "E", Accent: "#2563eb",
		ComputerConnected: true, Enabled: running, Running: running, Code: "ready",
	}
	if !running {
		app.Code = "stopped"
	}
	w.Header().Set("Content-Type", "application/json")
	if command.Action == "list" {
		_ = json.NewEncoder(w).Encode(wire.Catalog{
			OK: true, ComputerConnected: true, Code: "ready", Apps: []wire.ApplicationState{app},
		})
		return
	}
	_ = json.NewEncoder(w).Encode(wire.Action{
		OK: true, Action: command.Action, ComputerConnected: true,
		Enabled: running, Running: running, Code: app.Code, App: &app,
	})
}
