#!/usr/bin/env bash
set -euo pipefail

REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
MODELS_CONF="${MODELS_CONF:-/content/colab-comfyui-remote/config/models.conf}"
HF_TOKEN="${HF_TOKEN:-}"

download_file() {
  local subdir="$1"
  local filename="$2"
  local url="$3"
  local target_dir="${REMOTE_COMFY_DIR}/models/${subdir}"
  local target_path="${target_dir}/${filename}"

  mkdir -p "${target_dir}"

  if [[ -s "${target_path}" && ! -f "${target_path}.aria2" ]]; then
    echo "[remote] Already exists, skipping: models/${subdir}/${filename}"
    return 0
  fi

  echo "[remote] Downloading -> models/${subdir}/${filename}"
  if command -v aria2c >/dev/null 2>&1; then
    local aria_args=(
      --continue=true
      --max-connection-per-server=16
      --split=16
      --min-split-size=1M
      --console-log-level=warn
      --summary-interval=10
      --dir="${target_dir}"
      --out="${filename}"
    )
    if [[ -n "${HF_TOKEN}" && "${url}" == *"huggingface.co"* ]]; then
      aria_args+=(--header="Authorization: Bearer ${HF_TOKEN}")
    fi
    aria2c "${aria_args[@]}" "${url}"
  else
    local curl_args=(-fL -C - -o "${target_path}")
    if [[ -n "${HF_TOKEN}" && "${url}" == *"huggingface.co"* ]]; then
      curl_args+=(-H "Authorization: Bearer ${HF_TOKEN}")
    fi
    curl "${curl_args[@]}" "${url}"
  fi
  echo "[remote] Done: models/${subdir}/${filename}"
}

if [[ "${1:-}" == "--url" ]]; then
  URL=""
  SUBDIR=""
  FILENAME=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --url) URL="$2"; shift 2 ;;
      --dir) SUBDIR="$2"; shift 2 ;;
      --name) FILENAME="$2"; shift 2 ;;
      *) echo "[remote] Unknown arg: $1" >&2; exit 1 ;;
    esac
  done
  if [[ -z "${FILENAME}" ]]; then
    FILENAME="$(basename "${URL%%\?*}")"
  fi
  download_file "${SUBDIR}" "${FILENAME}" "${URL}"
  exit 0
fi

if [[ ! -f "${MODELS_CONF}" ]]; then
  echo "[remote] Models config not found: ${MODELS_CONF}" >&2
  exit 1
fi

for preset in "$@"; do
  matched=0
  while IFS='|' read -r p subdir filename url; do
    [[ -z "${p}" || "${p}" =~ ^[[:space:]]*# ]] && continue
    if [[ "${p}" == "${preset}" ]]; then
      matched=1
      download_file "${subdir}" "${filename}" "${url}"
    fi
  done < "${MODELS_CONF}"

  if [[ "${matched}" -eq 0 ]]; then
    echo "[remote] Unknown preset: '${preset}'" >&2
    exit 1
  fi
done
