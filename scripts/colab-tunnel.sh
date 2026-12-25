#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-tunnel.sh [选项]

建立本地 8188 端口转发，支持：
  - relay  模式（推荐）：Colab -> 私有中转 VPS (如香港 Azure) -> 本地，彻底绕开 Colab WebSocket 限速；
  - direct 模式（兜底）：裸 SSH 直连 Colab（不走 ControlMaster 复用，避免并发死锁）。

选项:
  --mode <auto|relay|direct>  指定通道模式 (默认: auto，若 .env 配了 RELAY_* 则自动用 relay)
  --local-port <PORT>         本地监听端口 (默认: 8188)
  --remote-port <PORT>        Colab 端 ComfyUI 端口 (默认: 8188)
  --drive                     启用 Google Drive 输出目录直写 (默认按 .env USE_GOOGLE_DRIVE)
  --no-drive                  不使用 Google Drive 输出目录
  --restart                   强制重启远端 ComfyUI
  --no-start                  跳过检查/启动远端 ComfyUI，仅建立端口转发通道
  --bind-all                  监听 0.0.0.0 而非仅 127.0.0.1
  -h, --help                  显示帮助
EOF
}

MODE="auto"
NO_START="false"
BIND_ADDR="127.0.0.1"
ENABLE_DRIVE="${USE_GOOGLE_DRIVE}"
RESTART_COMFY="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="$2"; shift 2 ;;
    --local-port)
      LOCAL_PORT="$2"; shift 2 ;;
    --remote-port)
      REMOTE_PORT="$2"; shift 2 ;;
    --drive)
      ENABLE_DRIVE="true"; shift ;;
    --no-drive)
      ENABLE_DRIVE="false"; shift ;;
    --restart)
      RESTART_COMFY="true"; shift ;;
    --no-start)
      NO_START="true"; shift ;;
    --bind-all)
      BIND_ADDR="0.0.0.0"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

if [[ "${MODE}" == "auto" ]]; then
  if relay_is_configured; then
    MODE="relay"
  else
    MODE="direct"
  fi
fi

if [[ "${MODE}" != "relay" && "${MODE}" != "direct" ]]; then
  log_err "无效的 --mode: ${MODE} (支持 auto | relay | direct)"
  exit 1
fi

ensure_session_active

if [[ "${NO_START}" == "false" ]]; then
  OUTPUT_DIR_ARG=""
  WF_DIR_ARG=""
  LORAS_DIR_ARG=""
  if [[ "${ENABLE_DRIVE}" == "true" ]]; then
    mount_google_drive
    OUTPUT_DIR_ARG="$(resolve_drive_output_dir)"
    WF_DIR_ARG="${DRIVE_BASE_DIR}/workflows"
    LORAS_DIR_ARG="${DRIVE_BASE_DIR}/loras"
  fi
  sync_remote_scripts
  log_info "检查并启动云端 ComfyUI (端口 ${REMOTE_PORT}) ..."
  colab_ssh \
    "REMOTE_COMFY_DIR='${REMOTE_COMFY_DIR}' REMOTE_PORT='${REMOTE_PORT}' OUTPUT_DIR='${OUTPUT_DIR_ARG}' DRIVE_WORKFLOWS_DIR='${WF_DIR_ARG}' DRIVE_LORAS_DIR='${LORAS_DIR_ARG}' RESTART_COMFYUI='${RESTART_COMFY}' bash '${REMOTE_SCRIPTS_DIR}/remote/start_comfyui.sh'"
fi

if [[ "${MODE}" == "relay" ]]; then
  start_remote_relay
  log_ok "正在建立高速私有中转隧道 (${RELAY_SSH_HOST} -> Colab:${REMOTE_PORT})..."
  if [[ -n "${COMFY_PUBLIC_URL}" ]]; then
    log_info "服务端代理模式：通道就绪后请直接点击右上角「打开 ComfyUI ↗」访问。"
  else
    echo ""
    printf '  浏览器访问地址: \033[1;32mhttp://127.0.0.1:%s\033[0m  (模式: SSH 私有高速中转)\n' "${LOCAL_PORT}"
    echo "  提示: 网页流量全程走私有中转 VPS，彻底绕开 Google WebSocket 限速，且不暴露公网端口。"
    echo "  提示: 按 Ctrl+C 仅断开本地转发；彻底关机止损请运行 ./comfy stop"
    echo ""
  fi

  exec ssh -N \
    -L "${BIND_ADDR}:${LOCAL_PORT}:127.0.0.1:${RELAY_BIND_PORT}" \
    -o ServerAliveInterval=20 \
    -o ServerAliveCountMax=3 \
    -o ExitOnForwardFailure=yes \
    "${RELAY_SSH_HOST}"
else
  # Close ControlMaster before opening bare direct tunnel so browser concurrency does not deadlock on mux
  close_ssh_master
  log_ok "正在建立 Colab 直连转发通道 (Colab:${REMOTE_PORT})..."
  if [[ -n "${COMFY_PUBLIC_URL}" ]]; then
    log_info "服务端代理模式：通道就绪后请直接点击右上角「打开 ComfyUI ↗」访问。"
  else
    echo ""
    printf '  浏览器访问地址: \033[1;32mhttp://127.0.0.1:%s\033[0m  (模式: Colab 直连)\n' "${LOCAL_PORT}"
    echo "  提示: 按 Ctrl+C 仅断开本地隧道；彻底关机止损请运行 ./comfy stop"
    echo ""
  fi

  exec ssh -N \
    -L "${BIND_ADDR}:${LOCAL_PORT}:127.0.0.1:${REMOTE_PORT}" \
    -o ServerAliveInterval=30 \
    -o ServerAliveCountMax=3 \
    -o ExitOnForwardFailure=yes \
    "${COLAB_SSH_HOST}"
fi
