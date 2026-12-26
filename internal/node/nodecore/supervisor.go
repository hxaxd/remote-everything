package nodecore

import (
	"context"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"time"

	"github.com/hxaxd/remote-everything/internal/node/nodeadapter"
)

const (
	stableRunPeriod    = 30 * time.Second
	baseBackoff        = 2 * time.Second
	maxBackoff         = 5 * time.Minute
	startupOutputLimit = 64 * 1024
)

type appProcess struct {
	proc     ManagedProcess
	adapter  *nodeadapter.Adapter
	logPath  string
	logStart int64
	started  bool
}

type launchRetry struct {
	after time.Time
	delay time.Duration
}

func (retry launchRetry) next() launchRetry {
	delay := min(maxBackoff, max(baseBackoff, 2*retry.delay))
	return launchRetry{after: time.Now().Add(delay), delay: delay}
}

func (node *Node) launch(app AppDefinition) error {
	logPath := filepath.Join(node.logsRoot, app.ID+".log")
	logFile, err := node.openLogFile(logPath)
	if err != nil {
		return err
	}
	// Startup credentials belong to one run. Earlier runs share this log.
	info, err := logFile.Stat()
	if err != nil {
		_ = logFile.Close()
		return err
	}
	// A wrapped writer makes os/exec wait on a pipe held by descendants,
	// delaying the process-group teardown that would close it.
	process, err := node.platform.Launch(app, logFile)
	if err != nil {
		_ = logFile.Close()
		return err
	}
	adapter := nodeadapter.New(app.Adapter, node.log)
	entry := &appProcess{
		proc: process, adapter: adapter, started: adapter.Unavailable(),
		logPath: logPath, logStart: info.Size(),
	}
	node.processesMu.Lock()
	node.processes[app.ID] = entry
	node.processesMu.Unlock()
	node.log("app %s launched pid=%d", app.ID, process.PID())
	go func() {
		<-process.Done()
		_ = logFile.Close()
	}()
	return nil
}

func (node *Node) detach(id string) {
	node.processesMu.Lock()
	delete(node.processes, id)
	node.processesMu.Unlock()
}

func (node *Node) terminate(id string, entry *appProcess) {
	node.detach(id)
	entry.adapter.OnStop(id)
	entry.proc.Terminate()
}

func (entry *appProcess) startupOutput() ([]byte, error) {
	file, err := os.Open(entry.logPath)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	if _, err := file.Seek(entry.logStart, io.SeekStart); err != nil {
		return nil, err
	}
	return io.ReadAll(io.LimitReader(file, startupOutputLimit))
}

func (node *Node) ensureRunning(app AppDefinition, retry launchRetry, manual bool) launchRetry {
	entry := node.processes[app.ID]
	if entry != nil {
		select {
		case <-entry.proc.Done():
			node.detach(app.ID)
			if time.Since(entry.proc.Started()) >= stableRunPeriod {
				retry = launchRetry{}
			} else if !manual {
				retry = retry.next()
				node.log("app %s exited early; retry in %s", app.ID, retry.delay)
			}
			entry = nil
		default:
			if entry.adapter.Source() != app.Adapter {
				node.log("app %s adapter changed; restarting", app.ID)
				node.terminate(app.ID, entry)
				entry = nil
			}
		}
	}

	if entry == nil {
		if time.Now().Before(retry.after) || probeOpen(probeAddress(app)) {
			return retry
		}
		if err := node.launch(app); err != nil {
			retry = retry.next()
			node.log("app %s launch failed; retry in %s: %v", app.ID, retry.delay, err)
		}
		return retry
	}

	// The port may open before the app prints its startup credentials.
	if !entry.started && probeOpen(probeAddress(app)) {
		stdout, err := entry.startupOutput()
		if err != nil {
			node.log("app %s startup output unavailable: %v", app.ID, err)
		}
		_, portText, _ := net.SplitHostPort(probeAddress(app))
		port, _ := strconv.Atoi(portText)
		entry.started = entry.adapter.OnStart(stdout, port, app.ID)
	}
	return retry
}

type appChange struct {
	id      string
	enabled bool
}

func (node *Node) reconcile(retries map[string]launchRetry, change appChange) map[string]launchRetry {
	registry, err := node.loadRegistry()
	if err != nil {
		return retries
	}
	enabled := make(map[string]launchRetry)
	for _, app := range registry.Apps {
		manual := app.ID == change.id
		// A quick restart can recreate the enable marker before the previous stop reaches this loop.
		if manual && !change.enabled {
			continue
		}
		if node.isEnabled(app.ID) {
			enabled[app.ID] = node.ensureRunning(app, retries[app.ID], manual)
		}
	}
	for id, entry := range node.processes {
		if _, keep := enabled[id]; !keep {
			node.log("app %s disabled or removed; stopping pid=%d", id, entry.proc.PID())
			node.terminate(id, entry)
		}
	}
	return enabled
}

func (node *Node) supervise(ctx context.Context) {
	retries := make(map[string]launchRetry)
	var change appChange
	for {
		retries = node.reconcile(retries, change)
		wait := 2 * time.Second
		for _, retry := range retries {
			if remaining := time.Until(retry.after); remaining > 0 {
				wait = min(wait, remaining)
			}
		}
		select {
		case <-ctx.Done():
			return
		case change = <-node.appChanges:
			delete(retries, change.id)
		case <-time.After(wait):
			change = appChange{}
		}
	}
}
