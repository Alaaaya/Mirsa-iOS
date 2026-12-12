#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import "fishhook.h"
#import "Table.h"
#import <os/lock.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>

static NSDictionary *table, *pieces, *keyTable;
static NSArray *rules, *pieceKeys;
static NSCache *cache;
static __thread BOOL translating;
static BOOL enabled;
static __thread BOOL drawing;
static void ReapplyTranslations(void);
#import "LocalTemplates.h"
// Weak targets and immutable source snapshots. No text input/history is observed.
static NSHashTable *translationTargets;
static os_unfair_lock targetsLock=OS_UNFAIR_LOCK_INIT;
static char sourceRecordsKey, attributedSourceKey;
static __thread BOOL reapplyingTranslations;
static BOOL reapplyScheduled;
static void RememberSource(id target,SEL selector,id source,NSNumber *state) {
 if(!target || reapplyingTranslations)return;
 NSString *key=[NSString stringWithFormat:@"%s/%@",sel_getName(selector),state?:@""];
 os_unfair_lock_lock(&targetsLock);
 if(!translationTargets)translationTargets=[NSHashTable weakObjectsHashTable];
 if(translationTargets.count>=4096 && ![translationTargets containsObject:target]){
  os_unfair_lock_unlock(&targetsLock);return;
 }
 NSMutableDictionary *records=[objc_getAssociatedObject(target,&sourceRecordsKey) mutableCopy]?:[NSMutableDictionary dictionary];
 if(source)records[key]=@{@"selector":NSStringFromSelector(selector),@"value":source,@"state":state?:NSNull.null};
 else [records removeObjectForKey:key];
 objc_setAssociatedObject(target,&sourceRecordsKey,[records copy],OBJC_ASSOCIATION_RETAIN);
 [translationTargets addObject:target];
 os_unfair_lock_unlock(&targetsLock);
}
static NSAttributedString *OriginalAttributed(NSAttributedString *value) {
 if(![value isKindOfClass:NSAttributedString.class])return value;
 NSString *original=objc_getAssociatedObject(value,&attributedSourceKey);
 BOOL previous=translating;translating=YES;
 NSMutableAttributedString *snapshot=[value mutableCopy];
 if(original)[snapshot replaceCharactersInRange:NSMakeRange(0,snapshot.length) withString:original];
 translating=previous;return snapshot;
}


// App-local diagnostic log. No network. Deduped per session (no count cap),
// bounded in-flight writes, 1 MiB disk cap.
static dispatch_queue_t missingQueue;
static NSMutableSet *missingSeen;
static os_unfair_lock missingLock=OS_UNFAIR_LOCK_INIT;
static NSUInteger missingWaiting;
static BOOL HasCJK(NSString *s) {
 for(NSUInteger i=0;i<s.length;i++){
   uint32_t c=[s characterAtIndex:i];
   if(c>=0xD800 && c<=0xDBFF && i+1<s.length){
     uint32_t lo=[s characterAtIndex:i+1];
     if(lo>=0xDC00 && lo<=0xDFFF){c=0x10000+((c-0xD800)<<10)+(lo-0xDC00);i++;}
   }
   if((c>=0x3040 && c<=0x30FF)||(c>=0xAC00 && c<=0xD7AF)||
      (c>=0x1100 && c<=0x11FF)||(c>=0x3130 && c<=0x318F)||(c>=0x31F0 && c<=0x31FF)||
      (c>=0x3400 && c<=0x4DBF)||(c>=0x4E00 && c<=0x9FFF)||
      (c>=0xF900 && c<=0xFAFF)||(c>=0x20000 && c<=0x323AF))return YES;
 }
 return NO;
}
#import "Tokens.h"
#import "Activation.h"
#import "Banner.h"
#import "Online.h"
#import "Bidi.h"
static void LogMissing(NSString *source,NSString *result) {
 if(!missingQueue)return;
 NSString *sample=SafePrefix(result,4096);
 os_unfair_lock_lock(&missingLock);
 BOOL add=missingWaiting<16 && ![missingSeen containsObject:sample];
 if(add){[missingSeen addObject:sample];missingWaiting++;}
 os_unfair_lock_unlock(&missingLock);
 if(!add)return;
 NSString *input=SafePrefix(source,4096);
 dispatch_async(missingQueue,^{
  @autoreleasepool {
   BOOL previous=translating;translating=YES;
   @try {
    NSString *dir=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path=[dir stringByAppendingPathComponent:@"MirsaTranslateMissing.txt"];
    NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"source":input,@"remaining":sample} options:0 error:NULL];
    if(!json.length)return;
    NSMutableData *line=[json mutableCopy];[line appendBytes:"\n" length:1];
    int fd=open(path.fileSystemRepresentation,O_WRONLY|O_APPEND|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0600);
    if(fd<0)return;
    struct stat st;
    if(fstat(fd,&st)==0 && S_ISREG(st.st_mode) && st.st_nlink==1 && fchmod(fd,0600)==0 && st.st_size>=0 &&
       (uint64_t)st.st_size+line.length<=1024*1024){
      const uint8_t *bytes=line.bytes;NSUInteger left=line.length;
      while(left){
        ssize_t n=write(fd,bytes,left);
        if(n<0 && errno==EINTR)continue;
        if(n<=0)break;
        bytes+=n;left-=(NSUInteger)n;
      }
    }
    close(fd);
   } @catch(__unused NSException *e) {}
   @finally {translating=previous;os_unfair_lock_lock(&missingLock);if(missingWaiting)missingWaiting--;os_unfair_lock_unlock(&missingLock);}
  }
 });
}

static NSString *Translate(NSString *s) {
 if (!enabled || translating || ![s isKindOfClass:NSString.class] || !s.length || s.length>16384) return s;
 NSDictionary *templateParts=LocalTemplateParts(s);
 if(templateParts){
  NSString *suffix=templateParts[@"source"],*translated=Translate(suffix);
  return [translated isEqual:suffix]?s:[templateParts[@"prefix"] stringByAppendingString:translated];
 }
 translating=YES;
 NSString *result=s;
 @try {
   // The signed capability deadline binds ONLY the network path and its cache:
   // a cached online result must not render after expiry. The embedded verified
   // dictionary is authoritative on its own (offline dictionary continues after
   // expiry), so an expired capability must never blank the static table.
   BOOL onlineLive=onlineConfig && !OnlineDenied() && OnlineExpiry(onlineConfig[@"expiresAt"])>OnlineNow() &&
     OnlineSignedExpiry(onlineConfig)>OnlineNow();
   NSString *remote=onlineLive?OnlineLookup(s):nil;
   if(remote)return IsolateLatin(remote);
   NSString *known=onlineLive?[cache objectForKey:s]:nil;
   if (known) { result=known; }
   else {
     NSString *exact=table[s];
     if ([exact isKindOfClass:NSString.class]) result=exact;
     else {
       // Only explicitly reviewed fragments, longest first; no arbitrary machine translation.
       // Full dynamic templates must run before fragment replacement.
       for (NSDictionary *r in rules) {
         NSRegularExpression *re=r[@"compiled"];
         result=[re stringByReplacingMatchesInString:result options:0 range:NSMakeRange(0,result.length) withTemplate:r[@"replacement"]];
       }
       for (NSString *key in pieceKeys) {
         if ([result containsString:key]) result=[result stringByReplacingOccurrencesOfString:key withString:pieces[key]];
       }
     }
     if(!PlaceholdersPreserved(s,result))result=s;
     if(![result isEqualToString:s])result=IsolateLatin(result);
     [cache setObject:result forKey:s cost:s.length+result.length];

   }
 LogMissing(s,result);
   if([s isEqualToString:result] && !HasLocalHistoryPrefix(s))QueueOnline(s);
 } @catch (__unused NSException *e) { result=s; }
 @finally { translating=NO; }
 return result;
}

static NSAttributedString *TranslateAttr(NSAttributedString *a) {
 if (![a isKindOfClass:NSAttributedString.class] || !a.length || translating) return a;
 @try {
  NSString *s=objc_getAssociatedObject(a,&attributedSourceKey)?:a.string, *t=Translate(s);
  if ([s isEqualToString:t]) return a;
  NSMutableAttributedString *out=[a mutableCopy];
  // Preserve every run when possible. If a translation crosses styled runs, inherit
  // the leading run for the new text instead of leaving out-of-bounds attributes.
  [out replaceCharactersInRange:NSMakeRange(0,out.length) withString:t];
  return out;
 } @catch (__unused NSException *e) { return a; }
}

// Only localization lookups inside this application's own bundle may be translated.
// Explicit en.lproj sub-bundles are included; OS/framework bundles outside it are not.
static BOOL AppLocalizationBundle(NSBundle *bundle) {
 NSString *path=bundle.bundleURL.URLByResolvingSymlinksInPath.path;
 NSString *root=NSBundle.mainBundle.bundleURL.URLByResolvingSymlinksInPath.path;
 return path.length && root.length && ([path isEqual:root] || [path hasPrefix:[root stringByAppendingString:@"/"]]);
}
static void HookBundleLocalization(void) {
 Class cls=NSBundle.class;
 SEL sel=@selector(localizedStringForKey:value:table:);
 Method method=class_getInstanceMethod(cls,sel);
 if(method){
  IMP original=method_getImplementation(method);
  IMP hook=imp_implementationWithBlock(^NSString *(NSBundle *bundle,NSString *key,NSString *value,NSString *name){
   NSString *result=((id(*)(id,SEL,id,id,id))original)(bundle,sel,key,value,name);
   if(!enabled || translating || !AppLocalizationBundle(bundle))return result;
   // Key first: opaque localization keys and SwiftUI catalog keys never appear
   // as the resolved text. A nil table name means the default Localizable table.
   if(key.length){
     NSDictionary *byTable=keyTable[name.length?name:@"Localizable"];
     NSString *byKey=[byTable isKindOfClass:NSDictionary.class]?byTable[key]:nil;
     if([byKey isKindOfClass:NSString.class] && byKey.length && PlaceholdersPreserved(result,byKey))return IsolateLatin(byKey);
   }
   NSString *translated=Translate(result);
   // Source tables can use stable opaque keys. Translate the resolved UI text first.
   return translated;
  });
  class_replaceMethod(cls,sel,hook,method_getTypeEncoding(method));
 }
 // Only string tables, never images, executable/config files, or system resources.
 SEL pathSel=@selector(pathForResource:ofType:inDirectory:forLocalization:);
 Method pathMethod=class_getInstanceMethod(cls,pathSel);
 if(pathMethod){
  IMP original=method_getImplementation(pathMethod);
  IMP hook=imp_implementationWithBlock(^NSString *(NSBundle *bundle,NSString *name,NSString *ext,NSString *directory,NSString *localization){
   if(enabled && !translating && AppLocalizationBundle(bundle) &&
      ([ext isEqual:@"strings"] || [ext isEqual:@"stringsdict"]) &&
      localization.length && ![localization isEqual:@"ar"]){
    NSString *arabic=((id(*)(id,SEL,id,id,id,id))original)(bundle,pathSel,name,ext,directory,@"ar");
    NSString *root=NSBundle.mainBundle.bundleURL.URLByResolvingSymlinksInPath.path;
    NSString *resolved=[arabic stringByResolvingSymlinksInPath];
    if([resolved hasPrefix:[root stringByAppendingString:@"/"]])return arabic;
   }
   return ((id(*)(id,SEL,id,id,id,id))original)(bundle,pathSel,name,ext,directory,localization);
  });
  class_replaceMethod(cls,pathSel,hook,method_getTypeEncoding(pathMethod));
 }
}

// Add an override on this class rather than mutating an inherited superclass method.
static void HookString(Class c, SEL sel) {
 Method m=class_getInstanceMethod(c,sel); if (!m) return;
 IMP original=method_getImplementation(m);
 IMP hook=imp_implementationWithBlock(^(id obj, NSString *s) {
   RememberSource(obj,sel,[s copy],nil);
   ((void(*)(id,SEL,id))original)(obj,sel,Translate(s));
 });
 if (!class_addMethod(c,sel,hook,method_getTypeEncoding(m))) class_replaceMethod(c,sel,hook,method_getTypeEncoding(m));
}
static void HookAttr(Class c, SEL sel) {
 Method m=class_getInstanceMethod(c,sel); if (!m) return;
 IMP original=method_getImplementation(m);
 IMP hook=imp_implementationWithBlock(^(id obj, NSAttributedString *s) {
   NSAttributedString *source=OriginalAttributed(s);RememberSource(obj,sel,source,nil);
   ((void(*)(id,SEL,id))original)(obj,sel,TranslateAttr(source));
 });
 if (!class_addMethod(c,sel,hook,method_getTypeEncoding(m))) class_replaceMethod(c,sel,hook,method_getTypeEncoding(m));
}
static void HookButton(SEL sel, BOOL attributed) {
 Class c=UIButton.class; Method m=class_getInstanceMethod(c,sel); if(!m)return;
 IMP original=method_getImplementation(m);
 IMP hook=imp_implementationWithBlock(^(id obj,id s,UIControlState state){
  id source=attributed?OriginalAttributed(s):[s copy];
  RememberSource(obj,sel,source,@(state));
  id translated=attributed ? TranslateAttr(source) : Translate(source);
  ((void(*)(id,SEL,id,UIControlState))original)(obj,sel,translated,state);
 });
 class_replaceMethod(c,sel,hook,method_getTypeEncoding(m));
}
static void HookAlert(void) {
 Class c=object_getClass(UIAlertController.class);
 SEL sel=@selector(alertControllerWithTitle:message:preferredStyle:);
 Method m=class_getClassMethod(UIAlertController.class,sel);if(!m)return;
 IMP original=method_getImplementation(m);
 class_replaceMethod(c,sel,imp_implementationWithBlock(^id(id obj,NSString *title,NSString *msg,UIAlertControllerStyle style){
  id alert=((id(*)(id,SEL,id,id,UIAlertControllerStyle))original)(obj,sel,Translate(title),Translate(msg),style);
  RememberSource(alert,@selector(setTitle:),[title copy],nil);
  RememberSource(alert,@selector(setMessage:),[msg copy],nil);return alert;
 }),method_getTypeEncoding(m));
 Class ac=object_getClass(UIAlertAction.class);SEL as=@selector(actionWithTitle:style:handler:);
 Method am=class_getClassMethod(UIAlertAction.class,as); if(!am)return; IMP ai=method_getImplementation(am);
 class_replaceMethod(ac,as,imp_implementationWithBlock(^id(id obj,NSString *title,UIAlertActionStyle style,id handler){
  return ((id(*)(id,SEL,id,UIAlertActionStyle,id))ai)(obj,as,Translate(title),style,handler);
 }),method_getTypeEncoding(am));
}
static CTLineRef (*realLine)(CFAttributedStringRef);
static CTTypesetterRef (*realTypesetter)(CFAttributedStringRef);
static CTFramesetterRef (*realFramesetter)(CFAttributedStringRef);
static CTTypesetterRef (*realTypesetterOptions)(CFAttributedStringRef, CFDictionaryRef);
static CTLineRef HookLine(CFAttributedStringRef s) {
 NSAttributedString *t=TranslateAttr((__bridge NSAttributedString*)s);
 return realLine((__bridge CFAttributedStringRef)t);
}
static CTTypesetterRef HookTypesetter(CFAttributedStringRef s) {
 NSAttributedString *t=TranslateAttr((__bridge NSAttributedString*)s);
 return realTypesetter((__bridge CFAttributedStringRef)t);
}
static CTTypesetterRef HookTypesetterOptions(CFAttributedStringRef s,CFDictionaryRef options) {
 NSAttributedString *t=TranslateAttr((__bridge NSAttributedString*)s);
 return realTypesetterOptions((__bridge CFAttributedStringRef)t,options);
}
static CTFramesetterRef HookFramesetter(CFAttributedStringRef s) {
 NSAttributedString *t=TranslateAttr((__bridge NSAttributedString*)s);
 return realFramesetter((__bridge CFAttributedStringRef)t);
}
static void HookDrawing(Class c) {
 SEL sel=@selector(drawWithRect:options:attributes:context:);
 Method m=class_getInstanceMethod(c,sel);if(!m)return;IMP orig=method_getImplementation(m);
 IMP hook=imp_implementationWithBlock(^(NSString *obj,CGRect rect,NSStringDrawingOptions opts,NSDictionary *attrs,NSStringDrawingContext *ctx){
   NSString *t=drawing ? obj : Translate(obj);
   if(t==obj || [t isEqualToString:obj]){
     ((void(*)(id,SEL,CGRect,NSStringDrawingOptions,id,id))orig)(obj,sel,rect,opts,attrs,ctx);
   } else {
     drawing=YES;
     @try { [t drawWithRect:rect options:opts attributes:attrs context:ctx]; }
     @finally { drawing=NO; }
   }
 });
 if(!class_addMethod(c,sel,hook,method_getTypeEncoding(m)))class_replaceMethod(c,sel,hook,method_getTypeEncoding(m));
}
// SwiftUI often creates attributed strings without UILabel. Intercept its concrete
// Foundation class-cluster initializers as well as CoreText shaping boundaries.
// Depth of hooked attributed-string initializers on this thread. A class-cluster
// initializer may forward to another hooked initializer (plain -> attributes, or a
// concrete subclass -> its hooked superclass IMP). Only the OUTERMOST call
// translates; nested calls receive the already-translated text unchanged, so one
// visible label is never looked up (or queued as missing) twice.
static __thread unsigned attributedInitDepth;
static void HookAttributedInit(Class c) {
 SEL sel=@selector(initWithString:attributes:);
 Method m=class_getInstanceMethod(c,sel);if(!m)return;IMP orig=method_getImplementation(m);
 IMP hook=imp_implementationWithBlock(^id(id obj,NSString *s,NSDictionary *attrs){
  NSString *t=attributedInitDepth?s:Translate(s);
  attributedInitDepth++;
  id result;
  @try { result=((id(*)(id,SEL,id,id))orig)(obj,sel,t,attrs); }
  @finally { attributedInitDepth--; }
  if(!translating && [s isKindOfClass:NSString.class])
   objc_setAssociatedObject(result,&attributedSourceKey,[s copy],OBJC_ASSOCIATION_RETAIN);
  return result;
 });
 if(!class_addMethod(c,sel,hook,method_getTypeEncoding(m)))class_replaceMethod(c,sel,hook,method_getTypeEncoding(m));
}
// Plain class-cluster initializers need their own hook: UIKit/Foundation may
// bypass initWithString:attributes: for the no-attributes entry point.
static void HookAttributedPlainInit(Class c) {
 SEL sel=@selector(initWithString:);
 Method m=class_getInstanceMethod(c,sel);if(!m)return;IMP original=method_getImplementation(m);
 IMP hook=imp_implementationWithBlock(^id(id obj,NSString *s){
  // Plain initializers are also used by Foundation/CFNetwork internals on worker
  // threads (descriptions, logging). Translate only UI construction on the main
  // thread and only at the outermost hooked initializer; never feed internal
  // strings into the online missing-label batch (NativePolicySmoke.m:69).
  NSString *t=(attributedInitDepth || !NSThread.isMainThread)?s:Translate(s);
  attributedInitDepth++;
  id result;
  @try { result=((id(*)(id,SEL,id))original)(obj,sel,t); }
  @finally { attributedInitDepth--; }
  if(!translating && NSThread.isMainThread && [s isKindOfClass:NSString.class])
   objc_setAssociatedObject(result,&attributedSourceKey,[s copy],OBJC_ASSOCIATION_RETAIN);
  return result;
 });
 if(!class_addMethod(c,sel,hook,method_getTypeEncoding(m)))class_replaceMethod(c,sel,hook,method_getTypeEncoding(m));
}
// Debounced main-thread reapply. SwiftUI hosting views get public redraw/layout
// invalidation; this does not claim to invalidate every private SwiftUI display list.
static void InvalidateTranslationView(UIView *view,NSUInteger *remaining) {
 if(!view || !*remaining)return;(*remaining)--;
 [view setNeedsLayout];[view setNeedsDisplay];[view.layer setNeedsDisplay];
 for(UIView *child in view.subviews){if(!*remaining)break;InvalidateTranslationView(child,remaining);}
}
static void ReapplyTranslations(void) {
 dispatch_async(dispatch_get_main_queue(),^{
  if(reapplyScheduled)return;reapplyScheduled=YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
   reapplyScheduled=NO;
   [cache removeAllObjects];
   os_unfair_lock_lock(&targetsLock);
   NSArray *targets=translationTargets.allObjects;
   NSMutableArray *snapshots=[NSMutableArray array];
   for(id target in targets){
    NSDictionary *records=objc_getAssociatedObject(target,&sourceRecordsKey);
    if(records.count)[snapshots addObject:@{@"target":target,@"records":records}];
   }
   os_unfair_lock_unlock(&targetsLock);
   reapplyingTranslations=YES;
   @try {
    for(NSDictionary *snapshot in snapshots){
     id target=snapshot[@"target"];
     for(NSDictionary *record in [snapshot[@"records"] allValues]){
      SEL selector=NSSelectorFromString(record[@"selector"]);
      id source=record[@"value"],state=record[@"state"];
      // Replay the original through its installed setter hook exactly once.
      // Pretranslating here would feed rendered text back into the missing queue.
      id value=source;
      if(![target respondsToSelector:selector])continue;
      IMP setter=[target methodForSelector:selector];
      if(state==NSNull.null)((void(*)(id,SEL,id))setter)(target,selector,value);
      else ((void(*)(id,SEL,id,UIControlState))setter)(target,selector,value,[state unsignedIntegerValue]);
     }
     if([target isKindOfClass:UIView.class]){[target setNeedsLayout];[target setNeedsDisplay];}
    }
    NSUInteger remaining=4096;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
     if(![scene isKindOfClass:UIWindowScene.class])continue;
     for(UIWindow *window in ((UIWindowScene *)scene).windows)InvalidateTranslationView(window,&remaining);
    }
   } @finally {reapplyingTranslations=NO;}
  });
 });
}
static void ObserveOnlineForeground(void) {
 [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note){
  OnlineForeground();RefreshBannerCoverage();ReapplyTranslations();
 }];
}
static void InstallTranslationHooks(void) {
 static dispatch_once_t once;
 dispatch_once(&once,^{
   HookBundleLocalization();
   HookString(UILabel.class,@selector(setText:));HookAttr(UILabel.class,@selector(setAttributedText:));
   HookString(UITextField.class,@selector(setPlaceholder:));HookAttr(UITextField.class,@selector(setAttributedPlaceholder:));
   HookString(UINavigationItem.class,@selector(setTitle:));HookString(UINavigationItem.class,@selector(setPrompt:));
   HookString(UITabBarItem.class,@selector(setTitle:));
   HookString(UIAlertController.class,@selector(setTitle:));HookString(UIAlertController.class,@selector(setMessage:));
   HookButton(@selector(setTitle:forState:),NO);HookButton(@selector(setAttributedTitle:forState:),YES);HookAlert();
   NSMutableSet *attrClasses=[NSMutableSet setWithObjects:NSAttributedString.class,NSMutableAttributedString.class,
      object_getClass([[NSAttributedString alloc] initWithString:@"sample"]),
      object_getClass([[NSMutableAttributedString alloc] initWithString:@"sample"]),nil];
   for(Class c in attrClasses){HookAttributedInit(c);HookAttributedPlainInit(c);}
   NSMutableSet *stringClasses=[NSMutableSet setWithObjects:NSString.class,object_getClass(@"sample"),
      object_getClass([NSString stringWithFormat:@"sample %d",42]),nil];
   for(Class c in stringClasses)HookDrawing(c);
   realLine=dlsym(RTLD_DEFAULT,"CTLineCreateWithAttributedString");
   realTypesetter=dlsym(RTLD_DEFAULT,"CTTypesetterCreateWithAttributedString");
   realFramesetter=dlsym(RTLD_DEFAULT,"CTFramesetterCreateWithAttributedString");
   realTypesetterOptions=dlsym(RTLD_DEFAULT,"CTTypesetterCreateWithAttributedStringAndOptions");
   struct rebinding rb[4];size_t n=0;
   if(realLine)rb[n++]=(struct rebinding){"CTLineCreateWithAttributedString",HookLine,NULL};
   if(realTypesetter)rb[n++]=(struct rebinding){"CTTypesetterCreateWithAttributedString",HookTypesetter,NULL};
   if(realFramesetter)rb[n++]=(struct rebinding){"CTFramesetterCreateWithAttributedString",HookFramesetter,NULL};
   if(realTypesetterOptions)rb[n++]=(struct rebinding){"CTTypesetterCreateWithAttributedStringAndOptions",HookTypesetterOptions,NULL};
   if(n)rebind_symbols(rb,n);
   ObserveOnlineForeground();
 });
}
static void ApplyEmbeddedConfig(NSDictionary *config) {
   table=[config[@"translations"] isKindOfClass:NSDictionary.class]?config[@"translations"]:@{};
   pieces=[config[@"substrings"] isKindOfClass:NSDictionary.class]?config[@"substrings"]:@{};
   // Key-based map: table name -> localization key -> Arabic. Values must be
   // real Arabic strings; anything else is dropped rather than rendered.
   NSMutableDictionary *keys=[NSMutableDictionary dictionary];
   __block NSUInteger keyCount=0;
   NSCharacterSet *arabic=[NSCharacterSet characterSetWithRange:NSMakeRange(0x0600,0x100)];
   id rawKeys=config[@"keys"];
   if([rawKeys isKindOfClass:NSDictionary.class])for(id t in (NSDictionary*)rawKeys){
     id entries=rawKeys[t];
     if(![t isKindOfClass:NSString.class]||![t length]||![entries isKindOfClass:NSDictionary.class])continue;
     NSMutableDictionary *safeTable=[NSMutableDictionary dictionary];
     [entries enumerateKeysAndObjectsUsingBlock:^(id k,id v,__unused BOOL *stop){
       if(keyCount>=20000)return;
       if([k isKindOfClass:NSString.class]&&[k length]&&[v isKindOfClass:NSString.class]&&[v length]&&[v length]<=4096&&
          [v rangeOfCharacterFromSet:arabic].location!=NSNotFound){safeTable[k]=v;keyCount++;}
     }];
     if(safeTable.count)keys[t]=[safeTable copy];
   }
   keyTable=[keys copy];
   NSMutableDictionary *safe=[NSMutableDictionary dictionary];
   [pieces enumerateKeysAndObjectsUsingBlock:^(id k,id v,__unused BOOL *stop){if([k isKindOfClass:NSString.class]&&[v isKindOfClass:NSString.class]&&[k length])safe[k]=v;}];
   pieces=[safe copy];
   pieceKeys=[[pieces allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString*a,NSString*b){return a.length>b.length?NSOrderedAscending:a.length<b.length?NSOrderedDescending:NSOrderedSame;}];
   NSMutableArray *rr=[NSMutableArray array];
   if([config[@"regex"] isKindOfClass:NSArray.class])for(id r in config[@"regex"]){
     if(![r isKindOfClass:NSDictionary.class]||![r[@"pattern"] isKindOfClass:NSString.class]||![r[@"replacement"] isKindOfClass:NSString.class])continue;
     NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:r[@"pattern"] options:0 error:NULL];
     if(re)[rr addObject:@{@"compiled":re,@"replacement":r[@"replacement"]}];
   }
   rules=[rr copy];
   cache=[NSCache new];cache.countLimit=2048;cache.totalCostLimit=1024*1024;
   missingSeen=[NSMutableSet set];
   missingQueue=dispatch_queue_create("app.mirsa.translate.missing",DISPATCH_QUEUE_SERIAL);
}
#if defined(MIRSA_RUNTIME_TESTING)
// Only isolated simulator fixtures export these. Device build never defines this macro.
__attribute__((visibility("default"))) int MirsaRuntimeTestConfigure(void) {
 if(!NSThread.isMainThread)return 0;
 enabled=YES;table=@{};pieces=@{};keyTable=@{};rules=@[];pieceKeys=@[];
 cache=[NSCache new];cache.countLimit=2048;cache.totalCostLimit=1024*1024;
 onlineConfig=nil;onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];
 onlineNegative=[NSMutableDictionary dictionary];onlineUncovered=[NSMutableSet set];
 missingSeen=[NSMutableSet set];missingQueue=dispatch_queue_create("mirsa.test.missing",DISPATCH_QUEUE_SERIAL);
 InstallTranslationHooks();return 1;
}
__attribute__((visibility("default"))) int MirsaRuntimeTestPendingNotice(int action) {
 if(!NSThread.isMainThread)return -1;
 NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
 NSString *key=BannerPreferenceKey(NSBundle.mainBundle.bundleIdentifier);
 if(action==0){BannerUpdate(YES);return 1;}
 if(action==1){BannerRemove();bannerShownThisProcess=NO;bannerPending=NO;[prefs removeObjectForKey:key];return 1;}
 if(action==2)return [prefs boolForKey:key]?1:0;
 return -1;
}
__attribute__((visibility("default"))) int MirsaRuntimeTestApplyJSON(const char *json) {
 if(!json)return 0;
 @try {
  NSData *data=[NSData dataWithBytes:json length:strlen(json)];
  if(data.length>8*1024*1024)return 0;
  id obj=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
  if(![obj isKindOfClass:NSDictionary.class] || ![obj[@"entries"] isKindOfClass:NSArray.class])return 0;
  ApplyOnlineEntries(obj[@"entries"]);return 1;
 } @catch(__unused NSException *e){return 0;}
}
#endif
#if defined(MIRSA_RUNTIME_TESTING)
static NSTimeInterval testNow;
static NSTimeInterval TestClock(void){return testNow;}
#endif
__attribute__((constructor)) static void Start(void) {
 @autoreleasepool { @try {
   NSData *data=[NSData dataWithBytes:runtime_table length:runtime_table_len];
   NSDictionary *config=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
   if (![config isKindOfClass:NSDictionary.class])return;
   // A local per-app JSON next to the dylib overrides its embedded defaults.
   Dl_info info;
   if(dladdr((void*)Start,&info) && info.dli_fname){
     NSString *path=[[@(info.dli_fname) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"MirsaTranslations.json"];
     NSData *override=[NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
     if(override.length && override.length<=8*1024*1024){
       id obj=[NSJSONSerialization JSONObjectWithData:override options:0 error:NULL];
       if([obj isKindOfClass:NSDictionary.class])config=obj;
     }
   }
#if defined(MIRSA_RUNTIME_TESTING)
   // Simulator fixtures only: fixed clock for the signed public vector and a per-launch config file.
   const char *tc=getenv("MIRSA_TEST_CONFIG");
   if(tc){id o=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(tc)] options:0 error:NULL];if([o isKindOfClass:NSDictionary.class])config=o;}
   const char *tn=getenv("MIRSA_TEST_NOW");
   if(tn){testNow=atof(tn);onlineClock=TestClock;}
#endif
   ApplyEmbeddedConfig(config);
   ConfigureOnline(config);
   // The embedded verified dictionary is authoritative on its own: install hooks
   // even when no live online capability exists (offline dictionary continues
   // after expiry, and a capability may never have been issued for this launch).
   if(!onlineConfig && !bootstrapConfig && !table.count && !keyTable.count)return;
   enabled=YES;
   InstallTranslationHooks();
 } @catch(__unused NSException*e){enabled=NO;} }
}
