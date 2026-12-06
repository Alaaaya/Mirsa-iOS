"""Source-only regressions. UIKit execution is a separate gate."""
from pathlib import Path
import re
import unittest

SOURCE = Path(__file__).with_name("LongShot.m").read_text()

class CleanupSourceTests(unittest.TestCase):
    def test_synchronous_begin_is_rechecked_before_mutation(self):
        start = SOURCE.split("static void LSStart(", 1)[1].split("static void LSOffer(", 1)[0]
        self.assertRegex(start, r'postNotificationName:MirsaAddonsLongCaptureWillBeginNotification object:nil\];\s*//[^\n]*\n\s*if \(s != gSession \|\| s.gen != gGeneration\) return;\s*sv.userInteractionEnabled = NO;')

    def test_end_is_finally_and_once_after_restore(self):
        finish = SOURCE.split("static void LSFinish(MirsaLSSession *s, NSString *failKey) {", 1)[1].split("static void LSShare(", 1)[0]
        self.assertLess(finish.index("gSession = nil"), finish.index("[s restore]"))
        self.assertRegex(finish, re.compile(r'@try \{ \[s restore\]; \}.*?@catch.*?@finally', re.S))
        self.assertIn("if (!s.ended)", finish)
        self.assertLess(finish.index("s.ended = YES"), finish.index("postNotificationName:MirsaAddonsLongCaptureDidEndNotification"))
        self.assertIn('} @catch (NSException *__unused exception) { failKey = @"failed"; }', finish)
        self.assertEqual(SOURCE.count("postNotificationName:MirsaAddonsLongCaptureDidEndNotification"), 1)

    def test_restore_preserves_interaction_and_hud_on_offset_exception(self):
        restore = SOURCE.split("- (void)restore {", 1)[1].split("- (void)cancel", 1)[0]
        self.assertEqual(restore.count("@finally"), 2)
        self.assertLess(restore.index("setContentOffset:"), restore.index("sv.userInteractionEnabled = self.originalInteraction"))
        self.assertLess(restore.index("sv.userInteractionEnabled"), restore.index("self.hud.hidden = YES"))

if __name__ == "__main__":
    unittest.main()
