#!/usr/bin/env python3
"""Tests for the optional DeepSeek Flash text-only chat adapter.

A loopback mock provider proves, without any real network or real key:
* the provider body is text-only (no tools/tool_choice/functions/function_call),
* requests are stateless (short system + current user message only),
* the message length cap is enforced before any provider call,
* per account/device rate limiting returns 429 rate_limited,
* timeout / provider failure / malformed reply / missing key return a calm
  Arabic fallback message without stack trace, key or raw provider detail,
* the API key never appears in responses, audit entries or request echoes.
"""

import json
import os
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

from relay import (
    DEEPSEEK_DEFAULT_BASE_URL,
    DEEPSEEK_DEFAULT_MODEL,
    DEEPSEEK_DEFAULT_TIMEOUT,
    DEEPSEEK_UNAVAILABLE_REPLY,
    DeepSeekConfig,
    RelayApp,
    RelayHTTPServer,
    RelayStore,
    app_from_env,
)

FAKE_KEY = "sk-test-deepseek-secret-0123456789abcdef"


class MockDeepSeek:
    def __init__(self):
        self.requests = []
        self.reply_text = "مرحبا من المزوّد التجريبي"
        self.fail_body = "upstream exploded " + FAKE_KEY + " raw-detail"
        parent = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                return

            def _send(self, status, body_bytes, content_type="application/json"):
                try:
                    self.send_response(status)
                    self.send_header("Content-Type", content_type)
                    self.send_header("Content-Length", str(len(body_bytes)))
                    self.end_headers()
                    self.wfile.write(body_bytes)
                except (BrokenPipeError, ConnectionResetError):
                    # The relay timed out and hung up; nothing to send.
                    pass

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0") or "0")
                raw = self.rfile.read(length)
                try:
                    parsed = json.loads(raw.decode("utf-8"))
                except ValueError:
                    parsed = None
                parent.requests.append({
                    "path": self.path,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "raw": raw,
                    "json": parsed,
                })
                message = ""
                if isinstance(parsed, dict):
                    messages = parsed.get("messages") or []
                    if messages and isinstance(messages[-1], dict):
                        message = str(messages[-1].get("content") or "")
                if message == "slow":
                    time.sleep(0.6)
                if message == "fail":
                    self._send(500, parent.fail_body.encode("utf-8"), "text/plain")
                    return
                if message == "badjson":
                    self._send(200, b"not-json-at-all", "text/plain")
                    return
                if message == "empty":
                    self._send(200, json.dumps({"choices": [{"message": {"content": "  "}}]}).encode("utf-8"))
                    return
                payload = {
                    "id": "chatcmpl-mock",
                    "object": "chat.completion",
                    "model": parsed.get("model") if isinstance(parsed, dict) else None,
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": parent.reply_text}}],
                }
                self._send(200, json.dumps(payload).encode("utf-8"))

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever,
                                       kwargs={"poll_interval": 0.02}, daemon=True)
        self.thread.start()

    @property
    def url(self):
        return "http://127.0.0.1:%d/chat/completions" % self.port

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class DeepSeekHarness:
    def __init__(self, **config_overrides):
        self.tmp = tempfile.TemporaryDirectory()
        db = os.path.join(self.tmp.name, "relay.sqlite3")
        self.store = RelayStore(db)
        self.now = [1_800_000_000.0]
        self.clock = lambda: self.now[0]
        self.mock = MockDeepSeek()
        settings = dict(
            api_key=FAKE_KEY,
            model="deepseek-flash",
            base_url=self.mock.url,
            timeout=5.0,
            max_message_chars=4000,
            rate_limit=50,
            rate_window=60.0,
            allow_insecure_loopback=True,
        )
        settings.update(config_overrides)
        self.config = DeepSeekConfig(**settings)
        self.app = RelayApp(self.store, owner_account_id="alaa", clock=self.clock,
                            deepseek=self.config)
        self.server = RelayHTTPServer(("127.0.0.1", 0), self.app)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever,
                                       kwargs={"poll_interval": 0.02}, daemon=True)
        self.thread.start()
        _, self.owner_secret = self.store.create_token("alaa", "owner-iphone", "Owner", self.now[0])
        _, self.owner_second_secret = self.store.create_token("alaa", "owner-iphone-2", "Owner 2", self.now[0])
        _, self.user_secret = self.store.create_token("user-1", "user-phone", "User", self.now[0])

    def request(self, method, path, token=None, body=None, headers=None):
        import http.client
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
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

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.mock.close()
        self.tmp.cleanup()


class DeepSeekAdapterTests(unittest.TestCase):
    def setUp(self):
        self.h = DeepSeekHarness()

    def tearDown(self):
        self.h.close()

    def test_request_is_text_only_and_stateless(self):
        status, first = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.h.owner_secret,
                                       body={"message": "first private context"})
        self.assertEqual(status, 200, first)
        self.assertEqual(first["reply"], self.h.mock.reply_text)
        self.assertEqual(first["model"], "deepseek-flash")
        self.assertFalse(first["toolsExecuted"])

        status, second = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.h.owner_secret,
                                        body={"message": "second message"})
        self.assertEqual(status, 200, second)
        self.assertEqual(len(self.h.mock.requests), 2)

        for recorded in self.h.mock.requests:
            self.assertEqual(recorded["path"], "/chat/completions")
            self.assertEqual(recorded["headers"].get("authorization"), "Bearer " + FAKE_KEY)
            body = recorded["json"]
            self.assertIsInstance(body, dict)
            for forbidden in ("tools", "tool_choice", "functions", "function_call",
                              "tool_calls", "mcp", "tool"):
                self.assertNotIn(forbidden, body)
            self.assertEqual(body["model"], "deepseek-flash")
            self.assertEqual(body["messages"][0]["role"], "system")
            self.assertEqual(body["messages"][1]["role"], "user")
            self.assertEqual(len(body["messages"]), 2)

        # Stateless: the second request carries only the current user message.
        second_body = self.h.mock.requests[1]["json"]
        self.assertEqual(second_body["messages"][1]["content"], "second message")
        dumped = json.dumps(second_body, ensure_ascii=False)
        self.assertNotIn("first private context", dumped)
        self.assertNotIn(self.h.mock.reply_text, dumped)

        # The key never appears in a response or in the audit log.
        raw_responses = json.dumps([first, second], ensure_ascii=False)
        self.assertNotIn(FAKE_KEY, raw_responses)
        self.assertNotIn(FAKE_KEY, json.dumps(self.h.store.list_audit(500)))

    def test_regular_user_chat_tool_payload_still_403_before_provider(self):
        status, body = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.h.user_secret,
                                      body={"message": "run", "tools": [{"name": "echo"}]})
        self.assertEqual(status, 403)
        self.assertEqual(body.get("reason"), "tools_not_allowed")
        self.assertEqual(self.h.mock.requests, [])

    def test_message_length_limit_blocks_before_provider(self):
        h = DeepSeekHarness(max_message_chars=10)
        try:
            status, body = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                     body={"message": "x" * 11})
            self.assertEqual(status, 400)
            self.assertEqual(body.get("error"), "message_too_long")
            self.assertEqual(h.mock.requests, [])

            status, body = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                     body={"message": "x" * 10})
            self.assertEqual(status, 200, body)
            self.assertEqual(len(h.mock.requests), 1)
        finally:
            h.close()

    def test_rate_limit_returns_429_per_account_device(self):
        h = DeepSeekHarness(rate_limit=2, rate_window=60.0)
        try:
            for i in range(2):
                status, _ = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                      body={"message": "hello %d" % i})
                self.assertEqual(status, 200)
            status, body = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                     body={"message": "hello 3"})
            self.assertEqual(status, 429)
            self.assertEqual(body.get("error"), "rate_limited")
            self.assertEqual(len(h.mock.requests), 2)

            # A different device on the same account has its own bucket.
            status, _ = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_second_secret,
                                  body={"message": "other device"})
            self.assertEqual(status, 200)
            self.assertEqual(len(h.mock.requests), 3)

            # After the window passes the first device is allowed again.
            h.now[0] += 61.0
            status, _ = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                  body={"message": "hello again"})
            self.assertEqual(status, 200)
            self.assertEqual(len(h.mock.requests), 4)

            rate_denied = [e for e in h.store.list_audit(500) if e["action"] == "chat.rate_limited"]
            self.assertEqual(len(rate_denied), 1)
            self.assertEqual(rate_denied[0]["status"], 429)
            self.assertNotIn("hello 3", json.dumps(rate_denied))
        finally:
            h.close()

    def test_timeout_returns_calm_arabic_message_without_leaks(self):
        h = DeepSeekHarness(timeout=0.2)
        try:
            started = time.monotonic()
            status, body = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                     body={"message": "slow"})
            elapsed = time.monotonic() - started
            self.assertEqual(status, 200, body)
            self.assertEqual(body["reply"], DEEPSEEK_UNAVAILABLE_REPLY)
            self.assertEqual(body["model"], "unavailable")
            self.assertFalse(body["toolsExecuted"])
            self.assertLess(elapsed, 0.55)
            raw = json.dumps(body, ensure_ascii=False)
            self.assertNotIn(FAKE_KEY, raw)
            self.assertNotIn("Traceback", raw)
            self.assertNotIn("raw-detail", raw)
        finally:
            h.close()

    def test_provider_failure_and_malformed_reply_are_sanitized(self):
        for message in ("fail", "badjson", "empty"):
            status, body = self.h.request("POST", "/v1/mirsa-ai/chat", token=self.h.owner_secret,
                                          body={"message": message})
            self.assertEqual(status, 200, (message, body))
            self.assertEqual(body["reply"], DEEPSEEK_UNAVAILABLE_REPLY, message)
            self.assertEqual(body["model"], "unavailable", message)
            raw = json.dumps(body, ensure_ascii=False)
            self.assertNotIn(FAKE_KEY, raw)
            self.assertNotIn("upstream exploded", raw)
            self.assertNotIn("raw-detail", raw)
            self.assertNotIn("Traceback", raw)
        audit = json.dumps(self.h.store.list_audit(500), ensure_ascii=False)
        self.assertNotIn(FAKE_KEY, audit)
        self.assertNotIn("upstream exploded", audit)
        self.assertNotIn("raw-detail", audit)
        failures = [e for e in self.h.store.list_audit(500) if e["action"] == "chat.provider_unavailable"]
        self.assertEqual(len(failures), 3)
        self.assertEqual({e["detail"] for e in failures}, {"provider unavailable"})

    def test_missing_key_or_insecure_url_never_calls_provider(self):
        for settings in (
            dict(api_key=""),
            dict(base_url="http://example.invalid/chat/completions", allow_insecure_loopback=False),
        ):
            h = DeepSeekHarness(**settings)
            try:
                status, body = h.request("POST", "/v1/mirsa-ai/chat", token=h.owner_secret,
                                         body={"message": "hello"})
                self.assertEqual(status, 200, body)
                self.assertEqual(body["reply"], DEEPSEEK_UNAVAILABLE_REPLY)
                self.assertEqual(body["model"], "unavailable")
                self.assertEqual(h.mock.requests, [])
            finally:
                h.close()

    def test_env_configuration_defaults_and_validation(self):
        config = DeepSeekConfig.from_env({})
        self.assertEqual(config.api_key, "")
        self.assertEqual(config.model, DEEPSEEK_DEFAULT_MODEL)
        self.assertEqual(config.model, "deepseek-flash")
        self.assertEqual(config.base_url, DEEPSEEK_DEFAULT_BASE_URL)
        self.assertEqual(config.base_url, "https://api.deepseek.com/v1/chat/completions")
        self.assertEqual(config.timeout, DEEPSEEK_DEFAULT_TIMEOUT)
        self.assertEqual(config.timeout, 15.0)
        self.assertEqual(config.max_message_chars, 4000)
        self.assertFalse(config.allow_insecure_loopback)
        self.assertFalse(config.usable())

        config = DeepSeekConfig.from_env({
            "DEEPSEEK_API_KEY": "  " + FAKE_KEY + "  ",
            "DEEPSEEK_MODEL": "deepseek-flash",
            "DEEPSEEK_BASE_URL": "https://api.deepseek.com/v1/chat/completions",
            "DEEPSEEK_TIMEOUT_SECONDS": "25",
            "DEEPSEEK_MAX_MESSAGE_CHARS": "1200",
            "DEEPSEEK_RATE_LIMIT": "7",
            "DEEPSEEK_RATE_WINDOW_SECONDS": "30",
        })
        self.assertEqual(config.api_key, FAKE_KEY)
        self.assertEqual(config.timeout, 25.0)
        self.assertEqual(config.max_message_chars, 1200)
        self.assertEqual(config.rate_limit, 7)
        self.assertEqual(config.rate_window, 30.0)
        self.assertTrue(config.usable())

        # Invalid values fall back to safe defaults; plain http is rejected.
        config = DeepSeekConfig.from_env({
            "DEEPSEEK_API_KEY": FAKE_KEY,
            "DEEPSEEK_TIMEOUT_SECONDS": "not-a-number",
            "DEEPSEEK_MAX_MESSAGE_CHARS": "999999",
            "DEEPSEEK_BASE_URL": "http://api.deepseek.com/v1/chat/completions",
        })
        self.assertEqual(config.timeout, DEEPSEEK_DEFAULT_TIMEOUT)
        self.assertEqual(config.max_message_chars, 4000)
        self.assertFalse(config.url_valid())
        self.assertFalse(config.usable())

    def test_app_from_env_wires_owner_and_deepseek(self):
        env = {
            "MIRSA_AI_OWNER_ACCOUNT_ID": "alaa",
            "DEEPSEEK_API_KEY": FAKE_KEY,
            "DEEPSEEK_MODEL": "deepseek-flash",
        }
        with mock.patch.dict(os.environ, env, clear=True):
            with tempfile.TemporaryDirectory() as tmp:
                app = app_from_env(db_path=os.path.join(tmp, "relay.sqlite3"))
        self.assertEqual(app.owner_account_id, "alaa")
        self.assertIsNotNone(app.deepseek)
        self.assertEqual(app.deepseek.model, "deepseek-flash")
        self.assertEqual(app.deepseek.api_key, FAKE_KEY)
        self.assertEqual(app.max_message_chars, 4000)


if __name__ == "__main__":
    unittest.main(verbosity=2)
