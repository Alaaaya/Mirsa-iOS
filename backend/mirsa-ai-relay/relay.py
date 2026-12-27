#!/usr/bin/env python3
"""Mirsa AI relay: owner-only admin controls with strict server-side authorization.

Standard library only (http.server + sqlite3 + hashlib/hmac/secrets).

Security model
--------------
* Every HTTP request and every WebSocket frame must carry a Bearer device/session
  token.  Only the SHA-256 hash of a token is stored; the presented token is
  hashed and compared in constant time (hmac.compare_digest).  Missing, unknown
  or revoked tokens -> 401 Unauthorized (JSON-RPC -32001 over WebSocket).
* Roles are derived ONLY on the server: an authenticated account is ``owner``
  when its account id matches MIRSA_AI_OWNER_ACCOUNT_ID (or its email matches
  MIRSA_AI_OWNER_EMAIL), otherwise ``user``.  Client supplied hints such as
  ``X-Role: owner``, ``isOwner: true``, ``role`` or another ``accountId`` in the
  body/headers are ignored for authorization.
* Fail-closed: when neither owner variable is configured, NO account is owner
  and every admin endpoint answers 403 Forbidden.
* Admin routes are re-checked (token looked up, role re-derived) on every single
  request / WebSocket frame, so a revoked token is rejected immediately.
* Regular users can only chat (no tool payloads), read their own session and
  disconnect their own device.  Admin endpoints, tool execution, audit, token
  management and relay config are owner-only.
* Every denied 401/403 attempt and every owner admin action is written to an
  SQLite audit log with timestamp, caller id, route, action and result.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import struct
import sys
import threading
import time
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
import urllib.request

MAX_BODY_BYTES = 64 * 1024
MAX_MESSAGE_CHARS = 4000
MAX_WS_FRAME_BYTES = 64 * 1024
TOKEN_PREFIX = "mkai_"
SERVICE_NAME = "mirsa-ai-relay"
SERVICE_VERSION = "1.0.0"
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
ADMIN = "/v1/mirsa-ai/admin"
WS_PATH = "/v1/mirsa-ai/ws"

# Keys that would ask the relay to run a tool / MCP call.  A regular user may
# never send these; the chat endpoint refuses them with 403 and logs the attempt.
TOOLISH_KEYS = (
    "tool", "tools", "tool_call", "tool_calls", "toolCall", "toolCalls",
    "function_call", "function_calls", "functions", "mcp", "method", "execute",
)

OWNER_RPC_PREFIXES = ("admin.", "audit.", "tokens.", "config.")

# Optional test-environment DeepSeek Flash adapter (text-only, stateless, no tools).
# Every value comes from the server environment; the key is never logged, audited
# or echoed back in a response.  Without DEEPSEEK_API_KEY the adapter answers with
# a calm Arabic fallback message instead of a stub or raw provider error.
DEEPSEEK_DEFAULT_BASE_URL = "https://api.deepseek.com/v1/chat/completions"
DEEPSEEK_DEFAULT_MODEL = "deepseek-flash"
DEEPSEEK_DEFAULT_TIMEOUT = 15.0
DEEPSEEK_MAX_MESSAGE_CHARS = 4000
DEEPSEEK_MAX_REPLY_CHARS = 8000
DEEPSEEK_MAX_RESPONSE_BYTES = 256 * 1024
DEEPSEEK_SYSTEM_PROMPT = "أنت مساعد مرسى. أجب بنص عادي فقط بلغة المستخدم، باختصار ووضوح، ولا تنفّذ أدوات."
DEEPSEEK_UNAVAILABLE_REPLY = "تعذّر الاتصال بخدمة المحادثة حالياً. جرّب مرة ثانية بعد قليل."
CHAT_RATE_LIMIT_DEFAULT = 30
CHAT_RATE_WINDOW_DEFAULT = 60.0

DEFAULT_CONFIG = {
    "enabled": True,
    "killSwitch": False,
    "relayUrl": "",
    "model": "stub",
    "updatedAt": None,
    "updatedBy": None,
}

KNOWN_TOOLS = {
    "echo": "Return the given arguments unchanged.",
    "time": "Return the server UTC time.",
    "list_tools": "List tools known to the relay.",
}


def sha256_hex(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def _header(headers, name: str) -> str | None:
    """Case-insensitive header lookup on a plain dict."""
    if not headers:
        return None
    target = name.lower()
    for key, value in headers.items():
        if str(key).lower() == target:
            return value
    return None


def iso_utc(ts: float) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def new_secret() -> str:
    return TOKEN_PREFIX + secrets.token_urlsafe(32)


class DeepSeekUnavailable(Exception):
    """Provider failure. Carries no detail so nothing sensitive can leak."""


@dataclass(frozen=True)
class DeepSeekConfig:
    """Server-side configuration for the optional DeepSeek Flash chat adapter."""

    api_key: str = ""
    model: str = DEEPSEEK_DEFAULT_MODEL
    base_url: str = DEEPSEEK_DEFAULT_BASE_URL
    timeout: float = DEEPSEEK_DEFAULT_TIMEOUT
    max_message_chars: int = DEEPSEEK_MAX_MESSAGE_CHARS
    rate_limit: int = CHAT_RATE_LIMIT_DEFAULT
    rate_window: float = CHAT_RATE_WINDOW_DEFAULT
    # Test-only escape hatch for a loopback mock server; env loading never sets it.
    allow_insecure_loopback: bool = False

    def url_valid(self) -> bool:
        try:
            parsed = urlparse(self.base_url)
        except ValueError:
            return False
        if parsed.username is not None or parsed.password is not None or parsed.fragment:
            return False
        host = parsed.hostname or ""
        if parsed.scheme == "https":
            return bool(host)
        if self.allow_insecure_loopback and parsed.scheme == "http" and host in ("127.0.0.1", "localhost", "::1"):
            return True
        return False

    def usable(self) -> bool:
        return bool(self.api_key) and self.url_valid()

    @classmethod
    def from_env(cls, env=None) -> "DeepSeekConfig":
        env = os.environ if env is None else env

        def number(name, default, cast, minimum, maximum):
            raw = env.get(name)
            if raw is None or str(raw).strip() == "":
                return default
            try:
                value = cast(str(raw).strip())
            except (TypeError, ValueError):
                return default
            if value < minimum or value > maximum:
                return default
            return value

        model = str(env.get("DEEPSEEK_MODEL") or "").strip() or DEEPSEEK_DEFAULT_MODEL
        base_url = str(env.get("DEEPSEEK_BASE_URL") or "").strip() or DEEPSEEK_DEFAULT_BASE_URL
        return cls(
            api_key=str(env.get("DEEPSEEK_API_KEY") or "").strip(),
            model=model[:120],
            base_url=base_url[:512],
            timeout=number("DEEPSEEK_TIMEOUT_SECONDS", DEEPSEEK_DEFAULT_TIMEOUT, float, 1.0, 120.0),
            max_message_chars=number("DEEPSEEK_MAX_MESSAGE_CHARS", DEEPSEEK_MAX_MESSAGE_CHARS, int, 1, MAX_MESSAGE_CHARS),
            rate_limit=number("DEEPSEEK_RATE_LIMIT", CHAT_RATE_LIMIT_DEFAULT, int, 1, 10000),
            rate_window=number("DEEPSEEK_RATE_WINDOW_SECONDS", CHAT_RATE_WINDOW_DEFAULT, float, 1.0, 86400.0),
        )


def call_deepseek_chat(config: DeepSeekConfig, message: str) -> str:
    """Single-turn, text-only DeepSeek Flash request.

    The body carries ONLY model, stream=false and two messages (short system +
    current user message).  It never sends tools, tool_choice, functions or
    function_call, so the provider cannot ask the relay to execute anything.
    """
    if not config.usable():
        raise DeepSeekUnavailable()
    body = {
        "model": config.model,
        "messages": [
            {"role": "system", "content": DEEPSEEK_SYSTEM_PROMPT},
            {"role": "user", "content": message},
        ],
        "stream": False,
    }
    request = urllib.request.Request(
        config.base_url,
        data=json.dumps(body).encode("utf-8"),
        method="POST",
        headers={
            "Authorization": "Bearer " + config.api_key,
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=config.timeout) as response:
            status = getattr(response, "status", 200)
            raw = response.read(DEEPSEEK_MAX_RESPONSE_BYTES + 1)
    except Exception:
        raise DeepSeekUnavailable() from None
    if status != 200 or len(raw) > DEEPSEEK_MAX_RESPONSE_BYTES:
        raise DeepSeekUnavailable()
    try:
        payload = json.loads(raw.decode("utf-8"))
        content = payload["choices"][0]["message"]["content"]
    except Exception:
        raise DeepSeekUnavailable() from None
    if not isinstance(content, str):
        raise DeepSeekUnavailable()
    reply = content.strip()
    if not reply:
        raise DeepSeekUnavailable()
    return reply[:DEEPSEEK_MAX_REPLY_CHARS]


def is_toolish_payload(obj) -> bool:
    """True when a JSON object tries to smuggle a tool/MCP call."""
    if isinstance(obj, dict):
        lower = {str(k).lower(): v for k, v in obj.items()}
        for key in TOOLISH_KEYS:
            if key.lower() in lower:
                return True
        return any(is_toolish_payload(v) for v in obj.values())
    if isinstance(obj, list):
        return any(is_toolish_payload(v) for v in obj)
    return False


@dataclass(frozen=True)
class Principal:
    account_id: str
    device_id: str
    token_id: str
    role: str  # "owner" | "user"
    account_email: str | None = None


class RelayStore:
    """SQLite persistence: tokens (hash only), devices, config, audit."""

    def __init__(self, db_path: str):
        self.db_path = db_path
        self._lock = threading.Lock()
        self.init_schema()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.db_path, timeout=10)
        conn.row_factory = sqlite3.Row
        return conn

    def init_schema(self) -> None:
        with self._lock, self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS tokens (
                    id TEXT PRIMARY KEY,
                    account_id TEXT NOT NULL,
                    account_email TEXT,
                    device_id TEXT NOT NULL,
                    label TEXT NOT NULL DEFAULT '',
                    token_hash TEXT NOT NULL UNIQUE,
                    created_at REAL NOT NULL,
                    last_used_at REAL,
                    revoked_at REAL
                );
                CREATE TABLE IF NOT EXISTS devices (
                    device_id TEXT PRIMARY KEY,
                    account_id TEXT NOT NULL,
                    connected INTEGER NOT NULL DEFAULT 1,
                    disconnected_at REAL,
                    last_seen_at REAL
                );
                CREATE TABLE IF NOT EXISTS config (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS audit (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts REAL NOT NULL,
                    account_id TEXT,
                    device_id TEXT,
                    role TEXT,
                    method TEXT NOT NULL,
                    route TEXT NOT NULL,
                    action TEXT NOT NULL,
                    result TEXT NOT NULL,
                    status INTEGER NOT NULL,
                    detail TEXT
                );
                """
            )

    # -- tokens -----------------------------------------------------------

    def create_token(self, account_id: str, device_id: str, label: str, now: float,
                     account_email: str | None = None) -> tuple[dict, str]:
        token_id = "tok_" + uuid.uuid4().hex[:16]
        secret = new_secret()
        digest = sha256_hex(secret)
        with self._lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO tokens (id, account_id, account_email, device_id, label, token_hash, created_at)"
                " VALUES (?, ?, ?, ?, ?, ?, ?)",
                (token_id, account_id, account_email, device_id, label, digest, now),
            )
        meta = {
            "id": token_id, "accountId": account_id, "accountEmail": account_email,
            "deviceId": device_id, "label": label, "createdAt": iso_utc(now),
            "lastUsedAt": None, "revokedAt": None, "active": True,
        }
        return meta, secret

    @staticmethod
    def _token_meta(row: sqlite3.Row) -> dict:
        return {
            "id": row["id"],
            "accountId": row["account_id"],
            "accountEmail": row["account_email"],
            "deviceId": row["device_id"],
            "label": row["label"],
            "createdAt": iso_utc(row["created_at"]) if row["created_at"] else None,
            "lastUsedAt": iso_utc(row["last_used_at"]) if row["last_used_at"] else None,
            "revokedAt": iso_utc(row["revoked_at"]) if row["revoked_at"] else None,
            "active": row["revoked_at"] is None,
        }

    def list_tokens(self) -> list[dict]:
        with self._lock, self._connect() as conn:
            rows = conn.execute("SELECT * FROM tokens ORDER BY created_at DESC").fetchall()
        return [self._token_meta(r) for r in rows]

    def find_token_by_hash(self, digest: str) -> dict | None:
        with self._lock, self._connect() as conn:
            row = conn.execute("SELECT * FROM tokens WHERE token_hash = ?", (digest,)).fetchone()
        if row is None:
            return None
        if not hmac.compare_digest(str(row["token_hash"]), digest):
            return None
        return dict(row)

    def touch_token(self, token_id: str, now: float) -> None:
        with self._lock, self._connect() as conn:
            conn.execute("UPDATE tokens SET last_used_at = ? WHERE id = ?", (now, token_id))

    def revoke_token(self, token_id: str, now: float) -> dict | None:
        with self._lock, self._connect() as conn:
            row = conn.execute("SELECT * FROM tokens WHERE id = ?", (token_id,)).fetchone()
            if row is None:
                return None
            if row["revoked_at"] is None:
                conn.execute("UPDATE tokens SET revoked_at = ? WHERE id = ?", (now, token_id))
                row = conn.execute("SELECT * FROM tokens WHERE id = ?", (token_id,)).fetchone()
        return self._token_meta(row)

    # -- devices ----------------------------------------------------------

    def ensure_device(self, account_id: str, device_id: str, now: float) -> dict:
        with self._lock, self._connect() as conn:
            conn.execute(
                "INSERT OR IGNORE INTO devices (device_id, account_id, connected, last_seen_at)"
                " VALUES (?, ?, 1, ?)",
                (device_id, account_id, now),
            )
            conn.execute("UPDATE devices SET last_seen_at = ? WHERE device_id = ?", (now, device_id))
            row = conn.execute("SELECT * FROM devices WHERE device_id = ?", (device_id,)).fetchone()
        return dict(row)

    def get_device(self, device_id: str) -> dict | None:
        with self._lock, self._connect() as conn:
            row = conn.execute("SELECT * FROM devices WHERE device_id = ?", (device_id,)).fetchone()
        return dict(row) if row else None

    def set_device_connected(self, account_id: str, device_id: str, connected: bool, now: float) -> None:
        with self._lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO devices (device_id, account_id, connected, disconnected_at, last_seen_at)"
                " VALUES (?, ?, ?, ?, ?)"
                " ON CONFLICT(device_id) DO UPDATE SET connected = excluded.connected,"
                " disconnected_at = excluded.disconnected_at, last_seen_at = excluded.last_seen_at",
                (device_id, account_id, 1 if connected else 0, None if connected else now, now),
            )

    # -- config -----------------------------------------------------------

    def get_config(self) -> dict:
        with self._lock, self._connect() as conn:
            row = conn.execute("SELECT value FROM config WHERE key = 'relay'").fetchone()
        merged = dict(DEFAULT_CONFIG)
        if row is not None:
            try:
                stored = json.loads(row["value"])
            except ValueError:
                stored = {}
            if isinstance(stored, dict):
                merged.update({k: v for k, v in stored.items() if k in DEFAULT_CONFIG or k in ("updatedAt", "updatedBy")})
        return merged

    def save_config(self, config: dict) -> None:
        with self._lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO config (key, value) VALUES ('relay', ?)"
                " ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (json.dumps(config, sort_keys=True),),
            )

    # -- audit ------------------------------------------------------------

    def add_audit(self, *, ts: float, account_id: str | None, device_id: str | None, role: str | None,
                  method: str, route: str, action: str, result: str, status: int, detail: str | None) -> None:
        with self._lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO audit (ts, account_id, device_id, role, method, route, action, result, status, detail)"
                " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (ts, account_id, device_id, role, method, route, action, result, status, detail),
            )

    def list_audit(self, limit: int = 100) -> list[dict]:
        limit = max(1, min(int(limit), 500))
        with self._lock, self._connect() as conn:
            rows = conn.execute("SELECT * FROM audit ORDER BY id DESC LIMIT ?", (limit,)).fetchall()
        return [
            {
                "id": r["id"],
                "timestamp": iso_utc(r["ts"]),
                "timeMs": int(r["ts"] * 1000),
                "accountId": r["account_id"],
                "deviceId": r["device_id"],
                "role": r["role"],
                "method": r["method"],
                "route": r["route"],
                "action": r["action"],
                "result": r["result"],
                "status": r["status"],
                "detail": r["detail"],
            }
            for r in rows
        ]


class RelayApp:
    """Authorization + routing.  Holds no per-request state."""

    def __init__(self, store: RelayStore, *, owner_account_id: str = "", owner_email: str = "",
                 owner_token_hash: str = "", clock=time.time, chat_hook=None,
                 deepseek: "DeepSeekConfig | None" = None,
                 chat_rate_limit: "int | None" = None, chat_rate_window: "float | None" = None):
        self.store = store
        self.owner_account_id = (owner_account_id or "").strip()
        self.owner_email = (owner_email or "").strip().lower()
        self.owner_token_hash = (owner_token_hash or "").strip().lower()
        self.clock = clock
        self.chat_hook = chat_hook  # optional callable(message: str, role: str) -> str
        self.deepseek = deepseek
        self.max_message_chars = min(
            MAX_MESSAGE_CHARS, deepseek.max_message_chars if deepseek is not None else MAX_MESSAGE_CHARS)
        self.chat_rate_limit = int(chat_rate_limit if chat_rate_limit is not None else (
            deepseek.rate_limit if deepseek is not None else CHAT_RATE_LIMIT_DEFAULT))
        self.chat_rate_window = float(chat_rate_window if chat_rate_window is not None else (
            deepseek.rate_window if deepseek is not None else CHAT_RATE_WINDOW_DEFAULT))
        self._chat_rate_lock = threading.Lock()
        self._chat_rate_events: dict = {}

    # -- per account/device chat rate limit -------------------------------

    def _allow_chat_request(self, principal: Principal, now: float) -> bool:
        key = (principal.account_id, principal.device_id)
        window = self.chat_rate_window
        with self._chat_rate_lock:
            events = [t for t in self._chat_rate_events.get(key, []) if now - t < window]
            if len(events) >= self.chat_rate_limit:
                self._chat_rate_events[key] = events
                return False
            events.append(now)
            self._chat_rate_events[key] = events
            return True

    # -- role derivation (server-only, fail closed) -----------------------

    def owner_configured(self) -> bool:
        return bool(self.owner_account_id or self.owner_email)

    def role_for(self, account_id: str, account_email: str | None = None) -> str:
        if not self.owner_configured():
            return "user"
        if self.owner_account_id and account_id and hmac.compare_digest(account_id, self.owner_account_id):
            return "owner"
        if self.owner_email and account_email and hmac.compare_digest(account_email.lower(), self.owner_email):
            return "owner"
        return "user"

    def authenticate(self, authorization: str | None) -> Principal | None:
        if not authorization or not isinstance(authorization, str):
            return None
        parts = authorization.strip().split(" ", 1)
        if len(parts) != 2 or parts[0] != "Bearer":
            return None
        secret = parts[1].strip()
        if not (16 <= len(secret) <= 512):
            return None
        digest = sha256_hex(secret)
        # Static owner device token supplied through the environment (hash only).
        if (self.owner_configured() and len(self.owner_token_hash) == 64
                and hmac.compare_digest(digest, self.owner_token_hash)):
            account_id = self.owner_account_id or self.owner_email
            return Principal(account_id=account_id, device_id="owner-env-device",
                             token_id="env-owner-token", role="owner",
                             account_email=self.owner_email or None)
        row = self.store.find_token_by_hash(digest)
        if row is None or row["revoked_at"] is not None:
            return None
        role = self.role_for(row["account_id"], row["account_email"])
        return Principal(account_id=row["account_id"], device_id=row["device_id"],
                         token_id=row["id"], role=role, account_email=row["account_email"])

    def remember_principal(self, principal: Principal, now: float) -> None:
        if principal.token_id != "env-owner-token":
            self.store.touch_token(principal.token_id, now)
        self.store.ensure_device(principal.account_id, principal.device_id, now)

    # -- audit helpers ----------------------------------------------------

    def audit(self, principal: Principal | None, method: str, route: str, action: str, result: str,
              status: int, detail: str | None, now: float | None = None) -> None:
        self.store.add_audit(
            ts=self.clock() if now is None else now,
            account_id=principal.account_id if principal else "anonymous",
            device_id=principal.device_id if principal else "unknown",
            role=principal.role if principal else None,
            method=method, route=route, action=action, result=result, status=status, detail=detail,
        )

    # -- HTTP -------------------------------------------------------------

    def handle_http(self, method: str, raw_path: str, headers: dict, body: bytes) -> tuple[int, dict]:
        now = self.clock()
        parsed = urlparse(raw_path)
        path = parsed.path or "/"
        route = path.rstrip("/") or "/"
        query = parse_qs(parsed.query)
        action_hint = f"{method.lower()} {route}"

        principal = self.authenticate(_header(headers, "authorization"))
        if principal is None:
            self.audit(None, method, route, action_hint, "denied", 401, "missing or invalid bearer token", now)
            return 401, {"error": "unauthorized", "message": "A valid Bearer device token is required."}

        self.remember_principal(principal, now)

        try:
            payload = json.loads(body.decode("utf-8")) if body else {}
        except (UnicodeDecodeError, ValueError):
            self.audit(principal, method, route, action_hint, "error", 400, "invalid json", now)
            return 400, {"error": "invalid_json", "message": "Request body must be JSON."}
        if not isinstance(payload, dict):
            self.audit(principal, method, route, action_hint, "error", 400, "json body must be an object", now)
            return 400, {"error": "invalid_json", "message": "JSON body must be an object."}

        # ---- regular user endpoints (user and owner) ----
        if route == "/v1/mirsa-ai/session" and method == "GET":
            device = self.store.get_device(principal.device_id)
            connected = bool(device["connected"]) if device else True
            is_owner = principal.role == "owner"
            return 200, {
                "role": principal.role,
                "accountId": principal.account_id,
                "deviceId": principal.device_id,
                "canAccessAdmin": is_owner,
                "canRunTools": is_owner,
                "connected": connected,
            }

        if route == "/v1/mirsa-ai/chat" and method == "POST":
            return self._chat(principal, payload, route, now)

        if route == "/v1/mirsa-ai/device/disconnect" and method == "POST":
            requested = payload.get("deviceId")
            if requested not in (None, "") and str(requested) != principal.device_id:
                self.audit(principal, method, route, "device.disconnect", "denied", 403,
                           "attempted to disconnect another device", now)
                return 403, {"error": "forbidden",
                             "message": "You can only disconnect your own device."}
            self.store.set_device_connected(principal.account_id, principal.device_id, False, now)
            self.audit(principal, method, route, "device.disconnect", "allowed", 200,
                       "own device only; relay config untouched", now)
            return 200, {"deviceId": principal.device_id, "connected": False}

        # ---- owner-only endpoints: re-checked right here, on every request ----
        if route == ADMIN or route.startswith(ADMIN + "/"):
            if principal.role != "owner":
                self.audit(principal, method, route, action_hint, "denied", 403, "owner only", now)
                return 403, {"error": "forbidden", "message": "Owner only."}
            return self._admin(principal, method, route, payload, query, now)

        self.audit(principal, method, route, action_hint, "error", 404, "unknown route", now)
        return 404, {"error": "not_found", "message": "Unknown route."}

    # -- chat (strict non-tool enforcement for regular users) -------------

    def _chat(self, principal: Principal, payload: dict, route: str, now: float) -> tuple[int, dict]:
        if is_toolish_payload(payload):
            if principal.role != "owner":
                self.audit(principal, "POST", route, "chat.tool_payload", "denied", 403,
                           "regular user may not send tool payloads", now)
                return 403, {"error": "forbidden", "reason": "tools_not_allowed",
                             "message": "Tool execution is owner-only."}
            self.audit(principal, "POST", route, "chat.tool_payload", "error", 400,
                       "use /v1/mirsa-ai/admin/tools/execute", now)
            return 400, {"error": "use_admin_tools",
                         "message": "Use POST /v1/mirsa-ai/admin/tools/execute."}
        message = payload.get("message")
        if not isinstance(message, str) or not message.strip():
            return 400, {"error": "invalid_message", "message": "message text is required."}
        message = message.strip()
        if len(message) > self.max_message_chars:
            return 400, {"error": "message_too_long", "message": "message is too long."}
        config = self.store.get_config()
        if config.get("killSwitch") or not config.get("enabled", True):
            self.audit(principal, "POST", route, "chat", "denied", 503, "relay disabled", now)
            return 503, {"error": "relay_disabled", "message": "Mirsa AI relay is currently disabled."}
        if not self._allow_chat_request(principal, now):
            self.audit(principal, "POST", route, "chat.rate_limited", "denied", 429, "rate limit exceeded", now)
            return 429, {"error": "rate_limited", "message": "Too many chat requests. Try again later."}
        if self.deepseek is not None:
            reply, model, ok = self._deepseek_reply(message)
            if not ok:
                # Never log the message, the key or raw provider details.
                self.audit(principal, "POST", route, "chat.provider_unavailable", "error", 200,
                           "provider unavailable", now)
            self.store.set_device_connected(principal.account_id, principal.device_id, True, now)
            return 200, {
                "reply": reply,
                "messageId": "msg_" + uuid.uuid4().hex,
                "model": model,
                "role": principal.role,
                "toolsExecuted": False,
                "timestamp": iso_utc(now),
            }
        reply, model = self._reply(message, principal.role)
        self.store.set_device_connected(principal.account_id, principal.device_id, True, now)
        return 200, {
            "reply": reply,
            "messageId": "msg_" + uuid.uuid4().hex,
            "model": model,
            "role": principal.role,
            "toolsExecuted": False,
            "timestamp": iso_utc(now),
        }

    def _deepseek_reply(self, message: str) -> tuple[str, str, bool]:
        try:
            return call_deepseek_chat(self.deepseek, message), self.deepseek.model, True
        except Exception:  # DeepSeekUnavailable or anything else: calm, generic Arabic reply
            return DEEPSEEK_UNAVAILABLE_REPLY, "unavailable", False

    def _reply(self, message: str, role: str) -> tuple[str, str]:
        if self.chat_hook is not None:
            try:
                hook_reply = self.chat_hook(message, role)
                if isinstance(hook_reply, str) and hook_reply.strip():
                    return hook_reply.strip(), "upstream"
            except Exception:  # upstream failure never crashes the relay or leaks details
                pass
        if self.deepseek is not None:
            reply, model, _ = self._deepseek_reply(message[:self.max_message_chars])
            return reply, model
        return f"Mirsa AI received: {message[:200]}", "stub"

    # -- admin endpoints (caller already verified as owner) ---------------

    def _admin(self, principal: Principal, method: str, route: str, payload: dict,
               query: dict, now: float) -> tuple[int, dict]:
        rest = route[len(ADMIN):].rstrip("/")

        if rest == "/config" and method == "GET":
            return 200, self.store.get_config()

        if rest == "/config" and method == "PUT":
            config, error = self._apply_config(payload, principal, now)
            if error:
                self.audit(principal, method, route, "admin.config.set", "error", 400, error, now)
                return 400, {"error": "invalid_config", "message": error}
            self.audit(principal, method, route, "admin.config.set", "allowed", 200,
                       "enabled=%s killSwitch=%s" % (config["enabled"], config["killSwitch"]), now)
            return 200, config

        if rest == "/tokens" and method == "GET":
            return 200, {"tokens": self.store.list_tokens()}

        if rest == "/tokens" and method == "POST":
            account_id = str(payload.get("accountId") or principal.account_id).strip()[:120]
            account_email = payload.get("accountEmail")
            account_email = str(account_email).strip().lower()[:200] if account_email else None
            device_id = str(payload.get("deviceId") or ("device-" + uuid.uuid4().hex[:12])).strip()[:120]
            label = str(payload.get("label") or "token").strip()[:80]
            if not account_id or not device_id:
                return 400, {"error": "invalid_token_request", "message": "accountId and deviceId are required."}
            meta, secret = self.store.create_token(account_id, device_id, label, now, account_email)
            self.audit(principal, method, route, "admin.tokens.create", "allowed", 201,
                       "token=%s device=%s" % (meta["id"], device_id), now)
            # The secret is returned exactly once and never stored or logged in clear text.
            return 201, {"token": meta, "secret": secret}

        match = re.fullmatch(r"/tokens/([A-Za-z0-9_.\-]{1,80})", rest)
        if match and method == "DELETE":
            token_id = match.group(1)
            revoked = self.store.revoke_token(token_id, now)
            if revoked is None:
                self.audit(principal, method, route, "admin.tokens.revoke", "error", 404, "unknown token", now)
                return 404, {"error": "not_found", "message": "Unknown token id."}
            self.audit(principal, method, route, "admin.tokens.revoke", "allowed", 200,
                       "token=%s" % token_id, now)
            return 200, {"revoked": True, "token": revoked}

        if rest == "/audit" and method == "GET":
            try:
                limit = int((query.get("limit") or ["100"])[0])
            except ValueError:
                limit = 100
            entries = self.store.list_audit(limit)
            self.audit(principal, method, route, "admin.audit.read", "allowed", 200, None, now)
            return 200, {"entries": entries, "count": len(entries)}

        if rest == "/ping" and method == "POST":
            nonce = payload.get("nonce")
            if not isinstance(nonce, str) or not nonce:
                nonce = "ping-" + uuid.uuid4().hex[:12]
            self.audit(principal, method, route, "admin.ping", "allowed", 200, "nonce=%s" % nonce[:64], now)
            return 200, {
                "pong": True,
                "nonce": nonce[:128],
                "serverTimestamp": iso_utc(now),
                "serverTimeMs": int(now * 1000),
                "service": SERVICE_NAME,
                "version": SERVICE_VERSION,
                "role": principal.role,
            }

        if rest == "/tools/execute" and method == "POST":
            tool = str(payload.get("tool") or "").strip()
            arguments = payload.get("arguments") if isinstance(payload.get("arguments"), dict) else {}
            result = self._execute_tool(tool, arguments, now)
            if result is None:
                self.audit(principal, method, route, "admin.tools.execute", "error", 400,
                           "unknown tool", now)
                return 400, {"error": "unknown_tool", "message": "Unknown tool."}
            self.audit(principal, method, route, "admin.tools.execute", "allowed", 200,
                       "tool=%s" % tool[:64], now)
            return 200, {"ok": True, "tool": tool, "result": result, "executedAt": iso_utc(now)}

        return 405, {"error": "method_not_allowed", "message": "Method not allowed for this route."}

    def _apply_config(self, payload: dict, principal: Principal, now: float) -> tuple[dict, str | None]:
        allowed_keys = {"enabled", "killSwitch", "relayUrl", "model"}
        unknown = [k for k in payload if k not in allowed_keys]
        existing = self.store.get_config()
        if unknown:
            return existing, "Unknown config key(s): " + ", ".join(sorted(unknown)[:5])
        config = dict(existing)
        for key in ("enabled", "killSwitch"):
            if key in payload:
                if not isinstance(payload[key], bool):
                    return existing, "%s must be a boolean" % key
                config[key] = payload[key]
        if "relayUrl" in payload:
            value = payload["relayUrl"]
            if not isinstance(value, str) or len(value) > 512:
                return existing, "relayUrl must be a string up to 512 characters"
            value = value.strip()
            if value and not (value.startswith("wss://") or value.startswith("https://")):
                return existing, "relayUrl must start with wss:// or https://"
            config["relayUrl"] = value
        if "model" in payload:
            value = payload["model"]
            if not isinstance(value, str) or len(value) > 64:
                return existing, "model must be a string up to 64 characters"
            config["model"] = value.strip()
        if "enabled" in payload and payload["enabled"] is True and existing.get("killSwitch") \
                and payload.get("killSwitch") is not False:
            return existing, "Kill switch is engaged; release it before enabling the relay"
        if config.get("killSwitch"):
            config["enabled"] = False
        config["updatedAt"] = iso_utc(now)
        config["updatedBy"] = principal.account_id
        self.store.save_config(config)
        return config, None

    def _execute_tool(self, tool: str, arguments: dict, now: float) -> dict | None:
        if tool not in KNOWN_TOOLS:
            return None
        if tool == "echo":
            return {"echo": arguments}
        if tool == "time":
            return {"serverTimestamp": iso_utc(now), "serverTimeMs": int(now * 1000)}
        if tool == "list_tools":
            return {"tools": [{"name": name, "description": desc} for name, desc in sorted(KNOWN_TOOLS.items())]}
        return None

    # -- WebSocket JSON-RPC: role re-checked on every frame ---------------

    def handle_rpc(self, raw_secret: str, frame: dict, now: float) -> tuple[dict | None, bool]:
        """Handle one JSON-RPC frame.  Returns (response or None, close_connection).

        The bearer secret presented at the WebSocket handshake is re-verified on
        EVERY frame: the token is re-hashed, looked up, and its role re-derived
        from server configuration, so a revoked token or a changed owner setting
        takes effect immediately mid-connection.
        """
        rpc_id = frame.get("id")
        method = frame.get("method") if isinstance(frame.get("method"), str) else ""
        params = frame.get("params") if isinstance(frame.get("params"), dict) else {}
        is_notification = "id" not in frame

        principal = self.authenticate("Bearer " + raw_secret) if raw_secret else None
        if principal is None:
            self.audit(None, "WS", WS_PATH, (method or "frame")[:80], "denied", 401,
                       "revoked or invalid token on frame", now)
            return self._rpc_error(rpc_id, -32001, "Unauthorized."), True
        self.remember_principal(principal, now)

        def respond(result=None, error=None):
            if is_notification:
                return None, False
            if error is not None:
                return {"jsonrpc": "2.0", "id": rpc_id, "error": error}, False
            return {"jsonrpc": "2.0", "id": rpc_id, "result": result}, False

        if method in ("notifications/initialized", "initialized"):
            return None, False
        if method == "initialize":
            return respond({
                "protocolVersion": "2025-03-26",
                "role": principal.role,
                "serverInfo": {"name": SERVICE_NAME, "title": "Mirsa AI", "version": SERVICE_VERSION},
                "capabilities": {"tools": {}},
            })
        if method == "ping":
            return respond({})
        if method == "chat.send":
            message = params.get("message")
            if is_toolish_payload(params):
                if principal.role != "owner":
                    self.audit_ws_denied(principal, method, now)
                    return respond(error={"code": -32003, "message": "Forbidden"})
                return respond(error={"code": -32602, "message": "Tool execution is admin-only."})
            if not isinstance(message, str) or not message.strip():
                return respond(error={"code": -32602, "message": "message text is required."})
            config = self.store.get_config()
            if config.get("killSwitch") or not config.get("enabled", True):
                return respond(error={"code": -32000, "message": "Relay is disabled."})
            if not self._allow_chat_request(principal, now):
                return respond(error={"code": -32029, "message": "rate_limited"})
            reply, model = self._reply(message.strip()[:self.max_message_chars], principal.role)
            self.store.set_device_connected(principal.account_id, principal.device_id, True, now)
            return respond({"reply": reply, "model": model, "toolsExecuted": False})
        if method == "device.disconnect":
            requested = params.get("deviceId")
            if requested not in (None, "") and str(requested) != principal.device_id:
                self.audit_ws_denied(principal, method, now)
                return respond(error={"code": -32003, "message": "Forbidden"})
            self.store.set_device_connected(principal.account_id, principal.device_id, False, now)
            return respond({"deviceId": principal.device_id, "connected": False})
        if method == "tools/list":
            if principal.role != "owner":
                # Regular users never see tool definitions.
                return respond({"tools": []})
            defs = [{"name": n, "description": d} for n, d in sorted(KNOWN_TOOLS.items())]
            return respond({"tools": defs})
        if method == "tools/call":
            if principal.role != "owner":
                self.audit_ws_denied(principal, method, now)
                return respond(error={"code": -32003, "message": "Forbidden"})
            tool = params.get("name") if isinstance(params.get("name"), str) else ""
            arguments = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
            result = self._execute_tool(tool, arguments, now)
            if result is None:
                return respond(error={"code": -32602, "message": "Unknown tool."})
            self.audit(principal, "WS", WS_PATH, "ws.tools.call", "allowed", 200, "tool=%s" % tool[:64], now)
            return respond({"content": [{"type": "text", "text": json.dumps(result, sort_keys=True)}],
                            "isError": False})

        if method.startswith(OWNER_RPC_PREFIXES) or method == "tools.execute":
            if principal.role != "owner":
                self.audit_ws_denied(principal, method, now)
                return respond(error={"code": -32003, "message": "Forbidden"})
            return self._owner_rpc(principal, method, params, respond, now)

        return respond(error={"code": -32601, "message": "Method not found."})

    def audit_ws_denied(self, principal: Principal, method: str, now: float) -> None:
        self.audit(principal, "WS", WS_PATH, method[:80], "denied", 403, "owner only", now)

    def _owner_rpc(self, principal: Principal, method: str, params: dict, respond, now: float):
        if method in ("admin.ping", "ping.admin"):
            nonce = params.get("nonce") if isinstance(params.get("nonce"), str) and params.get("nonce") else "ping-" + uuid.uuid4().hex[:12]
            self.audit(principal, "WS", WS_PATH, "admin.ping", "allowed", 200, None, now)
            return respond({"pong": True, "nonce": nonce[:128], "serverTimestamp": iso_utc(now),
                            "serverTimeMs": int(now * 1000), "service": SERVICE_NAME})
        if method in ("config.get", "admin.config.get", "config.getAll"):
            return respond(self.store.get_config())
        if method in ("config.set", "admin.config.set"):
            patch = params.get("patch") if isinstance(params.get("patch"), dict) else {
                k: v for k, v in params.items() if k in ("enabled", "killSwitch", "relayUrl", "model")}
            config, error = self._apply_config(patch, principal, now)
            if error:
                return respond(error={"code": -32602, "message": error})
            self.audit(principal, "WS", WS_PATH, "admin.config.set", "allowed", 200, None, now)
            return respond(config)
        if method in ("tokens.list", "admin.tokens.list"):
            return respond({"tokens": self.store.list_tokens()})
        if method in ("tokens.create", "admin.tokens.create"):
            account_id = str(params.get("accountId") or principal.account_id).strip()[:120]
            account_email = str(params.get("accountEmail")).strip().lower()[:200] if params.get("accountEmail") else None
            device_id = str(params.get("deviceId") or ("device-" + uuid.uuid4().hex[:12])).strip()[:120]
            label = str(params.get("label") or "token").strip()[:80]
            meta, secret = self.store.create_token(account_id, device_id, label, now, account_email)
            self.audit(principal, "WS", WS_PATH, "admin.tokens.create", "allowed", 201,
                       "token=%s" % meta["id"], now)
            return respond({"token": meta, "secret": secret})
        if method in ("tokens.revoke", "admin.tokens.revoke"):
            token_id = str(params.get("id") or "")
            revoked = self.store.revoke_token(token_id, now)
            if revoked is None:
                return respond(error={"code": -32602, "message": "Unknown token id."})
            self.audit(principal, "WS", WS_PATH, "admin.tokens.revoke", "allowed", 200,
                       "token=%s" % token_id, now)
            return respond({"revoked": True, "token": revoked})
        if method in ("audit.list", "admin.audit.list", "admin.audit"):
            return respond({"entries": self.store.list_audit(int(params.get("limit") or 100))})
        if method in ("admin.tools.execute", "tools.execute"):
            tool = str(params.get("tool") or "").strip()
            arguments = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
            result = self._execute_tool(tool, arguments, now)
            if result is None:
                return respond(error={"code": -32602, "message": "Unknown tool."})
            self.audit(principal, "WS", WS_PATH, "admin.tools.execute", "allowed", 200,
                       "tool=%s" % tool[:64], now)
            return respond({"ok": True, "tool": tool, "result": result})
        return respond(error={"code": -32601, "message": "Method not found."})

    @staticmethod
    def _rpc_error(rpc_id, code: int, message: str) -> dict:
        return {"jsonrpc": "2.0", "id": rpc_id, "error": {"code": code, "message": message}}


# ---------------------------------------------------------------------------
# WebSocket plumbing (RFC 6455, server side, standard library only)
# ---------------------------------------------------------------------------

def ws_accept_key(key: str) -> str:
    digest = hashlib.sha1((key.strip() + WS_GUID).encode("ascii")).digest()
    return base64.b64encode(digest).decode("ascii")


def ws_read_frame(rfile):
    header = rfile.read(2)
    if len(header) < 2:
        return None
    b1, b2 = header[0], header[1]
    opcode = b1 & 0x0F
    masked = bool(b2 & 0x80)
    length = b2 & 0x7F
    if length == 126:
        ext = rfile.read(2)
        if len(ext) < 2:
            return None
        length = struct.unpack("!H", ext)[0]
    elif length == 127:
        ext = rfile.read(8)
        if len(ext) < 8:
            return None
        length = struct.unpack("!Q", ext)[0]
    if length > MAX_WS_FRAME_BYTES:
        return None
    mask_key = rfile.read(4) if masked else b""
    payload = rfile.read(length) if length else b""
    if masked and len(mask_key) == 4:
        payload = bytes(b ^ mask_key[i % 4] for i, b in enumerate(payload))
    return opcode, payload


def ws_send_frame(conn, opcode: int, payload: bytes = b"") -> None:
    header = bytes([0x80 | opcode])
    n = len(payload)
    if n < 126:
        header += bytes([n])
    elif n < 65536:
        header += bytes([126]) + struct.pack("!H", n)
    else:
        header += bytes([127]) + struct.pack("!Q", n)
    conn.sendall(header + payload)


class RelayHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, addr, app: RelayApp):
        self.app = app
        super().__init__(addr, RelayHandler)


class RelayHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "mirsa-ai-relay/" + SERVICE_VERSION
    sys_version = ""

    # Never print request lines/headers: they can carry bearer tokens.
    def log_message(self, fmt, *args):
        return

    @property
    def app(self) -> RelayApp:
        return self.server.app

    def _send_json(self, status: int, payload: dict, extra_headers: dict | None = None) -> None:
        body = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if status == 401:
            self.send_header("WWW-Authenticate", 'Bearer realm="mirsa-ai-relay"')
        for key, value in (extra_headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(body)

    def _headers_lower(self) -> dict:
        return {k.lower(): v for k, v in self.headers.items()}

    def _read_body(self) -> tuple[bytes | None, int]:
        raw_length = self.headers.get("Content-Length")
        if raw_length is None:
            return b"", 0
        try:
            length = int(raw_length)
        except ValueError:
            return None, 400
        if length < 0:
            return None, 400
        if length > MAX_BODY_BYTES:
            return None, 413
        return self.rfile.read(length), 0

    def _handle(self, method: str) -> None:
        parsed = urlparse(self.path)
        if method == "GET" and parsed.path.rstrip("/") == WS_PATH:
            self._handle_websocket()
            return
        body, error_status = self._read_body()
        if body is None:
            status = error_status or 400
            if status == 413:
                self.close_connection = True
                self._send_json(413, {"error": "payload_too_large", "message": "Request body too large."})
            else:
                self._send_json(400, {"error": "bad_request", "message": "Invalid Content-Length."})
            return
        headers = self._headers_lower()
        try:
            status, payload = self.app.handle_http(method, self.path, headers, body)
        except Exception:  # never leak internals
            status, payload = 500, {"error": "internal_error", "message": "Internal relay error."}
        self._send_json(status, payload)

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def do_PUT(self):
        self._handle("PUT")

    def do_DELETE(self):
        self._handle("DELETE")

    # -- WebSocket endpoint ------------------------------------------------

    def _handle_websocket(self) -> None:
        now = self.app.clock()
        headers = self._headers_lower()
        principal = self.app.authenticate(headers.get("authorization"))
        if principal is None:
            self.app.audit(None, "GET", WS_PATH, "ws.connect", "denied", 401,
                           "missing or invalid bearer token", now)
            self.close_connection = True
            self._send_json(401, {"error": "unauthorized", "message": "A valid Bearer device token is required."})
            return
        key = headers.get("sec-websocket-key", "")
        if headers.get("upgrade", "").lower() != "websocket" or not key:
            self._send_json(400, {"error": "bad_request", "message": "WebSocket upgrade required."})
            return
        self.app.remember_principal(principal, now)
        accept = ws_accept_key(key)
        response = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            "Sec-WebSocket-Accept: " + accept + "\r\n\r\n"
        )
        self.wfile.write(response.encode("ascii"))
        self.wfile.flush()
        # The raw secret is kept in this local scope only, for per-frame
        # re-authentication; it is never written to the audit log or responses.
        raw_secret = self._bearer_secret(headers.get("authorization"))
        self.close_connection = True
        try:
            while True:
                frame = ws_read_frame(self.rfile)
                if frame is None:
                    break
                opcode, payload = frame
                if opcode == 0x8:  # close
                    try:
                        ws_send_frame(self.connection, 0x8, b"")
                    except OSError:
                        pass
                    break
                if opcode == 0x9:  # ping
                    ws_send_frame(self.connection, 0xA, payload[:125])
                    continue
                if opcode == 0xA:  # pong
                    continue
                if opcode != 0x1:  # only text frames carry JSON-RPC
                    continue
                try:
                    message = json.loads(payload.decode("utf-8"))
                except (UnicodeDecodeError, ValueError):
                    ws_send_frame(self.connection, 0x1, json.dumps(
                        {"jsonrpc": "2.0", "id": None,
                         "error": {"code": -32700, "message": "Parse error"}}).encode("utf-8"))
                    continue
                if not isinstance(message, dict):
                    ws_send_frame(self.connection, 0x1, json.dumps(
                        {"jsonrpc": "2.0", "id": None,
                         "error": {"code": -32600, "message": "Invalid Request"}}).encode("utf-8"))
                    continue
                response_obj, should_close = self.app.handle_rpc(raw_secret, message, self.app.clock())
                if response_obj is not None:
                    ws_send_frame(self.connection, 0x1, json.dumps(response_obj, sort_keys=True).encode("utf-8"))
                if should_close:
                    try:
                        ws_send_frame(self.connection, 0x8, b"")
                    except OSError:
                        pass
                    break
        except (ConnectionError, OSError):
            pass

    @staticmethod
    def _bearer_secret(authorization: str | None) -> str:
        if not authorization:
            return ""
        parts = authorization.strip().split(" ", 1)
        return parts[1].strip() if len(parts) == 2 else ""


# ---------------------------------------------------------------------------
# Configuration + CLI
# ---------------------------------------------------------------------------

def app_from_env(store: RelayStore | None = None, **overrides) -> RelayApp:
    env = os.environ
    db_path = overrides.pop("db_path", None) or env.get("MIRSA_AI_DB_PATH") or "mirsa-ai-relay.sqlite3"
    store = store or RelayStore(db_path)
    if "deepseek" in overrides:
        deepseek = overrides.pop("deepseek")
    else:
        deepseek = DeepSeekConfig.from_env(env)
    return RelayApp(
        store,
        owner_account_id=overrides.pop("owner_account_id", env.get("MIRSA_AI_OWNER_ACCOUNT_ID", "")),
        owner_email=overrides.pop("owner_email", env.get("MIRSA_AI_OWNER_EMAIL", "")),
        owner_token_hash=overrides.pop("owner_token_hash", env.get("MIRSA_AI_OWNER_TOKEN_HASH", "")),
        chat_hook=overrides.pop("chat_hook", None),
        deepseek=deepseek,
        **overrides,
    )


def serve(host: str = "127.0.0.1", port: int = 8787, app: RelayApp | None = None) -> RelayHTTPServer:
    app = app or app_from_env()
    return RelayHTTPServer((host, port), app)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Mirsa AI relay (owner-only admin, fail-closed)")
    sub = parser.add_subparsers(dest="command")

    serve_p = sub.add_parser("serve", help="run the HTTPS/WSS relay (use behind Caddy TLS)")
    serve_p.add_argument("--host", default=os.environ.get("MIRSA_AI_HOST", "127.0.0.1"))
    serve_p.add_argument("--port", type=int, default=int(os.environ.get("MIRSA_AI_PORT", "8787")))
    serve_p.add_argument("--db", default=os.environ.get("MIRSA_AI_DB_PATH", "mirsa-ai-relay.sqlite3"))

    mint_p = sub.add_parser("mint-token", help="create a device token and print its secret once")
    mint_p.add_argument("--db", default=os.environ.get("MIRSA_AI_DB_PATH", "mirsa-ai-relay.sqlite3"))
    mint_p.add_argument("--account-id", required=True)
    mint_p.add_argument("--account-email", default="")
    mint_p.add_argument("--device-id", required=True)
    mint_p.add_argument("--label", default="device token")

    hash_p = sub.add_parser("hash-token", help="read a token from stdin and print its sha256 hex")
    hash_p.add_argument("token", nargs="?")

    audit_p = sub.add_parser("audit", help="print recent audit entries")
    audit_p.add_argument("--db", default=os.environ.get("MIRSA_AI_DB_PATH", "mirsa-ai-relay.sqlite3"))
    audit_p.add_argument("--limit", type=int, default=50)

    args = parser.parse_args(argv)
    if args.command == "serve":
        app = app_from_env(db_path=args.db)
        if not app.owner_configured():
            print("warning: MIRSA_AI_OWNER_ACCOUNT_ID / MIRSA_AI_OWNER_EMAIL unset — fail-closed, nobody is owner",
                  file=sys.stderr)
        server = RelayHTTPServer((args.host, args.port), app)
        print("mirsa-ai-relay listening on http://%s:%d (TLS terminated by reverse proxy)" % (args.host, args.port),
              file=sys.stderr)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            server.server_close()
        return 0
    if args.command == "mint-token":
        store = RelayStore(args.db)
        meta, secret = store.create_token(args.account_id, args.device_id, args.label, time.time(),
                                          args.account_email or None)
        print(json.dumps({"token": meta, "secret": secret}, indent=2, sort_keys=True))
        print("Store the secret now; only its SHA-256 hash is kept on the server.", file=sys.stderr)
        return 0
    if args.command == "hash-token":
        token = args.token if args.token is not None else sys.stdin.readline().strip()
        if not token:
            print("no token given", file=sys.stderr)
            return 2
        print(sha256_hex(token))
        return 0
    if args.command == "audit":
        store = RelayStore(args.db)
        for entry in store.list_audit(args.limit):
            print(json.dumps(entry, sort_keys=True))
        return 0
    parser.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
