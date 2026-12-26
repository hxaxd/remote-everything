#!/usr/bin/env bash
set -euo pipefail

SCRIPT_TEMPLATE="frps-healthcheck.sh"
SERVICE_TEMPLATE="remote-everything-frps-healthcheck.service"
TIMER_TEMPLATE="remote-everything-frps-healthcheck.timer"

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="/usr/local/bin"
UNIT_DIR="/etc/systemd/system"
DATA_DIR="/var/lib/remote-everything/frps-healthcheck"
LOCK_DIR="/run/lock"
ENABLE=1
INSTALLATION_ID=""
FRPS_LISTEN=""
TUNNEL_LISTENS=()

usage() {
    cat <<'USAGE'
为一台网关安装 frps 健康检查和 systemd 定时器。默认立即启用。

sudo ./install.sh --installation-id HEX64 --frps-listen 127.0.0.1:PORT \
    --tunnel-listen 127.0.0.1:PORT [--tunnel-listen 127.0.0.1:PORT ...] \
    [--target-dir DIR] [--unit-dir DIR] [--data-dir DIR] [--lock-dir DIR] [--no-enable]

从网关初始化结果读取 installation_id 和 frps_listen。按 gateway node list 的输出，
为每个节点的 address 传一次 --tunnel-listen。脚本与运行状态按 installation_id 隔离。
服务端口不可达或所有隧道连续探测失败时，定时器会尝试重启 frps。
只要仍有隧道可用，单台节点离线就不会触发重启。所有节点关机时也可能触发重启。
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --installation-id) INSTALLATION_ID="${2:-}"; shift 2 ;;
        --frps-listen) FRPS_LISTEN="${2:-}"; shift 2 ;;
        --tunnel-listen) TUNNEL_LISTENS+=("${2:-}"); shift 2 ;;
        --target-dir) TARGET_DIR="${2:-}"; shift 2 ;;
        --unit-dir) UNIT_DIR="${2:-}"; shift 2 ;;
        --data-dir) DATA_DIR="${2:-}"; shift 2 ;;
        --lock-dir) LOCK_DIR="${2:-}"; shift 2 ;;
        --no-enable) ENABLE=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数: $1（用 --help 查看用法）" >&2; exit 2 ;;
    esac
done

die() { echo "$*" >&2; exit 2; }

[[ "$INSTALLATION_ID" =~ ^[0-9a-f]{64}$ ]] \
    || die "必须用 --installation-id 传入 64 位十六进制 installation_id"
BASE_NAME="remote-everything-$INSTALLATION_ID-frps-healthcheck"
SCRIPT_NAME="$BASE_NAME.sh"
SERVICE_NAME="$BASE_NAME.service"
TIMER_NAME="$BASE_NAME.timer"
STATE_DIR="$DATA_DIR/$INSTALLATION_ID"
LOCK_FILE="$LOCK_DIR/$BASE_NAME.lock"

loopback_port() { # 取值来源只能是 loopback:PORT，并检查端口范围
    local value="$1" name="$2" port
    [[ "$value" =~ ^127\.0\.0\.1:[0-9]{2,5}$ ]] \
        || die "$name 必须是 127.0.0.1:PORT 形式（取自 gateway init / node list 的 loopback 地址）"
    port="${value##*:}"
    [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] || die "$name 探活端口越界: $port"
    printf '%s' "$value"
}

[ -n "$FRPS_LISTEN" ] || die "必须用 --frps-listen 传入 frps 自己的监听地址（gateway init 的 frps_listen）"
FRPS_LISTEN="$(loopback_port "$FRPS_LISTEN" "--frps-listen")"
[ "${#TUNNEL_LISTENS[@]}" -ge 1 ] || die "必须至少用一个 --tunnel-listen 传入一条节点隧道地址（gateway node list 的 address）"
TUNNEL_ADDRESSES=""
for index in "${!TUNNEL_LISTENS[@]}"; do
    address="$(loopback_port "${TUNNEL_LISTENS[$index]}" "--tunnel-listen")"
    TUNNEL_LISTENS[index]="$address"
    TUNNEL_ADDRESSES="${TUNNEL_ADDRESSES:+$TUNNEL_ADDRESSES }$address"
done
case "$TARGET_DIR" in /*) ;; *) die "脚本安装目录必须是绝对路径: $TARGET_DIR" ;; esac
case "$UNIT_DIR" in /*) ;; *) die "systemd 单元目录必须是绝对路径: $UNIT_DIR" ;; esac
case "$DATA_DIR" in /*) ;; *) die "数据目录必须是绝对路径: $DATA_DIR" ;; esac
case "$LOCK_DIR" in /*) ;; *) die "锁目录必须是绝对路径: $LOCK_DIR" ;; esac

SCRIPT_PATH="$TARGET_DIR/$SCRIPT_NAME"
# 路径会直接写入 systemd 单元，空格会拆分参数。
for path in "$SCRIPT_PATH" "$STATE_DIR" "$LOCK_FILE"; do
    case "$path" in
        *[[:space:]\"]*|*\'*|*\\*|*\|*|*\%*|*\$*|*\`*) die "安装路径含不支持的特殊字符: $path" ;;
    esac
done

render() {
    local placeholder="$1" value="$2" file="$3"
    local escaped="${value//\\/\\\\}"
    escaped="${escaped//&/\\&}"
    sed -i "s|$placeholder|$escaped|g" "$file"
}

mkdir -p "$TARGET_DIR" "$UNIT_DIR"
installed_script="$(mktemp)"
rendered_service="$(mktemp)"
installed_timer="$(mktemp)"
trap 'rm -f "$installed_script" "$rendered_service" "$installed_timer"' EXIT

# Windows 检出的模板可能含 CRLF，安装到 systemd 前统一为 LF。
copy_lf() { tr -d '\r' < "$1" > "$2"; }

copy_lf "$SRC_DIR/$SCRIPT_TEMPLATE" "$installed_script"
render "{{INSTALLATION_ID}}" "$INSTALLATION_ID" "$installed_script"
render "{{FRPS_ADDRESS}}" "$FRPS_LISTEN" "$installed_script"
render "{{TUNNEL_ADDRESSES}}" "$TUNNEL_ADDRESSES" "$installed_script"
render "{{STATE_DIR}}" "$STATE_DIR" "$installed_script"
render "{{LOCK_FILE}}" "$LOCK_FILE" "$installed_script"
copy_lf "$SRC_DIR/$SERVICE_TEMPLATE" "$rendered_service"
render "{{INSTALLATION_ID}}" "$INSTALLATION_ID" "$rendered_service"
render "{{HEALTHCHECK_SCRIPT}}" "$SCRIPT_PATH" "$rendered_service"
copy_lf "$SRC_DIR/$TIMER_TEMPLATE" "$installed_timer"
render "{{INSTALLATION_ID}}" "$INSTALLATION_ID" "$installed_timer"

if grep -qE '\{\{[A-Z_]+\}\}' "$installed_script" "$rendered_service" "$installed_timer"; then
    echo "渲染失败：仍存在未替换的占位符" >&2
    grep -nE '\{\{[A-Z_]+\}\}' "$installed_script" "$rendered_service" "$installed_timer" >&2 || true
    exit 1
fi
if grep -qU $'\r' "$installed_script" "$rendered_service" "$installed_timer"; then
    die "渲染失败：装出去的文件含 CR，systemd 与 bash 都读不了"
fi
grep -qxF "INSTALL_ID=\"$INSTALLATION_ID\"" "$installed_script" \
    || die "脚本渲染校验失败：INSTALL_ID 不匹配"
grep -qxF "FRPS_ADDRESS=\"$FRPS_LISTEN\"" "$installed_script" \
    || die "脚本渲染校验失败：FRPS_ADDRESS 不匹配"
grep -qxF "TUNNEL_ADDRESSES=\"$TUNNEL_ADDRESSES\"" "$installed_script" \
    || die "脚本渲染校验失败：TUNNEL_ADDRESSES 不匹配"
grep -qxF "ExecStart=$SCRIPT_PATH" "$rendered_service" \
    || die "单元渲染校验失败：期望 ExecStart=$SCRIPT_PATH"
grep -qxF "After=remote-everything-$INSTALLATION_ID-frps.service" "$rendered_service" \
    || die "单元渲染校验失败：After 与 installation_id 不匹配"
grep -qxF "Unit=$SERVICE_NAME" "$installed_timer" \
    || die "定时器渲染校验失败：Unit 与 installation_id 不匹配"
bash -n "$installed_script" || die "渲染后脚本语法检查失败"

install -m 0755 "$installed_script" "$SCRIPT_PATH"
install -m 0644 "$rendered_service" "$UNIT_DIR/$SERVICE_NAME"
install -m 0644 "$installed_timer" "$UNIT_DIR/$TIMER_NAME"

# systemd-analyze 同时报告其他单元的告警，只检查本次安装的服务。
if systemd-analyze verify "$UNIT_DIR/$SERVICE_NAME" 2>&1 | grep -qF "$SERVICE_NAME"; then
    die "systemd-analyze verify 报告单元错误，未启用定时器"
fi

echo "已安装脚本:   $SCRIPT_PATH  (installation_id=$INSTALLATION_ID, frps=$FRPS_LISTEN, tunnels=$TUNNEL_ADDRESSES)"
echo "已安装单元:   $UNIT_DIR/$SERVICE_NAME"
echo "已安装定时器: $UNIT_DIR/$TIMER_NAME"
echo "检查数据目录: $STATE_DIR"
echo "检查锁文件:   $LOCK_FILE"

if [ "$ENABLE" -eq 1 ] && [ "$UNIT_DIR" = "/etc/systemd/system" ]; then
    systemctl daemon-reload
    systemctl enable --now "$TIMER_NAME"
    echo "已启用定时器: $TIMER_NAME"
    systemctl is-active "$TIMER_NAME"
else
    echo "已跳过自动启用（--no-enable 或非默认单元目录），请手动 daemon-reload/enable"
fi
