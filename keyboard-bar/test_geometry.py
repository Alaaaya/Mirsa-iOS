#!/usr/bin/env python3
"""Native-accessory contracts. Source checks are not device placement proof."""
import pathlib, re, subprocess, sys, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parent
S=(ROOT/"KeyboardBar.m").read_text()

class Ownership(unittest.TestCase):
 def test_no_native_double_adjustment(self):
  layout=S.split("- (void)layoutSubviews{",1)[1].split("- (void)traitCollectionDidChange:",1)[0]
  for forbidden in ("KBFlushShift", "y+=", "self.frame=", ".transform=", "safeAreaInsets", "keyboardLayoutGuide"):
   if forbidden=="y+=":
    self.assertEqual(layout.count(forbidden),0) # only advances from emoji row to tools row
   else:self.assertNotIn(forbidden,layout)
  self.assertNotIn("inputAccessoryView=",S)
  self.assertNotIn("setInputAccessoryView:",S)
  self.assertNotIn("_shift",S)
  self.assertNotIn("- (BOOL)pointInside:",S)
  self.assertNotIn('#import "Geometry.h"',S)
  self.assertIn("- (CGFloat)flushShift{return 0;}",S)
 def test_getter_original_and_inheritance(self):
  hook=S.split("static void KBObserveAccessory(Class cls){",1)[1].split("static void KBRefreshSecureResponder",1)[0]
  self.assertEqual(hook.count("original)(field,selector)"),1)
  self.assertIn("if(!method)return",hook)
  self.assertIn("if(!original)return",hook)
  self.assertIn("class_replaceMethod(cls,selector,replacement,types)",hook)
  self.assertNotIn("method_setImplementation",hook)
  self.assertNotIn("method_exchangeImplementations",hook)
  self.assertIn("return KBAccessoryForResponder(field,accessory)",hook)
  provider=S.split("static UIView *KBAccessoryForResponder",1)[1].split("static void KBObserveAccessory",1)[0]
  self.assertLess(provider.index("if(original!=nil)"),provider.index("KBEligible(field)"))
  self.assertIn("return original;",provider)
  self.assertIn("!field.isFirstResponder",provider)
  self.assertIn("!((UIView*)field).window",provider)
  self.assertIn("objc_getAssociatedObject(field,&KBResponderBarKey)",provider)
  self.assertNotIn("inputAccessoryView",provider)
  self.assertNotIn("reloadInputViews",provider)
  attach=S.split("+ (void)attach:",1)[1].split("+ (void)detach:",1)[0]
  self.assertIn("KBAttachReloadKey",attach)
  self.assertIn("@finally",attach)
  self.assertEqual(attach.count("reloadInputViews"),1)
 def test_geometry_logs_only(self):
  self.assertIn("UIKeyboardFrameEndUserInfoKey",S)
  self.assertIn("KBKeyboardWindow==owner",S)
  self.assertIn("fromCoordinateSpace:w.screen.coordinateSpace",S)
  self.assertIn("[self convertRect:self.bounds toView:w]",S)
  self.assertIn("n.object!=owner.windowScene",S)
  self.assertIn("if(local&&!local.boolValue)return",S)
  logs=[line for line in S.splitlines() if "os_log_debug(" in line]
  self.assertEqual(len(logs),2)
  for fragment in ("endFrame=", "windowBounds=", "window=", "ownerWindow=", "scene=", "attached="):
   self.assertIn(fragment,logs[0])
  self.assertNotIn("text",logs[0].lower())
 def test_hide_rows_and_custom_noninterference(self):
  self.assertIn("KBKeyboardScreenFrame=CGRectNull;KBKeyboardWindow=nil;[KBShared stopRepeat]",S)
  self.assertIn("_emojiCap.hidden=single||!emoji||!list.count",S)
  self.assertIn("_preferredHeight=KBRowsHeight(KBRowHeight,!_emojiCap.hidden)",S)
  self.assertIn("KBSuspended=YES;[self detach:nil]",S)
  self.assertIn("KBRefreshSecureResponder(field)",S)
  self.assertIn("if(sm)",S)
  self.assertIn("if(cm)",S)
  # No fallback geometry is necessary when we leave the app's custom accessory alone.
  self.assertNotIn("addSubview:KBShared",S)
  self.assertNotIn("UIScreen.mainScreen",S.split("// ---- install / lifecycle ----",1)[1])
 def test_executed_production_row_geometry(self):
  source=r'''
#include "RowGeometry.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
int main(void){
 for(int mode=0;mode<2;mode++)for(int h=44;h<=80;h+=12)for(int origin=0;origin<=37;origin+=37){
  double preferred=KBRowsHeight(h,mode);
  for(int extra=0;extra<=160;extra+=80){
   KBRowsGeometry rows=KBRowsMake(11,origin,390,preferred+extra,h,mode);
   assert(fabs(rows.tools.y+rows.tools.height-(origin+preferred+extra))<0.0001);
   assert(rows.tools.height==h);
   assert(mode ? rows.emoji.height==h : rows.emoji.height==0);
   if(mode)assert(rows.emoji.y+rows.emoji.height+4==rows.tools.y);
   if(!extra)assert((mode?rows.emoji.y:rows.tools.y)==origin+4);
   printf("mode=%d container=(11,%d,390,%.0f) tools=(%.0f,%.0f,%.0f,%.0f) emoji=(%.0f,%.0f,%.0f,%.0f) bottomPASS\n",mode,origin,preferred+extra,rows.tools.x,rows.tools.y,rows.tools.width,rows.tools.height,rows.emoji.x,rows.emoji.y,rows.emoji.width,rows.emoji.height);
  }
 }
 return 0;
}
'''
  with tempfile.TemporaryDirectory() as d:
   p=pathlib.Path(d);(p/"rows.c").write_text(source)
   subprocess.run(["cc","-std=c11","-Wall","-Wextra","-Werror","-I",str(ROOT),str(p/"rows.c"),"-o",str(p/"rows")],check=True)
   subprocess.run([str(p/"rows")],check=True)
  self.assertIn("KBRowsMake(self.bounds.origin.x",S)
  self.assertIn("_toolCap.frame=CGRectMake(rows.tools.x",S)
  self.assertIn("_preferredHeight);}",S)
  self.assertNotIn("UIViewNoIntrinsicMetric,self.frame.size.height",S)
 def test_native_runtime_ownership(self):
  if sys.platform!="darwin":
   self.skipTest("Apple Foundation/runtime required; executed by the macOS compile-only gate")
  provider=S[S.index("static UIView *KBAccessoryForResponder("):S.index("static void KBRefreshSecureResponder(")]
  detach=S[S.index("+ (void)detach:(UIResponder *)r{"):S.index("+ (void)began:")]
  source=r'''
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <CoreGraphics/CoreGraphics.h>
#include <assert.h>
typedef NSObject UIWindow;
@interface UIResponder : NSObject
@property(getter=isFirstResponder) BOOL firstResponder;
@property BOOL eligible;
@end
@implementation UIResponder
@end
@interface UIView : UIResponder
@property(nonatomic,strong) UIView *inputAccessoryView;
@property(strong) NSObject *window;
@property NSUInteger getterCalls;
@end
@implementation UIView
@synthesize inputAccessoryView=_inputAccessoryView;
- (UIView *)inputAccessoryView{self.getterCalls++;return _inputAccessoryView;}
@end
@interface UITextField : UIView @end
@implementation UITextField @end
@interface UITextView : UIView @end
@implementation UITextView @end
@interface KBBar : UIView
@property(weak) UIResponder *target;
@property(weak) NSObject *ownerWindow;
@property BOOL repeating;
- (void)stopRepeat;
@end
@implementation KBBar
- (void)stopRepeat{self.repeating=NO;}
@end
static CGRect KBKeyboardScreenFrame;
static KBBar *KBShared;
static __weak UIResponder *KBActiveField;
static NSObject *KBKeyboardWindow;
static char KBResponderBarKey;
static BOOL KBSuspended;
static BOOL KBEligible(UIResponder *field){return field.eligible;}
@interface KBController : NSObject
+ (void)detach:(UIResponder *)field;
@end
@implementation KBController
DETACH
@end
PROVIDER
@interface InheritedField : UITextField @end
@implementation InheritedField @end
@interface SuperField : UITextField @end
@implementation SuperField
- (UIView *)inputAccessoryView{return [super inputAccessoryView];}
@end
static UIView *customView;
@interface CustomField : UITextField @end
@implementation CustomField
- (UIView *)inputAccessoryView{return customView;}
@end
static void ready(UIView *v,NSObject *w){v.window=w;v.firstResponder=YES;v.eligible=YES;}
int main(void){@autoreleasepool{
 IMP base=class_getMethodImplementation(UIView.class,@selector(inputAccessoryView));
 KBObserveAccessory(UITextField.class);KBObserveAccessory(UITextView.class);
 assert(base==class_getMethodImplementation(UIView.class,@selector(inputAccessoryView)));
 NSObject *window=[NSObject new],*otherWindow=[NSObject new];
 UIView *plain=[UIView new];ready(plain,window);assert(plain.inputAccessoryView==nil);
 UITextField *f=[UITextField new];ready(f,window);
 UIView *first=f.inputAccessoryView;assert(first&&first==KBShared&&KBActiveField==f&&f.getterCalls==1);
 assert(f.inputAccessoryView==first&&f.getterCalls==2);
 ((KBBar*)first).repeating=YES;
 UITextView *v=[UITextView new];ready(v,otherWindow);
 UIView *second=v.inputAccessoryView;assert(second&&second!=first&&second==KBShared&&KBActiveField==v);
 assert(!((KBBar*)first).repeating&&((KBBar*)first).target==nil&&v.getterCalls==1);
 assert(f.inputAccessoryView==first&&KBActiveField==f);
 UIView *custom=[UIView new];f.inputAccessoryView=custom;((KBBar*)first).repeating=YES;
 assert(f.inputAccessoryView==custom&&KBActiveField==nil&&!((KBBar*)first).repeating);
 assert(f.inputAccessoryView==custom);f.inputAccessoryView=nil;
 f.eligible=NO;assert(f.inputAccessoryView==nil);f.eligible=YES;
 f.firstResponder=NO;assert(f.inputAccessoryView==nil);f.firstResponder=YES;
 f.window=nil;assert(f.inputAccessoryView==nil);f.window=window;
 assert(f.inputAccessoryView==first);
 KBSuspended=YES;((KBBar*)first).repeating=YES;
 assert(f.inputAccessoryView==nil&&!((KBBar*)first).repeating&&KBActiveField==nil);
 KBSuspended=NO;assert(f.inputAccessoryView==first);
 InheritedField *child=[InheritedField new];ready(child,window);
 assert(child.inputAccessoryView!=nil&&child.getterCalls==1);
 SuperField *sub=[SuperField new];ready(sub,window);
 assert(sub.inputAccessoryView!=nil&&sub.getterCalls==1);
 CustomField *c=[CustomField new];ready(c,otherWindow);customView=custom;
 assert(c.inputAccessoryView==custom&&c.getterCalls==0);
 UIView *old=f.inputAccessoryView;f.window=otherWindow;
 UIView *moved=f.inputAccessoryView;assert(moved!=old&&((KBBar*)moved).ownerWindow==otherWindow);
 assert(((KBBar*)old).target==nil);
 // Non-nil originals also pass through when ineligible, inactive or detached.
 v.inputAccessoryView=custom;v.firstResponder=NO;v.eligible=NO;v.window=nil;
 assert(v.inputAccessoryView==custom);
 NSLog(@"Extracted production provider/getter native runtime ownership assertions passed. Mock responders, not UIKit placement proof.");
}return 0;}
'''.replace("DETACH",detach).replace("PROVIDER",provider)
  with tempfile.TemporaryDirectory() as d:
   p=pathlib.Path(d);(p/"ownership.m").write_text(source)
   subprocess.run(["xcrun","--sdk","macosx","clang","-fobjc-arc","-fblocks","-Wall","-Wextra","-Werror",str(p/"ownership.m"),"-framework","Foundation","-framework","CoreGraphics","-o",str(p/"ownership")],check=True)
   subprocess.run([str(p/"ownership")],check=True)

if __name__=="__main__":unittest.main(verbosity=2)
