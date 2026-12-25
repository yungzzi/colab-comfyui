from __future__ import annotations

import asyncio
import json
import os
import re
import signal
import socket
import time
import urllib.request
from collections import deque
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, AsyncIterator

from .config import AppConfig, load_config

os.environ["PATH"] = f"{os.path.expanduser('~/.local/bin')}:{os.environ.get('PATH', '')}"

ANSI_RE = re.compile(r"\x1b\[[0-9;]*[a-zA-Z]")
AUTH_URL_RE = re.compile(r"https://accounts\.google\.com/o/oauth2/[^\s\"'<>]+")


def strip_ansi(text: str) -> str:
    return ANSI_RE.sub("", text)


def now_hms() -> str:
    return datetime.now().strftime("%H:%M:%S")


class LogBus:
    """In-memory ring buffer + live SSE pub/sub for terminal logs."""

    def __init__(self, maxlen: int = 800) -> None:
        self._buffer: deque[dict[str, Any]] = deque(maxlen=maxlen)
        self._subscribers: set[asyncio.Queue[dict[str, Any]]] = set()
        self._seq = 0

    def emit(self, text: str, level: str = "info") -> None:
        cleaned = strip_ansi(text).rstrip("\r\n")
        if not cleaned:
            return
        self._seq += 1
        inferred = level
        if "[ERROR]" in cleaned or "Error:" in cleaned or "Traceback" in cleaned:
            inferred = "error"
        elif "[WARN]" in cleaned or "WARNING" in cleaned or "503" in cleaned or "REQUIRED:" in cleaned:
            inferred = "warn"
        elif "[OK]" in cleaned or "Session READY" in cleaned or "启动成功" in cleaned or "已就绪" in cleaned:
            inferred = "ok"
        entry = {
            "seq": self._seq,
            "ts": now_hms(),
            "level": inferred,
            "text": cleaned,
        }
        self._buffer.append(entry)
        for q in list(self._subscribers):
            try:
                q.put_nowait(entry)
            except asyncio.QueueFull:
                pass

    def clear(self) -> None:
        self._buffer.clear()
        self.emit("[INFO] 日志已清空。", level="info")

    async def subscribe(self) -> AsyncIterator[str]:
        q: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=400)
        backlog = list(self._buffer)
        self._subscribers.add(q)
        try:
            for item in backlog:
                yield f"data: {json.dumps(item, ensure_ascii=False)}\n\n"
            while True:
                try:
                    item = await asyncio.wait_for(q.get(), timeout=15.0)
                    yield f"data: {json.dumps(item, ensure_ascii=False)}\n\n"
                except asyncio.TimeoutError:
                    yield ": ping\n\n"
        finally:
            self._subscribers.discard(q)


@dataclass
class TaskState:
    task_id: str
    action: str
    status: str = "running"  # running | done | failed | cancelled
    started_at: str = field(default_factory=now_hms)
    finished_at: str | None = None
    exit_code: int | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "task_id": self.task_id,
            "action": self.action,
            "status": self.status,
            "started_at": self.started_at,
            "finished_at": self.finished_at,
            "exit_code": self.exit_code,
        }


class ColabManager:
    def __init__(self) -> None:
        self.logs = LogBus()
        self._task_lock = asyncio.Lock()
        self._active_task: TaskState | None = None
        self._active_bg: asyncio.Task[None] | None = None
        self._active_proc: asyncio.subprocess.Process | None = None
        self._cancel_requested = False

        self._pending_auth: dict[str, str] | None = None

        self._tunnel_proc: asyncio.subprocess.Process | None = None
        self._tunnel_reader_task: asyncio.Task[None] | None = None
        self._tunnel_mode: str = "auto"

        # Lightweight cache & lock to prevent spawning concurrent colab CLI processes on low-RAM VPS
        self._status_lock = asyncio.Lock()
        self._usage_cache: dict[str, Any] = {"ts": 0.0, "balance": None, "rate": None, "active_assignments": None}
        self._session_cache: dict[str, Any] = {"ts": 0.0, "active": False}
        self._last_comfy_probe_ts: float = 0.0
        self._last_comfy_stats: dict[str, Any] | None = None

    @property
    def cfg(self) -> AppConfig:
        return load_config()

    def current_task_dict(self) -> dict[str, Any] | None:
        return self._active_task.to_dict() if self._active_task else None

    def is_task_running(self) -> bool:
        return self._active_task is not None and self._active_task.status == "running"

    def _inspect_for_auth(self, line: str) -> None:
        m = AUTH_URL_RE.search(line)
        if m:
            url = m.group(0).rstrip(".,;)")
            self._pending_auth = {
                "url": url,
                "message": "Google Drive 挂载需要授权：请先打开授权页点允许，再点击「我已完成授权，继续执行」。",
                "waiting_enter": "false",
            }
        if "Press Enter" in line or "granted access" in line:
            if self._pending_auth is None:
                self._pending_auth = {
                    "url": "",
                    "message": "检测到终端等待回车确认，请在授权完成后点击「我已完成授权，继续执行」。",
                    "waiting_enter": "true",
                }
            else:
                self._pending_auth["waiting_enter"] = "true"

    async def confirm_auth(self) -> bool:
        proc = self._active_proc
        if proc is None or proc.returncode is not None or proc.stdin is None:
            self._pending_auth = None
            return False
        try:
            proc.stdin.write(b"\n")
            await proc.stdin.drain()
            self._pending_auth = None
            self.logs.emit("[OK] 已向挂载进程发送回车确认，正在继续挂载 Google Drive...", level="ok")
            return True
        except Exception as exc:
            self.logs.emit(f"[ERROR] 发送确认信号失败: {exc}", level="error")
            return False

    def _local_port_open(self, port: int) -> bool:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.4):
                return True
        except OSError:
            return False

    def _probe_comfy_stats(self, port: int) -> dict[str, Any] | None:
        url = f"http://127.0.0.1:{port}/api/system_stats"
        try:
            with urllib.request.urlopen(url, timeout=2.5) as resp:
                if resp.status == 200:
                    return json.loads(resp.read().decode("utf-8"))
        except Exception:
            return None
        return None

    async def _run_capture(self, args: list[str], timeout: float = 15.0) -> tuple[int, str]:
        proc = await asyncio.create_subprocess_exec(
            *args,
            cwd=str(self.cfg.repo_root),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
        )
        try:
            out_bytes, _ = await asyncio.wait_for(proc.communicate(), timeout=timeout)
            return proc.returncode or 0, out_bytes.decode("utf-8", errors="replace")
        except asyncio.TimeoutError:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
            return 124, "command timed out"

    async def _run_step(self, cmd: list[str], label: str) -> int:
        if self._cancel_requested:
            return 130
        self.logs.emit(f"--- {label} ---", level="info")
        self.logs.emit(f"$ {' '.join(cmd)}", level="info")

        env = os.environ.copy()
        env["BROWSER"] = "/bin/true"
        env["PYTHONUNBUFFERED"] = "1"

        proc = await asyncio.create_subprocess_exec(
            *cmd,
            cwd=str(self.cfg.repo_root),
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            env=env,
            start_new_session=True,
        )
        self._active_proc = proc
        self._pending_auth = None
        try:
            assert proc.stdout is not None
            buf = ""
            while True:
                chunk = await proc.stdout.read(1024)
                if not chunk:
                    if buf.strip():
                        self._inspect_for_auth(buf)
                        self.logs.emit(buf)
                    break
                buf += chunk.decode("utf-8", errors="replace")
                while "\n" in buf:
                    line, buf = buf.split("\n", 1)
                    self._inspect_for_auth(line)
                    self.logs.emit(line)
                if buf and ("Press Enter" in buf or "granted access" in buf):
                    self._inspect_for_auth(buf)
                    self.logs.emit(buf)
                    buf = ""
            rc = await proc.wait()
            return rc
        finally:
            self._active_proc = None
            self._pending_auth = None

    async def start_tunnel(self, mode: str = "auto", bind_all: bool = False) -> bool:
        cfg = self.cfg
        resolved_mode = mode
        if resolved_mode == "auto":
            resolved_mode = "relay" if cfg.relay_configured else "direct"

        if self._tunnel_proc and self._tunnel_proc.returncode is None:
            if self._local_port_open(cfg.local_port) and self._tunnel_mode == resolved_mode:
                self.logs.emit(
                    f"[OK] 本地 {cfg.local_port} 隧道已在运行中 ({resolved_mode})。", level="ok"
                )
                return True
            await self.stop_tunnel()

        if self._local_port_open(cfg.local_port):
            self.logs.emit(
                f"[WARN] 端口 {cfg.local_port} 已被外部进程占用，跳过新建隧道。",
                level="warn",
            )
            return True

        cmd = [
            str(cfg.repo_root / "scripts" / "colab-tunnel.sh"),
            "--no-start",
            "--mode",
            resolved_mode,
        ]
        if bind_all or cfg.tunnel_bind_addr == "0.0.0.0":
            cmd.append("--bind-all")

        mode_label = (
            f"SSH 私有高速中转 ({cfg.relay_ssh_host})"
            if resolved_mode == "relay"
            else "Colab 裸 SSH 直连"
        )
        self.logs.emit(f"[INFO] 正在后台建立 8188 访问通道 [{mode_label}] ...")

        proc = await asyncio.create_subprocess_exec(
            *cmd,
            cwd=str(cfg.repo_root),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            start_new_session=True,
        )
        self._tunnel_proc = proc
        self._tunnel_mode = resolved_mode
        self._last_comfy_stats = None
        self._last_comfy_probe_ts = 0.0

        async def _pump() -> None:
            assert proc.stdout is not None
            while True:
                line = await proc.stdout.readline()
                if not line:
                    break
                self.logs.emit(line.decode("utf-8", errors="replace"))

        self._tunnel_reader_task = asyncio.create_task(_pump())

        for _ in range(120):
            if proc.returncode is not None:
                self.logs.emit("[ERROR] SSH 通道意外退出，请检查上方日志。", level="error")
                return False
            if self._local_port_open(cfg.local_port):
                ready_hint = (
                    "请直接点击右上角「打开 ComfyUI ↗」进入。"
                    if cfg.comfy_public_url
                    else f"浏览器可打开 http://127.0.0.1:{cfg.local_port}"
                )
                self.logs.emit(
                    f"[OK] 通道就绪 [{mode_label}]！{ready_hint}",
                    level="ok",
                )
                return True
            await asyncio.sleep(0.5)

        self.logs.emit("[WARN] 通道已拉起但端口探测超时，请稍后刷新状态。", level="warn")
        return False

    async def stop_tunnel(self) -> None:
        proc = self._tunnel_proc
        self._tunnel_proc = None
        self._last_comfy_stats = None
        if proc and proc.returncode is None:
            self.logs.emit("[INFO] 正在关闭托管的本地 SSH 通道...")
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                await asyncio.wait_for(proc.wait(), timeout=4.0)
            except asyncio.TimeoutError:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        if self._tunnel_reader_task and not self._tunnel_reader_task.done():
            self._tunnel_reader_task.cancel()
        self._tunnel_reader_task = None

    async def launch_job(self, action: str, coro_fn) -> TaskState:
        async with self._task_lock:
            if self.is_task_running():
                raise RuntimeError("当前已有后台任务正在执行，请等待完成或先取消。")
            self._cancel_requested = False
            task_state = TaskState(task_id=str(int(time.time())), action=action)
            self._active_task = task_state

            async def _runner() -> None:
                try:
                    rc = await coro_fn()
                    task_state.exit_code = rc
                    if self._cancel_requested:
                        task_state.status = "cancelled"
                        self.logs.emit(f"[WARN] 任务 '{action}' 已取消。", level="warn")
                    elif rc == 0:
                        task_state.status = "done"
                        self.logs.emit(f"[OK] 任务 '{action}' 执行完成！", level="ok")
                    else:
                        task_state.status = "failed"
                        self.logs.emit(
                            f"[ERROR] 任务 '{action}' 执行失败 (exit={rc})。",
                            level="error",
                        )
                except Exception as exc:
                    task_state.exit_code = 1
                    task_state.status = "failed"
                    self.logs.emit(f"[ERROR] 任务异常: {exc}", level="error")
                finally:
                    task_state.finished_at = now_hms()
                    self._pending_auth = None
                    self._usage_cache["ts"] = 0.0
                    self._session_cache["ts"] = 0.0

            self._active_bg = asyncio.create_task(_runner())
            return task_state

    async def cancel_job(self) -> bool:
        if not self.is_task_running():
            return False
        self._cancel_requested = True
        self._pending_auth = None
        proc = self._active_proc
        if proc and proc.returncode is None:
            self.logs.emit("[WARN] 正在中止当前运行中的子进程...", level="warn")
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        return True

    async def start_pipeline(
        self,
        gpu: str,
        high_mem: bool,
        models: list[str],
        use_drive: bool,
        verbose: bool,
        tunnel_mode: str = "auto",
    ) -> TaskState:
        cfg = self.cfg

        async def _run() -> int:
            up_cmd = [str(cfg.repo_root / "scripts" / "colab-up.sh"), "--gpu", gpu]
            if high_mem:
                up_cmd.append("--high-mem")
            if verbose:
                up_cmd.append("--verbose")
            rc = await self._run_step(up_cmd, f"步骤 1/3：启动 Colab 运行时 ({gpu})")
            if rc != 0:
                return rc

            setup_cmd = [
                str(cfg.repo_root / "scripts" / "colab-setup.sh"),
                "--start",
                "--drive" if use_drive else "--no-drive",
            ]
            if models:
                setup_cmd.extend(["--models", ",".join(models)])
            rc = await self._run_step(
                setup_cmd, "步骤 2/3：挂载 Drive / 安装 ComfyUI / 拉取模型并启动服务"
            )
            if rc != 0:
                return rc

            self.logs.emit("--- 步骤 3/3：建立本地 8188 访问通道 ---", level="info")
            ok = await self.start_tunnel(mode=tunnel_mode)
            return 0 if ok else 1

        return await self.launch_job("start_pipeline", _run)

    async def stop_session(
        self, sync: bool = False, to_win: bool = False, all_sessions: bool = False
    ) -> TaskState:
        cfg = self.cfg

        async def _run() -> int:
            await self.stop_tunnel()
            down_cmd = [str(cfg.repo_root / "scripts" / "colab-down.sh")]
            if sync:
                down_cmd.append("--sync")
            if to_win:
                down_cmd.append("--to-win")
            if all_sessions:
                down_cmd.append("--all")
            return await self._run_step(down_cmd, "停止并释放 Colab 会话")

        return await self.launch_job("stop_session", _run)

    async def download_models(
        self,
        presets: list[str],
        custom_url: str = "",
        custom_dir: str = "",
        custom_name: str = "",
    ) -> TaskState:
        cfg = self.cfg

        async def _run() -> int:
            cmd = [str(cfg.repo_root / "scripts" / "colab-models.sh")]
            if custom_url:
                cmd.extend(["--url", custom_url, "--dir", custom_dir or "loras"])
                if custom_name:
                    cmd.extend(["--name", custom_name])
            else:
                cmd.extend(presets)
            return await self._run_step(cmd, "下载模型权重")

        return await self.launch_job("download_models", _run)

    async def get_status(self, deep: bool = False) -> dict[str, Any]:
        cfg = self.cfg
        now = time.time()
        busy = self.is_task_running()

        # Skip spawning extra colab CLI subprocesses while a pipeline/model job is actively running
        # to keep peak memory minimal on lightweight VPS hosts.
        if not busy or deep:
            async with self._status_lock:
                now = time.time()
                if deep or (now - self._usage_cache["ts"] > 30.0):
                    usage_rc, usage_out = await self._run_capture(["colab", "usage"], timeout=12.0)
                    if usage_rc == 0:
                        balance = rate = active_assignments = None
                        m = re.search(r"Current balance:\s*([0-9.]+)", usage_out)
                        if m:
                            balance = float(m.group(1))
                        m = re.search(r"Usage rate:\s*([0-9.]+/hr)", usage_out)
                        if m:
                            rate = m.group(1)
                        m = re.search(r"Active assignments:\s*(\d+)", usage_out)
                        if m:
                            active_assignments = int(m.group(1))
                        self._usage_cache = {
                            "ts": now,
                            "balance": balance,
                            "rate": rate,
                            "active_assignments": active_assignments,
                        }

                if deep or (now - self._session_cache["ts"] > 15.0):
                    status_rc, _ = await self._run_capture(
                        ["colab", "status", "-s", cfg.colab_session], timeout=10.0
                    )
                    self._session_cache = {"ts": now, "active": status_rc == 0}

        session_active = bool(self._session_cache["active"])

        tunnel_managed = (
            self._tunnel_proc is not None and self._tunnel_proc.returncode is None
        )
        port_open = self._local_port_open(cfg.local_port)

        # Only probe 8188/api/system_stats at most every 15s (or on deep refresh) to avoid saturating direct tunnels
        comfy_stats = self._last_comfy_stats
        if not port_open:
            comfy_stats = None
            self._last_comfy_stats = None
        elif deep or self._last_comfy_stats is None or (now - self._last_comfy_probe_ts > 15.0):
            comfy_stats = await asyncio.to_thread(
                self._probe_comfy_stats, cfg.local_port
            )
            self._last_comfy_stats = comfy_stats
            self._last_comfy_probe_ts = now

        gpu_info: dict[str, Any] | None = None
        if comfy_stats and comfy_stats.get("devices"):
            dev = comfy_stats["devices"][0]
            vram_total = dev.get("vram_total", 0)
            vram_free = dev.get("vram_free", 0)
            vram_used = max(0, vram_total - vram_free)
            gpu_info = {
                "name": dev.get("name", "GPU"),
                "vram_used_gb": round(vram_used / (1024**3), 2),
                "vram_total_gb": round(vram_total / (1024**3), 2),
            }

        remote_detail: dict[str, Any] | None = None
        if deep and session_active and not self.is_task_running():
            rc, out = await self._run_capture(
                [str(cfg.repo_root / "scripts" / "colab-status.sh"), "--no-usage"],
                timeout=15.0,
            )
            if rc == 0:
                remote_detail = {"raw": strip_ansi(out)}

        return {
            "session_name": cfg.colab_session,
            "session_active": session_active,
            "usage": {
                "balance": self._usage_cache["balance"],
                "rate": self._usage_cache["rate"],
                "active_assignments": self._usage_cache["active_assignments"],
            },
            "tunnel": {
                "managed": tunnel_managed,
                "mode": self._tunnel_mode if tunnel_managed else ("relay" if cfg.relay_configured else "direct"),
                "port_open": port_open,
                "local_port": cfg.local_port,
                "url": cfg.effective_comfy_url,
            },
            "comfy_ready": comfy_stats is not None,
            "gpu": gpu_info,
            "task": self.current_task_dict(),
            "pending_auth": self._pending_auth,
            "remote_detail": remote_detail,
        }

    async def shutdown(self) -> None:
        await self.cancel_job()
        await self.stop_tunnel()
