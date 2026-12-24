#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-sync.sh [选项]

备用拉取工具：使用 rsync 将 Colab 容器内 ComfyUI/output 成品拉回本地。
(注：推荐开启 Google Drive 直写，无需通过限速的 SSH 隧道拉取大文件。)

选项:
  --to-win        同步到 .env 中配置的 Windows 目录 (WINDOWS_OUTPUT_DIR)
  --dest <PATH>   自定义本地保存目录
  --workflows     同时拉取云端保存的用户工作流 JSON 到本地 workflows/
  -h, --help      显示帮助
EOF
}

DEST_DIR="${LOCAL_OUTPUT_DIR}"
SYNC_WORKFLOWS="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --to-win)
      DEST_DIR="${WINDOWS_OUTPUT_DIR}"; shift ;;
    --dest)
      DEST_DIR="$2"; shift 2 ;;
    --workflows)
      SYNC_WORKFLOWS="true"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

if [[ "${DEST_DIR}" != /* ]]; then
  DEST_DIR="${REPO_ROOT}/${DEST_DIR}"
fi

require_cmd rsync
ensure_session_active

RSYNC_SSH="$(colab_rsync_ssh_cmd)"

mkdir -p "${DEST_DIR}"
log_info "正在拉取成品: ${COLAB_SSH_HOST}:${REMOTE_COMFY_DIR}/output/ -> ${DEST_DIR}/"
rsync -av --progress -e "${RSYNC_SSH}" \
  "${COLAB_SSH_HOST}:${REMOTE_COMFY_DIR}/output/" \
  "${DEST_DIR}/"

if [[ "${SYNC_WORKFLOWS}" == "true" ]]; then
  WF_DIR="${REPO_ROOT}/workflows"
  mkdir -p "${WF_DIR}"
  log_info "正在拉取云端工作流 JSON -> ${WF_DIR}/"
  if colab_ssh "test -d '${REMOTE_COMFY_DIR}/user/default/workflows'"; then
    rsync -av --progress -e "${RSYNC_SSH}" \
      "${COLAB_SSH_HOST}:${REMOTE_COMFY_DIR}/user/default/workflows/" \
      "${WF_DIR}/"
  else
    log_warn "云端尚未存在 ${REMOTE_COMFY_DIR}/user/default/workflows 目录，跳过工作流同步。"
  fi
fi

log_ok "同步完成！保存目录: ${DEST_DIR}"
