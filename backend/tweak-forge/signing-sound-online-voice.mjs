// Staged extension of the existing authenticated chat/operator speech flow, never a new queue.
// Activation must supply the canonical transaction adapter and existing relay consumer together.
export const SOUND_VOICE_ACTIONS = new Set(['sound-voice-create','sound-voice-status','sound-voice-download','sound-voice-cancel']);
const uuid = x => typeof x === 'string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(x);
const formats = new Set(['aac','m4a','caf','wav','aif','aiff','mp3']);
const states = new Set(['queued','generating','ready','failed','cancelled','expired']);
const MAX_BYTES = 8 * 1024 * 1024;
const headers = {'cache-control':'private, no-store','x-content-type-options':'nosniff','referrer-policy':'no-referrer'};
const json = (b,status=200) => new Response(JSON.stringify(b),{status,headers:{...headers,'content-type':'application/json'}});
export function voiceInput(body) {
  if (!body || !SOUND_VOICE_ACTIONS.has(body.action) || !uuid(body.id)) throw Error('bad_request');
  const expected = body.action === 'sound-voice-create' ? ['action','id','text','targetDurationMS','format'] : ['action','id'];
  if (Object.keys(body).sort().join() !== expected.sort().join()) throw Error('bad_request');
  if (body.action === 'sound-voice-create' && (typeof body.text !== 'string' || !body.text.trim() ||
      [...body.text].length > 500 || new TextEncoder().encode(body.text).length > 2000 ||
      new TextDecoder().decode(new TextEncoder().encode(body.text)) !== body.text ||
      !Number.isInteger(body.targetDurationMS) || body.targetDurationMS < 1 || body.targetDurationMS > 60000 || !formats.has(body.format))) throw Error('bad_request');
  return body;
}
export function ownedVoice(row, owner, id) {
  return row && row.id === id && row.user_id === owner.user && row.device === owner.device;
}
function publicJob(row) {
  if (!states.has(row.status)) throw Error('invalid_result');
  const value = {id:row.id,status:row.status};
  if (row.status === 'ready') {
    if (!Number.isInteger(row.targetDurationMS) || row.targetDurationMS < 1 || row.targetDurationMS > 60000 || !Number.isInteger(row.size) || row.size < 1 || row.size > MAX_BYTES || row.mime !== 'audio/mp4' ||
        !Number.isInteger(row.durationMS) || row.durationMS < 1 || row.durationMS > Math.min(60000,row.targetDurationMS) ||
        typeof row.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(row.sha256)) throw Error('invalid_result');
    Object.assign(value,{size:row.size,mime:row.mime,durationMS:row.durationMS,sha256:row.sha256});
  }
  return value;
}
/**
 * Required approved canonical adapters, no in-memory quota or queue substitute.
 * authenticate(req,signal) validates getUser plus the existing device binding on EVERY operation.
 * reserveOriginal(owner,input,signal) performs ONE DB transaction with per-user advisory lock,
 * 10/hour and 2 active cap, immutable idempotency hash, 180-second expiry and owned message/thread
 * persistence into the EXISTING silent-review queue. A replay with different text/format/duration
 * returns conflict and consumes no extra quota. Returns {row,replayed}. No free-form user URLs.
 * wakeOriginal(row,signal) calls the EXISTING unansweredCommittedHook relay, not a new service.
 * ownedJob/ownedAudio/cancelOwned each independently enforce user+device+id+expiry and cancellation.
 * ownedAudio uses the EXISTING private speech artifact store and returns bytes, never a URL.
 * Consumer is the existing operator speech handler extended to recognize this typed request,
 * generate exactly the requested text, verify duration/hash and commit to existing owned audio.
 * It must recheck cancellation before generation and atomically before attachment commit.
 * Marker alone is not sufficient proof of activation; deployment review must verify live consumption.
 */
export function signingSoundOnlineVoice(adapters) {
  async function handle(req, body) {
    if (!SOUND_VOICE_ACTIONS.has(body?.action)) return null;
    const signal = AbortSignal.timeout(8000);
    try {
      const owner = await adapters.authenticate(req,signal);
      if (!owner || !uuid(owner.user) || !uuid(owner.device)) return json({error:'unauthorized'},401);
      try { voiceInput(body); } catch { return json({error:'bad_request'},400); }
      if (adapters.consumerProtocol !== 'mirsa-owned-sound-speech-v1' ||
          !['reserveOriginal','wakeOriginal','ownedJob','ownedAudio','cancelOwned'].every(k=>typeof adapters[k]==='function')) {
        return json({error:'sound_voice_not_activated'},503);
      }
      if (body.action === 'sound-voice-create') {
        const result = await adapters.reserveOriginal(owner,body,signal);
        if (result?.error === 'rate_limit') return json({error:'rate_limit'},429);
        if (result?.error === 'conflict') return json({error:'idempotency_conflict'},409);
        if (!ownedVoice(result?.row,owner,body.id)) return json({error:'not_found'},404);
        // Durable original is already on the current queue before this wake, so a lost wake is
        // recoverable through existing polling. Wake success does not claim synthesis completion.
        await adapters.wakeOriginal(result.row,signal);
        return json(publicJob(result.row),result.row.status==='ready'?200:202);
      }
      const row = await adapters.ownedJob(owner,body.id,signal);
      if (!ownedVoice(row,owner,body.id)) return json({error:'not_found'},404);
      if (!Number.isFinite(Date.parse(row.expiresAt)) || Date.parse(row.expiresAt) <= Date.now()) return json({id:body.id,status:'expired'},410);
      if (body.action === 'sound-voice-cancel') {
        const cancelled = await adapters.cancelOwned(owner,body.id,signal);
        if (!ownedVoice(cancelled,owner,body.id)) return json({error:'not_found'},404);
        return json(publicJob(cancelled));
      }
      const info = publicJob(row);
      if (body.action === 'sound-voice-status') return json(info);
      if (row.status !== 'ready') return json({error:'not_ready'},409);
      const bytes = await adapters.ownedAudio(owner,body.id,signal);
      if (!(bytes instanceof Uint8Array) || bytes.length !== info.size) throw Error('invalid_result');
      const hash = [...new Uint8Array(await crypto.subtle.digest('SHA-256',bytes))].map(x=>x.toString(16).padStart(2,'0')).join('');
      if (hash !== info.sha256) throw Error('invalid_result');
      // Fence cancellation/expiry during storage read. No direct storage keys go to clients.
      const current = await adapters.ownedJob(owner,body.id,signal);
      if (!ownedVoice(current,owner,body.id) || current.status !== 'ready' || current.sha256 !== info.sha256 || Date.parse(current.expiresAt)<=Date.now()) return json({error:'not_found'},404);
      return new Response(bytes,{headers:{...headers,'content-type':'audio/mp4','content-length':String(bytes.length)}});
    } catch {
      // Never expose tokens, text, private keys, storage errors or provider responses.
      return json({error:'sound_voice_unavailable'},503);
    }
  }
  return async function route(req, body) {
    let timer;
    try {
      return await Promise.race([handle(req,body),new Promise(resolve=>{
        timer=setTimeout(()=>resolve(json({error:'sound_voice_unavailable'},503)),8000);
      })]);
    } finally { clearTimeout(timer); }
  };
}
