package logline

import (
	"encoding/json"
	"io"
	"os"
	"sync"
	"time"
)

var (
	mutex    sync.Mutex
	logOut   io.Writer = os.Stdout
	auditOut io.Writer = os.Stderr
)

// Log values are written verbatim. Keep credentials out of them.
func line(writer io.Writer, component, level, message string, keyValues ...string) {
	entry := map[string]string{
		"ts":        time.Now().UTC().Format("2006-01-02T15:04:05.000Z"),
		"level":     level,
		"component": component,
		"msg":       message,
	}
	for index := 0; index+1 < len(keyValues); index += 2 {
		entry[keyValues[index]] = keyValues[index+1]
	}
	data, err := json.Marshal(entry)
	if err != nil {
		return
	}
	mutex.Lock()
	defer mutex.Unlock()
	_, _ = writer.Write(append(data, '\n'))
}

func Log(component, level, message string, keyValues ...string) {
	line(logOut, component, level, message, keyValues...)
}

func Audit(message string, keyValues ...string) {
	line(auditOut, "device", "info", message, keyValues...)
}
