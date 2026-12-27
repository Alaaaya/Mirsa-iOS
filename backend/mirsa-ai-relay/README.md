# Mirsa AI relay — owner-only admin, server-enforced

Standalone Python **standard library only** service (`http.server` + `sqlite3`)
that sits behind Caddy (HTTPS/WSS) on Alaa's Oracle Free Tier VM. It enforces
the Mirsa AI owner rules **on the server**, not only by hiding buttons in the app:

* **Every request is authenticated.** `Authorization: Bearer <device token>`
  is required everywhere (HTTP routes and the WebSocket JSON-RPC endpoint).
  Only the SHA-256 hash of each token is stored; presented tokens are hashed
  and compared in constant time (`hmac.compare_digest`). Missing, unknown or
  revoked tokens → `401 Unauthorized` (JSON-RPC `-32001` over WebSocket).
* **Role comes only from the server.** An authenticated account is `owner` iff
  its account id equals `MIRSA_AI_OWNER_ACCOUNT_ID` (or its account email
  equals `MIRSA_AI_OWNER_EMAIL`). Client hints like `X-Role: owner`,
  `isOwner: true`, `role: "owner"` or a body `accountId` never affect
  authorization.
* **Fail closed.** If neither owner variable is set, **nobody** is owner:
  every `/v1/mirsa-ai/admin/*` route answers `403 Forbidden`, including for
  tokens of the (then unknown) owner account.
* **Owner routes are re-verified on every single request / frame**: token
  lookup + role derivation happen per request, so revoking a token takes
  effect immediately (even on an already open WebSocket).
* **Regular users** can only: read their own session, chat (plain text only;
  tool-ish payloads are refused with `403`), and disconnect **their own**
  device (passing another `deviceId` → `403`, global relay config untouched).
* Every denied `401`/`403` attempt and every owner admin action is appended to
  an SQLite audit log (timestamp, caller account/device, route, action, result).

## Files

| File | Purpose |
| --- | --- |
| `relay.py` | server, SQLite store, HTTP + WebSocket JSON-RPC routing, CLI |
| `test_relay.py` | end-to-end tests on a real loopback server (HTTP + WS) |
| `test_pairing.py` | owner chat pairing: session returns the caller's own `accountId` only |
| `test_deepseek.py` | DeepSeek Flash text-only adapter against a local mock provider |

Run the tests from this directory:

```bash
python3 -m unittest -v          # or: python3 -m unittest -v test_relay
```

No third-party packages are required.

## Environment variables (no secrets in the repository)

| Variable | Required | Meaning |
| --- | --- | --- |
| `MIRSA_AI_OWNER_ACCOUNT_ID` | yes (unless email is used) | Account id that is the owner. Unset → fail-closed, nobody is owner. |
| `MIRSA_AI_OWNER_EMAIL` | optional | Alternative owner key (matched case-insensitively against token `accountEmail`). |
| `MIRSA_AI_OWNER_TOKEN_HASH` | optional | SHA-256 hex of a static owner device token (mint locally, set only the hash on the server). Ignored unless an owner key is configured. |
| `MIRSA_AI_DB_PATH` | yes in production | Path of the SQLite file (e.g. `/var/lib/mirsa-ai-relay/relay.sqlite3`). |
| `MIRSA_AI_HOST` / `MIRSA_AI_PORT` | optional | Bind address (default `127.0.0.1:8787`, loopback only — TLS is terminated by Caddy). |
| `DEEPSEEK_API_KEY` | optional (test env) | DeepSeek key read on the server only. Never logged, audited or returned. Missing key → calm Arabic fallback message. |
| `DEEPSEEK_MODEL` | optional | Model name, default `deepseek-flash`. |
| `DEEPSEEK_BASE_URL` | optional | Chat-completions URL, default `https://api.deepseek.com/v1/chat/completions`. Must be `https://`. |
| `DEEPSEEK_TIMEOUT_SECONDS` | optional | Provider timeout, default `15` (1–120). |
| `DEEPSEEK_MAX_MESSAGE_CHARS` | optional | Max chat message length, default `4000` (capped at 4000). |
| `DEEPSEEK_RATE_LIMIT` / `DEEPSEEK_RATE_WINDOW_SECONDS` | optional | Per account+device chat rate limit, default `30` requests per `60` seconds → `429 rate_limited`. |

Put these in a root-owned, mode `600` environment file such as
`/etc/mirsa-ai-relay.env`; never commit real values.

## HTTP API

All routes require `Authorization: Bearer <token>`. JSON in/out, body ≤ 64 KB.

### Regular user (also allowed for owner)

| Method & path | Notes |
| --- | --- |
| `GET /v1/mirsa-ai/session` | `{ role, accountId, deviceId, canAccessAdmin, canRunTools, connected }` — `accountId` is only the authenticated caller's own id; never leaks tokens/secrets/other devices. |
| `POST /v1/mirsa-ai/chat` | `{ "message": "..." }` → `{ reply, messageId, model, role, toolsExecuted: false, timestamp }`. Any tool-ish key (`tool`, `tools`, `tool_calls`, `method`, `mcp`, …) from a regular user → `403 tools_not_allowed` + audit. With the DeepSeek adapter enabled the request is text-only and stateless (short system message + current user message, never `tools`/`tool_choice`/`functions`/`function_call`), capped at `DEEPSEEK_MAX_MESSAGE_CHARS`, and rate limited per account+device (`429 { "error": "rate_limited" }`). Provider failure, timeout or missing key → one calm Arabic fallback reply with no key or raw provider detail. |
| `POST /v1/mirsa-ai/device/disconnect` | Disconnects only the caller's own device. A different `deviceId` in the body → `403`. Never touches global config, the kill switch, or other users. |

### Owner only (`403` for everyone else, even via direct request with spoofed headers/body)

| Method & path | Notes |
| --- | --- |
| `GET /v1/mirsa-ai/admin/config` | `{ enabled, killSwitch, relayUrl, model, updatedAt, updatedBy }` |
| `PUT /v1/mirsa-ai/admin/config` | Partial update of `enabled`, `killSwitch`, `relayUrl` (`wss://`/`https://` only), `model`. Setting `killSwitch: true` forces `enabled: false`; it must be released before re-enabling. |
| `GET /v1/mirsa-ai/admin/tokens` | Token metadata only — never the secret or hash. |
| `POST /v1/mirsa-ai/admin/tokens` | `{ accountId?, accountEmail?, deviceId?, label? }` → `201 { token: {…metadata…}, secret }`. The secret is returned **once**; only its hash is stored. |
| `DELETE /v1/mirsa-ai/admin/tokens/:id` | Revoke. Any later request with that token → `401`. |
| `GET /v1/mirsa-ai/admin/audit?limit=100` | Newest-first audit entries (includes denied `401`/`403` attempts). |
| `POST /v1/mirsa-ai/admin/ping` | `{ nonce? }` → `{ pong: true, nonce, serverTimestamp, serverTimeMs, service, version, role }` (echo smoke test). |
| `POST /v1/mirsa-ai/admin/tools/execute` | `{ tool, arguments }` → tool execution. Regular users get `403` even sending a raw MCP/tool payload directly. Built-in tools: `echo`, `time`, `list_tools`. |

### WebSocket JSON-RPC (`GET /v1/mirsa-ai/ws`, `Authorization: Bearer …`)

Authenticated at the upgrade (`401` otherwise), then **every frame** is
re-authenticated and re-authorized:

* `initialize`, `ping`, `chat.send`, `device.disconnect` (own device) — user + owner.
* `tools/list` — regular users get `tools: []`.
* `tools/call`, `tools.execute`, and any method starting with `admin.`,
  `audit.`, `tokens.`, `config.` → JSON-RPC error `-32003 Forbidden` for
  regular users (logged to audit). Owner gets the real result
  (`echo`/`time`/`list_tools`, `admin.ping`, `config.get/set`,
  `tokens.list/create/revoke`, `audit.list`, `admin.tools.execute`).
* Revoked token mid-connection → `-32001 Unauthorized` and the socket closes.

## CLI helpers

```bash
# Run the server (reads env vars above)
python3 relay.py serve --host 127.0.0.1 --port 8787 --db /var/lib/mirsa-ai-relay/relay.sqlite3

# Mint a device token (prints the secret exactly once; only its hash is stored)
python3 relay.py mint-token --db /var/lib/mirsa-ai-relay/relay.sqlite3 \
  --account-id alaa --device-id alaa-iphone --label "Alaa iPhone"

# Print the SHA-256 hex of a token (for MIRSA_AI_OWNER_TOKEN_HASH), token via stdin
python3 relay.py hash-token

# Inspect recent audit entries
python3 relay.py audit --db /var/lib/mirsa-ai-relay/relay.sqlite3 --limit 50
```

## Oracle Free Tier deployment (sketch)

1. **User + directories** (dedicated unprivileged account, private umask):

   ```bash
   sudo useradd --system --home-dir /var/lib/mirsa-ai-relay --shell /usr/sbin/nologin mirsa-relay
   sudo install -d -o mirsa-relay -g mirsa-relay -m 750 /var/lib/mirsa-ai-relay /opt/mirsa-ai-relay
   sudo install -o mirsa-relay -g mirsa-relay -m 640 relay.py /opt/mirsa-ai-relay/relay.py
   ```

2. **Environment file** `/etc/mirsa-ai-relay.env` (`root:root`, `600`):

   ```ini
   MIRSA_AI_OWNER_ACCOUNT_ID=alaa
   # MIRSA_AI_OWNER_EMAIL=owner@example.com
   # MIRSA_AI_OWNER_TOKEN_HASH=<python3 relay.py hash-token  < token.txt>
   MIRSA_AI_DB_PATH=/var/lib/mirsa-ai-relay/relay.sqlite3
   MIRSA_AI_HOST=127.0.0.1
   MIRSA_AI_PORT=8787
   # Optional DeepSeek Flash test environment (never commit a real key):
   # DEEPSEEK_API_KEY=...
   # DEEPSEEK_MODEL=deepseek-flash
   # DEEPSEEK_BASE_URL=https://api.deepseek.com/v1/chat/completions
   # DEEPSEEK_TIMEOUT_SECONDS=15
   # DEEPSEEK_MAX_MESSAGE_CHARS=4000
   # DEEPSEEK_RATE_LIMIT=30
   # DEEPSEEK_RATE_WINDOW_SECONDS=60
   ```

   Leave both owner keys unset temporarily if you want to prove fail-closed:
   every admin call must answer `403`.

3. **systemd unit** `/etc/systemd/system/mirsa-ai-relay.service`:

   ```ini
   [Unit]
   Description=Mirsa AI relay (owner-only admin)
   After=network.target

   [Service]
   User=mirsa-relay
   Group=mirsa-relay
   UMask=0077
   EnvironmentFile=/etc/mirsa-ai-relay.env
   ExecStart=/usr/bin/python3 /opt/mirsa-ai-relay/relay.py serve
   Restart=on-failure
   NoNewPrivileges=true
   PrivateTmp=true
   ProtectSystem=strict
   ProtectHome=true
   ReadWritePaths=/var/lib/mirsa-ai-relay

   [Install]
   WantedBy=multi-user.target
   ```

   `sudo systemctl daemon-reload && sudo systemctl enable --now mirsa-ai-relay`

4. **HTTPS/WSS with Caddy** (Caddy owns ports 80/443 and certificates).
   Add to `/etc/caddy/Caddyfile` (replace the host with your domain, which
   must resolve to the VM's public IP; open 80/443 in the OCI security list):

   ```
   relay.example.com {
       @mirsa path /v1/mirsa-ai/*
       handle @mirsa {
           reverse_proxy 127.0.0.1:8787
       }
       handle {
           respond 404
       }
   }
   ```

   `sudo caddy validate --config /etc/caddy/Caddyfile && sudo systemctl reload caddy`

   Caddy proxies WebSocket upgrades automatically (including
   `/v1/mirsa-ai/ws`). The relay itself binds loopback only and never opens a
   port to the internet.

5. **Smoke check** (from your laptop, token from `mint-token`):

   ```bash
   curl -sS -H "Authorization: Bearer $TOKEN" https://relay.example.com/v1/mirsa-ai/session
   curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
        -d '{"nonce":"check-1"}' https://relay.example.com/v1/mirsa-ai/admin/ping
   # Expected for the owner token: role "owner", pong true; for any other token: 403
   ```

## iOS bootstrap note

The iPhone app stores its device bearer token in the Keychain (service
`com.alaa.mirsa.ai.device`, account `device-token`, this-device-only). Mint a
token for the owner account with `mint-token` and provision that secret into
the app's Keychain (or set its SHA-256 as `MIRSA_AI_OWNER_TOKEN_HASH` on the
server and store the token on the device). The app calls
`GET /v1/mirsa-ai/session` and treats itself as owner **only** when the server
answers `role: "owner"` with `canAccessAdmin: true`.

The chat-only owner pairing screen (Settings → Mirsa AI → Owner Chat Pairing,
outside the owner admin gate) stores its token in a **separate** Keychain
namespace `com.alaa.mirsa.ai.chat-pairing` / `owner-device-token`
(this-device-only, non-synchronizable) and only ever calls
`GET /v1/mirsa-ai/session` and `POST /v1/mirsa-ai/chat` through its own
chat-only client — never the admin/tool controller. Its trusted HTTPS origin
comes from the build's Info.plist key `MirsaAIOwnerRelayOrigin` (scheme + host
only; fill it with the deployed relay origin before use). Set
`MIRSA_AI_OWNER_ACCOUNT_ID=alaa`.

## What still needs live deployment

Nothing in this repository can configure Alaa's Oracle VM. Live deployment
requires: copying `relay.py`, setting the env vars, running the systemd unit,
pointing Caddy/DNS at the VM, and minting the owner's device token.
