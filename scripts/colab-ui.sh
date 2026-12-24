#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./scripts/colab-ui.sh [选项]  (或 ./comfy ui [选项])

使用 uv + FastAPI 启动本地极简 Web 控制台。

选项:
  --port <PORT>   控制台监听端口 (默认读取 .env UI_PORT 或 8787)
  --bind-all      监听 0.0.0.0 而非 127.0.0.1
  -h, --help      显示帮助
EOF
}

HOST="127.0.0.1"
PORT="${UI_PORT}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port)
      PORT="$2"; shift 2 ;;
    --bind-all)
      HOST="0.0.0.0"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      log_err "未知参数: $1"; usage; exit 1 ;;
  esac
done

require_cmd uv

cd "${REPO_ROOT}"
log_info "正在准备 Python 虚拟环境 (uv) 并启动极简 Web 控制台..."
echo ""
printf '  控制台访问地址: \033[1;32mhttp://127.0.0.1:%s\033[0m\n' "${PORT}"
echo "  提示: 按 Ctrl+C 停止控制台（不会自动关闭云端 Colab 会话，关机请点页面红色按钮或运行 ./comfy stop）"
echo ""

exec uv run uvicorn web.app:app --host "${HOST}" --port "${PORT}"
