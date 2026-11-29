import { BUNDLE_RE, HASH_RE, acceptable, parseModelMap, sameTokens, tokens } from '../ar-localize/logic.mjs';
export { parseModelMap };
export class Fault extends Error { constructor(code, status = 400) { super(code); this.status = status; } }
export const fail = (code, status) => { throw new Fault(code, status); };
export const byteLength = s => new TextEncoder().encode(s).length;
export function safeText(s) {
  // No length cap any more: a long source is translated or stays original,
  // never rejected for its length (the old 1024 cap dropped long UI labels
  // at extraction, and one over-long item then failed the whole signing
  // batch server-side). Per-request totals still bound the request size
  // (validate maxTotal), and the 48KiB body cap still bounds transport.
  // Digit rule is 7+ CONSECUTIVE digits on purpose: a phone number or long
  // ID always contains such a run ('2298195' in '+49 (179) 2298195'), while
  // an ordinary date ('10.10.2026', longest run 4) is normal UI text and
  // must pass. The old separator-tolerant rule blocked every date.
  return typeof s === 'string' && s.trim().length > 0 &&
    !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f\u202a-\u202e\u2066-\u2069]/u.test(s) &&
    !/(?:https?:|www\.|mailto:|[\w.+-]+@[\w.-]+|\b[a-z0-9-]+\.(?:com|net|org|de|io|app)\b|[0-9０-９]{7,}|(?:bearer|password|passwd|secret|api[_ -]?key|token|address|phone|email|iban|ssn|姓名|身份证|手机号|密码|邮箱|住址)\s*[:=：]|(?:sk-|eyJ)[a-zA-Z0-9_-]{12}|[a-zA-Z0-9_+/=-]{40,}|(?:\/Users\/|\/home\/|file:\/\/))/iu.test(s);
}
export function runtimeSafeText(s) {
 // Queue screening for runtime (missing-label) strings. Latin UI text is
 // ordinary here, so the old CJK-only rule is gone (validate() no longer
 // rejects non-CJK runtime items either): years/dates (2026, 10.10.2026)
 // and slashes (On/Off, and/or) are normal labels, not secrets. What stays
 // blocked is the privacy core: mentions, Windows paths, credential words
 // and the CJK personal-data words. Long digit runs are still caught by
 // safeText (7+ digits); a 4-digit year alone is not a secret.
 const stripped=typeof s==='string'?s.replace(/%(?:[0-9]+\$)?[-+#0 ']*(?:\*|[0-9]+)?(?:\.(?:\*|[0-9]+))?(?:hh|ll|[hljztL])?[@a-zA-Z%]/g,''):'';
 return safeText(s) && !/(?:@|[\\]|token|secret|password|passwd|bearer|api.?key|authorization|cookie|private|密码|密钥|验证码|账户|账号|地址|姓名|电话|邮件|订单|余额|消息|聊天|身份证|信用卡)/iu.test(stripped);
}
export function validate(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) fail('bad_body');
  if (!['issue','dictionary','missing','refresh'].includes(body.action)) fail('bad_action');
  const keys = ['action','bundleId','revision','consent',...(body.action === 'issue' ? ['installationId'] : body.action === 'refresh' ? ['cursor','limit'] : ['items'])];
  if (Object.keys(body).some(k => !keys.includes(k))) fail('bad_fields');
  if (typeof body.bundleId !== 'string' || !BUNDLE_RE.test(body.bundleId) || !body.bundleId.includes('.')) fail('bad_bundle');
  if (typeof body.revision !== 'string' || !HASH_RE.test(body.revision)) fail('bad_revision');
  if (body.consent !== true) fail('consent_required',403);
  if (body.action === 'issue' && (typeof body.installationId !== 'string' || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(body.installationId))) fail('bad_installation');
  if (body.action === 'refresh') {
    // Paginated refresh: cursor is the id of the last entry of the previous
    // page (opaque to the client; null/omitted for the first page), limit is
    // the page size (server default 5000, clamped to 10000 in the RPC).
    // No total cap: the client pages until nextCursor is null, so a 50k-entry
    // dictionary arrives in full.
    if (body.cursor !== undefined && body.cursor !== null &&
        (typeof body.cursor !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.cursor))) fail('bad_cursor');
    if (body.limit !== undefined && body.limit !== null &&
        (typeof body.limit !== 'number' || !Number.isInteger(body.limit) || body.limit < 1 || body.limit > 10000)) fail('bad_limit');
    return { ...body, chars: 0 };
  }
  if (body.action === 'issue') return { ...body, chars: 0 };
  // Dictionary maxTotal is 16384 chars per request (was 8192): a single long
  // source must fit in its own group, and the client chunks groups at 8192,
  // so only a lone item over 16384 can trip this. The 48KiB body cap is the
  // ultimate transport bound. Missing keeps 2048 (the dylib chunks at 2048).
  const runtime = body.action === 'missing', maxItems = runtime ? 16 : 128, maxTotal = runtime ? 2048 : 16384;
  if (!Array.isArray(body.items) || !body.items.length || body.items.length > maxItems) fail('bad_items');
  const ids = new Set(); let chars = 0;
  for (const item of body.items) {
    if (!item || Object.keys(item).some(k => !['id','text'].includes(k)) || typeof item.id !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(item.id) || ids.has(item.id)) fail('bad_item');
    ids.add(item.id);
    if (!safeText(item.text)) fail('unsafe_text');
    if (runtime && !runtimeSafeText(item.text)) fail('unsafe_text');
    // No CJK gate: the runtime queue is language-agnostic since 9b708308
    // (client/dylib) — a Latin label is a valid missing label. The old
    // server-side not_cjk rejection is what kept Reloc batches out of the
    // queue even after the client fix was deployed.
    chars += item.text.length;
  }
  if (chars > maxTotal) fail('too_large',413);
  return { ...body, chars };
}
export function scopeAllowed(cap, body, now = Date.now()) {
  return !!cap && cap.revoked === false && cap.bundle_id === body.bundleId && cap.revision === body.revision &&
    Number.isFinite(Date.parse(cap.expires_at)) && Date.parse(cap.expires_at) > now;
}
export function filterTranslations(items, map) {
  const result = Object.create(null);
  if (!map || typeof map !== 'object' || Array.isArray(map)) return result;
  for (const {id,text} of items) {
    const out = Object.hasOwn(map,id) ? map[id] : undefined;
    if (typeof out === 'string' && safeText(out) && acceptable(text,out) && /[\u0600-\u06ff]/u.test(out) &&
      !/[\u3400-\u9fff]/u.test(out)) result[id] = out.trim();
  }
  return result;
}
// Name the exact safeText rule a candidate breaks. Returns null when the
// value passes every safeText check. The branches below are the single
// safeText alternation split apart in the same order, with the same `iu`
// flags, so the verdict never disagrees with safeText itself.
export function unsafeTextReason(value) {
  if (typeof value !== 'string') return 'not a string';
  if (value.trim().length === 0) return 'empty translation';
  if (/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f\u202a-\u202e\u2066-\u2069]/u.test(value)) return 'contains control or bidi-override characters';
  if (/(?:https?:|www\.|mailto:)/iu.test(value)) return 'contains a URL or mailto link';
  if (/[\w.+-]+@[\w.-]+/iu.test(value)) return 'contains an email address';
  if (/\b[a-z0-9-]+\.(?:com|net|org|de|io|app)\b/iu.test(value)) return 'contains a domain name';
  if (/[0-9０-９]{7,}/iu.test(value)) return 'contains a run of 7+ consecutive digits (phone/ID-like)';
  const cred = /(bearer|password|passwd|secret|api[_ -]?key|token|address|phone|email|iban|ssn|姓名|身份证|手机号|密码|邮箱|住址)\s*[:=：]/iu.exec(value);
  if (cred) return `contains the word '${cred[1]}' followed by ':' or '=' (credential/personal-data word)`;
  if (/(?:sk-|eyJ)[a-zA-Z0-9_-]{12}/iu.test(value)) return 'looks like an API key or JWT (sk-/eyJ prefix)';
  if (/[a-zA-Z0-9_+/=-]{40,}/iu.test(value)) return 'contains a 40+ character token-like run';
  if (/(?:\/Users\/|\/home\/|file:\/\/)/iu.test(value)) return 'contains a local file path';
  return null;
}
// Mirror of the printf conversion pattern in ../ar-localize/logic.mjs
// (PRINTF_RE, not exported): used ONLY to describe a reordering in the
// rejection message. The pass/fail decision always comes from sameTokens
// itself, so a drift here can only blur the wording, never the verdict.
const PRINTF_RE = /%(?:\d+\$)?#@\w+@|%(?:\d+\$)?[-+ 0#']*(?:\d+|\*(?:\d+\$)?)?(?:\.(?:\d+|\*(?:\d+\$)?))?(?:hh|h|ll|l|q|L|z|t|j)?[@diDuUoOxXeEfFgGaAcCsSpn]|%%/g;
function tokenRejection(source, out) {
  const count = (arr) => { const m = new Map(); for (const t of arr) m.set(t, (m.get(t) ?? 0) + 1); return m; };
  const src = count(tokens(source)), dst = count(tokens(out));
  const missing = [], extra = [];
  for (const [t, n] of src) { const d = n - (dst.get(t) ?? 0); for (let i = 0; i < d; i++) missing.push(t); }
  for (const [t, n] of dst) { const d = n - (src.get(t) ?? 0); for (let i = 0; i < d; i++) extra.push(t); }
  if (missing.length || extra.length) {
    const parts = [];
    if (missing.length) parts.push(`missing placeholder${missing.length > 1 ? 's' : ''} ${missing.map(t => `'${t}'`).join(', ')}`);
    if (extra.length) parts.push(`extra placeholder${extra.length > 1 ? 's' : ''} ${extra.map(t => `'${t}'`).join(', ')}`);
    return `placeholders changed: ${parts.join('; ')}`;
  }
  // Same token multiset: the only remaining sameTokens failure is order —
  // the source conversions are implicitly numbered and were reordered.
  const args = (s) => (s.match(PRINTF_RE) ?? []).filter(t => t !== '%%');
  const a = args(source), b = args(out);
  if (a.length !== b.length || a.some((v, i) => v !== b[i]))
    return `placeholders reordered (source order: ${a.join(', ') || 'none'}; translation order: ${b.join(', ') || 'none'})`;
  return 'placeholders changed order (same set, different order)';
}
// Diagnose exactly why a candidate translation fails the checks
// filterTranslations applies (safeText, then acceptable, then Arabic, then
// no CJK), in that order, so the operator can report which text and which
// rule failed instead of a bare 'unsafe output or changed placeholders'.
// Returns null when the candidate passes. `source` may be null, in which
// case only the checks that do not need it run (the token check is skipped).
export function translationRejection(source, value) {
  const unsafe = unsafeTextReason(value);
  if (unsafe) return unsafe;
  const out = String(value), t = out.trim();
  // acceptable(): trimmed length and control characters (safeText already
  // caps at 1024, so the 4000 limit is unreachable through the operator,
  // but it is part of the rule and kept for parity).
  if (t.length > 4000) return 'longer than 4000 characters';
  if (/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/.test(t)) return 'contains control characters';
  if (typeof source === 'string' && source && !sameTokens(source, out)) return tokenRejection(source, out);
  if (!/[\u0600-\u06ff]/u.test(out)) return 'contains no Arabic text';
  if (/[\u3400-\u9fff]/u.test(out)) return 'contains CJK characters';
  return null;
}
export function providerConfig(env) {
  // Fallback (2026-11-29): the deployed signing endpoint (staging host) had no
  // RUNTIME_* vars at all, so every dictionary call 503'd as not_configured and
  // the client silently signed an empty dictionary. The key may come from the
  // conventional GEMINI_API_KEY/LLM_API_KEY names (same secret class, same
  // provider — ar-localize already accepts LLM_API_KEY ?? GEMINI_API_KEY).
  // Model/origin/base are still exactly pinned below: an absent var falls back
  // to the one approved route only; a set-but-unapproved (or empty) value
  // still 503s, so there is no downgrade route. Nullish (??) on purpose:
  // an explicitly empty value must fail closed, not silently become a default.
  const model = env('RUNTIME_LLM_MODEL') ?? 'gemini-2.5-flash',
        key = env('RUNTIME_LLM_API_KEY') ?? env('GEMINI_API_KEY') ?? env('LLM_API_KEY'),
        base = env('RUNTIME_LLM_BASE_URL') ?? 'https://generativelanguage.googleapis.com/v1beta/openai';
  const allowed = (env('RUNTIME_STRONG_MODELS') ?? 'gemini-2.5-flash').split(',').map(x=>x.trim()).filter(Boolean);
  const origins = (env('RUNTIME_PROVIDER_ORIGINS') ?? 'https://generativelanguage.googleapis.com').split(',').map(x=>x.trim());
  let url; try { url = new URL(base); } catch { fail('not_configured',503); }
  if (model !== 'gemini-2.5-flash' || !key || !allowed.includes(model) ||
      url.origin !== 'https://generativelanguage.googleapis.com' ||
      url.pathname.replace(/\/$/,'') !== '/v1beta/openai' ||
      url.username || url.password || url.search || url.hash || !origins.includes(url.origin)) fail('not_configured',503);
  return { model, key, url: url.href.replace(/\/$/,'') + '/chat/completions' };
}
export async function readBounded(stream, max, signal) {
  if (!stream) fail('bad_body');
  const reader = stream.getReader(); let size = 0; const parts = [];
  const abort = () => { void reader.cancel().catch(()=>{}); };
  signal?.addEventListener('abort',abort,{once:true});
  try {
    while (true) {
      if (signal?.aborted) fail('timeout',503);
      const {done,value} = await reader.read();
      if (signal?.aborted) fail('timeout',503);
      if(done) break;
      size += value.byteLength; if(size > max) { await reader.cancel(); fail('too_large',413); }
      parts.push(value);
    }
    const data = new Uint8Array(size); let at = 0;
    for (const part of parts) { data.set(part,at); at += part.length; }
    return new TextDecoder('utf-8',{fatal:true}).decode(data);
  } finally { signal?.removeEventListener('abort',abort); reader.releaseLock(); }
}
export async function digest(token) {
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(token))),x=>x.toString(16).padStart(2,'0')).join('');
}
export function newToken() { return 'mrt1.' + Array.from(crypto.getRandomValues(new Uint8Array(32)),x=>x.toString(16).padStart(2,'0')).join(''); }
