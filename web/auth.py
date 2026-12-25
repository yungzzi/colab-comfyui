from __future__ import annotations

import hashlib
import hmac
import secrets
import time
from collections import defaultdict, deque

from fastapi import Request

from .config import AppConfig

COOKIE_NAME = "colab_comfy_session"
SESSION_TTL_SECONDS = 7 * 24 * 3600  # 7 days
MAX_FAILURES = 10
WINDOW_SECONDS = 300

_EPHEMERAL_SECRET = secrets.token_hex(32)
_FAILED_LOGINS: dict[str, deque[float]] = defaultdict(deque)


def _signing_key(cfg: AppConfig) -> bytes:
    if cfg.console_secret:
        return cfg.console_secret.encode("utf-8")
    # Derive deterministic fallback from password + process secret if CONSOLE_SECRET unset
    seed = f"{cfg.console_password}:{_EPHEMERAL_SECRET}".encode("utf-8")
    return hashlib.sha256(seed).digest()


def issue_session_token(cfg: AppConfig, ttl: int = SESSION_TTL_SECONDS) -> str:
    exp = int(time.time()) + ttl
    payload = f"ok.{exp}"
    sig = hmac.new(_signing_key(cfg), payload.encode("utf-8"), hashlib.sha256).hexdigest()
    return f"{payload}.{sig}"


def verify_session_token(cfg: AppConfig, token: str | None) -> bool:
    if not cfg.auth_enabled:
        return True
    if not token:
        return False
    parts = token.split(".")
    if len(parts) != 3 or parts[0] != "ok":
        return False
    try:
        exp = int(parts[1])
    except ValueError:
        return False
    if exp < int(time.time()):
        return False
    payload = f"{parts[0]}.{parts[1]}"
    expected = hmac.new(_signing_key(cfg), payload.encode("utf-8"), hashlib.sha256).hexdigest()
    return hmac.compare_digest(parts[2], expected)


def client_ip(request: Request) -> str:
    xff = request.headers.get("x-forwarded-for", "")
    if xff:
        return xff.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def is_rate_limited(ip: str) -> bool:
    now = time.time()
    q = _FAILED_LOGINS[ip]
    while q and now - q[0] > WINDOW_SECONDS:
        q.popleft()
    return len(q) >= MAX_FAILURES


def record_failure(ip: str) -> None:
    _FAILED_LOGINS[ip].append(time.time())


def clear_failures(ip: str) -> None:
    _FAILED_LOGINS.pop(ip, None)


def check_password(cfg: AppConfig, candidate: str) -> bool:
    if not cfg.auth_enabled:
        return True
    return hmac.compare_digest(candidate.encode("utf-8"), cfg.console_password.encode("utf-8"))
