#!/usr/bin/env bash
set -euo pipefail

REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
REMOTE_PORT="${REMOTE_PORT:-8188}"
LOG_FILE="${LOG_FILE:-/content/comfyui.log}"

if [[ ! -f "${REMOTE_COMFY_DIR}/main.py" ]]; then
  echo "[remote] ComfyUI 未安装 (${REMOTE_COMFY_DIR}/main.py 不存在)，请先运行 ./scripts/colab-setup.sh" >&2
  exit 1
fi

if curl -fsS "http://127.0.0.1:${REMOTE_PORT}/system_stats" >/dev/null 2>&1; then
  echo "[remote] ComfyUI 已在 127.0.0.1:${REMOTE_PORT} 运行。"
  exit 0
fi

echo "[remote] 正在后台启动 ComfyUI (127.0.0.1:${REMOTE_PORT}) ..."
cd "${REMOTE_COMFY_DIR}"
nohup python3 main.py --listen 127.0.0.1 --port "${REMOTE_PORT}" > "${LOG_FILE}" 2>&1 </dev/null &
PID=$!

for i in $(seq 1 45); do
  if curl -fsS "http://127.0.0.1:${REMOTE_PORT}/system_stats" >/dev/null 2>&1; then
    echo "[remote] ComfyUI 启动成功 (PID=${PID}, 端口=${REMOTE_PORT})。"
    exit 0
  fi
  if ! kill -0 "${PID}" 2>/dev/null; then
    echo "[remote] ComfyUI 启动失败，最近日志如下：" >&2
    tail -n 40 "${LOG_FILE}" >&2 || true
    exit 1
  fi
  sleep 1
done

echo "[remote] 等待 ComfyUI 就绪超时（45s），请查看日志: ${LOG_FILE}" >&2
tail -n 30 "${LOG_FILE}" >&2 || true
exit 1
