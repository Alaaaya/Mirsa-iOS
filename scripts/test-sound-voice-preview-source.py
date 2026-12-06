#!/usr/bin/env python3
"""Picker data-flow and cancellation gates; not playback/device proof."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
EDITOR=(R/'ios-app/Apps/SigningSoundEditor.swift').read_text()
SPEECH=(R/'ios-app/Apps/SigningSoundSpeech.swift').read_text()
POLICY=(R/'ios-app/Apps/SigningSoundVoicePolicy.swift').read_text()
TEXT=(R/'ios-app/Apps/SigningSoundText.swift').read_text()
class VoicePreview(unittest.TestCase):
 def test_installed_origin_and_all_name_paths(self):
  self.assertIn('AVSpeechSynthesisVoice.speechVoices().map',SPEECH)
  self.assertIn('name: SigningSoundVoicePolicy.systemDisplayName(voice.name, identifier: voice.identifier, fallback: SigningSoundText.text(.systemVoice))',SPEECH)
  self.assertIn('!folded.contains("kat")',POLICY)
  self.assertIn('value != identifier',POLICY)
  self.assertIn('value.unicodeScalars.allSatisfy',POLICY)
  self.assertIn('Text(voice.name)',EDITOR)
  self.assertIn('SigningSoundText.text(.previewVoice) + " " + voice.name',EDITOR)
  self.assertIn('.systemVoice: ["iOS voice", "صوت iOS", "iOS-Stimme", "Dengê iOS", "دەنگی iOS"]',TEXT)
 def test_preview_uses_owned_existing_route_without_selection_or_recipe_mutation(self):
  preview=EDITOR.split('func previewMirsaVoice(text: String) {')[1].split('func stopVoicePreview()')[0]
  for value in ['SigningSoundOnlineVoice.generate(text: text)','play(generated)','previewProgress = value','previewGenerationID == id','Task.isCancelled']:
   self.assertIn(value,preview)
  for value in ['selectedVoiceIdentifier =','selectVoice(','workspace.replace','publishSelection','UserDefaults','URLSession']:
   self.assertNotIn(value,preview)
 def test_cancel_and_cleanup_are_scoped_to_preview(self):
  stop=EDITOR.split('func stopVoicePreview() {')[1].split('func cancelOnlineVoice()')[0]
  for value in ['previewTask?.cancel()','previewGenerationID = nil','player?.stop()','removeItem(at: previewURL)']:
   self.assertIn(value,stop)
  self.assertNotIn('task?.cancel()',stop)
  self.assertIn('.onDismiss: { model.stopVoicePreview() }',EDITOR.replace(', onDismiss:', '.onDismiss:'))
  self.assertIn('else { model.stopVoicePreview() }',EDITOR)
 def test_button_progress_errors_and_selection_remain_separate(self):
  self.assertIn('Button { model.previewMirsaVoice(text: text) }',EDITOR)
  self.assertIn('Button { model.selectVoice(SigningSoundEditorModel.onlineVoiceIdentifier) }',EDITOR)
  self.assertIn('ProgressView(SigningSoundText.text(.onlineProgress), value: model.previewProgress)',EDITOR)
  self.assertIn('Button(SigningSoundText.text(.cancelVoice)) { model.stopVoicePreview() }',EDITOR)
  self.assertIn('SigningSoundText.text(.onlineUnavailable)',EDITOR)
  self.assertIn('SigningSoundText.text(.onlineFailed)',EDITOR)
if __name__=='__main__':unittest.main(verbosity=2)
