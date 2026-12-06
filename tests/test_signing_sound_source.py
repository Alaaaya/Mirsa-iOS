"""Linux source/syntax gates only. These do not execute CoreAudio or XCTest."""
# /// script
# dependencies = ["tree-sitter", "tree-sitter-swift"]
# ///
import json
from pathlib import Path
import re
import unittest
import subprocess
from tree_sitter import Language, Parser
import tree_sitter_swift

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "ios-app/Apps"

class SigningSoundSourceTests(unittest.TestCase):
    def test_all_changed_swift_parses(self):
        parser = Parser(Language(tree_sitter_swift.language()))
        paths = [*APPS.glob("SigningSound*.swift"), APPS / "CertificateInstall.swift", APPS / "AppsView.swift", ROOT / "tests/SigningSoundWorkspaceTests.swift", ROOT / "tests/SigningSoundVoicePolicyTests.swift", APPS / "IPAEditorView.swift", APPS / "IPAEditorService.swift", APPS / "PersonalProjectOptions.swift", APPS / "PersonalProjectDetailView.swift", APPS / "PersonalCertificateView.swift"]
        for path in paths:
            with self.subTest(path=path.name):
                parsed = parser.parse(path.read_bytes()).root_node
                if path.name in {"IPAEditorService.swift", "PersonalCertificateView.swift"}:
                    # This grammar cannot parse some pre-existing Swift syntax in these large files.
                    # Require the exact same error fragments as the unmodified integration base.
                    original = subprocess.check_output(["git", "show", "99902963:" + str(path.relative_to(ROOT))], cwd=ROOT)
                    def errors(node):
                        if node.type == "ERROR" or node.is_missing:
                            return [(node.type, node.text)]
                        return [e for child in node.children for e in errors(child)]
                    self.assertEqual(errors(parsed), errors(parser.parse(original).root_node))
                else:
                    self.assertFalse(parsed.has_error)

    def test_every_text_key_has_five_nonempty_translations(self):
        source = (APPS / "SigningSoundText.swift").read_text()
        keys = re.search(r"case (.+)\n", source).group(1).split(", ")
        values = {}
        for line in source.splitlines():
            match = re.match(r"\s*\.(\w+): (\[.*\]),$", line)
            if match:
                values[match[1]] = json.loads(match[2])
        self.assertEqual(set(keys), set(values))
        for key, translations in values.items():
            self.assertEqual(len(translations), 5, key)
            self.assertTrue(all(translations), key)

    def test_encoder_and_metadata_fail_closed(self):
        source = (APPS / "SigningSoundWorkspace.swift").read_text()
        for required in ["kAudioFilePropertyFileFormat", "kAudioFilePropertyDataFormat", "AudioFileOpenURL", "result.container == target.container", "abs(result.frames - target.frames) <= target.frameTolerance", "asbd.mFormatID == kAudioFormatLinearPCM", "result.asbd.mBitsPerChannel == target.asbd.mBitsPerChannel"]:
            self.assertIn(required, source)
        self.assertIn("appendingPathExtension(suffix)", source)
        self.assertNotIn("appendingPathExtension(original.pathExtension)", source)

    def test_aac_native_encoder_and_shared_file_speech_path(self):
        source = (APPS / "SigningSoundWorkspace.swift").read_text()
        for token in ["ExtAudioFileCreateWithURL", "ExtAudioFileSetProperty", "ExtAudioFileWrite",
                      "ExtAudioFileDispose", "kAudioFileAAC_ADTSType", "kAudioFileM4AType",
                      "kAudioFileMPEG4Type", "kAudioFormatMPEG4AAC", "tracks(withMediaType: .video)",
                      "try writer.finish()", "frameTolerance"]:
            self.assertIn(token, source)
        editor = (APPS / "SigningSoundEditor.swift").read_text()
        self.assertIn("workspace.replace(entry, with: source", editor)
        self.assertIn("workspace.replace(entry, with: generated", editor)
        store = (APPS / "SigningSoundStore.swift").read_text()
        self.assertIn('"aac", "m4a", "mp4"', store)

    def test_genuine_mp3_native_writer_is_shared_and_dynamically_linked(self):
        source = (APPS / "SigningSoundWorkspace.swift").read_text()
        self.assertIn('kAudioFileMP3Type', source)
        self.assertIn('kAudioFormatMPEGLayer3', source)
        self.assertIn('SigningSoundMP3.supports(rate:', source)
        self.assertIn('mp3 = try SigningSoundMP3(url:', source)
        self.assertIn('try mp3.write(from: buffer)', source)
        self.assertIn('try encoder.finish()', source)
        package = (ROOT / "vendor/SigningMP3Codec/Package.swift").read_text()
        self.assertIn('type: .dynamic', package)
        self.assertIn('lame_encode_buffer_ieee_float', (APPS / "SigningSoundMP3.swift").read_text())
        self.assertIn('SigningSoundMP3', (ROOT / "scripts/test-sound-apple.sh").read_text())

    def test_resource_guards_and_caps_present(self):
        source = (APPS / "SigningSoundWorkspace.swift").read_text()
        for required in [".isSymbolicLinkKey", ".referenceCount", "0o111", '"frameworks"', '"plugins"', '"_codesignature"', "maximumBytes", "maximumSeconds", "visited <= 50000", "candidates <= 250", "frames <= 120 * 96000", "seconds <= 120", "if budget.exhausted { throw error }", "Task.checkCancellation()"]:
            self.assertIn(required, source)

    def test_scan_charges_before_decode_including_failed_candidates(self):
        source = (APPS / "SigningSoundWorkspace.swift").read_text()
        scan = source.split("static func open(", 1)[1].split("func replacement(", 1)[0]
        self.assertLess(scan.index("try budget.candidate()"), scan.index("try safeFile("))
        self.assertIn("beforeDecode: { try budget.decode($0, rate: $1) }", scan)
        self.assertNotIn("try? metadata", scan)
        metadata = source.split("static func metadata(", 1)[1].split("static func open(", 1)[0]
        self.assertLess(metadata.index("try beforeDecode?"), metadata.index("try file.read("))
        self.assertIn("frameCount: requested", metadata)
        self.assertIn("catch is CancellationError", scan)

    def test_native_signing_pipeline_and_no_default_bypass(self):
        certificate = (APPS / "CertificateInstall.swift").read_text()
        apps = (APPS / "AppsView.swift").read_text()
        editor = (APPS / "IPAEditorView.swift").read_text()
        native = (APPS / "IPAEditorService.swift").read_text()
        signer = (APPS / "PersonalCertificateView.swift").read_text()
        self.assertIn("Text(SigningSoundText.text(.editSubtitle))", apps)
        self.assertIn("soundsPanel", editor)
        self.assertIn("SigningSoundEditor(ipa: originalSoundIPA", editor)
        self.assertIn('pending.workDir.appendingPathComponent("original.ipa")', editor)
        self.assertNotIn("SigningSoundEditor(", certificate)
        self.assertIn("CertificateInstall.run(input: pending.originalIPA", certificate)
        self.assertIn("SigningSoundStore.apply(options.soundReplacements, to: app)", native)
        self.assertIn("SigningSoundStore.apply(options.soundReplacements, to: app)", signer)
        self.assertLess(native.index("SigningSoundStore.apply"), native.index('try run("pack", input: stage'))
        store = (APPS / "AppsStore.swift").read_text()
        self.assertIn("installToContainer(&app, extracted: p.extractedApp)", store)
        self.assertIn("fm.copyItem(at: p.originalIPA, to: publication)", store)
        self.assertLess(editor.index("try await store.editPending(options"), editor.index("AutoUpdateSoundHandoff.publish"))

    def test_canonical_recipe_is_durable_bounded_and_hash_checked(self):
        store = (APPS / "SigningSoundStore.swift").read_text()
        options = (APPS / "PersonalProjectOptions.swift").read_text()
        self.assertIn("var soundReplacements: [SigningSoundReplacement]? = nil", options)
        for guard in [".applicationSupportDirectory", "MirsaSigningSounds", "SHA256.hash", "== choice.sha256", "safeFile(filename(choice)", "maximumStoreBytes", "maximumReplacementBytes", "recipe.count <= 250", ".completeFileProtection", "Set(recipe.map(\\.targetPath))", "missingReplacement"]:
            self.assertIn(guard, store)
        self.assertNotIn("continue", store)
        self.assertIn("SigningSoundWorkspace.converted(resource(choice)", store)

    def test_conversion_and_document_access_are_off_ui_and_bounded(self):
        source = (APPS / "SigningSoundEditor.swift").read_text()
        self.assertIn("Task.detached", source)
        self.assertIn("source.startAccessingSecurityScopedResource()", source)
        self.assertIn("defer { if access { source.stopAccessingSecurityScopedResource() } }", source)
        self.assertIn("onCancel: { worker.cancel() }", source)
        core = (APPS / "SigningSoundWorkspace.swift").read_text()
        self.assertIn("status == .endOfStream && output.frameLength == 0", core)
        self.assertIn("(src[0][n] + src[1][n]) * 0.5", core)
        self.assertIn("samples.update(repeating: 0", core)

    def test_local_speech_has_cancel_timeout_and_no_network_client(self):
        source = (APPS / "SigningSoundSpeech.swift").read_text()
        for token in ["AVSpeechSynthesizer", "speechVoices()", "text.unicodeScalars.count <= 500", "seconds <= SigningSoundWorkspace.maximumSeconds", ".now() + 30", "withTaskCancellationHandler", "stopSpeaking", "commonFormat: pcm.format.commonFormat"]:
            self.assertIn(token, source)
        self.assertNotIn("URLSession", source)
        self.assertNotIn("https://", source)

    def test_voice_picker_is_language_scoped_best_first_and_persistent(self):
        policy = (APPS / "SigningSoundVoicePolicy.swift").read_text()
        speech = (APPS / "SigningSoundSpeech.swift").read_text()
        editor = (APPS / "SigningSoundEditor.swift").read_text()
        for token in ["$0.quality > $1.quality", "language($0.language) == language(code)",
                      'parts.contains("arab") ? "ckb" : "kmr"', 'case "kur", "kmr"',
                      "defaults.string(forKey:", "defaults.set(id", "best.value >= 0.8",
                      "best.value -", "CharacterSet.letters"]:
            self.assertIn(token, policy)
        for token in ["NLLanguageRecognizer()", "languageHypotheses(withMaximum: 5)", "voice.quality == .premium",
                      "voice.quality == .enhanced", "AVSpeechSynthesisVoice(identifier: identifier)",
                      "SigningSoundVoicePolicy.language(voice.language) == language",
                      "utterance.voice = voice", "voiceIdentifier: String"]:
            self.assertIn(token, speech)
        self.assertNotIn("speechVoices().first", speech)
        for token in ["ForEach(model.voices)", "voiceRow(voice)", "SigningSoundText.text(voice.quality == 2 ? .premium : .enhanced)",
                      "SigningSoundVoicePolicy.selected(available, language: language, defaults: .standard)",
                      "SigningSoundVoicePolicy.remember(identifier", "voiceIdentifier: identifier",
                      "onChange(of: scenePhase)", "SigningSoundText.text(.downloadVoices)"]:
            self.assertIn(token, editor)

    def test_preview_cannot_apply_and_sheet_dismiss_cannot_cancel_generation(self):
        speech = (APPS / "SigningSoundSpeech.swift").read_text()
        editor = (APPS / "SigningSoundEditor.swift").read_text()
        preview = speech.split("func preview(", 1)[1].split("private final class Sink", 1)[0]
        self.assertIn("previewSynthesizer.speak(utterance)", preview)
        self.assertNotIn("synthesizer.write", preview)
        self.assertNotIn("replace(", preview)
        self.assertIn("onDismiss: { model.stopVoicePreview() }", editor)
        self.assertNotIn("onDismiss: { model.stop()", editor)
        self.assertIn("self.generationID == operationID", speech)
        self.assertIn("func stopPreview() { previewSynthesizer.stopSpeaking", speech)
        self.assertIn("speech.stopPreview()", editor)

    def test_online_voice_is_first_opt_in_and_reuses_native_conversion(self):
        editor = (APPS / "SigningSoundEditor.swift").read_text()
        self.assertIn('onlineVoiceIdentifier = "mirsa-online"', editor)
        self.assertLess(editor.index("Text(SigningSoundText.text(.mirsaVoice))"), editor.index("ForEach(model.voices)"))
        self.assertIn("ProgressView(SigningSoundText.text(.onlineProgress), value:", editor)
        self.assertIn("generated = try await SigningSoundOnlineVoice.generate(text: text, targetDuration: min(entry.seconds, 60))", editor)
        self.assertIn("error.code == .notConnectedToInternet", editor)
        self.assertIn("throw SigningSoundWorkspace.fail(.onlineFailed)", editor)
        self.assertIn("workspace.replace(entry, with: generated, persist: persist)", editor)
        self.assertNotIn("URLSession", editor)
        self.assertIn("selectedVoiceIdentifier == nil || model.busy", editor)

    def test_project_settings_reuses_canonical_sound_editor(self):
        source = (APPS / "PersonalProjectDetailView.swift").read_text()
        self.assertIn('SigningSoundEditor(ipa: library.url(app), model: soundEditor', source)
        self.assertIn('recipe: draft.soundReplacements ?? []', source)
        self.assertIn('onSave: { draft.soundReplacements = $0 }', source)
        self.assertIn('settingSymbol("waveform", color: MirsaPalette.accent)', source)
        self.assertIn('settingSymbol("sparkles.square.filled.on.square", color: MirsaPalette.accent)', source)
        self.assertLess(source.index('accessibilityIdentifier("project-sign-sounds")'), source.index('            backgroundNotificationsSettings'))

    def test_sound_only_signing_does_not_skip_packed_resource_verification(self):
        source = (APPS / "PersonalCertificateView.swift").read_text()
        self.assertIn('let soundResources = try SigningSoundStore.appliedResources(in: app)', source)
        self.assertIn('Snapshot(dependencies: [:], resources: soundResources)', source)
        self.assertIn('!snapshot.dependencies.isEmpty || !snapshot.resources.isEmpty', source)
        core = (APPS / "SigningSoundWorkspace.swift").read_text()
        self.assertIn('AVAudioPlayer(contentsOf: url)', core)
        self.assertIn('"ringtone", "notification", "alert", "tone"', core)
        self.assertIn('originalMetadata.seconds < 30', core)
        self.assertIn('commonFormat: .pcmFormatInt16', core)

    def test_runtime_tests_cover_fixtures_and_cleanup(self):
        source = (ROOT / "tests/SigningSoundWorkspaceTests.swift").read_text()
        for name in ["testPathGuards", "testMetadataRejectsFakeAudioAndExcessiveChannels", "testPaddingTrimmingResamplingResetAndSourcePreservation", "testRealContainerWinsOverFilenameSuffix", "testPreCancelledReplacementDoesNotPublish", "testWorkspaceCleanupAndFailedReplacementPreservesSelection", "testEveryStringHasAllFiveLanguages"]:
            self.assertIn("func " + name, source)

if __name__ == "__main__":
    unittest.main(verbosity=2)
