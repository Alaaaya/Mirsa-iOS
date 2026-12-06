"""Source contract gates only; does not execute or compile Swift/UIKit."""
import pathlib
import re
import unittest
ROOT = pathlib.Path(__file__).resolve().parents[2]
MODEL = (ROOT / "ios-app/Apps/KeyboardBarConfiguration.swift").read_text()
UI = (ROOT / "ios-app/Apps/KeyboardBarSettingsView.swift").read_text()
SIGNING = (ROOT / "ios-app/Apps/SigningAddons.swift").read_text()
TEXT = (ROOT / "ios-app/Apps/KeyboardBarSettingsText.swift").read_text()

class Contract(unittest.TestCase):
    def test_all_runtime_tools_exposed(self):
        tools = re.findall(r'"([^"]+)"', re.search(r'static let tools = \[(.*?)\]', MODEL)[1])
        self.assertEqual(tools, ["selectAll", "cut", "copy", "paste", "undo", "redo", "left", "right", "start", "end", "snippets"])
        for key in tools:
            self.assertIn('case "' + key + '": return tr5(', TEXT)
        self.assertIn("ForEach(config.toolOrder", UI)
        self.assertIn("config.enabledTools.contains(key)", UI)
    def test_engine_default_and_optin(self):
        self.assertIn("var allowEngines = false", MODEL)
        self.assertIn('"allowEngines": v.allowEngines', MODEL)
        self.assertIn('Toggle(label("allowEngines"), isOn: $config.allowEngines)', UI)
    def test_snapshot_revision_content_based(self):
        seed = MODEL.split("func seed(language:")[1].split("private static func file")[0]
        self.assertIn("JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])", seed)
        self.assertIn('result["revision"] = SHA256.hash(data: canonical)', seed)
        self.assertNotIn("Date(", seed)
        self.assertNotIn("UUID(", seed)
    def test_snippet_limits_privacy(self):
        for fragment in ["var snippets: [Snippet] = []", "var includeSnippets = false", ".prefix(20)",
                         "item.id.utf16.count <= 80", "item.label.prefix(80)", "item.value.prefix(1024)",
                         "v.includeSnippets ?", ".completeFileProtection", "isExcludedFromBackup = true"]:
            self.assertIn(fragment, MODEL)
        self.assertIn("can be read by that app", UI)
        self.assertIn('filename == "MirsaKeyboardBar.plist" ? 256 * 1024 : 4096', SIGNING)
    def test_single_existing_draft_choice(self):
        self.assertIn("var draft = try ProjectAttachmentStore.draft(app)", UI)
        self.assertIn("draft.keyboardBar = value", UI)
        self.assertIn("library.draftURL(app)", UI)
        self.assertIn("try KeyboardBarConfiguration.load().seed(language: language)", SIGNING)
        self.assertNotIn("UIPasteboard", MODEL + UI)
if __name__ == "__main__":
    unittest.main()
