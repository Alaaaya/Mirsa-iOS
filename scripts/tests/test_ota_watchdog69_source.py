"""Focused source/provenance regressions, not native execution clearance."""
import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BASELINE = "bc50dd5b7a27ff58e2d4b7b2fad27836e00572ae"
spec = importlib.util.spec_from_file_location("ota_precommit", ROOT / "scripts/prepare-ota-watchdog69-precommit.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)
scope_spec = importlib.util.spec_from_file_location("ota_scope", ROOT / "scripts/tests/ota_watchdog69_scope.py")
scope = importlib.util.module_from_spec(scope_spec)
scope_spec.loader.exec_module(scope)


NEW_GUARD_BLOCK = '        if f == "ios-app/Apps/CertificateOTA.swift":\n            original = subprocess.check_output(["git", "show", BASE + ":" + f], cwd=root)\n            check(accepts_exact_certificate_ota_decomposition(f, original, (root/f).read_bytes()),\n                  f"scope drift outside exact approved OTA expression decomposition: {f}")\n            # Additional proof checks do not replace any existing theme gate.\n            for flags in ([], ["-O"]):\n                result = subprocess.run([sys.executable, *flags, str(root/"scripts/tests/test_ota_watchdog69_source.py")], cwd=root)\n                check(result.returncode == 0, "exact OTA decomposition mutation/provenance regressions")\n        elif f == "ios-app/Apps/SigningSoundEditor.swift":\n            # UI-only sound editor. Its only accepted change is the theme switch\n            # (.preferredColorScheme(.dark) -> MirsaPalette.scheme), proven byte-for-byte\n            # against the baseline file instead of a blanket name allowlist.\n            original = subprocess.check_output(["git", "show", BASE + ":" + f], cwd=root)\n            expected = original.replace(b".preferredColorScheme(.dark)", b".preferredColorScheme(MirsaPalette.scheme)")\n            check(expected != original and expected == (root/f).read_bytes(),\n                  f"scope drift outside preferredColorScheme theme switch: {f}")\n        else:\n            check(False, f"scope drift: {f}")\n'


class OTAWatchdog69SourceTests(unittest.TestCase):
    def test_guard_preserves_every_original_check_and_baseline(self):
        guard = (ROOT / "scripts/tests/test_theme_hark69_source.py").read_text()
        self.assertIn('BASE = "477c8ab"', guard)
        guard = guard.replace("from ota_watchdog69_scope import accepts_exact_certificate_ota_decomposition\n", "", 1)
        guard = guard.replace(NEW_GUARD_BLOCK, '        check(False, f"scope drift: {f}")', 1)
        self.assertEqual(hashlib.sha256(guard.encode()).hexdigest(),
                         "0f7998b9ba647ebb18e46c833e1db50cac5db73cf1f19dd48039c19e2153db55")

    def test_scope_accepts_only_reviewed_before_after_and_same_rest(self):
        original = subprocess.check_output(["git", "show", scope.BASELINE + ":" + scope.PATH], cwd=ROOT)
        candidate = (ROOT / scope.PATH).read_bytes()
        self.assertTrue(scope.accepts_exact_certificate_ota_decomposition(scope.PATH, original, candidate))
        bp, br, bs = scope.parts(original)
        ap, ar, ass = scope.parts(candidate)
        self.assertEqual(bp, ap)
        self.assertEqual(bs, ass)
        self.assertEqual(hashlib.sha256(br).hexdigest(), scope.BEFORE_RUN_SHA256)
        self.assertEqual(hashlib.sha256(ar).hexdigest(), scope.AFTER_RUN_SHA256)
        self.assertEqual(hashlib.sha256(original).hexdigest(), scope.BEFORE_SHA256)
        self.assertEqual(hashlib.sha256(candidate).hexdigest(), scope.AFTER_SHA256)

    def test_negative_mutations_reject_other_paths_baselines_and_source_changes(self):
        original = subprocess.check_output(["git", "show", scope.BASELINE + ":" + scope.PATH], cwd=ROOT)
        candidate = (ROOT / scope.PATH).read_bytes()
        accept = scope.accepts_exact_certificate_ota_decomposition
        for path in ("CertificateOTA.swift", "ios-app/Apps/CertificateOther.swift",
                     "ios-app/Apps/CertificateInstall.swift", "../" + scope.PATH):
            with self.subTest(path=path):
                self.assertFalse(accept(path, original, candidate))
        for raw in (original, candidate + b"\n", b" " + candidate, candidate[:-1], b"", None):
            with self.subTest(mutation="unreviewed full file"):
                self.assertFalse(accept(scope.PATH, original, raw))
        for baseline in (original + b"\n", candidate, b"", None):
            with self.subTest(mutation="baseline"):
                self.assertFalse(accept(scope.PATH, baseline, candidate))
        mutations = [
            (b"guard !finished else", b"guard finished else"),
            (b"c?.resume(with: result)", b"c?.resume(with: result); c?.resume(with: result)"),
            (b"worker?.cancel(); timer?.cancel()", b"timer?.cancel()"),
            (b"try Task.checkCancellation()", b"try Task<Never, Never>.checkCancellation()"),
            (b"@MainActor () async throws -> T", b"() async throws -> T"),
            (b"let cancelWait: @Sendable", b"let cancelWait:"),
            (b"box.finish(.failure(error))", b"box.finish(.failure(CancellationError()))"),
            (b"withCheckedThrowingContinuation", b"withUnsafeThrowingContinuation"),
            (b"idleTimeout: TimeInterval = 45", b"idleTimeout: TimeInterval = 46"),
            (b"tick: TimeInterval = 5", b"tick: TimeInterval = 6"),
            (b"if idle >= idleTimeout", b"if idle > idleTimeout"),
            (b"URLError.timedOut.rawValue", b"URLError.cancelled.rawValue"),
            (b"box.lastActivity = ProcessInfo", b"box.lastActivity = 0 + ProcessInfo"),
            (b"diagnostic(waiting +", b"diagnostic(waiting + \"extra\" +"),
            (b"box.finish(.success(value))", b"box.finish(.success(value)); box.finish(.success(value))"),
            (b"Task { @MainActor in box.finish", b"Task.detached { @MainActor in box.finish"),
            (b"static let endpoint =", b"static let changedEndpoint ="),
        ]
        for before, after in mutations:
            with self.subTest(mutation=before):
                self.assertIn(before, candidate)
                self.assertFalse(accept(scope.PATH, original, candidate.replace(before, after, 1)))
        prefix, region, suffix = scope.parts(candidate)
        for offset in (0, len(prefix)-1, len(prefix), len(prefix)+len(region)//2,
                       len(prefix)+len(region), len(candidate)-1):
            changed = bytearray(candidate)
            changed[offset] ^= 1
            with self.subTest(offset=offset):
                self.assertFalse(accept(scope.PATH, original, bytes(changed)))

    def test_only_authorized_expression_decomposition(self):
        current = (ROOT / "ios-app/Apps/CertificateOTA.swift").read_text()
        baseline = subprocess.check_output(["git", "show", BASELINE + ":ios-app/Apps/CertificateOTA.swift"],
                                           cwd=ROOT, text=True)
        # Inverting only the approved typed splits must restore the entire file.
        current = current.replace("        let waitForResult: @MainActor () async throws -> T = {\n",
                                  "        return try await withTaskCancellationHandler {\n", 1)
        current = current.replace("withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in",
                                  "withCheckedThrowingContinuation { c in", 1)
        current = current.replace("box.worker = Task<Void, Never>", "box.worker = Task", 1)
        current = current.replace("box.timer = Task<Void, Never>", "box.timer = Task", 1)
        current = current.replace(
            '                        let elapsedSeconds: String = String(Int(now - box.started))\n'
            '                        let idleSeconds: String = String(Int(idle))\n'
            '                        let waiting: String = "[mirsa-time] ota upload-" + phase + " waiting elapsed=" + elapsedSeconds\n'
            '                        diagnostic(waiting + "s idle=" + idleSeconds + "s")',
            '                        diagnostic("[mirsa-time] ota upload-" + phase + " waiting elapsed=" + String(Int(now - box.started)) + "s idle=" + String(Int(idle)) + "s")', 1)
        current = current.replace(
            "        }\n        let cancelWait: @Sendable () -> Void = {\n"
            "            Task { @MainActor in box.finish(.failure(CancellationError())) }\n"
            "        }\n"
            "        return try await withTaskCancellationHandler(operation: waitForResult, onCancel: cancelWait)",
            "        } onCancel: {\n"
            "            Task { @MainActor in box.finish(.failure(CancellationError())) }\n"
            "        }", 1)
        # Approved 3.6.1 German localization: the timeout message became a formatted template.
        current = current.replace(
            '                            let message = String(format: personalText("Upload stalled during %@. No progress for 45 seconds. Try again.",\n'
            '                                "توقف الرفع بمرحلة %@. ما صار تقدم خلال 45 ثانية. جرب مرة تانية."), phase)',
            '                            let message = personalText("Upload stalled during " + phase + ". No progress for 45 seconds. Try again.",\n'
            '                                "توقف الرفع بمرحلة " + phase + ". ما صار تقدم خلال 45 ثانية. جرب مرة تانية.")', 1)
        self.assertEqual(current, baseline)

    def test_continuation_and_terminal_transition_are_unchanged(self):
        current = (ROOT / "ios-app/Apps/CertificateOTA.swift").read_text()
        baseline = subprocess.check_output(["git", "show", BASELINE + ":ios-app/Apps/CertificateOTA.swift"],
                                           cwd=ROOT, text=True)
        start, end = "    private func finish(", "    static func run("
        self.assertEqual(builder.exact_between(current, start, end),
                         builder.exact_between(baseline, start, end))
        self.assertIn("try Task.checkCancellation()\n            return try await withCheckedThrowingContinuation", current)
        watchdog = builder.exact_between(current, "@MainActor final class OTAUploadWatchdog<T> {", "\nfinal class OTANoRedirect:")
        self.assertNotIn("@unchecked Sendable", watchdog)
        self.assertNotIn("Task.detached", watchdog)

    def test_payload_has_exact_production_bytes_and_hashes(self):
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder)
            proof = builder.prepare(out)
            dispatch = json.loads((out / "dispatch.json").read_text())
            raw = base64.b64decode(dispatch["inputs"]["candidate_b64"], validate=True)
            digest = lambda b: hashlib.sha256(b).hexdigest()
            self.assertEqual(digest(raw), dispatch["inputs"]["candidate_sha256"])
            self.assertEqual(digest(raw), proof["payloadSHA256"])
            self.assertEqual(raw, (out / "Watchdog69Candidate.swift").read_bytes())
            source = (ROOT / proof["sourcePath"]).read_bytes()
            self.assertEqual(digest(source), proof["sourceSHA256"])
            watchdog = builder.exact_between(source.decode(), "@MainActor final class OTAUploadWatchdog<T> {",
                                             "\nfinal class OTANoRedirect:")
            self.assertEqual(digest(watchdog.encode()), proof["watchdogSHA256"])
            self.assertEqual(raw.decode().count(watchdog), 1)
            self.assertLess(len(json.dumps(dispatch).encode()), 65000)
            self.assertEqual(dispatch["ref"], "mirsa69-hark-themes")
            self.assertEqual(dispatch["inputs"]["mode"], "precommit")

    def test_extractor_rejects_missing_or_ambiguous_boundaries(self):
        for text in ("start", "end", "start X start end", "start end end"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                builder.exact_between(text, "start", "end")


if __name__ == "__main__":
    unittest.main()
