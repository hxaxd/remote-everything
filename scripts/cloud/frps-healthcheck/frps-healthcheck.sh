#!/usr/bin/env bash
# 由 install.sh 渲染。部分节点离线不重启共享服务，全部关机时也会触发恢复。
set -u

INSTALL_ID="{{INSTALLATION_ID}}"
FRPS_SERVICE="remote-everything-${INSTALL_ID}-frps"
FRPS_ADDRESS="{{FRPS_ADDRESS}}"
TUNNEL_ADDRESSES="{{TUNNEL_ADDRESSES}}"
PROBE_TIMEOUT=8
STATE_DIR="{{STATE_DIR}}"
STATE_FILE="${STATE_DIR}/state.json"
LOG_FILE="${STATE_DIR}/health.log"
LOCK_FILE="{{LOCK_FILE}}"
MAX_CONSECUTIVE_FAILURES=2

log() {
    printf '%s [healthcheck] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "$LOG_FILE"
}

# frps 端口使用 FRP 协议，只探测 TCP 连接。
probe_frps() {
    timeout "$PROBE_TIMEOUT" bash -c "exec 3<>/dev/tcp/${FRPS_ADDRESS%:*}/${FRPS_ADDRESS##*:}" 2>/dev/null
}

probe_tunnel() {
    curl -fsS -o /dev/null --max-time "$PROBE_TIMEOUT" "http://$1/__remote_everything/apps"
}

probe() {
    local address reachable=0 total=0
    if ! probe_frps; then
        PROBE_DETAIL="frps ${FRPS_ADDRESS} is not accepting connections"
        return 1
    fi
    for address in $TUNNEL_ADDRESSES; do
        total=$((total + 1))
        if probe_tunnel "$address"; then
            reachable=$((reachable + 1))
        else
            PROBE_DETAIL="${PROBE_DETAIL} ${address}"
        fi
    done
    if [ "$total" -eq 0 ]; then
        PROBE_DETAIL=""
        return 0
    fi
    if [ "$reachable" -eq 0 ]; then
        PROBE_DETAIL="frps ${FRPS_ADDRESS} answers but no tunnel through it does (${PROBE_DETAIL# })"
        return 1
    fi
    if [ "$reachable" -lt "$total" ]; then
        log "INFO: ${reachable}/${total} tunnels reachable; down:${PROBE_DETAIL} (partial tunnel outage)"
    fi
    PROBE_DETAIL=""
    return 0
}

write_state() {
    local tmp="${STATE_FILE}.tmp"
    printf '{"consecutive_failures":%s}\n' "$1" > "$tmp"
    mv -f "$tmp" "$STATE_FILE"
}

read_failures() {
    if [ -f "$STATE_FILE" ]; then
        grep -o '"consecutive_failures":[0-9]*' "$STATE_FILE" | cut -d: -f2 | tr -dc 0-9
    fi
}

mkdir -p "$STATE_DIR" "$(dirname "$LOCK_FILE")" || exit 1
exec 9>"$LOCK_FILE"
flock -w 240 9 || { log "WARN: could not acquire lock (another run in progress?), skipping"; exit 0; }

failures="$(read_failures)"
failures="${failures:-0}"
PROBE_DETAIL=""

if probe; then
    if [ "$failures" -ge 1 ]; then
        log "OK: frps and its tunnels are reachable (recovered), consecutive_failures was ${failures}, reset to 0"
    fi
    write_state 0
    exit 0
fi

failures=$((failures + 1))
write_state "$failures"
log "FAIL: $PROBE_DETAIL (attempt ${failures}/${MAX_CONSECUTIVE_FAILURES})"

if [ "$failures" -lt "$MAX_CONSECUTIVE_FAILURES" ]; then
    log "INFO: waiting 5s and retrying once before deciding"
    sleep 5
    if probe; then
        log "OK: reachable on retry, reset failures to 0"
        write_state 0
        exit 0
    fi
    failures=$((failures + 1))
    write_state "$failures"
    log "FAIL: retry also failed, $PROBE_DETAIL (attempt ${failures}/${MAX_CONSECUTIVE_FAILURES})"
fi

if [ "$failures" -lt "$MAX_CONSECUTIVE_FAILURES" ]; then
    log "SKIP: not enough consecutive failures yet, waiting for next tick"
    exit 0
fi

log "ACTING: restarting ${FRPS_SERVICE} because $PROBE_DETAIL"
systemctl restart "$FRPS_SERVICE"

sleep 5
if probe; then
    log "RECOVERED: ${FRPS_SERVICE} restarted, frps and its tunnels are reachable again"
else
    log "STILL-DOWN: restart done but $PROBE_DETAIL, will retry on next tick"
fi
write_state 0
exit 0
