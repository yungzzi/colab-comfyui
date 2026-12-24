#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-setup.sh [选项]

在已启动的 Colab 会话中一键安装 ComfyUI + ComfyUI-Manager，并可选拉取模型与启动服务。

选项:
  --models <P1,P2>  逗号分隔的模型预设名 (如 flux-dev 或 flux-dev,wan22-5b)
                    查看可用预设: ./scripts/colab-models.sh --list
  --no-manager      跳过安装 ComfyUI-Manager
  --start           安装完成后立即在后台启动 ComfyUI
  -h, --help        显示帮助
EOF
}

MODELS_CSV=""
INSTALL_MANAGER="true"
AUTO_START="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --models)
      MODELS_CSV="$2"; shift 2 ;;
    --no-manager)
      INSTALL_MANAGER="false"; shift ;;
    --start)
      AUTO_START="true"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

ensure_session_active
sync_remote_scripts

log_info "开始在 ${COLAB_SSH_HOST} 上初始化 ComfyUI 环境 ..."
ssh "${COLAB_SSH_HOST}" \
  "REMOTE_COMFY_DIR='${REMOTE_COMFY_DIR}' INSTALL_MANAGER='${INSTALL_MANAGER}' bash '${REMOTE_SCRIPTS_DIR}/remote/setup_comfyui.sh'"

if [[ -n "${MODELS_CSV}" ]]; then
  IFS=',' read -r -a PRESETS <<< "${MODELS_CSV}"
  log_info "开始拉取预设模型: ${PRESETS[*]}"
  "${SCRIPT_DIR}/colab-models.sh" "${PRESETS[@]}"
fi

if [[ "${AUTO_START}" == "true" ]]; then
  log_info "正在后台启动 ComfyUI (端口 ${REMOTE_PORT}) ..."
  ssh "${COLAB_SSH_HOST}" \
    "REMOTE_COMFY_DIR='${REMOTE_COMFY_DIR}' REMOTE_PORT='${REMOTE_PORT}' bash '${REMOTE_SCRIPTS_DIR}/remote/start_comfyui.sh'"
fi

log_ok "环境初始化完成！"
log_info "运行端口转发即可在浏览器打开 ComfyUI: ./scripts/colab-tunnel.sh"
