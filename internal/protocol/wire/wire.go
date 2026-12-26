package wire

import "regexp"

type ApplicationState struct {
	ID                string `json:"id"`
	Name              string `json:"name"`
	Description       string `json:"description"`
	Icon              string `json:"icon"`
	Accent            string `json:"accent"`
	LaunchFragment    string `json:"launch_fragment"`
	ComputerConnected bool   `json:"computer_connected"`
	Enabled           bool   `json:"enabled"`
	Running           bool   `json:"running"`
	Code              string `json:"code"`
}

type Catalog struct {
	OK                bool               `json:"ok"`
	ComputerConnected bool               `json:"computer_connected"`
	Code              string             `json:"code"`
	Apps              []ApplicationState `json:"apps"`
}

type Action struct {
	OK                bool              `json:"ok"`
	Action            string            `json:"action,omitempty"`
	ComputerConnected bool              `json:"computer_connected"`
	Enabled           bool              `json:"enabled"`
	Running           bool              `json:"running"`
	Code              string            `json:"code"`
	App               *ApplicationState `json:"app,omitempty"`
	ErrorCode         string            `json:"error_code,omitempty"`
}

const AppIDPattern = `[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?`

var validAppID = regexp.MustCompile(`^` + AppIDPattern + `$`)

func ValidAppID(value string) bool {
	return validAppID.MatchString(value)
}
