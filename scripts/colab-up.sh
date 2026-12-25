#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-up.sh [选项]

创建（或复用）一个 Google Colab GPU 会话。

选项:
  --gpu <TYPE>      指定 GPU 型号: T4 | L4 | G4 | A100 | H100 (默认读取 .env 或 L4)
  --high-mem        申请高内存机型 (适用于 T4/A100/CPU，L4 会自动忽略)
  --session <NAME>  指定会话名称 (默认: dev，需与 ~/.ssh/config 中 -s 参数一致)
  -v, --verbose     输出 colab CLI 详细日志（便于查看 503 重试状态）
  -h, --help        显示帮助
EOF
}

GPU="${COLAB_GPU}"
HIGH_MEM="${COLAB_HIGH_MEM}"
VERBOSE="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --gpu)
      GPU="$2"; shift 2 ;;
    --high-mem)
      HIGH_MEM="true"; shift ;;
    --session)
      COLAB_SESSION="$2"; shift 2 ;;
    -v|--verbose)
      VERBOSE="true"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

require_cmd colab

if session_is_active; then
  log_ok "Colab 会话 '${COLAB_SESSION}' 已在运行，直接复用。"
  colab status -s "${COLAB_SESSION}" || true
  exit 0
fi

# Clear any stale ControlMaster socket from a previous terminated runtime
close_ssh_master

CMD=(colab)
if [[ "${VERBOSE}" == "true" ]]; then
  CMD+=(--logtostderr)
fi
CMD+=(new -s "${COLAB_SESSION}" --gpu "${GPU}")
if [[ "${HIGH_MEM}" == "true" ]]; then
  CMD+=(--high-mem)
fi

log_info "正在创建 Colab 会话 '${COLAB_SESSION}' (GPU=${GPU}, high_mem=${HIGH_MEM}) ..."
"${CMD[@]}"

log_ok "Colab 会话 '${COLAB_SESSION}' 启动完成！"
if [[ -z "${COMFY_PUBLIC_URL}" ]]; then
  log_info "下一步初始化环境与模型: ./scripts/colab-setup.sh --models flux-schnell"
fi
