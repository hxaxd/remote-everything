package nodecore

import (
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

type unavailableApps struct {
	testPlatform
	attempts chan string
}

func (apps unavailableApps) Launch(app AppDefinition, _ io.Writer) (ManagedProcess, error) {
	apps.attempts <- app.ID
	return nil, errors.New("not installed")
}

type startingApps struct {
	testPlatform
	launches chan *startingProcess
	release  chan struct{}
}

type startingProcess struct {
	started time.Time
	done    chan struct{}
}

func (p *startingProcess) Done() <-chan struct{} { return p.done }
func (p *startingProcess) Started() time.Time    { return p.started }
func (p *startingProcess) PID() int              { return 1 }
func (p *startingProcess) Terminate()            { close(p.done) }

func (apps startingApps) Launch(AppDefinition, io.Writer) (ManagedProcess, error) {
	process := &startingProcess{started: time.Now(), done: make(chan struct{})}
	apps.launches <- process
	<-apps.release
	return process, nil
}

func applicationControl(t *testing.T, platform Platform, apps ...AppDefinition) func(string, string) map[string]any {
	t.Helper()
	root := t.TempDir()
	token := strings.Repeat("a", 64)
	if _, err := Initialize(root, "127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	if _, err := AddBinding(root, writeTestBundle(t, strings.Repeat("b", 64), token)); err != nil {
		t.Fatal(err)
	}
	node, err := Open(root, platform)
	if err != nil {
		t.Fatal(err)
	}
	for _, app := range apps {
		registerTestApplication(t, root, app)
	}
	go node.supervise(t.Context())
	synctest.Wait()
	return func(action, id string) map[string]any {
		t.Helper()
		body := strings.NewReader(`{"action":"` + action + `","id":"` + id + `"}`)
		request := httptest.NewRequest(http.MethodPost, "/__local_remote_control", body)
		request.Header.Set("Authorization", "Bearer "+token)
		response := httptest.NewRecorder()
		node.gatewayHandler(response, request)
		var result map[string]any
		if response.Code != http.StatusOK || json.Unmarshal(response.Body.Bytes(), &result) != nil || result["action"] != action {
			t.Errorf("%s %s: HTTP %d, %s", action, id, response.Code, response.Body)
		}
		return result
	}
}

func TestManualStartOnlyResetsTheSelectedApplicationsBackoff(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		apps := unavailableApps{attempts: make(chan string, 4)}
		control := applicationControl(t, apps, testApplication(t, "editor"), testApplication(t, "reader"))
		expectLaunches := func(want ...string) {
			t.Helper()
			synctest.Wait()
			var got []string
			for len(apps.attempts) > 0 {
				got = append(got, <-apps.attempts)
			}
			slices.Sort(got)
			if !slices.Equal(got, want) {
				t.Fatalf("launched %v, want %v at %v", got, want, time.Now())
			}
		}
		time.Sleep(100 * time.Millisecond)
		control("start", "reader")
		synctest.Wait()
		control("start", "editor")
		expectLaunches("editor", "reader")
		for _, seconds := range []time.Duration{2, 4, 8, 16, 32, 64, 128, 256, 300, 300} {
			time.Sleep((seconds - 1) * time.Second)
			expectLaunches()
			time.Sleep(time.Second)
			expectLaunches("editor", "reader")
		}
		control("start", "editor")
		expectLaunches("editor")
		time.Sleep(2 * time.Second)
		expectLaunches("editor")
		control("stop", "editor")
		time.Sleep(time.Minute)
		expectLaunches()
		control("start", "editor")
		expectLaunches("editor")
	})
}

func TestControlReportsBothDesiredStateAndReachability(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		listener, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		app := testApplication(t, "editor")
		app.ProxyURL = "http://" + listener.Addr().String()
		control := applicationControl(t, testPlatform{}, app)
		expect := func(action, code string, enabled, running bool) {
			t.Helper()
			got := control(action, app.ID)
			if got["ok"] != true || got["code"] != code || got["enabled"] != enabled || got["running"] != running {
				t.Fatalf("%s: wanted %s, enabled=%t running=%t; got %+v", action, code, enabled, running, got)
			}
		}
		expect("status", "stopping", false, true)
		expect("start", "ready", true, true)
		synctest.Wait()
		listener.Close()
		expect("status", "starting", true, false)
		expect("stop", "stopped", false, false)
	})
}

func TestStopCommandFailureIsObservableWithoutLosingState(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		app := testApplication(t, "editor")
		app.StopCommand = app.Command
		platform := unavailableApps{testPlatform: testPlatform{commandErr: errors.New("stop failed")}, attempts: make(chan string, 1)}
		control := applicationControl(t, platform, app)
		control("start", app.ID)
		result := control("stop", app.ID)
		if result["ok"] != false || result["error_code"] != "stop_command_failed" || result["enabled"] != false || result["code"] != "stopped" {
			t.Fatalf("stop failure was hidden or state was lost: %+v", result)
		}
	})
}

func TestStopThenStartWhileTheFirstProcessIsStillLaunching(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		apps := startingApps{launches: make(chan *startingProcess, 2), release: make(chan struct{})}
		control := applicationControl(t, apps, testApplication(t, "editor"))
		control("start", "editor")
		first := <-apps.launches
		control("stop", "editor")
		go control("start", "editor")
		synctest.Wait()
		close(apps.release)
		synctest.Wait()
		control("stop", "editor")
		synctest.Wait()
		select {
		case <-first.Done():
		default:
			t.Fatal("the first process survived the stop")
		}
		select {
		case second := <-apps.launches:
			select {
			case <-second.Done():
			default:
				t.Fatal("the replacement process survived the final stop")
			}
		default:
			t.Fatal("the restart kept the original process")
		}
	})
}

func TestAProcessThatExitsEarlyWaitsUnlessTheUserRetries(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		apps := startingApps{launches: make(chan *startingProcess, 2), release: make(chan struct{})}
		close(apps.release)
		control := applicationControl(t, apps, testApplication(t, "editor"))
		control("start", "editor")
		first := <-apps.launches
		first.Terminate()
		time.Sleep(3 * time.Second)
		synctest.Wait()
		if len(apps.launches) != 0 {
			t.Fatal("a crashed application was relaunched without a delay")
		}
		control("start", "editor")
		synctest.Wait()
		select {
		case <-apps.launches:
		default:
			t.Fatal("the user retry waited for the crash backoff")
		}
		control("stop", "editor")
		synctest.Wait()
	})
}
