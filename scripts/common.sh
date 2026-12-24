#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Load optional .env overrides
if [[ -f "${REPO_ROOT}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "${REPO_ROOT}/.env"
  set +a
fi

COLAB_SESSION="${COLAB_SESSION:-dev}"
COLAB_SSH_HOST="${COLAB_SSH_HOST:-colab-dev}"
COLAB_GPU="${COLAB_GPU:-L4}"
COLAB_HIGH_MEM="${COLAB_HIGH_MEM:-false}"
LOCAL_PORT="${LOCAL_PORT:-8188}"
REMOTE_PORT="${REMOTE_PORT:-8188}"
REMOTE_ROOT="${REMOTE_ROOT:-/content}"
REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
REMOTE_SCRIPTS_DIR="${REMOTE_SCRIPTS_DIR:-/content/colab-comfyui-remote}"
LOCAL_OUTPUT_DIR="${LOCAL_OUTPUT_DIR:-outputs}"
WINDOWS_OUTPUT_DIR="${WINDOWS_OUTPUT_DIR:-/mnt/d/研究生学习资料/04_自用工具与脚本/Colab生图生视频/outputs}"
HF_TOKEN="${HF_TOKEN:-}"

log_info() { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
log_ok()   { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
log_err()  { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; }

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log_err "缺少必需命令: ${cmd}，请先安装后再重试。"
    exit 1
  fi
}

session_is_active() {
  colab status -s "${COLAB_SESSION}" >/dev/null 2>&1
}

ensure_session_active() {
  require_cmd colab
  if ! session_is_active; then
    log_err "未检测到活跃的 Colab 会话 '${COLAB_SESSION}'。"
    log_info "请先运行: ./scripts/colab-up.sh"
    exit 1
  fi
}

sync_remote_scripts() {
  require_cmd ssh
  require_cmd tar
  log_info "同步本地远端脚本与模型清单到 ${COLAB_SSH_HOST}:${REMOTE_SCRIPTS_DIR} ..."
  tar -czf - -C "${REPO_ROOT}" remote config \
    | ssh "${COLAB_SSH_HOST}" "mkdir -p '${REMOTE_SCRIPTS_DIR}' && tar -xzf - -C '${REMOTE_SCRIPTS_DIR}' && chmod +x '${REMOTE_SCRIPTS_DIR}'/remote/*.sh"
}
