#!/usr/bin/env bash
set -euo pipefail

REMOTE_COMFY_DIR="${REMOTE_COMFY_DIR:-/content/ComfyUI}"
INSTALL_MANAGER="${INSTALL_MANAGER:-true}"

echo "[remote] Checking GPU & PyTorch..."
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader || echo "[remote] WARNING: No GPU detected"
python3 -c "import torch; print(f'[remote] PyTorch {torch.__version__}, CUDA available: {torch.cuda.is_available()}')"

echo "[remote] Installing aria2 for fast model downloads..."
if ! command -v aria2c >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq aria2 >/dev/null
fi

if [[ ! -d "${REMOTE_COMFY_DIR}/.git" ]]; then
  echo "[remote] Cloning ComfyUI into ${REMOTE_COMFY_DIR} ..."
  git clone --depth 1 https://github.com/comfyanonymous/ComfyUI.git "${REMOTE_COMFY_DIR}"
else
  echo "[remote] ComfyUI already exists at ${REMOTE_COMFY_DIR}, skipping clone."
fi

echo "[remote] Installing ComfyUI Python dependencies (reusing Colab PyTorch)..."
pip install -q --no-input -r "${REMOTE_COMFY_DIR}/requirements.txt"

if [[ "${INSTALL_MANAGER}" == "true" ]]; then
  MANAGER_DIR="${REMOTE_COMFY_DIR}/custom_nodes/ComfyUI-Manager"
  if [[ ! -d "${MANAGER_DIR}/.git" ]]; then
    echo "[remote] Cloning ComfyUI-Manager..."
    git clone --depth 1 https://github.com/ltdrdata/ComfyUI-Manager.git "${MANAGER_DIR}"
  else
    echo "[remote] ComfyUI-Manager already exists, skipping clone."
  fi
  if [[ -f "${MANAGER_DIR}/requirements.txt" ]]; then
    pip install -q --no-input -r "${MANAGER_DIR}/requirements.txt"
  fi
fi

mkdir -p \
  "${REMOTE_COMFY_DIR}/models/checkpoints" \
  "${REMOTE_COMFY_DIR}/models/diffusion_models" \
  "${REMOTE_COMFY_DIR}/models/text_encoders" \
  "${REMOTE_COMFY_DIR}/models/vae" \
  "${REMOTE_COMFY_DIR}/models/loras" \
  "${REMOTE_COMFY_DIR}/output"

echo "[remote] ComfyUI setup finished."
