#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-tunnel.sh [选项]

确保云端 ComfyUI 已启动，并建立本地 SSH 端口转发，便于在 Windows 浏览器直接访问。

选项:
  --local-port <PORT>   本地监听端口 (默认: 8188)
  --remote-port <PORT>  Colab 端 ComfyUI 端口 (默认: 8188)
  --no-start            仅建立端口转发，不检查/启动远端 ComfyUI
  --bind-all            监听 0.0.0.0 而非仅 127.0.0.1 (若 WSL2 未自动转发 localhost 可尝试)
  -h, --help            显示帮助
EOF
}

NO_START="false"
BIND_ADDR="127.0.0.1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local-port)
      LOCAL_PORT="$2"; shift 2 ;;
    --remote-port)
      REMOTE_PORT="$2"; shift 2 ;;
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

ensure_session_active

if [[ "${NO_START}" == "false" ]]; then
  sync_remote_scripts
  log_info "检查并启动云端 ComfyUI (端口 ${REMOTE_PORT}) ..."
  ssh "${COLAB_SSH_HOST}" \
    "REMOTE_COMFY_DIR='${REMOTE_COMFY_DIR}' REMOTE_PORT='${REMOTE_PORT}' bash '${REMOTE_SCRIPTS_DIR}/remote/start_comfyui.sh'"
fi

log_ok "准备建立 SSH 端口转发: ${BIND_ADDR}:${LOCAL_PORT} -> ${COLAB_SSH_HOST}:127.0.0.1:${REMOTE_PORT}"
echo ""
printf '  浏览器访问地址: \033[1;32mhttp://127.0.0.1:%s\033[0m\n' "${LOCAL_PORT}"
echo "  提示: 按 Ctrl+C 仅断开本地隧道；彻底关机止损算力请运行 ./scripts/colab-down.sh --sync"
echo ""

exec ssh -N \
  -L "${BIND_ADDR}:${LOCAL_PORT}:127.0.0.1:${REMOTE_PORT}" \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes \
  "${COLAB_SSH_HOST}"
