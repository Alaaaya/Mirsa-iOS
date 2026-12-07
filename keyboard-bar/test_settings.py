#!/usr/bin/env python3
"""Source contracts + real ICU grapheme/emoji fixtures; not UIKit/device proof."""
import json,pathlib,re,subprocess,tempfile,unittest,math,sys
ROOT=pathlib.Path(__file__).resolve().parents[1]
S=(ROOT/'keyboard-bar/KeyboardBar.m').read_text()
class Settings(unittest.TestCase):
 def test_seed_and_local_keys(self):
  for key in ('toolOrder','enabledTools','layout','emojiEnabled','displayStyle','autoRecent','colorMode','customColor'):
   self.assertIn('saved[@"'+key+'"]',S)
   self.assertIn('seed[@"'+key+'"]',S)
   self.assertIn('config[@"'+key+'"]',S)
  self.assertIn('NSDataWritingAtomic|NSDataWritingFileProtectionComplete',S)
  self.assertIn('containsObject:colorMode]?colorMode:@"automatic"',S)
  self.assertIn('isEqual:@"single"]?@"single":@"double"',S)
 def test_order_filter_empty_and_layout_contract(self):
  self.assertIn('KBValidatedTools(tools,NO)',S)
  self.assertIn('KBValidatedTools(saved[@"toolOrder"]?:seed[@"toolOrder"],YES)',S)
  self.assertIn('prefs[@"enabledTools"] containsObject:key',S)
  self.assertIn('if(single)[_tools insertArrangedSubview:button atIndex:emojiIndex++]',S)
  self.assertIn('_emojiCap.hidden=single||!emoji||!list.count',S)
  self.assertIn('width-44),0,44,KBRowHeight',S)
  self.assertIn('width-88),0,44,KBRowHeight',S)
  self.assertIn('width-92),KBRowHeight',S)
  self.assertIn('UISemanticContentAttributeForceLeftToRight',S)
  self.assertNotIn('[_tools addArrangedSubview:_gear]',S)
  self.assertNotIn('[_tools addArrangedSubview:_hide]',S)
 def test_native_color_and_accessibility(self):
  for text in ('UIColorPickerViewController','picker.supportsAlpha=NO','KBValidatedColor(@[@(r),@(g),@(b)])','UIAccessibilityIsReduceTransparencyEnabled','__IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_0','@available(iOS 26.0,*)','[UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular]','UIBlurEffectStyleSystemMaterial','host.tintColor?:host.window.tintColor','keyboardAppearance','traitCollectionDidChange'):
   self.assertIn(text,S)
  for color in ([0,0,0],[1,1,1],[.2,.3,.9],[1,.1,.1]):
   self.assertEqual(json.loads(json.dumps(color)),color)
  for step in range(1001):
   lum=step/1000
   contrast=(lum+.05)/.05 if lum>.179 else 1.05/(lum+.05)
   self.assertGreaterEqual(contrast,4.5)
 def test_privacy_and_repeat_lifecycle(self):
  self.assertEqual(S.count('scheduledTimerWithTimeInterval:'),1)
  for key in ('KBStateTimer','pasteboard.string','generalPasteboard.string','pasteboard.types','UIPasteboardChangedNotification','CADisplayLink'):
   self.assertNotIn(key,S)
  for key in ('UIPasteControl','UIPasteControlDisplayModeIconOnly','generalPasteboard.hasStrings','UIKeyboardWillHideNotification','UIApplicationWillResignActiveNotification','UIControlEventTouchCancel','UIControlEventTouchUpOutside','UIControlEventTouchDragExit','__weak KBBar *weakSelf','_heldArrow.state','!bar.window','[KBShared stopRepeat]','NSDataWritingAtomic|NSDataWritingFileProtectionComplete','NSURLIsExcludedFromBackupKey','removeObjectForKey:KBDefaultsKey','saved=KBSavedForSeed(saved,snapshot)'):
   self.assertIn(key,S)
  self.assertNotIn('removePersistentDomain',S)
 def test_new_tools_and_snippets_contract(self):
  for key in ('start','end','snippets','selectAll'):
   self.assertIn('@"'+key+'"',S)
  for key in ('character.cursor.ibeam','UITextLayoutDirectionLeft','UITextLayoutDirectionRight','out.count>=20','KBPrefix(label,80)','KBPrefix(text,1024)','identifier.length>80','p[@"signedSeed"]=snapshot','pan.minimumNumberOfTouches=2','self.bounds.size.width<350','KBDetectedEngine','@"allowEngines"'):
   self.assertIn(key,S)
  self.assertNotIn('image.crop',S)
 def test_real_icu_emoji(self):
  pattern=re.search(r'regularExpressionWithPattern:@"(.*?)" options:0',S).group(1).replace('\\\\','\\')
  fixtures={'👨‍👩‍👧‍👦':True,'👍🏽':True,'🇸🇾':True,'❤️':True,'1️⃣':True,'😀':True,'🫠':True,'a':False,'1':False,'#':False,'漢':False,'😀😀':False,'':False}
  if sys.platform == 'darwin':
   # Compile the production Foundation implementation itself. No third-party
   # headers or duplicate Unicode pattern, and exactly the same fixture matrix.
   function=S[S.index('static BOOL KBValidEmoji('):S.index('static NSArray<NSString*> *KBDefaultEmoji(')]
   checks=[]
   for text,expected in fixtures.items():
    literal='@'+json.dumps(text,ensure_ascii=False)
    checks.append('if(KBValidEmoji('+literal+')!='+('YES' if expected else 'NO')+'){fprintf(stderr,"emoji fixture failed: %d\\n",'+str(len(checks))+');return 1;}')
   native='#import <Foundation/Foundation.h>\n#import <dispatch/dispatch.h>\n#include <stdio.h>\n'+function+'\nint main(void){@autoreleasepool{\n'+'\n'.join(checks)+'\n}return 0;}\n'
   with tempfile.TemporaryDirectory() as d:
    path=pathlib.Path(d);(path/'test.m').write_text(native)
    subprocess.run(['xcrun','--sdk','macosx','clang','-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror',str(path/'test.m'),'-framework','Foundation','-o',str(path/'test')],check=True)
    subprocess.run([str(path/'test')],check=True)
   return
  source=r'''#include <unicode/regex.h>
#include <unicode/brkiter.h>
#include <cassert>
#include <memory>
using namespace icu;
int main(){UErrorCode status=U_ZERO_ERROR;
std::unique_ptr<RegexPattern> pattern(RegexPattern::compile(UnicodeString::fromUTF8(PATTERN),0,status));assert(U_SUCCESS(status));
std::unique_ptr<BreakIterator> breaks(BreakIterator::createCharacterInstance(Locale::getRoot(),status));assert(U_SUCCESS(status));
FIXTURES
}
'''.replace('PATTERN',json.dumps(pattern))
  checks=[]
  for text,expected in fixtures.items():
   checks.append('{UnicodeString text=UnicodeString::fromUTF8('+json.dumps(text,ensure_ascii=False)+');breaks->setText(text);int count=0;breaks->first();while(breaks->next()!=BreakIterator::DONE)count++;std::unique_ptr<RegexMatcher> match(pattern->matcher(text,status));bool valid=count==1&&match->matches(status);assert(valid=='+str(expected).lower()+');}')
  source=source.replace('FIXTURES','\n'.join(checks))
  with tempfile.TemporaryDirectory() as d:
   path=pathlib.Path(d);(path/'test.cc').write_text(source)
   subprocess.run(['c++',str(path/'test.cc'),'-licui18n','-licuuc','-o',str(path/'test')],check=True)
   subprocess.run([str(path/'test')],check=True)
if __name__=='__main__':unittest.main(verbosity=2)
