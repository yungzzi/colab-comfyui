#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-down.sh [选项]

停止并释放 Colab 会话以停止消耗 Compute Units，同时清理本地 SSH 复用 socket。

选项:
  --sync        关机前先通过 rsync 拉取 ComfyUI/output 到本地（若已直写 Drive 则无需此项）
  --to-win      配合 --sync 使用，拉取到 WINDOWS_OUTPUT_DIR
  --all         停止所有活跃的 Colab 会话
  -h, --help    显示帮助
EOF
}

DO_SYNC="false"
TO_WIN="false"
STOP_ALL="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sync)
      DO_SYNC="true"; shift ;;
    --to-win)
      TO_WIN="true"; shift ;;
    --all)
      STOP_ALL="true"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

require_cmd colab

if [[ "${DO_SYNC}" == "true" ]]; then
  if session_is_active; then
    SYNC_ARGS=()
    [[ "${TO_WIN}" == "true" ]] && SYNC_ARGS+=(--to-win)
    "${SCRIPT_DIR}/colab-sync.sh" "${SYNC_ARGS[@]}"
  else
    log_warn "会话 '${COLAB_SESSION}' 未运行，跳过同步。"
  fi
fi

# Close multiplexed SSH master before terminating the remote runtime
close_ssh_master

if [[ "${STOP_ALL}" == "true" ]]; then
  log_info "正在停止所有 Colab 会话 ..."
  colab stop --all
else
  if ! session_is_active; then
    log_warn "会话 '${COLAB_SESSION}' 已经处于停止状态。"
    exit 0
  fi
  log_info "正在停止 Colab 会话 '${COLAB_SESSION}' ..."
  colab stop -s "${COLAB_SESSION}"
fi

log_ok "Colab 会话已释放，停止计费。"
