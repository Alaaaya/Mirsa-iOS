#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <dlfcn.h>
#import <assert.h>
#import "Tokens.h"
#import "Bidi.h"
static void check(NSString *s,NSString *expect){if(![s isEqualToString:expect]){NSLog(@"Expected %@ got %@",expect,s);abort();}}
int main(int argc,char **argv){@autoreleasepool{
 check(IsolateLatin(@"iOS 27.0.1 (البنية 24A446)"),@"\u2066iOS 27.0.1\u2069 (البنية \u206624A446\u2069)");
 check(IsolateLatin(@"الإصدار %1$@ و%d و{build}"),@"الإصدار %1$@ و%d و{build}");
 check(IsolateLatin(IsolateLatin(@"بناء App Group 24A446")),IsolateLatin(@"بناء App Group 24A446"));
 assert(PlaceholdersPreserved(@"设置 %lld %.*f %%",@"إعدادات %lld %.*f %%"));
 assert(!PlaceholdersPreserved(@"设置 %lld %.*f",@"إعدادات %.*f %lld"));
 check(IsolateLatin(@"قيمة %lld و%.*f و%1$*2$.*3$f %%"),@"قيمة %lld و%.*f و%1$*2$.*3$f %%");
 assert(argc==3);
 NSString *mode=@(argv[2]);BOOL offline=[mode isEqual:@"offline"];
 assert(offline || [mode isEqual:@"inactive"]);
 NSString *cancel=offline?@"إلغاء":@"取消",*confirm=offline?@"تأكيد":@"确定",*settings=offline?@"الإعدادات":@"设置";
 // Exercise the real adjacent-file constructor with simulator-visible paths.
 NSString *overridePath=[[@(argv[1]) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"MirsaTranslations.json"];
 NSData *overrideData=[NSData dataWithContentsOfFile:overridePath];
 if(offline){
  assert(overrideData.length>0);
  NSDictionary *override=[NSJSONSerialization JSONObjectWithData:overrideData options:0 error:NULL];
  check(override[@"translations"][@"取消"],@"إلغاء");
 }else{assert(overrideData==nil);}
 void*h=dlopen(argv[1],RTLD_NOW);if(!h){fprintf(stderr,"%s",dlerror());return 2;}
 UILabel*l=[UILabel new];l.text=@"取消";check(l.text,cancel);
 l.attributedText=[[NSAttributedString alloc]initWithString:@"确定" attributes:@{NSForegroundColorAttributeName:UIColor.redColor}];check(l.attributedText.string,confirm);assert([[l.attributedText attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:UIColor.redColor]);
 UIButton*b=[UIButton new];[b setTitle:@"设置" forState:UIControlStateNormal];check([b titleForState:UIControlStateNormal],settings);
 UITextField*f=[UITextField new];f.placeholder=@"取消";check(f.placeholder,cancel);
 UINavigationItem*n=[UINavigationItem new];n.title=@"确定";check(n.title,confirm);
 UITabBarItem*t=[UITabBarItem new];t.title=@"设置";check(t.title,settings);
 UIAlertController*a=[UIAlertController alertControllerWithTitle:@"确定" message:@"取消" preferredStyle:UIAlertControllerStyleAlert];check(a.title,confirm);check(a.message,cancel);
 UIAlertAction*aa=[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil];check(aa.title,cancel);
 l.text=@"Unmatched harmless text";check(l.text,@"Unmatched harmless text");l.text=nil;assert(l.text==nil||l.text.length==0);
 for(int i=0;i<5000;i++){l.text=@"设置";check(l.text,settings);}
 NSAttributedString*cs=[[NSAttributedString alloc]initWithString:@"取消"];check(cs.string,cancel);CTLineRef line=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)cs);assert(line);CFRelease(line);
 NSMutableAttributedString *mutable=[[NSMutableAttributedString alloc]initWithString:@"取消"];check(mutable.string,cancel);
 [mutable addAttribute:NSForegroundColorAttributeName value:UIColor.redColor range:NSMakeRange(0,mutable.length)];
 assert([[mutable attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:UIColor.redColor]);
 NSLog(@"Runtime %@ dictionary simulator checks passed",mode);return 0;
}}
