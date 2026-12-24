#!/usr/bin/env bash
set -euo pipefail

export PATH="${HOME}/.local/bin:${PATH}"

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
UI_PORT="${UI_PORT:-8787}"
USE_GOOGLE_DRIVE="${USE_GOOGLE_DRIVE:-true}"
DRIVE_MOUNT_PATH="${DRIVE_MOUNT_PATH:-/content/drive}"
DRIVE_BASE_DIR="${DRIVE_BASE_DIR:-/content/drive/MyDrive/colab-comfyui}"
REMOTE_ROOT="${REMOTE_ROOT:-/content}"
REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
REMOTE_SCRIPTS_DIR="${REMOTE_SCRIPTS_DIR:-/content/colab-comfyui-remote}"
SSH_CONTROL_DIR="${SSH_CONTROL_DIR:-/tmp/colab-comfyui-ssh}"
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
    log_info "请先运行: ./comfy start 或 ./scripts/colab-up.sh"
    exit 1
  fi
}

ssh_control_path() {
  mkdir -p "${SSH_CONTROL_DIR}"
  chmod 700 "${SSH_CONTROL_DIR}" 2>/dev/null || true
  printf '%s/cm-%s-%s.sock' "${SSH_CONTROL_DIR}" "${COLAB_SSH_HOST}" "${COLAB_SESSION}"
}

clean_stale_ssh_master() {
  local ctl
  ctl="$(ssh_control_path)"
  if [[ -e "${ctl}" ]]; then
    if ! ssh -S "${ctl}" -O check "${COLAB_SSH_HOST}" >/dev/null 2>&1; then
      rm -f "${ctl}"
    fi
  fi
}

close_ssh_master() {
  local ctl
  ctl="$(ssh_control_path)"
  if [[ -e "${ctl}" ]]; then
    ssh -S "${ctl}" -O exit "${COLAB_SSH_HOST}" >/dev/null 2>&1 || true
    rm -f "${ctl}"
  fi
}

# Multiplexed SSH wrapper: reuses a single colab ssh session to prevent HTTP 429
colab_ssh() {
  require_cmd ssh
  local ctl
  ctl="$(ssh_control_path)"
  clean_stale_ssh_master
  ssh \
    -o ControlMaster=auto \
    -o "ControlPath=${ctl}" \
    -o ControlPersist=10m \
    -o ServerAliveInterval=30 \
    -o ServerAliveCountMax=3 \
    "${COLAB_SSH_HOST}" "$@"
}

colab_rsync_ssh_cmd() {
  local ctl
  ctl="$(ssh_control_path)"
  clean_stale_ssh_master
  printf 'ssh -o ControlMaster=auto -o ControlPath=%s -o ControlPersist=10m -o ServerAliveInterval=30 -o ServerAliveCountMax=3' "${ctl}"
}

sync_remote_scripts() {
  require_cmd tar
  log_info "同步远端脚本与模型清单到 ${COLAB_SSH_HOST}:${REMOTE_SCRIPTS_DIR} ..."
  tar -czf - -C "${REPO_ROOT}" remote config \
    | colab_ssh "mkdir -p '${REMOTE_SCRIPTS_DIR}' && tar -xzf - -C '${REMOTE_SCRIPTS_DIR}' && chmod +x '${REMOTE_SCRIPTS_DIR}'/remote/*.sh"
}

mount_google_drive() {
  require_cmd colab
  if colab_ssh "test -d '${DRIVE_MOUNT_PATH}/MyDrive'" >/dev/null 2>&1; then
    log_ok "Google Drive 已挂载于 ${DRIVE_MOUNT_PATH}。"
  else
    log_info "正在挂载 Google Drive 到 ${DRIVE_MOUNT_PATH} ..."
    colab drivemount -s "${COLAB_SESSION}" "${DRIVE_MOUNT_PATH}"
  fi

  local date_tag out_dir wf_dir
  date_tag="$(date +%Y-%m-%d)"
  out_dir="${DRIVE_BASE_DIR}/outputs/${date_tag}"
  wf_dir="${DRIVE_BASE_DIR}/workflows"
  colab_ssh "mkdir -p '${out_dir}' '${wf_dir}'"
  log_ok "Google Drive 目录就绪: ${out_dir}"
}

resolve_drive_output_dir() {
  local date_tag
  date_tag="$(date +%Y-%m-%d)"
  printf '%s/outputs/%s' "${DRIVE_BASE_DIR}" "${date_tag}"
}
