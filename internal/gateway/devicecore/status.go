package devicecore

import (
	"errors"
	"net/http"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/hxaxd/remote-everything/internal/backplane/proxysecurity"
	"github.com/hxaxd/remote-everything/internal/gateway/gatewaycore"
)

func requestFingerprint(request *http.Request) string {
	return strings.ToLower(strings.TrimSpace(request.Header.Get(clientFingerprintHeader)))
}

func (service *Trust) authorizedDevice(request *http.Request) (deviceRecord, bool) {
	fingerprint := requestFingerprint(request)
	if !validHex64.MatchString(fingerprint) {
		return deviceRecord{}, false
	}
	record, err := service.loadDeviceRecord(fingerprint)
	return record, err == nil && record.Status == "approved"
}

func (service *Trust) nodeByID(nodeID string) (gatewaycore.Node, bool) {
	return gatewaycore.FindNode(service.node.Nodes(), nodeID)
}

// Unknown and unauthorized node IDs must be indistinguishable to the caller.
func (service *Trust) nodeForRequest(request *http.Request, record deviceRecord) (gatewaycore.Node, string, error) {
	nodeID := strings.TrimSpace(request.Header.Get(proxysecurity.NodeHeader))
	if !validHex64.MatchString(nodeID) {
		return gatewaycore.Node{}, "node_required", errors.New("request names no node")
	}
	node, ok := service.nodeByID(nodeID)
	if !ok || !slices.Contains(record.Nodes, node.ID) {
		return gatewaycore.Node{}, "unauthorized", errors.New("node not granted")
	}
	return node, "", nil
}

func (service *Trust) activateDevice(request *http.Request) (any, string, error) {
	fingerprint := requestFingerprint(request)
	if !validHex64.MatchString(fingerprint) {
		return nil, "unauthorized", errors.New("missing device fingerprint")
	}
	record, err := service.loadDeviceRecord(fingerprint)
	if err != nil || record.Status == "revoked" {
		return nil, "unauthorized", errors.New("device unavailable")
	}
	node, code, err := service.nodeForRequest(request, record)
	if err != nil {
		return nil, code, err
	}
	if record.Status == "pending" {
		expires, parseErr := parseTimestamp(record.PendingExpiresAt)
		if parseErr != nil || !time.Now().UTC().Before(expires) {
			return nil, "invitation_expired", errors.New("pending device expired")
		}
		if service.approveOnRedemption {
			if record.ApprovedAt == "" {
				now := isoUTC(time.Now())
				record.ApprovalRequestedAt = now
				record.ApprovedAt = now
				if err := service.writeDeviceRecord(record); err != nil {
					return nil, "activation_failed", err
				}
				service.audit("device approved by invitation", "fingerprint", fingerprint, "device_name", record.DeviceName)
			}
		} else {
			if record.ApprovalRequestedAt == "" {
				record.ApprovalRequestedAt = isoUTC(time.Now())
				if err := service.writeDeviceRecord(record); err != nil {
					return nil, "activation_failed", err
				}
				service.audit("device approval requested", "fingerprint", fingerprint, "device_name", record.DeviceName)
			}
			if record.ApprovedAt == "" {
				return nil, "approval_pending", errors.New("device approval pending")
			}
		}
	}
	apps, connected := service.node.ConnectedList(node.ID)
	if !connected {
		return nil, "computer_offline", errors.New("node validation failed")
	}
	if record.Status == "pending" {
		transaction, transactionPath, err := service.invitationTransaction(fingerprint)
		if err != nil {
			return nil, "activation_failed", errors.New("pending invitation transaction unavailable")
		}
		if transaction.ReplacesFingerprint != "" {
			replaced, err := service.loadDeviceRecord(transaction.ReplacesFingerprint)
			if err != nil || (replaced.Status != "approved" && (replaced.Status != "revoked" || replaced.ReplacedByFingerprint != fingerprint)) {
				return nil, "activation_failed", errors.New("renewed device unavailable")
			}
			if replaced.Status == "approved" {
				replaced.Status = "revoked"
				replaced.RevokedAt = isoUTC(time.Now())
				replaced.ReplacedByFingerprint = fingerprint
				if err := service.writeDeviceRecord(replaced); err != nil {
					return nil, "activation_failed", err
				}
				service.revokeDevice(replaced.CertificateFingerprint)
			}
		}
		record.Status = "approved"
		record.ActivatedAt = isoUTC(time.Now())
		record.PendingExpiresAt = ""
		if err := service.writeDeviceRecord(record); err != nil {
			return nil, "activation_failed", err
		}
		if err := os.Remove(transactionPath); err != nil {
			service.log("gateway", "warn", "remove completed invitation failed", "code", err.Error())
		}
		service.audit("device activated", "fingerprint", fingerprint, "device_name", record.DeviceName)
	}
	return apps, "", nil
}

func rawRequestPath(request *http.Request) string {
	path := request.URL.EscapedPath()
	if path == "" {
		return "/"
	}
	return path
}

type nodeEntry struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Link string `json:"link,omitempty"`
}

type nodeListResponse struct {
	OK    bool        `json:"ok"`
	Nodes []nodeEntry `json:"nodes"`
}

func (service *Trust) nodeList(record deviceRecord) nodeListResponse {
	nodes := []nodeEntry{}
	for _, node := range service.node.Nodes() {
		if slices.Contains(record.Nodes, node.ID) {
			nodes = append(nodes, nodeEntry{ID: node.ID, Name: node.Name, Link: node.Link})
		}
	}
	return nodeListResponse{OK: true, Nodes: nodes}
}

func (service *Trust) statusHTTPHandler(writer http.ResponseWriter, request *http.Request) {
	path := rawRequestPath(request)
	if path == "/healthz" && request.Method == http.MethodGet {
		gatewaycore.WriteJSON(writer, http.StatusOK, map[string]bool{"ok": true})
		return
	}
	if path == TLSAskPath {
		service.answerTLSPermission(writer, request)
		return
	}
	if path == "/__remote_everything_activate" && request.Method == http.MethodPost {
		if !service.statusLimiter.allow(ClientAddress(request)) {
			gatewaycore.WriteJSON(writer, http.StatusTooManyRequests, gatewaycore.Error("rate_limited"))
			return
		}
		apps, code, err := service.activateDevice(request)
		if err != nil {
			status := http.StatusUnauthorized
			if code == "approval_pending" {
				status = http.StatusAccepted
			}
			if code == "computer_offline" || code == "activation_failed" {
				status = http.StatusServiceUnavailable
			}
			gatewaycore.WriteJSON(writer, status, gatewaycore.Error(code))
			return
		}
		gatewaycore.WriteJSON(writer, http.StatusOK, apps)
		return
	}
	record, ok := service.authorizedDevice(request)
	if !ok {
		gatewaycore.WriteJSON(writer, http.StatusUnauthorized, gatewaycore.Error("unauthorized"))
		return
	}
	if path == "/__remote_everything/nodes" && request.Method == http.MethodGet {
		gatewaycore.WriteJSON(writer, http.StatusOK, service.nodeList(record))
		return
	}
	node, code, err := service.nodeForRequest(request, record)
	if err != nil {
		gatewaycore.WriteJSON(writer, http.StatusUnauthorized, gatewaycore.Error(code))
		return
	}
	service.node.ServeNode(node.ID, writer, request)
}

type WebDeviceState struct {
	Fingerprint string   `json:"fingerprint"`
	DeviceName  string   `json:"device_name"`
	Status      string   `json:"status"`
	Nodes       []string `json:"nodes"`
}

func (service *Trust) ActivateWebDevice(fingerprint string) (WebDeviceState, string, error) {
	fingerprint = strings.ToLower(strings.TrimSpace(fingerprint))
	if !validHex64.MatchString(fingerprint) {
		return WebDeviceState{}, "unauthorized", errors.New("missing device fingerprint")
	}
	record, err := service.loadDeviceRecord(fingerprint)
	if err != nil || record.Status == "revoked" {
		return WebDeviceState{}, "unauthorized", errors.New("device unavailable")
	}
	if record.Status == "pending" {
		expires, parseErr := parseTimestamp(record.PendingExpiresAt)
		if parseErr != nil || !time.Now().UTC().Before(expires) {
			return WebDeviceState{}, "invitation_expired", errors.New("pending device expired")
		}
		if service.approveOnRedemption {
			if record.ApprovedAt == "" {
				now := isoUTC(time.Now())
				record.ApprovalRequestedAt = now
				record.ApprovedAt = now
				record.Status = "approved"
				record.ActivatedAt = now
				record.PendingExpiresAt = ""
				if err := service.writeDeviceRecord(record); err != nil {
					return WebDeviceState{}, "activation_failed", err
				}
				service.audit("web device approved by invitation", "fingerprint", fingerprint, "device_name", record.DeviceName)
			}
		} else {
			if record.ApprovalRequestedAt == "" {
				record.ApprovalRequestedAt = isoUTC(time.Now())
				if err := service.writeDeviceRecord(record); err != nil {
					return WebDeviceState{}, "activation_failed", err
				}
				service.audit("web device approval requested", "fingerprint", fingerprint, "device_name", record.DeviceName)
			}
			if record.ApprovedAt == "" {
				return WebDeviceState{
					Fingerprint: fingerprint,
					DeviceName:  record.DeviceName,
					Status:      "pending",
					Nodes:       record.Nodes,
				}, "approval_pending", errors.New("device approval pending")
			}
			record.Status = "approved"
			record.ActivatedAt = isoUTC(time.Now())
			record.PendingExpiresAt = ""
			if err := service.writeDeviceRecord(record); err != nil {
				return WebDeviceState{}, "activation_failed", err
			}
			service.audit("web device activated", "fingerprint", fingerprint, "device_name", record.DeviceName)
		}
	}
	return WebDeviceState{
		Fingerprint: fingerprint,
		DeviceName:  record.DeviceName,
		Status:      record.Status,
		Nodes:       record.Nodes,
	}, "", nil
}
