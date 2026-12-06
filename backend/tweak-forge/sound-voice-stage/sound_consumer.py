"""Staged extension of the existing trusted manual speech bridge. No server or polling daemon."""
import argparse, base64, hashlib, importlib.util, json, os
from pathlib import Path
import uuid

def load_bridge(path):
    spec = importlib.util.spec_from_file_location("mirsa_existing_speech_bridge", path)
    bridge = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bridge)
    return bridge

def consume(bridge, thread_id, job_id, prepared, language="ar"):
    """Kat invokes this after reading the existing unanswered event and full operator context."""
    for value in (thread_id, job_id):
        if str(uuid.UUID(value)) != value:
            raise ValueError("invalid_scope")
    prepared = Path(prepared)
    if prepared.is_symlink():
        raise ValueError("unsafe_prepared_file")
    if prepared.exists():
        envelope = json.loads(prepared.read_text())
        if envelope.get("threadID") != thread_id or envelope.get("id") != job_id:
            raise ValueError("prepared_scope")
        # Renew the SAME persisted lease after a process restart. A ready replay is
        # completed below even when claim correctly returns not_pending.
        renewal = bridge.operator({"action": "chat-operator-sound-claim", "threadID": thread_id,
                                   "id": job_id, "lease": envelope["lease"]})
        if renewal.get("error") not in (None, "not_pending"):
            raise ValueError("prepared_lease_lost")
    else:
        lease = str(uuid.uuid4())
        j = bridge.operator({"action": "chat-operator-sound-claim", "threadID": thread_id, "id": job_id, "lease": lease})
        if j.get("error"):
            raise ValueError("job_not_claimed")
        if (j.get("id"), j.get("thread_id"), j.get("request_id")) != (job_id, thread_id, job_id):
            raise ValueError("claim_scope")
        try:
            read = bridge.operator({"action": "chat-operator-read", "threadID": thread_id})
            typed = next(x for x in read["soundVoice"]["jobs"] if x["id"] == job_id)
            request = next(x for x in read["context"]["messages"] if x["id"] == job_id and x["role"] == "user")
            if typed["text"] != j["text"] or request["text"] != j["text"]:
                raise ValueError("text_scope")
            # Exact persisted text, never a response invented by an autonomous model.
            raw, ms, provider = bridge.synthesize(j["text"], "Charon", language)
            if not 1 <= ms <= j["target_ms"]:
                raise ValueError("target_duration_exceeded")
            audio = {"action": "chat-operator-send-audio", "id": str(uuid.uuid4()),
                     "threadID": thread_id, "requestMessageID": job_id, "requestedByUser": True,
                     "requestEvidence": "Typed owned sound replacement request " + job_id,
                     "reviewedText": j["text"], "contextSHA256": read["audioReplyContextSHA256"],
                     "stateToken": read["context"]["stateToken"], "voice": "Charon", "provider": provider,
                     "durationMS": ms, "sha256": hashlib.sha256(raw).hexdigest(),
                     "base64": base64.b64encode(raw).decode("ascii")}
            envelope = {"action": "chat-operator-sound-complete", "id": job_id, "threadID": thread_id,
                        "lease": lease, "audio": audio}
            fd = os.open(prepared, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w") as out:
                json.dump(envelope, out, ensure_ascii=False)
                out.flush()
                os.fsync(out.fileno())
        except Exception:
            try:
                bridge.operator({"action": "chat-operator-sound-fail", "id": job_id, "threadID": thread_id, "lease": lease})
            except Exception:
                pass
            raise
    done = bridge.operator(envelope)
    if done.get("id") != job_id or done.get("status") != "ready":
        raise ValueError("owned_completion_not_confirmed")
    prepared.unlink()
    return {"id": job_id, "status": "ready"}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bridge", required=True, help="Existing trusted tts_worker.py absolute path")
    parser.add_argument("--thread", required=True)
    parser.add_argument("--job", required=True)
    parser.add_argument("--prepared-file", required=True)
    parser.add_argument("--language", choices=["ar", "en", "de", "kmr", "ckb"], default="ar")
    parser.add_argument("--send", action="store_true", required=True)
    args = parser.parse_args()
    print(json.dumps(consume(load_bridge(args.bridge), args.thread, args.job, args.prepared_file, args.language)))

if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Provider and credentials must never appear in logs.
        print(json.dumps({"status": "failed", "error": type(error).__name__}))
        raise SystemExit(1)
