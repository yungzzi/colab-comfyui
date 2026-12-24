from __future__ import annotations

from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel, Field

from .config import load_config, load_model_presets
from .manager import ColabManager

STATIC_DIR = Path(__file__).resolve().parent / "static"
manager = ColabManager()


@asynccontextmanager
async def lifespan(_app: FastAPI):
    cfg = load_config()
    mode_hint = (
        f"SSH 私有高速中转 ({cfg.relay_ssh_host} -> 127.0.0.1:{cfg.relay_bind_port})"
        if cfg.relay_configured
        else "Colab 裸 SSH 直连"
    )
    manager.logs.emit(f"[INFO] Colab ComfyUI 控制台已启动，默认通道: {mode_hint}", level="ok")
    yield
    await manager.shutdown()


app = FastAPI(title="Colab ComfyUI Console", version="0.3.0", lifespan=lifespan)


class StartRequest(BaseModel):
    gpu: str = Field(default="L4")
    high_mem: bool = Field(default=False)
    models: list[str] = Field(default_factory=list)
    use_drive: bool = Field(default=True)
    verbose: bool = Field(default=False)
    tunnel_mode: str = Field(default="auto")


class StopRequest(BaseModel):
    sync: bool = Field(default=False)
    to_win: bool = Field(default=False)
    all_sessions: bool = Field(default=False)


class ModelsRequest(BaseModel):
    presets: list[str] = Field(default_factory=list)
    custom_url: str = Field(default="")
    custom_dir: str = Field(default="loras")
    custom_name: str = Field(default="")


class TunnelRequest(BaseModel):
    mode: str = Field(default="auto")


@app.get("/")
async def index() -> FileResponse:
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/api/config")
async def get_config() -> dict[str, Any]:
    cfg = load_config()
    return {
        "session": cfg.colab_session,
        "ssh_host": cfg.colab_ssh_host,
        "default_gpu": cfg.colab_gpu,
        "default_high_mem": cfg.colab_high_mem,
        "local_port": cfg.local_port,
        "ui_port": cfg.ui_port,
        "use_google_drive": cfg.use_google_drive,
        "drive_base_dir": cfg.drive_base_dir,
        "relay_configured": cfg.relay_configured,
        "relay_ssh_host": cfg.relay_ssh_host,
        "relay_bind_port": cfg.relay_bind_port,
        "gpu_options": [
            {"id": "L4", "label": "L4 (24GB · 性价比主力)", "gpu": "L4", "high_mem": False},
            {"id": "T4_HM", "label": "T4 + 高内存 (16GB · 最易分到)", "gpu": "T4", "high_mem": True},
            {"id": "A100", "label": "A100 (40GB · 高性能)", "gpu": "A100", "high_mem": False},
            {"id": "A100_HM", "label": "A100 + 高内存 (40GB/80GB)", "gpu": "A100", "high_mem": True},
        ],
        "model_presets": load_model_presets(),
    }


@app.get("/api/status")
async def get_status(deep: bool = False) -> dict[str, Any]:
    return await manager.get_status(deep=deep)


@app.post("/api/start")
async def start_pipeline(req: StartRequest) -> dict[str, Any]:
    try:
        task = await manager.start_pipeline(
            gpu=req.gpu,
            high_mem=req.high_mem,
            models=req.models,
            use_drive=req.use_drive,
            verbose=req.verbose,
            tunnel_mode=req.tunnel_mode,
        )
        return {"ok": True, "task": task.to_dict()}
    except RuntimeError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc


@app.post("/api/stop")
async def stop_session(req: StopRequest) -> dict[str, Any]:
    try:
        task = await manager.stop_session(
            sync=req.sync, to_win=req.to_win, all_sessions=req.all_sessions
        )
        return {"ok": True, "task": task.to_dict()}
    except RuntimeError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc


@app.post("/api/models")
async def download_models(req: ModelsRequest) -> dict[str, Any]:
    if not req.custom_url and not req.presets:
        raise HTTPException(status_code=400, detail="请至少选择一个预设或填写模型 URL。")
    try:
        task = await manager.download_models(
            presets=req.presets,
            custom_url=req.custom_url.strip(),
            custom_dir=req.custom_dir.strip() or "loras",
            custom_name=req.custom_name.strip(),
        )
        return {"ok": True, "task": task.to_dict()}
    except RuntimeError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc


@app.post("/api/tunnel/start")
async def start_tunnel(req: TunnelRequest | None = None) -> dict[str, Any]:
    mode = req.mode if req else "auto"
    ok = await manager.start_tunnel(mode=mode)
    return {"ok": ok}


@app.post("/api/tunnel/stop")
async def stop_tunnel() -> dict[str, Any]:
    await manager.stop_tunnel()
    return {"ok": True}


@app.post("/api/task/cancel")
async def cancel_task() -> dict[str, Any]:
    cancelled = await manager.cancel_job()
    return {"ok": cancelled}


@app.post("/api/task/confirm-auth")
async def confirm_auth() -> dict[str, Any]:
    ok = await manager.confirm_auth()
    if not ok:
        raise HTTPException(status_code=400, detail="当前没有等待授权确认的任务。")
    return {"ok": True}


@app.post("/api/logs/clear")
async def clear_logs() -> dict[str, Any]:
    manager.logs.clear()
    return {"ok": True}


@app.get("/api/logs/stream")
async def stream_logs() -> StreamingResponse:
    return StreamingResponse(
        manager.logs.subscribe(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",
        },
    )
