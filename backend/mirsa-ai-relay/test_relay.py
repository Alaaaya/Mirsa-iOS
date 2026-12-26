#!/usr/bin/env python3
"""End-to-end tests for the Mirsa AI relay.

Run from this directory:  python3 -m unittest -v

Every test spins a real loopback HTTP/WebSocket server backed by a temporary
SQLite file, then sends real requests (including spoofed headers/bodies) to
prove the server-side authorization rules.
"""

import base64
import http.client
import json
import os
import socket
import struct
import tempfile
import threading
import unittest

from relay import RelayApp, RelayHTTPServer, RelayStore, WS_PATH, sha256_hex


class WSClient:
    """Minimal RFC 6455 client used only by tests."""

    def __init__(self, port, path, token):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=5)
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        lines = [
            "GET %s HTTP/1.1" % path,
            "Host: 127.0.0.1:%d" % port,
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: " + key,
            "Sec-WebSocket-Version: 13",
        ]
        if token:
            lines.append("Authorization: Bearer " + token)
        self.sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("ascii"))
        self.buf = b""
        while b"\r\n\r\n" not in self.buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                break
            self.buf += chunk
        head, _, rest = self.buf.partition(b"\r\n\r\n")
        self.buf = rest
        self.head = head.decode("latin1")
        parts = self.head.split(" ")
        self.status = int(parts[1]) if len(parts) > 1 else 0

    def _write_frame(self, opcode, payload: bytes):
        mask = os.urandom(4)
        n = len(payload)
        header = bytes([0x80 | opcode])
        if n < 126:
            header += bytes([0x80 | n])
        elif n < 65536:
            header += bytes([0x80 | 126]) + struct.pack("!H", n)
        else:
            header += bytes([0x80 | 127]) + struct.pack("!Q", n)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(header + mask + masked)

    def send_json(self, obj):
        self._write_frame(0x1, json.dumps(obj).encode("utf-8"))

    def _read_exact(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise EOFError("connection closed")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def recv_json(self):
        b1, b2 = self._read_exact(2)
        opcode = b1 & 0x0F
        length = b2 & 0x7F
        if length == 126:
            length = struct.unpack("!H", self._read_exact(2))[0]
        elif length == 127:
            length = struct.unpack("!Q", self._read_exact(8))[0]
        payload = self._read_exact(length) if length else b""
        if opcode == 0x8:
            return {"_close": True}
        return json.loads(payload.decode("utf-8"))

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class Harness:
    def __init__(self, owner_account_id="owner-1", owner_email="", owner_token_hash=""):
        self.tmp = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.tmp.name, "relay.sqlite3")
        self.store = RelayStore(self.db)
        self.now = 1_800_000_000.0
        self.clock = lambda: self.now
        self.app = RelayApp(
            self.store,
            owner_account_id=owner_account_id,
            owner_email=owner_email,
            owner_token_hash=owner_token_hash,
            clock=self.clock,
        )
        self.server = RelayHTTPServer(("127.0.0.1", 0), self.app)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(
            target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        self.thread.start()
        self.owner_meta, self.owner_secret = self.store.create_token(
            "owner-1", "owner-iphone", "Owner iPhone", self.now)

    def mint(self, account_id, device_id, label="member", email=None):
        return self.store.create_token(account_id, device_id, label, self.now, email)

    def request(self, method, path, token=None, body=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        h = {}
        if token:
            h["Authorization"] = "Bearer " + token
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            h["Content-Type"] = "application/json"
        if headers:
            h.update(headers)
        conn.request(method, path, body=data, headers=h)
        resp = conn.getresponse()
        raw = resp.read()
        status = resp.status
        conn.close()
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except ValueError:
            parsed = {"_raw": raw.decode("utf-8", errors="replace")}
        return status, parsed

    def ws(self, token):
        return WSClient(self.port, WS_PATH, token)

    def audit_entries(self, limit=500):
        return self.store.list_audit(limit)

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()


class RelayTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness()
        self.user_meta, self.user_secret = self.h.mint("user-42", "user-phone", "Regular user")
        self.user2_meta, self.user2_secret = self.h.mint("user-99", "other-phone", "Other user")

    def tearDown(self):
        self.h.close()

    # 1 ------------------------------------------------------------------
    def test_unauthenticated_requests_receive_401(self):
        calls = [
            ("GET", "/v1/mirsa-ai/session", None),
            ("POST", "/v1/mirsa-ai/chat", {"message": "hi"}),
            ("POST", "/v1/mirsa-ai/device/disconnect", {}),
            ("GET", "/v1/mirsa-ai/admin/config", None),
            ("PUT", "/v1/mirsa-ai/admin/config", {"enabled": True}),
            ("GET", "/v1/mirsa-ai/admin/tokens", None),
            ("POST", "/v1/mirsa-ai/admin/tokens", {"label": "x"}),
            ("DELETE", "/v1/mirsa-ai/admin/tokens/tok_whatever", None),
            ("GET", "/v1/mirsa-ai/admin/audit", None),
            ("POST", "/v1/mirsa-ai/admin/ping", {"nonce": "n"}),
            ("POST", "/v1/mirsa-ai/admin/tools/execute", {"tool": "echo", "arguments": {}}),
        ]
        for method, path, body in calls:
            status, payload = self.h.request(method, path, token=None, body=body)
            self.assertEqual(status, 401, "%s %s -> %s" % (method, path, payload))
            self.assertEqual(payload.get("error"), "unauthorized")
        # Wrong / malformed tokens are also 401.
        status, _ = self.h.request("GET", "/v1/mirsa-ai/session", token="wrong-token-value-123456")
        self.assertEqual(status, 401)
        status, _ = self.h.request("GET", "/v1/mirsa-ai/session", headers={"Authorization": "Basic abc"})
        self.assertEqual(status, 401)
        # WebSocket upgrade without a token is 401 too.
        ws = self.h.ws(None)
        self.assertEqual(ws.status, 401)
        ws.close()
        # Denied 401 attempts are written to the audit log with route + action.
        entries = self.h.audit_entries()
        denied401 = [e for e in entries if e["status"] == 401]
        self.assertGreaterEqual(len(denied401), len(calls))
        self.assertTrue(all(e["accountId"] == "anonymous" for e in denied401))
        self.assertTrue(any(e["route"] == "/v1/mirsa-ai/admin/tokens" and e["method"] == "POST"
                            for e in denied401))

    # 2 ------------------------------------------------------------------
    def test_regular_user_session_and_chat(self):
        status, session = self.h.request("GET", "/v1/mirsa-ai/session", token=self.user_secret)
        self.assertEqual(status, 200)
        self.assertEqual(session["role"], "user")
        self.assertEqual(session["deviceId"], "user-phone")
        self.assertFalse(session["canAccessAdmin"])
        self.assertFalse(session["canRunTools"])
        self.assertTrue(session["connected"])
        raw = json.dumps(session)
        self.assertNotIn("secret", raw.lower())
        self.assertNotIn("hash", raw.lower())

        status, reply = self.h.request("POST", "/v1/mirsa-ai/chat",
                                       token=self.user_secret, body={"message": "Hello Mirsa"})
        self.assertEqual(status, 200)
        self.assertIn("Mirsa AI", reply["reply"])
        self.assertFalse(reply["toolsExecuted"])
        self.assertEqual(reply["role"], "user")

        # Regular users cannot smuggle a tool call through chat.
        for payload in (
            {"message": "run", "tool": "echo", "arguments": {"a": 1}},
            {"message": "run", "tool_calls": [{"name": "echo"}]},
            {"message": "run", "method": "tools/call", "params": {"name": "echo"}},
            {"message": "run", "mcp": {"tool": "echo"}},
        ):
            status, body = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.user_secret, body=payload)
            self.assertEqual(status, 403, payload)
            self.assertEqual(body.get("reason"), "tools_not_allowed")
        denied = [e for e in self.h.audit_entries() if e["action"] == "chat.tool_payload"]
        self.assertGreaterEqual(len(denied), 4)
        self.assertTrue(all(e["accountId"] == "user-42" and e["result"] == "denied" for e in denied))

    # 3 ------------------------------------------------------------------
    def test_regular_user_disconnect_only_own_device_and_global_config_unchanged(self):
        status, before = self.h.request("GET", "/v1/mirsa-ai/admin/config", token=self.h.owner_secret)
        self.assertEqual(status, 200)

        # Another device/user cannot be disconnected.
        for target in ("user-phone-2", "other-phone", "owner-iphone"):
            status, body = self.h.request("POST", "/v1/mirsa-ai/device/disconnect",
                                          token=self.user_secret, body={"deviceId": target})
            self.assertEqual(status, 403, target)
            self.assertEqual(body.get("error"), "forbidden")

        # Own device disconnect succeeds and only affects that device.
        status, body = self.h.request("POST", "/v1/mirsa-ai/device/disconnect",
                                      token=self.user_secret, body={"deviceId": "user-phone"})
        self.assertEqual(status, 200)
        self.assertEqual(body, {"deviceId": "user-phone", "connected": False})

        _, own_session = self.h.request("GET", "/v1/mirsa-ai/session", token=self.user_secret)
        self.assertFalse(own_session["connected"])
        # Other user's device is untouched.
        _, other_session = self.h.request("GET", "/v1/mirsa-ai/session", token=self.user2_secret)
        self.assertTrue(other_session["connected"])
        # Global relay config / kill switch untouched.
        status, after = self.h.request("GET", "/v1/mirsa-ai/admin/config", token=self.h.owner_secret)
        self.assertEqual(status, 200)
        self.assertEqual(before, after)
        self.assertTrue(after["enabled"])
        self.assertFalse(after["killSwitch"])
        # Other users can still chat.
        status, _ = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.user2_secret, body={"message": "still here"})
        self.assertEqual(status, 200)
        denied = [e for e in self.h.audit_entries() if e["action"] == "device.disconnect" and e["result"] == "denied"]
        self.assertEqual(len(denied), 3)

    # 4 ------------------------------------------------------------------
    def test_regular_user_cannot_call_any_admin_route_even_spoofed(self):
        spoof_headers = {
            "X-Role": "owner",
            "X-Mirsa-Role": "owner",
            "X-Owner": "true",
        }
        spoof_body = {"isOwner": True, "role": "owner", "accountId": "owner-1",
                      "account_id": "owner-1", "enabled": False, "label": "owned"}
        admin_calls = [
            ("GET", "/v1/mirsa-ai/admin/config", None),
            ("PUT", "/v1/mirsa-ai/admin/config", dict(spoof_body)),
            ("GET", "/v1/mirsa-ai/admin/tokens", None),
            ("POST", "/v1/mirsa-ai/admin/tokens", dict(spoof_body)),
            ("DELETE", "/v1/mirsa-ai/admin/tokens/" + self.h.owner_meta["id"], None),
            ("GET", "/v1/mirsa-ai/admin/audit", None),
            ("POST", "/v1/mirsa-ai/admin/ping", dict(spoof_body)),
            ("POST", "/v1/mirsa-ai/admin/tools/execute",
             dict(spoof_body, tool="echo", arguments={"x": 1})),
        ]
        for method, path, body in admin_calls:
            status, payload = self.h.request(method, path, token=self.user_secret,
                                             body=body, headers=spoof_headers)
            self.assertEqual(status, 403, "%s %s -> %s" % (method, path, payload))
            self.assertEqual(payload.get("error"), "forbidden")

        # Nothing changed on the server.
        status, config = self.h.request("GET", "/v1/mirsa-ai/admin/config", token=self.h.owner_secret)
        self.assertEqual(status, 200)
        self.assertTrue(config["enabled"])
        self.assertFalse(config["killSwitch"])
        _, tokens = self.h.request("GET", "/v1/mirsa-ai/admin/tokens", token=self.h.owner_secret)
        ids = {t["id"] for t in tokens["tokens"]}
        self.assertIn(self.h.owner_meta["id"], ids)
        self.assertEqual(len(tokens["tokens"]), 3)  # owner + 2 users, no spoofed token created
        # Owner token still works; user's own token is unchanged.
        status, session = self.h.request("GET", "/v1/mirsa-ai/session", token=self.user_secret)
        self.assertEqual(session["role"], "user")

        # Each denied admin attempt is in the audit log with caller id, route and action.
        denied = [e for e in self.h.audit_entries() if e["result"] == "denied" and e["status"] == 403]
        routes = {e["route"] for e in denied}
        for _, path, _ in admin_calls:
            prefix = path.split("/tokens/")[0] if "/tokens/" in path else path
            self.assertTrue(any(r == prefix or r.startswith(prefix + "/") for r in routes), prefix)
        for entry in denied:
            self.assertEqual(entry["accountId"], "user-42")
            self.assertEqual(entry["deviceId"], "user-phone")
            self.assertEqual(entry["role"], "user")
            self.assertTrue(entry["action"])
            self.assertIsNotNone(entry["timestamp"])

    # 5 ------------------------------------------------------------------
    def test_unset_owner_env_fails_closed_for_everyone(self):
        h = Harness(owner_account_id="", owner_email="", owner_token_hash="")
        try:
            meta, secret = h.store.create_token("owner-1", "owner-iphone", "Owner iPhone", h.now)
            status, session = h.request("GET", "/v1/mirsa-ai/session", token=secret)
            self.assertEqual(status, 200)
            self.assertEqual(session["role"], "user")
            self.assertFalse(session["canAccessAdmin"])
            self.assertFalse(session["canRunTools"])
            for method, path, body in (
                ("GET", "/v1/mirsa-ai/admin/config", None),
                ("PUT", "/v1/mirsa-ai/admin/config", {"enabled": True}),
                ("GET", "/v1/mirsa-ai/admin/tokens", None),
                ("POST", "/v1/mirsa-ai/admin/tokens", {"label": "x"}),
                ("GET", "/v1/mirsa-ai/admin/audit", None),
                ("POST", "/v1/mirsa-ai/admin/ping", {"nonce": "n"}),
                ("POST", "/v1/mirsa-ai/admin/tools/execute", {"tool": "echo", "arguments": {}}),
            ):
                status, payload = h.request(method, path, token=secret, body=body)
                self.assertEqual(status, 403, "%s %s" % (method, path))
            # WS admin frame is forbidden too.
            ws = h.ws(secret)
            self.assertEqual(ws.status, 101)
            ws.send_json({"jsonrpc": "2.0", "id": 1, "method": "admin.ping", "params": {}})
            reply = ws.recv_json()
            self.assertEqual(reply["error"]["code"], -32003)
            ws.close()
        finally:
            h.close()

    def test_owner_token_hash_without_owner_key_is_rejected(self):
        token = "static-owner-secret-1234567890abcdef"
        h = Harness(owner_account_id="", owner_email="", owner_token_hash=sha256_hex(token))
        try:
            status, _ = h.request("GET", "/v1/mirsa-ai/session", token=token)
            self.assertEqual(status, 401)
        finally:
            h.close()

    # 6 ------------------------------------------------------------------
    def test_owner_admin_flow_ping_tools_and_token_revocation(self):
        owner = self.h.owner_secret
        status, session = self.h.request("GET", "/v1/mirsa-ai/session", token=owner)
        self.assertEqual(status, 200)
        self.assertEqual(session["role"], "owner")
        self.assertTrue(session["canAccessAdmin"])
        self.assertTrue(session["canRunTools"])

        # Config read + update (enable / kill switch)
        status, config = self.h.request("GET", "/v1/mirsa-ai/admin/config", token=owner)
        self.assertEqual(status, 200)
        self.assertTrue(config["enabled"])
        status, config = self.h.request("PUT", "/v1/mirsa-ai/admin/config", token=owner,
                                        body={"relayUrl": "wss://relay.example.com/v1/mirsa-ai/ws"})
        self.assertEqual(status, 200)
        self.assertEqual(config["relayUrl"], "wss://relay.example.com/v1/mirsa-ai/ws")
        status, _ = self.h.request("PUT", "/v1/mirsa-ai/admin/config", token=owner,
                                   body={"relayUrl": "http://insecure.example.com"})
        self.assertEqual(status, 400)
        status, _ = self.h.request("PUT", "/v1/mirsa-ai/admin/config", token=owner, body={"bogus": 1})
        self.assertEqual(status, 400)

        # Kill switch disables chat for everyone and must be released before re-enabling.
        status, config = self.h.request("PUT", "/v1/mirsa-ai/admin/config", token=owner,
                                        body={"killSwitch": True})
        self.assertEqual(status, 200)
        self.assertFalse(config["enabled"])
        status, body = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.user_secret,
                                      body={"message": "hi"})
        self.assertEqual(status, 503)
        self.assertEqual(body["error"], "relay_disabled")
        status, _ = self.h.request("PUT", "/v1/mirsa-ai/admin/config", token=owner, body={"enabled": True})
        self.assertEqual(status, 400)
        status, config = self.h.request("PUT", "/v1/mirsa-ai/admin/config", token=owner,
                                        body={"killSwitch": False, "enabled": True})
        self.assertEqual(status, 200)
        self.assertTrue(config["enabled"])
        self.assertFalse(config["killSwitch"])
        status, _ = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.user_secret, body={"message": "back"})
        self.assertEqual(status, 200)

        # Ping / Echo
        status, pong = self.h.request("POST", "/v1/mirsa-ai/admin/ping", token=owner,
                                      body={"nonce": "abc123"})
        self.assertEqual(status, 200)
        self.assertTrue(pong["pong"])
        self.assertEqual(pong["nonce"], "abc123")
        self.assertIn("serverTimestamp", pong)
        self.assertIn("serverTimeMs", pong)

        # Token management: create (secret shown once), list (no secrets), revoke.
        status, created = self.h.request("POST", "/v1/mirsa-ai/admin/tokens", token=owner,
                                         body={"accountId": "user-77", "deviceId": "new-phone",
                                               "label": "New phone"})
        self.assertEqual(status, 201)
        secret = created["secret"]
        token_id = created["token"]["id"]
        self.assertTrue(secret.startswith("mkai_"))
        self.assertTrue(created["token"]["active"])
        status, listed = self.h.request("GET", "/v1/mirsa-ai/admin/tokens", token=owner)
        self.assertEqual(status, 200)
        raw_list = json.dumps(listed)
        self.assertNotIn(secret, raw_list)
        self.assertNotIn("tokenHash", raw_list)
        self.assertNotIn("token_hash", raw_list)
        self.assertEqual(sum(1 for t in listed["tokens"] if t["id"] == token_id), 1)

        # New token works as a regular user.
        status, session2 = self.h.request("GET", "/v1/mirsa-ai/session", token=secret)
        self.assertEqual(status, 200)
        self.assertEqual(session2["role"], "user")
        self.assertEqual(session2["deviceId"], "new-phone")
        status, _ = self.h.request("POST", "/v1/mirsa-ai/chat", token=secret, body={"message": "hello"})
        self.assertEqual(status, 200)
        status, _ = self.h.request("GET", "/v1/mirsa-ai/admin/config", token=secret)
        self.assertEqual(status, 403)

        # Tool execution (owner only)
        status, tool = self.h.request("POST", "/v1/mirsa-ai/admin/tools/execute", token=owner,
                                      body={"tool": "echo", "arguments": {"hello": "world"}})
        self.assertEqual(status, 200)
        self.assertTrue(tool["ok"])
        self.assertEqual(tool["result"]["echo"], {"hello": "world"})
        status, _ = self.h.request("POST", "/v1/mirsa-ai/admin/tools/execute", token=owner,
                                   body={"tool": "nope", "arguments": {}})
        self.assertEqual(status, 400)

        # Audit log contains allowed admin actions and the denied regular-user attempt.
        status, audit = self.h.request("GET", "/v1/mirsa-ai/admin/audit?limit=200", token=owner)
        self.assertEqual(status, 200)
        actions = [e["action"] for e in audit["entries"]]
        for expected in ("admin.ping", "admin.config.set", "admin.tokens.create", "admin.tools.execute"):
            self.assertIn(expected, actions)

        # Revoke the new token -> every endpoint returns 401 from now on.
        status, revoked = self.h.request("DELETE", "/v1/mirsa-ai/admin/tokens/" + token_id, token=owner)
        self.assertEqual(status, 200)
        self.assertTrue(revoked["revoked"])
        status, _ = self.h.request("GET", "/v1/mirsa-ai/session", token=secret)
        self.assertEqual(status, 401)
        status, _ = self.h.request("POST", "/v1/mirsa-ai/chat", token=secret, body={"message": "x"})
        self.assertEqual(status, 401)
        status, _ = self.h.request("GET", "/v1/mirsa-ai/admin/config", token=secret)
        self.assertEqual(status, 401)
        # Revoking an unknown id is 404; other tokens still work.
        status, _ = self.h.request("DELETE", "/v1/mirsa-ai/admin/tokens/tok_missing", token=owner)
        self.assertEqual(status, 404)
        status, _ = self.h.request("GET", "/v1/mirsa-ai/session", token=self.user_secret)
        self.assertEqual(status, 200)

    def test_owner_email_match_and_env_token_hash(self):
        h = Harness(owner_account_id="", owner_email="owner@example.com")
        try:
            meta, secret = h.store.create_token("random-account-id", "mac", "Owner by email",
                                                h.now, "Owner@Example.com")
            status, session = h.request("GET", "/v1/mirsa-ai/session", token=secret)
            self.assertEqual(status, 200)
            self.assertEqual(session["role"], "owner")
            status, _ = h.request("GET", "/v1/mirsa-ai/admin/config", token=secret)
            self.assertEqual(status, 200)
        finally:
            h.close()

        static = "env-owner-device-secret-0123456789"
        h2 = Harness(owner_account_id="owner-1", owner_token_hash=sha256_hex(static))
        try:
            status, session = h2.request("GET", "/v1/mirsa-ai/session", token=static)
            self.assertEqual(status, 200)
            self.assertEqual(session["role"], "owner")
            self.assertEqual(session["deviceId"], "owner-env-device")
            status, _ = h2.request("POST", "/v1/mirsa-ai/admin/ping", token=static, body={"nonce": "z"})
            self.assertEqual(status, 200)
            # Any other token is still a regular user.
            _, other_secret = h2.mint("someone-else", "their-phone", "Regular")
            status, session = h2.request("GET", "/v1/mirsa-ai/session", token=other_secret)
            self.assertEqual(status, 200)
            self.assertEqual(session["role"], "user")
            status, _ = h2.request("GET", "/v1/mirsa-ai/admin/config", token=other_secret)
            self.assertEqual(status, 403)
        finally:
            h2.close()

    # 7 ------------------------------------------------------------------
    def test_websocket_rpc_role_checked_on_every_frame(self):
        # Unauthenticated handshake is rejected.
        bad = self.h.ws("not-a-real-token-000000000000")
        self.assertEqual(bad.status, 401)
        bad.close()

        # Regular user over WebSocket.
        ws = self.h.ws(self.user_secret)
        self.assertEqual(ws.status, 101)
        ws.send_json({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
        init = ws.recv_json()
        self.assertEqual(init["result"]["role"], "user")

        ws.send_json({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
        tools_list = ws.recv_json()
        self.assertEqual(tools_list["result"]["tools"], [])

        for i, method in enumerate(["tools/call", "admin.ping", "admin.config.set", "config.get",
                                    "tokens.list", "tokens.create", "audit.list", "admin.audit",
                                    "admin.tools.execute"], start=10):
            ws.send_json({"jsonrpc": "2.0", "id": i, "method": method,
                          "params": {"name": "echo", "arguments": {"a": 1}, "role": "owner"}})
            reply = ws.recv_json()
            self.assertEqual(reply["error"]["code"], -32003, method)

        ws.send_json({"jsonrpc": "2.0", "id": 30, "method": "chat.send", "params": {"message": "hi"}})
        chat = ws.recv_json()
        self.assertIn("Mirsa AI", chat["result"]["reply"])
        self.assertFalse(chat["result"]["toolsExecuted"])

        # Cannot disconnect another device over RPC either.
        ws.send_json({"jsonrpc": "2.0", "id": 31, "method": "device.disconnect",
                      "params": {"deviceId": "other-phone"}})
        self.assertEqual(ws.recv_json()["error"]["code"], -32003)
        ws.send_json({"jsonrpc": "2.0", "id": 32, "method": "device.disconnect", "params": {}})
        self.assertTrue(ws.recv_json()["result"]["connected"] is False)
        ws.close()

        # Owner over WebSocket: everything works.
        owner_ws = self.h.ws(self.h.owner_secret)
        self.assertEqual(owner_ws.status, 101)
        owner_ws.send_json({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
        self.assertEqual(owner_ws.recv_json()["result"]["role"], "owner")
        owner_ws.send_json({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
        names = {t["name"] for t in owner_ws.recv_json()["result"]["tools"]}
        self.assertIn("echo", names)
        owner_ws.send_json({"jsonrpc": "2.0", "id": 3, "method": "tools/call",
                            "params": {"name": "echo", "arguments": {"k": "v"}}})
        call = owner_ws.recv_json()
        self.assertFalse(call["result"]["isError"])
        self.assertIn('"k": "v"', call["result"]["content"][0]["text"])
        owner_ws.send_json({"jsonrpc": "2.0", "id": 4, "method": "admin.ping", "params": {"nonce": "n1"}})
        self.assertEqual(owner_ws.recv_json()["result"]["nonce"], "n1")
        owner_ws.send_json({"jsonrpc": "2.0", "id": 5, "method": "config.get", "params": {}})
        self.assertTrue(owner_ws.recv_json()["result"]["enabled"])
        owner_ws.send_json({"jsonrpc": "2.0", "id": 6, "method": "tokens.create",
                            "params": {"accountId": "user-55", "deviceId": "ws-device", "label": "WS"}})
        created = owner_ws.recv_json()["result"]
        self.assertTrue(created["secret"].startswith("mkai_"))
        owner_ws.send_json({"jsonrpc": "2.0", "id": 7, "method": "audit.list", "params": {"limit": 50}})
        self.assertGreater(len(owner_ws.recv_json()["result"]["entries"]), 0)

        # Revoking the owner token immediately invalidates the open WebSocket on the next frame.
        status, _ = self.h.request("DELETE", "/v1/mirsa-ai/admin/tokens/" + self.h.owner_meta["id"],
                                   token=self.h.owner_secret)
        self.assertEqual(status, 200)
        owner_ws.send_json({"jsonrpc": "2.0", "id": 8, "method": "admin.ping", "params": {}})
        closed = owner_ws.recv_json()
        self.assertEqual(closed["error"]["code"], -32001)
        owner_ws.close()
        status, _ = self.h.request("GET", "/v1/mirsa-ai/session", token=self.h.owner_secret)
        self.assertEqual(status, 401)


if __name__ == "__main__":
    unittest.main(verbosity=2)
