#!/usr/bin/env bash
set -euo pipefail

RELAY_REMOTE_HOST="${RELAY_REMOTE_HOST:?missing RELAY_REMOTE_HOST}"
RELAY_REMOTE_USER="${RELAY_REMOTE_USER:?missing RELAY_REMOTE_USER}"
RELAY_REMOTE_PORT="${RELAY_REMOTE_PORT:-22}"
RELAY_BIND_PORT="${RELAY_BIND_PORT:-18188}"
REMOTE_PORT="${REMOTE_PORT:-8188}"
RELAY_KEY_FILE="/tmp/colab_relay_key"
RELAY_PID_FILE="/content/relay.pid"
RELAY_LOG="/content/relay.log"

if [[ ! -f "${RELAY_KEY_FILE}" ]]; then
  echo "[remote] 中转私钥 ${RELAY_KEY_FILE} 不存在。" >&2
  exit 1
fi
chmod 600 "${RELAY_KEY_FILE}"

# Stop any previous relay process cleanly
if [[ -f "${RELAY_PID_FILE}" ]]; then
  OLD_PID="$(cat "${RELAY_PID_FILE}" 2>/dev/null || true)"
  if [[ -n "${OLD_PID}" ]] && kill -0 "${OLD_PID}" 2>/dev/null; then
    kill "${OLD_PID}" 2>/dev/null || true
    sleep 1
    kill -9 "${OLD_PID}" 2>/dev/null || true
  fi
fi
pkill -f "127.0.0.1:${RELAY_BIND_PORT}:127.0.0.1:${REMOTE_PORT}" 2>/dev/null || true
sleep 0.5

echo "[remote] 正在建立 Colab -> ${RELAY_REMOTE_USER}@${RELAY_REMOTE_HOST}:${RELAY_REMOTE_PORT} (127.0.0.1:${RELAY_BIND_PORT}) 反向高速隧道..."
nohup ssh -N \
  -i "${RELAY_KEY_FILE}" \
  -o IdentitiesOnly=yes \
  -o BatchMode=yes \
  -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=20 \
  -o ServerAliveCountMax=3 \
  -p "${RELAY_REMOTE_PORT}" \
  -R "127.0.0.1:${RELAY_BIND_PORT}:127.0.0.1:${REMOTE_PORT}" \
  "${RELAY_REMOTE_USER}@${RELAY_REMOTE_HOST}" \
  > "${RELAY_LOG}" 2>&1 </dev/null &
PID=$!
echo "${PID}" > "${RELAY_PID_FILE}"

sleep 2
if ! kill -0 "${PID}" 2>/dev/null; then
  echo "[remote] 反向高速隧道建立失败，日志如下：" >&2
  cat "${RELAY_LOG}" >&2 || true
  exit 1
fi

echo "[remote] 反向高速隧道已就绪 (PID=${PID}, Azure 127.0.0.1:${RELAY_BIND_PORT} -> Colab 127.0.0.1:${REMOTE_PORT})。"
