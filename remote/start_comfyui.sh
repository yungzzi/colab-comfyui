#!/usr/bin/env bash
set -euo pipefail

REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
REMOTE_PORT="${REMOTE_PORT:-8188}"
LOG_FILE="${LOG_FILE:-/content/comfyui.log}"
PID_FILE="/content/comfyui.pid"
OUT_STATE_FILE="/content/comfyui.output_dir"
OUTPUT_DIR="${OUTPUT_DIR:-}"
DRIVE_WORKFLOWS_DIR="${DRIVE_WORKFLOWS_DIR:-}"
DRIVE_LORAS_DIR="${DRIVE_LORAS_DIR:-}"
RESTART_COMFYUI="${RESTART_COMFYUI:-false}"

if [[ ! -f "${REMOTE_COMFY_DIR}/main.py" ]]; then
  echo "[remote] ComfyUI 未安装 (${REMOTE_COMFY_DIR}/main.py 不存在)，请先运行初始化脚本。" >&2
  exit 1
fi

EFFECTIVE_OUT="${REMOTE_COMFY_DIR}/output"
if [[ -n "${OUTPUT_DIR}" ]]; then
  mkdir -p "${OUTPUT_DIR}"
  EFFECTIVE_OUT="${OUTPUT_DIR}"
fi

# Optionally link user workflows directory to Google Drive for persistence
if [[ -n "${DRIVE_WORKFLOWS_DIR}" && -d "$(dirname "${DRIVE_WORKFLOWS_DIR}")" ]]; then
  mkdir -p "${DRIVE_WORKFLOWS_DIR}"
  LOCAL_WF_DIR="${REMOTE_COMFY_DIR}/user/default/workflows"
  mkdir -p "$(dirname "${LOCAL_WF_DIR}")"
  if [[ -L "${LOCAL_WF_DIR}" ]]; then
    ln -sfn "${DRIVE_WORKFLOWS_DIR}" "${LOCAL_WF_DIR}"
  elif [[ -d "${LOCAL_WF_DIR}" ]]; then
    cp -rn "${LOCAL_WF_DIR}/." "${DRIVE_WORKFLOWS_DIR}/" 2>/dev/null || true
    rm -rf "${LOCAL_WF_DIR}"
    ln -s "${DRIVE_WORKFLOWS_DIR}" "${LOCAL_WF_DIR}"
  else
    ln -s "${DRIVE_WORKFLOWS_DIR}" "${LOCAL_WF_DIR}"
  fi
fi

# Optionally link models/loras directory to Google Drive for persistence
if [[ -n "${DRIVE_LORAS_DIR}" && -d "$(dirname "${DRIVE_LORAS_DIR}")" ]]; then
  mkdir -p "${DRIVE_LORAS_DIR}"
  LOCAL_LORAS_DIR="${REMOTE_COMFY_DIR}/models/loras"
  mkdir -p "$(dirname "${LOCAL_LORAS_DIR}")"
  if [[ -L "${LOCAL_LORAS_DIR}" ]]; then
    ln -sfn "${DRIVE_LORAS_DIR}" "${LOCAL_LORAS_DIR}"
  elif [[ -d "${LOCAL_LORAS_DIR}" ]]; then
    cp -rn "${LOCAL_LORAS_DIR}/." "${DRIVE_LORAS_DIR}/" 2>/dev/null || true
    rm -rf "${LOCAL_LORAS_DIR}"
    ln -s "${DRIVE_LORAS_DIR}" "${LOCAL_LORAS_DIR}"
  else
    ln -s "${DRIVE_LORAS_DIR}" "${LOCAL_LORAS_DIR}"
  fi
fi

stop_existing() {
  if [[ -f "${PID_FILE}" ]]; then
    local old_pid
    old_pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${old_pid}" ]] && kill -0 "${old_pid}" 2>/dev/null; then
      kill "${old_pid}" 2>/dev/null || true
      sleep 2
      kill -9 "${old_pid}" 2>/dev/null || true
    fi
  fi
  pkill -f "python3 main.py .*--port ${REMOTE_PORT}" 2>/dev/null || true
  sleep 1
}

if curl -fsS "http://127.0.0.1:${REMOTE_PORT}/api/system_stats" >/dev/null 2>&1; then
  PREV_OUT="$(cat "${OUT_STATE_FILE}" 2>/dev/null || echo "${REMOTE_COMFY_DIR}/output")"
  if [[ "${RESTART_COMFYUI}" == "true" || "${PREV_OUT}" != "${EFFECTIVE_OUT}" ]]; then
    echo "[remote] 检测到输出目录变更或要求重启 (${PREV_OUT} -> ${EFFECTIVE_OUT})，正在重启 ComfyUI..."
    stop_existing
  else
    echo "[remote] ComfyUI 已在 127.0.0.1:${REMOTE_PORT} 运行 (输出目录: ${EFFECTIVE_OUT})。"
    exit 0
  fi
fi

echo "[remote] 正在后台启动 ComfyUI (127.0.0.1:${REMOTE_PORT}, 输出目录: ${EFFECTIVE_OUT}) ..."
cd "${REMOTE_COMFY_DIR}"
CMD=(python3 main.py --listen 127.0.0.1 --port "${REMOTE_PORT}" --output-directory "${EFFECTIVE_OUT}")
nohup "${CMD[@]}" > "${LOG_FILE}" 2>&1 </dev/null &
PID=$!
echo "${PID}" > "${PID_FILE}"
echo "${EFFECTIVE_OUT}" > "${OUT_STATE_FILE}"

for _ in $(seq 1 45); do
  if curl -fsS "http://127.0.0.1:${REMOTE_PORT}/api/system_stats" >/dev/null 2>&1; then
    echo "[remote] ComfyUI 启动成功 (PID=${PID}, 端口=${REMOTE_PORT}, 输出目录=${EFFECTIVE_OUT})。"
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
