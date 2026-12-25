#!/usr/bin/env bash
set -euo pipefail

REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
MODELS_CONF="${MODELS_CONF:-/content/colab-comfyui-remote/config/models.conf}"
HF_TOKEN="${HF_TOKEN:-}"
DL_TMP_ROOT="${DL_TMP_ROOT:-/tmp/colab-comfyui-dl}"

normalize_url() {
  local raw_url="$1"
  local normalized="$raw_url"

  # Auto-convert Hugging Face web preview URLs (/blob/) to direct download URLs (/resolve/)
  if [[ "${normalized}" =~ ^(https?://(www\.)?huggingface\.co/[^[:space:]]+)/blob/(.+)$ ]]; then
    normalized="${BASH_REMATCH[1]}/resolve/${BASH_REMATCH[3]}"
    echo "[remote] 检测到 Hugging Face 预览链接 (/blob/)，已自动转换为直链 (/resolve/)" >&2
  fi

  printf '%s' "${normalized}"
}

validate_model_file() {
  local filepath="$1"
  python3 - "$filepath" <<'PYEOF'
import json
import os
import struct
import sys

path = sys.argv[1]
if not os.path.isfile(path):
    print("文件不存在", file=sys.stderr)
    sys.exit(1)

size = os.path.getsize(path)
if size == 0:
    print("文件为空 (0 字节)", file=sys.stderr)
    sys.exit(1)

with open(path, "rb") as f:
    head = f.read(4096)

stripped = head.lstrip(b"\xef\xbb\xbf \t\r\n").lower()
if stripped.startswith((b"<!doctype html", b"<html", b"<!doctype", b"<head", b"<script", b"<?xml")):
    print("下载到的是网页 HTML/XML 而非模型权重（常见原因：填了仓库主页或预览页链接而非具体文件直链，或该模型需要登录/HF_TOKEN）", file=sys.stderr)
    sys.exit(1)

if size < 65536 and stripped.startswith(b"{"):
    try:
        with open(path, "rb") as f:
            payload = json.loads(f.read().decode("utf-8", errors="strict"))
        if isinstance(payload, dict) and any(k in payload for k in ("error", "errors", "message", "detail")):
            print(f"下载到的是接口错误 JSON 而非模型权重: {str(payload)[:200]}", file=sys.stderr)
            sys.exit(1)
    except Exception:
        pass

if path.lower().endswith(".safetensors"):
    if size < 16:
        print(f"safetensors 文件过小 ({size} 字节)", file=sys.stderr)
        sys.exit(1)
    header_len = struct.unpack("<Q", head[:8])[0]
    if header_len < 2 or header_len > 100_000_000 or 8 + header_len > size:
        print(f"safetensors 文件头不合法 (header_len={header_len}, file_size={size})", file=sys.stderr)
        sys.exit(1)
    try:
        with open(path, "rb") as f:
            f.seek(8)
            header_bytes = f.read(header_len)
        header_obj = json.loads(header_bytes.decode("utf-8"))
        if not isinstance(header_obj, dict):
            print("safetensors 元数据不是合法 JSON 对象", file=sys.stderr)
            sys.exit(1)
    except Exception as exc:
        print(f"safetensors 文件头解析失败: {exc}", file=sys.stderr)
        sys.exit(1)

sys.exit(0)
PYEOF
}

download_to_path() {
  local url="$1"
  local dest_dir="$2"
  local dest_name="$3"
  local dest_path="${dest_dir}/${dest_name}"

  mkdir -p "${dest_dir}"

  if command -v aria2c >/dev/null 2>&1; then
    local aria_args=(
      --continue=true
      --file-allocation=none
      --max-connection-per-server=16
      --split=16
      --min-split-size=1M
      --console-log-level=warn
      --summary-interval=10
      --dir="${dest_dir}"
      --out="${dest_name}"
    )
    if [[ -n "${HF_TOKEN}" && "${url}" == *"huggingface.co"* ]]; then
      aria_args+=(--header="Authorization: Bearer ${HF_TOKEN}")
    fi
    aria2c "${aria_args[@]}" "${url}"
  else
    local curl_args=(-fL -C - -o "${dest_path}")
    if [[ -n "${HF_TOKEN}" && "${url}" == *"huggingface.co"* ]]; then
      curl_args+=(-H "Authorization: Bearer ${HF_TOKEN}")
    fi
    curl "${curl_args[@]}" "${url}"
  fi
}

download_file() {
  local subdir="$1"
  local filename="$2"
  local raw_url="$3"
  local url
  url="$(normalize_url "${raw_url}")"

  local target_dir="${REMOTE_COMFY_DIR}/models/${subdir}"
  local target_path="${target_dir}/${filename}"

  mkdir -p "${target_dir}"

  if [[ -s "${target_path}" && ! -f "${target_path}.aria2" ]]; then
    if validate_model_file "${target_path}" 2>/dev/null; then
      echo "[remote] Already exists (verified), skipping: models/${subdir}/${filename}"
      return 0
    else
      echo "[remote] 检测到已存在但损坏/无效的旧文件，自动清理并重新下载: models/${subdir}/${filename}" >&2
      rm -f "${target_path}" "${target_path}.aria2"
    fi
  fi

  local real_target_dir
  real_target_dir="$(readlink -f "${target_dir}" 2>/dev/null || echo "${target_dir}")"

  local use_staging=0
  local dl_dir="${target_dir}"
  local dl_path="${target_path}"

  # When target resolves to Google Drive FUSE, download & validate on fast local SSD first,
  # then move atomically/cleanly to Drive so Drive never receives corrupt or .aria2 partial files.
  if [[ "${real_target_dir}" == /content/drive/* ]]; then
    use_staging=1
    dl_dir="${DL_TMP_ROOT}/${subdir}"
    dl_path="${dl_dir}/${filename}"
    rm -f "${dl_path}" "${dl_path}.aria2"
  fi

  echo "[remote] Downloading -> models/${subdir}/${filename}"
  if ! download_to_path "${url}" "${dl_dir}" "${filename}"; then
    echo "[remote] 下载失败: ${url}" >&2
    if [[ "${use_staging}" -eq 1 ]]; then
      rm -f "${dl_path}" "${dl_path}.aria2"
    fi
    return 1
  fi

  local err_msg=""
  if ! err_msg="$(validate_model_file "${dl_path}" 2>&1)"; then
    echo "[remote] 校验失败，已自动删除无效文件 models/${subdir}/${filename}: ${err_msg}" >&2
    rm -f "${dl_path}" "${dl_path}.aria2"
    return 1
  fi

  if [[ "${use_staging}" -eq 1 ]]; then
    echo "[remote] 校验通过，正在写入持久化目录 models/${subdir}/${filename} ..."
    if ! cp -f "${dl_path}" "${target_path}"; then
      rm -f "${target_path}" "${dl_path}" "${dl_path}.aria2"
      echo "[remote] 写入持久化目录失败（请检查 Google Drive 剩余空间）: models/${subdir}/${filename}" >&2
      return 1
    fi
    rm -f "${dl_path}" "${dl_path}.aria2"
  fi

  local final_size
  final_size="$(du -h "${target_path}" | awk '{print $1}')"
  echo "[remote] Done (verified, ${final_size}): models/${subdir}/${filename}"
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
  if [[ ! "${URL}" =~ ^https?:// ]]; then
    echo "[remote] 无效的下载链接（必须以 http:// 或 https:// 开头）: ${URL}" >&2
    exit 1
  fi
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
