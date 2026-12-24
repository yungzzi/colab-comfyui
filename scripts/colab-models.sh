#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法:
  ./scripts/colab-models.sh --list
  ./scripts/colab-models.sh <preset1> [preset2 ...]
  ./scripts/colab-models.sh --url <URL> --dir <models子目录> [--name <文件名>]

说明:
  在 Colab 机房高速下载模型到 ComfyUI/models/，支持断点续传与已存在跳过。

示例:
  ./scripts/colab-models.sh --list
  ./scripts/colab-models.sh flux-dev
  ./scripts/colab-models.sh flux-dev wan22-5b
  ./scripts/colab-models.sh --url https://huggingface.co/.../my_lora.safetensors --dir loras
EOF
}

list_presets() {
  local conf="${REPO_ROOT}/config/models.conf"
  log_info "可用模型预设 (${conf}):"
  awk -F'|' '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    {
      if (!($1 in seen)) {
        seen[$1] = 1
        order[++n] = $1
      }
      count[$1]++
      files[$1] = files[$1] "\n    - models/" $2 "/" $3
    }
    END {
      for (i = 1; i <= n; i++) {
        p = order[i]
        printf "  * %-16s (%d file%s)%s\n", p, count[p], (count[p]>1?"s":""), files[p]
      }
    }
  ' "$conf"
}

if [[ $# -eq 0 ]]; then
  usage
  exit 1
fi

CUSTOM_URL=""
CUSTOM_DIR=""
CUSTOM_NAME=""
PRESETS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list)
      list_presets; exit 0 ;;
    --url)
      CUSTOM_URL="$2"; shift 2 ;;
    --dir)
      CUSTOM_DIR="$2"; shift 2 ;;
    --name)
      CUSTOM_NAME="$2"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    -*)
      log_err "未知选项: $1"; usage; exit 1 ;;
    *)
      PRESETS+=("$1"); shift ;;
  esac
done

ensure_session_active
sync_remote_scripts

REMOTE_ARGS=()
if [[ -n "${CUSTOM_URL}" ]]; then
  if [[ -z "${CUSTOM_DIR}" ]]; then
    log_err "使用 --url 时必须同时指定 --dir (如 checkpoints / loras / diffusion_models / vae)"
    exit 1
  fi
  REMOTE_ARGS+=(--url "${CUSTOM_URL}" --dir "${CUSTOM_DIR}")
  if [[ -n "${CUSTOM_NAME}" ]]; then
    REMOTE_ARGS+=(--name "${CUSTOM_NAME}")
  fi
else
  if [[ ${#PRESETS[@]} -eq 0 ]]; then
    log_err "请至少指定一个模型预设名，或使用 --list 查看预设。"
    exit 1
  fi
  REMOTE_ARGS+=("${PRESETS[@]}")
fi

# Safely escape arguments for remote execution
ESCAPED_ARGS=""
for arg in "${REMOTE_ARGS[@]}"; do
  ESCAPED_ARGS+=" $(printf '%q' "$arg")"
done

log_info "正在 Colab 上执行模型下载 ..."
printf '%s' "${HF_TOKEN}" | ssh "${COLAB_SSH_HOST}" \
  "HF_TOKEN=\$(cat) REMOTE_COMFY_DIR='${REMOTE_COMFY_DIR}' MODELS_CONF='${REMOTE_SCRIPTS_DIR}/config/models.conf' bash '${REMOTE_SCRIPTS_DIR}/remote/download_models.sh'${ESCAPED_ARGS}"

log_ok "模型下载任务完成。"
