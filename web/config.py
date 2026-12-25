from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parent.parent


def parse_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        values[key] = val
    return values


def _env(file_vals: dict[str, str], key: str, default: str = "") -> str:
    if key in os.environ and os.environ[key] != "":
        return os.environ[key]
    return file_vals.get(key, default)


@dataclass
class AppConfig:
    repo_root: Path
    colab_session: str
    colab_ssh_host: str
    colab_gpu: str
    colab_high_mem: bool
    local_port: int
    remote_port: int
    ui_port: int
    console_password: str
    console_secret: str
    console_base_path: str
    comfy_public_url: str
    tunnel_bind_addr: str
    use_google_drive: bool
    drive_mount_path: str
    drive_base_dir: str
    remote_comfy_dir: str
    ssh_control_dir: str
    relay_ssh_host: str
    relay_remote_host: str
    relay_remote_user: str
    relay_remote_port: int
    relay_bind_port: int
    relay_key_path: str

    @property
    def auth_enabled(self) -> bool:
        return bool(self.console_password)

    @property
    def effective_comfy_url(self) -> str:
        if self.comfy_public_url:
            return self.comfy_public_url
        return f"http://127.0.0.1:{self.local_port}"

    @property
    def relay_configured(self) -> bool:
        return bool(
            self.relay_ssh_host
            and self.relay_remote_host
            and self.relay_remote_user
            and Path(os.path.expanduser(self.relay_key_path)).is_file()
        )


def load_config() -> AppConfig:
    file_vals = parse_env_file(REPO_ROOT / ".env")
    base_path = _env(file_vals, "CONSOLE_BASE_PATH", "").strip().rstrip("/")
    if base_path and not base_path.startswith("/"):
        base_path = "/" + base_path
    return AppConfig(
        repo_root=REPO_ROOT,
        colab_session=_env(file_vals, "COLAB_SESSION", "dev"),
        colab_ssh_host=_env(file_vals, "COLAB_SSH_HOST", "colab-dev"),
        colab_gpu=_env(file_vals, "COLAB_GPU", "L4"),
        colab_high_mem=_env(file_vals, "COLAB_HIGH_MEM", "false").lower() == "true",
        local_port=int(_env(file_vals, "LOCAL_PORT", "8188")),
        remote_port=int(_env(file_vals, "REMOTE_PORT", "8188")),
        ui_port=int(_env(file_vals, "UI_PORT", "8787")),
        console_password=_env(file_vals, "CONSOLE_PASSWORD", ""),
        console_secret=_env(file_vals, "CONSOLE_SECRET", ""),
        console_base_path=base_path,
        comfy_public_url=_env(file_vals, "COMFY_PUBLIC_URL", ""),
        tunnel_bind_addr=_env(file_vals, "TUNNEL_BIND_ADDR", "127.0.0.1"),
        use_google_drive=_env(file_vals, "USE_GOOGLE_DRIVE", "true").lower() == "true",
        drive_mount_path=_env(file_vals, "DRIVE_MOUNT_PATH", "/content/drive"),
        drive_base_dir=_env(file_vals, "DRIVE_BASE_DIR", "/content/drive/MyDrive/colab-comfyui"),
        remote_comfy_dir=_env(file_vals, "REMOTE_COMFY_DIR", "/content/ComfyUI"),
        ssh_control_dir=_env(file_vals, "SSH_CONTROL_DIR", "/tmp/colab-comfyui-ssh"),
        relay_ssh_host=_env(file_vals, "RELAY_SSH_HOST", ""),
        relay_remote_host=_env(file_vals, "RELAY_REMOTE_HOST", ""),
        relay_remote_user=_env(file_vals, "RELAY_REMOTE_USER", ""),
        relay_remote_port=int(_env(file_vals, "RELAY_REMOTE_PORT", "22")),
        relay_bind_port=int(_env(file_vals, "RELAY_BIND_PORT", "18188")),
        relay_key_path=_env(file_vals, "RELAY_KEY_PATH", "~/.ssh/id_ed25519_colab_relay"),
    )


PRESET_DESCRIPTIONS: dict[str, str] = {
    "flux-schnell": "FLUX.1 Schnell FP8（4步极速生图，T4/L4 均流畅）",
    "flux-dev": "FLUX.1 Dev FP8（20步高画质生图，推荐 L4）",
    "wan22-5b": "Wan 2.2 5B（轻量文生/图生视频，L4 友好）",
    "wan22-i2v-14b": "Wan 2.2 14B FP8（高质量图生视频，推荐 L4/A100）",
}


def load_model_presets() -> list[dict[str, Any]]:
    conf = REPO_ROOT / "config" / "models.conf"
    presets: dict[str, dict[str, Any]] = {}
    if not conf.is_file():
        return []
    for raw in conf.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("|")]
        if len(parts) < 4:
            continue
        name, subdir, filename, url = parts[0], parts[1], parts[2], parts[3]
        if name not in presets:
            presets[name] = {
                "name": name,
                "description": PRESET_DESCRIPTIONS.get(name, f"{name} 模型预设"),
                "files": [],
            }
        presets[name]["files"].append(
            {"subdir": subdir, "filename": filename, "url": url}
        )
    return list(presets.values())
