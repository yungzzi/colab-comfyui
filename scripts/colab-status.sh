#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-status.sh [选项]

查看当前 Colab 活跃会话、计算单元余额、远端 GPU/磁盘/Drive 状态及 ComfyUI 运行状态。

选项:
  --no-usage    跳过查询 Colab 计算单元余额
  -h, --help    显示帮助
EOF
}

SHOW_USAGE="true"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-usage)
      SHOW_USAGE="false"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

require_cmd colab

log_info "=== 1. Colab 活跃会话 ==="
colab sessions || true

if [[ "${SHOW_USAGE}" == "true" ]]; then
  echo ""
  log_info "=== 2. Compute Units 额度与消耗 ==="
  colab usage || true
fi

if session_is_active; then
  echo ""
  log_info "=== 3. 远端 GPU / 磁盘 / Drive / ComfyUI 状态 (${COLAB_SSH_HOST}) ==="
  colab_ssh "
    echo '--- GPU ---'
    nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu --format=csv,noheader 2>/dev/null || echo '未检测到 GPU'
    echo '--- Disk (/content) ---'
    df -h /content | tail -n 1
    echo '--- Google Drive ---'
    if [ -d '${DRIVE_MOUNT_PATH}/MyDrive' ]; then
      echo 'MOUNTED (${DRIVE_MOUNT_PATH}/MyDrive)'
    else
      echo 'NOT MOUNTED'
    fi
    echo '--- ComfyUI (port ${REMOTE_PORT}) ---'
    if curl -fsS http://127.0.0.1:${REMOTE_PORT}/api/system_stats >/dev/null 2>&1; then
      OUT=\$(cat /content/comfyui.output_dir 2>/dev/null || echo '${REMOTE_COMFY_DIR}/output')
      echo \"RUNNING (http://127.0.0.1:${REMOTE_PORT}, output=\${OUT})\"
    else
      echo 'STOPPED (端口 ${REMOTE_PORT} 未监听)'
    fi
  "
else
  echo ""
  log_warn "会话 '${COLAB_SESSION}' 当前未运行。"
fi
