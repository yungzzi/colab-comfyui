from __future__ import annotations

from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, FastAPI, HTTPException, Request, Response
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse, StreamingResponse
from pydantic import BaseModel, Field

from .auth import (
    COOKIE_NAME,
    SESSION_TTL_SECONDS,
    check_password,
    clear_failures,
    client_ip,
    is_rate_limited,
    issue_session_token,
    record_failure,
    verify_session_token,
)
from .config import load_config, load_model_presets
from .manager import ColabManager

STATIC_DIR = Path(__file__).resolve().parent / "static"
manager = ColabManager()
startup_cfg = load_config()
BASE_PATH = startup_cfg.console_base_path  # "" locally or "/console" behind Azure Nginx


@asynccontextmanager
async def lifespan(_app: FastAPI):
    cfg = load_config()
    mode_hint = (
        f"SSH 私有高速中转 ({cfg.relay_ssh_host} -> 127.0.0.1:{cfg.relay_bind_port})"
        if cfg.relay_configured
        else "Colab 裸 SSH 直连"
    )
    auth_hint = "已开启密码鉴权" if cfg.auth_enabled else "本地免密模式"
    manager.logs.emit(
        f"[INFO] Colab ComfyUI 控制台已启动 ({auth_hint}，默认通道: {mode_hint})",
        level="ok",
    )
    yield
    await manager.shutdown()


app = FastAPI(
    title="Colab ComfyUI Console",
    version="0.4.0",
    lifespan=lifespan,
    docs_url=f"{BASE_PATH}/docs" if not startup_cfg.auth_enabled else None,
    redoc_url=None,
    openapi_url=f"{BASE_PATH}/openapi.json" if not startup_cfg.auth_enabled else None,
)


@app.middleware("http")
async def auth_middleware(request: Request, call_next):
    cfg = load_config()
    if not cfg.auth_enabled:
        return await call_next(request)

    path = request.url.path
    public_paths = {
        f"{BASE_PATH}/login",
        f"{BASE_PATH}/login/",
        f"{BASE_PATH}/api/auth/login",
        f"{BASE_PATH}/api/auth/logout",
        f"{BASE_PATH}/api/auth/check",
    }
    if path in public_paths:
        return await call_next(request)

    token = request.cookies.get(COOKIE_NAME)
    if verify_session_token(cfg, token):
        return await call_next(request)

    if path.startswith(f"{BASE_PATH}/api/"):
        return JSONResponse(status_code=401, content={"detail": "未登录或会话已过期"})

    next_target = quote(path or (f"{BASE_PATH}/" if BASE_PATH else "/"), safe="/")
    return RedirectResponse(url=f"{BASE_PATH}/login?next={next_target}", status_code=302)


router = APIRouter(prefix=BASE_PATH)


class LoginRequest(BaseModel):
    password: str = Field(default="")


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


@router.get("/login")
async def login_page() -> FileResponse:
    return FileResponse(STATIC_DIR / "login.html")


@router.post("/api/auth/login")
async def auth_login(req: LoginRequest, request: Request, response: Response) -> dict[str, Any]:
    cfg = load_config()
    if not cfg.auth_enabled:
        return {"ok": True, "auth_enabled": False}
    ip = client_ip(request)
    if is_rate_limited(ip):
        raise HTTPException(status_code=429, detail="尝试次数过多，请 5 分钟后再试。")
    if not check_password(cfg, req.password):
        record_failure(ip)
        raise HTTPException(status_code=401, detail="密码错误。")
    clear_failures(ip)
    token = issue_session_token(cfg)
    is_https = (
        request.url.scheme == "https"
        or request.headers.get("x-forwarded-proto", "").lower() == "https"
    )
    response.set_cookie(
        key=COOKIE_NAME,
        value=token,
        max_age=SESSION_TTL_SECONDS,
        path="/",
        httponly=True,
        samesite="lax",
        secure=is_https,
    )
    return {"ok": True}


@router.post("/api/auth/logout")
async def auth_logout(response: Response) -> dict[str, Any]:
    response.delete_cookie(key=COOKIE_NAME, path="/")
    return {"ok": True}


@router.get("/api/auth/check")
async def auth_check(request: Request) -> Response:
    cfg = load_config()
    token = request.cookies.get(COOKIE_NAME)
    if verify_session_token(cfg, token):
        return Response(status_code=200)
    return Response(status_code=401)


@router.get("/")
async def index() -> FileResponse:
    return FileResponse(STATIC_DIR / "index.html")


@router.get("/api/config")
async def get_config() -> dict[str, Any]:
    cfg = load_config()
    return {
        "session": cfg.colab_session,
        "ssh_host": cfg.colab_ssh_host,
        "default_gpu": cfg.colab_gpu,
        "default_high_mem": cfg.colab_high_mem,
        "local_port": cfg.local_port,
        "ui_port": cfg.ui_port,
        "base_path": cfg.console_base_path,
        "comfy_url": cfg.effective_comfy_url,
        "auth_enabled": cfg.auth_enabled,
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


@router.get("/api/status")
async def get_status(deep: bool = False) -> dict[str, Any]:
    return await manager.get_status(deep=deep)


@router.post("/api/start")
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


@router.post("/api/stop")
async def stop_session(req: StopRequest) -> dict[str, Any]:
    try:
        task = await manager.stop_session(
            sync=req.sync, to_win=req.to_win, all_sessions=req.all_sessions
        )
        return {"ok": True, "task": task.to_dict()}
    except RuntimeError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc


@router.post("/api/models")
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


@router.post("/api/tunnel/start")
async def start_tunnel(req: TunnelRequest | None = None) -> dict[str, Any]:
    mode = req.mode if req else "auto"
    ok = await manager.start_tunnel(mode=mode)
    return {"ok": ok}


@router.post("/api/tunnel/stop")
async def stop_tunnel() -> dict[str, Any]:
    await manager.stop_tunnel()
    return {"ok": True}


@router.post("/api/task/cancel")
async def cancel_task() -> dict[str, Any]:
    cancelled = await manager.cancel_job()
    return {"ok": cancelled}


@router.post("/api/task/confirm-auth")
async def confirm_auth() -> dict[str, Any]:
    ok = await manager.confirm_auth()
    if not ok:
        raise HTTPException(status_code=400, detail="当前没有等待授权确认的任务。")
    return {"ok": True}


@router.post("/api/logs/clear")
async def clear_logs() -> dict[str, Any]:
    manager.logs.clear()
    return {"ok": True}


@router.get("/api/logs/stream")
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


app.include_router(router)

if BASE_PATH:
    @app.get(BASE_PATH)
    async def redirect_base_slash() -> RedirectResponse:
        return RedirectResponse(url=f"{BASE_PATH}/", status_code=302)
