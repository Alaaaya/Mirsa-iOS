#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <math.h>

// Mirsa keyboard bar. Original code. Main-thread UIKit only. No network, no selectors from data,
// no automatic pasteboard reads. Paste is the system paste action, run only from a user tap.

NSString * const MirsaKeyboardBarConfigDidChange = @"MirsaKeyboardBarConfigDidChange";
static NSString * const KBDefaultsKey = @"MirsaKeyboardBar.prefs.v1";
static NSString * const KBPlistName = @"MirsaKeyboardBar";
static const NSUInteger KBMaxChosen = 512, KBMaxRecent = 12;
static CGFloat KBHeight(void){return MAX(44,[UIFont preferredFontForTextStyle:UIFontTextStyleBody].lineHeight+12);}
#define KBRowHeight KBHeight()

static NSMutableDictionary *KBPrefs(void);
static UIColor *KBHostTint;
static UIKeyboardAppearance KBHostAppearance;
static UIColor *KBPurple(void){return [UIColor colorWithRed:0x2A/255.0 green:0x1C/255.0 blue:0x4A/255.0 alpha:1];}
static UIColor *KBBarColor(void){
    NSDictionary *p=KBPrefs();
    if([@[@"automatic",@"adaptive",@"glass"] containsObject:p[@"colorMode"]]){
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits){
            BOOL dark=KBHostAppearance==UIKeyboardAppearanceDark||(KBHostAppearance==UIKeyboardAppearanceDefault&&traits.userInterfaceStyle==UIUserInterfaceStyleDark);
            UIColor *base=dark?[UIColor colorWithWhite:.10 alpha:1]:[UIColor colorWithWhite:.95 alpha:1];
            UIColor *tint=[(KBHostTint?:UIColor.systemBlueColor) resolvedColorWithTraitCollection:traits];
            CGFloat r=0,g=0,b=0,a=1;if(![tint getRed:&r green:&g blue:&b alpha:&a])return base;
            CGFloat gray=dark?.10:.95;return [UIColor colorWithRed:gray*.88+r*.12 green:gray*.88+g*.12 blue:gray*.88+b*.12 alpha:1];
        }];
    }
    if([p[@"colorMode"] isEqual:@"custom"]){NSArray *v=p[@"customColor"];return [UIColor colorWithRed:[v[0] doubleValue] green:[v[1] doubleValue] blue:[v[2] doubleValue] alpha:1];}
    return KBPurple();
}
static UIColor *KBForeground(UITraitCollection *traits){
    UIColor *background=[KBBarColor() resolvedColorWithTraitCollection:traits];CGFloat r=0,g=0,b=0,a=1;[background getRed:&r green:&g blue:&b alpha:&a];
    double values[3]={r,g,b};for(int i=0;i<3;i++)values[i]=values[i]<=0.04045?values[i]/12.92:pow((values[i]+0.055)/1.055,2.4);
    double luminance=.2126*values[0]+.7152*values[1]+.0722*values[2];
    return luminance>0.179?UIColor.blackColor:UIColor.whiteColor;
}
static NSArray *KBValidatedColor(id value){
    if(![value isKindOfClass:NSArray.class]||[value count]!=3)return @[@0.16,@0.11,@0.29];
    for(id number in value)if(![number isKindOfClass:NSNumber.class]||!isfinite([number doubleValue])||[number doubleValue]<0||[number doubleValue]>1)return @[@0.16,@0.11,@0.29];
    return [value copy];
}
static UIColor *KBAccent(void){return [UIColor colorWithRed:0xB3/255.0 green:0x8C/255.0 blue:0xFF/255.0 alpha:1];}

static NSString *KBLang(void){
    NSString *lang=nil;
    for(NSString *n in @[KBPlistName,@"MirsaLiveEdit"]){
        NSString *p=[NSBundle.mainBundle pathForResource:n ofType:@"plist"];
        NSDictionary *d=p?[NSDictionary dictionaryWithContentsOfFile:p]:nil;
        if([d[@"language"] isKindOfClass:NSString.class]){lang=d[@"language"];break;}
    }
    return lang?:@"en";
}
// Order: en, ar, de, kmr, ckb
static NSString *KT(NSString *key){
    static NSDictionary *t;static dispatch_once_t once;
    dispatch_once(&once,^{t=@{
        @"automatic":@[@"Automatic",@"تلقائي",@"Automatisch",@"Bixweber",@"خۆکار"],
        @"glass":@[@"Glass",@"زجاج",@"Glas",@"Cam",@"شووشە"],
        @"glassHint":@[@"Native glass when available, system material otherwise.",@"زجاج النظام إذا متوفر، ومادة النظام بالإصدارات الأقدم.",@"Natives Glas wenn verfügbar, sonst Systemmaterial.",@"Ger hebe cama pergalê, wekî din materyala pergalê.",@"ئەگەر بەردەست بێت شووشەی سیستەم، ئەگەرنا ماددەی سیستەم."],
        @"color":@[@"Bar color",@"لون الشريط",@"Leistenfarbe",@"Rengê darikê",@"ڕەنگی ستوون"],
        @"purple":@[@"Mirsa purple",@"بنفسجي مرسى",@"Mirsa-Violett",@"Binefşê Mirsa",@"مۆری میرسە"],
        @"adaptive":@[@"Match keyboard",@"مثل الكيبورد",@"Wie Tastatur",@"Li gor klavyeyê",@"وەک کیبۆرد"],
        @"custom":@[@"Custom color",@"لون مخصص",@"Eigene Farbe",@"Rengê taybet",@"ڕەنگی تایبەت"],
        @"enabled":@[@"Enable bar",@"تفعيل الشريط",@"Leiste aktivieren",@"Darikê çalak bike",@"چالاککردنی ستوون"],
        @"style":@[@"Tool display",@"عرض الأدوات",@"Werkzeugdarstellung",@"Nîşandana amûran",@"پیشاندانی ئامراز"],
        @"icons":@[@"Icons",@"أيقونات",@"Symbole",@"Îkon",@"وێنۆچکە"],
        @"text":@[@"Text",@"كتابة",@"Text",@"Nivîs",@"نووسین"],
        @"autoRecent":@[@"Use recent emoji automatically",@"استخدام الإيموجي الأخيرة تلقائياً",@"Letzte Emoji automatisch verwenden",@"Emojiyên dawî bixweber bikar bîne",@"بەکارهێنانی دواین ئیمۆجی بەخۆکار"],
        @"settingsHint":@[@"Turning off content keeps settings reachable. Choose any system emoji (up to 512 saved); recent emoji are recorded only from this bar, separately for each app.",@"إيقاف المحتوى بيخلّي الإعدادات متاحة. اختار أي إيموجي من النظام (لحد 512 محفوظة). الأخيرة بتنحفظ من هالشريط بس، ولكل تطبيق لحاله.",@"Bei ausgeschaltetem Inhalt bleiben Einstellungen erreichbar. Beliebige System-Emoji (bis 512 gespeichert); letzte Emoji nur aus dieser Leiste, getrennt je App.",@"Dema naverok girtî ye mîheng dimînin. Her emojiya pergalê (heta 512 tomarkirî); dawî tenê ji vê darikê, ji bo her sepanê cuda.",@"کوژاندنەوەی ناوەڕۆک ڕێکخستن دەهێڵێتەوە. هەر ئیمۆجییەکی سیستەم (تا 512 پاشەکەوتکراو)؛ دواینەکان تەنها لەم ستوونە، بۆ هەر ئەپێک جیاوازن."],
        @"keyboardHint":@[@"Choose any emoji with the system keyboard emoji key.",@"اختار أي إيموجي من زر الإيموجي بكيبورد النظام.",@"Beliebige Emoji mit der Emoji-Taste der Systemtastatur wählen.",@"Bi bişkojka emoji ya klavyeya pergalê emojiyek hilbijêre.",@"هەر ئیمۆجییەک لە دوگمەی ئیمۆجی کیبۆردی سیستەم هەڵبژێرە."],
        @"settings":@[@"Settings",@"الإعدادات",@"Einstellungen",@"Mîheng",@"ڕێکخستن"],
        @"layout":@[@"Bar layout",@"شكل الشريط",@"Anordnung",@"Rêzkirin",@"شێوازی ستوون"],
        @"single":@[@"One bar",@"شريط واحد",@"Eine Leiste",@"Darikek",@"یەک ستوون"],
        @"double":@[@"Two bars",@"شريطين",@"Zwei Leisten",@"Du darik",@"دوو ستوون"],
        @"emojiEnabled":@[@"Show emoji",@"إظهار الإيموجي",@"Emoji anzeigen",@"Emoji nîşan bide",@"پیشاندانی ئیمۆجی"],
        @"toolOrder":@[@"Tools (drag to reorder)",@"الأدوات (اسحب للترتيب)",@"Werkzeuge (zum Sortieren ziehen)",@"Amûr (ji bo rêzkirinê kaş bike)",@"ئامراز (بکێشە بۆ ڕیزکردن)"],
        @"title":@[@"Keyboard bar",@"شريط الكيبورد",@"Tastaturleiste",@"Darika klavyeyê",@"ستوونی کیبۆرد"],
        @"selectAll":@[@"Select all",@"تحديد الكل",@"Alles auswählen",@"Hemûyan hilbijêre",@"هەموو دیاری بکە"],
        @"cut":@[@"Cut",@"قص",@"Ausschneiden",@"Bibire",@"بڕین"],
        @"copy":@[@"Copy",@"نسخ",@"Kopieren",@"Kopî bike",@"لەبەرگرتنەوە"],
        @"paste":@[@"Paste",@"لصق",@"Einsetzen",@"Pêve bike",@"لکاندن"],
        @"undo":@[@"Undo",@"تراجع",@"Widerrufen",@"Vegerîne",@"گەڕانەوە"],
        @"redo":@[@"Redo",@"إعادة",@"Wiederholen",@"Dubare bike",@"دووبارەکردنەوە"],
        @"left":@[@"Cursor left",@"المؤشر لليسار",@"Cursor nach links",@"Nîşander çep",@"نیشاندەر چەپ"],
        @"right":@[@"Cursor right",@"المؤشر لليمين",@"Cursor nach rechts",@"Nîşander rast",@"نیشاندەر ڕاست"],
        @"dismiss":@[@"Hide keyboard (hold for settings)",@"إخفاء الكيبورد (اضغط مطولاً للإعدادات)",@"Tastatur ausblenden (halten für Einstellungen)",@"Klavyeyê veşêre (ji bo mîhengan bigire)",@"شاردنەوەی کیبۆرد (بۆ ڕێکخستن بیگرە)"],
        @"swap":@[@"Switch tools and emoji",@"تبديل الأدوات والإيموجي",@"Werkzeuge und Emoji wechseln",@"Amûr û emoji biguherîne",@"گۆڕینی ئامراز و ئیمۆجی"],
        @"mode":@[@"Show",@"العرض",@"Anzeige",@"Nîşan",@"پیشاندان"],
        @"tools":@[@"Tools only",@"الأدوات فقط",@"Nur Werkzeuge",@"Tenê amûr",@"تەنها ئامراز"],
        @"emoji":@[@"Emoji only",@"الإيموجي فقط",@"Nur Emoji",@"Tenê emoji",@"تەنها ئیمۆجی"],
        @"both":@[@"Both",@"الاثنان",@"Beides",@"Herdu",@"هەردووک"],
        @"chosen":@[@"My emoji (drag to reorder)",@"إيموجي المفضلة (اسحب للترتيب)",@"Meine Emoji (zum Sortieren ziehen)",@"Emojiyên min (ji bo rêzkirinê kaş bike)",@"ئیمۆجییەکانم (بکێشە بۆ ڕیزکردن)"],
        @"add":@[@"Add emoji",@"إضافة إيموجي",@"Emoji hinzufügen",@"Emoji zêde bike",@"زیادکردنی ئیمۆجی"],
        @"addHint":@[@"Type one emoji",@"اكتب إيموجي واحد",@"Ein Emoji eingeben",@"Emojiyek binivîse",@"یەک ئیمۆجی بنووسە"],
        @"clearRecent":@[@"Clear recent emoji",@"مسح المستخدم مؤخراً",@"Zuletzt verwendete löschen",@"Emojiyên dawî paqij bike",@"پاککردنەوەی دواینەکان"],
        @"recent":@[@"Recent",@"الأخيرة",@"Zuletzt",@"Dawî",@"دوایین"],
        @"done":@[@"Done",@"تم",@"Fertig",@"Temam",@"تەواو"],
        @"cancel":@[@"Cancel",@"إلغاء",@"Abbrechen",@"Betal",@"هەڵوەشاندنەوە"],
        @"invalid":@[@"Not a single emoji or list is full",@"ليس إيموجي واحد أو القائمة ممتلئة",@"Kein einzelnes Emoji oder Liste voll",@"Ne emojiyek e an lîste tije ye",@"یەک ئیمۆجی نییە یان لیستەکە پڕە"]};});
    NSUInteger col=[@[@"en",@"ar",@"de",@"kmr",@"ckb"] indexOfObject:KBLang()];if(col==NSNotFound)col=0;
    return t[key][col]?:key;
}

// ---- preferences (validated, bounded) ----
static BOOL KBValidEmoji(NSString *s){
    if(![s isKindOfClass:NSString.class] || !s.length || s.length>128)return NO;
    __block NSUInteger n=0;
    [s enumerateSubstringsInRange:NSMakeRange(0,s.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *x,NSRange r,NSRange e,BOOL *stop){(void)x;(void)r;(void)e;if(++n>1)*stop=YES;}];
    if(n!=1)return NO;
    // ICU Unicode properties, not a preset palette or UTF-16-unit count.
    static NSRegularExpression *emoji;static dispatch_once_t once;
    dispatch_once(&once,^{emoji=[NSRegularExpression regularExpressionWithPattern:@"^(?:[#*0-9]\\uFE0F?\\u20E3|[\\p{Emoji}&&[^#*0-9]](?:[\\p{Emoji}\\uFE0E\\uFE0F\\u200D\\x{E0020}-\\x{E007F}])*)$" options:0 error:nil];});
    return emoji&&[emoji numberOfMatchesInString:s options:0 range:NSMakeRange(0,s.length)]==1;
}
static NSArray<NSString*> *KBDefaultEmoji(void){return @[@"😀",@"😂",@"❤️",@"👍",@"🙏",@"😍",@"🔥",@"🎉"];}
static NSArray<NSString*> *KBToolKeys(void){return @[@"selectAll",@"cut",@"copy",@"paste",@"undo",@"redo",@"left",@"right"];}
static NSArray *KBValidatedTools(id value, BOOL appendMissing){
    NSMutableArray *out=[NSMutableArray array];
    if([value isKindOfClass:NSArray.class])for(id key in value){if([KBToolKeys() containsObject:key]&&![out containsObject:key])[out addObject:key];}
    if(appendMissing)for(NSString *key in KBToolKeys())if(![out containsObject:key])[out addObject:key];
    return out;
}
static NSMutableDictionary *KBPrefs(void){
    static NSMutableDictionary *p;
    if(p)return p;
    NSDictionary *saved=[NSUserDefaults.standardUserDefaults dictionaryForKey:KBDefaultsKey];
    NSDictionary *seed=nil; // root bundle MirsaKeyboardBar.plist written at signing; all values re-validated below
    NSString *plist=[NSBundle.mainBundle pathForResource:KBPlistName ofType:@"plist"];
    if(plist)seed=[NSDictionary dictionaryWithContentsOfFile:plist];
    NSString *mode=saved[@"mode"]?:seed[@"mode"];
    if(![@[@"tools",@"emoji",@"both"] containsObject:mode])mode=@"tools";
    NSMutableArray *chosen=[NSMutableArray array];
    NSArray *src=[saved[@"chosen"] isKindOfClass:NSArray.class]?saved[@"chosen"]:([seed[@"chosen"] isKindOfClass:NSArray.class]?seed[@"chosen"]:KBDefaultEmoji());
    for(id e in src){if(chosen.count>=KBMaxChosen)break;if(KBValidEmoji(e)&&![chosen containsObject:e])[chosen addObject:e];}
    NSMutableArray *recent=[NSMutableArray array];
    for(id e in ([saved[@"recent"] isKindOfClass:NSArray.class]?saved[@"recent"]:@[])){if(recent.count>=KBMaxRecent)break;if(KBValidEmoji(e)&&![recent containsObject:e])[recent addObject:e];}
    p=[@{@"mode":mode,@"chosen":chosen,@"recent":recent,@"enabled":@(saved[@"enabled"]?[saved[@"enabled"] boolValue]:(seed[@"enabled"]?[seed[@"enabled"] boolValue]:YES))} mutableCopy];
    p[@"toolOrder"]=KBValidatedTools(saved[@"toolOrder"]?:seed[@"toolOrder"],YES);
    id tools=saved[@"enabledTools"]?:seed[@"enabledTools"];
    p[@"enabledTools"]=[tools isKindOfClass:NSArray.class]?KBValidatedTools(tools,NO):KBToolKeys();
    p[@"layout"]=[(saved[@"layout"]?:seed[@"layout"]) isEqual:@"single"]?@"single":@"double";
    id emoji=saved[@"emojiEnabled"]?:seed[@"emojiEnabled"];
    p[@"emojiEnabled"]=[emoji isKindOfClass:NSNumber.class]?@([emoji boolValue]):@YES;
    p[@"displayStyle"]=[(saved[@"displayStyle"]?:seed[@"displayStyle"]) isEqual:@"text"]?@"text":@"icons";
    id autoRecent=saved[@"autoRecent"]?:seed[@"autoRecent"];
    p[@"autoRecent"]=[autoRecent isKindOfClass:NSNumber.class]?@([autoRecent boolValue]):@YES;
    NSString *colorMode=saved[@"colorMode"]?:seed[@"colorMode"];
    p[@"colorMode"]=[@[@"automatic",@"purple",@"adaptive",@"custom",@"glass"] containsObject:colorMode]?colorMode:@"automatic";
    p[@"customColor"]=KBValidatedColor(saved[@"customColor"]?:seed[@"customColor"]);
    return p;
}
static void KBSave(void){
    [NSUserDefaults.standardUserDefaults setObject:[KBPrefs() copy] forKey:KBDefaultsKey];
    [NSNotificationCenter.defaultCenter postNotificationName:MirsaKeyboardBarConfigDidChange object:nil];
}
// Explicit configure interface for the integration owner. Invalid values are ignored.
// Validated signing seeds and app-local preferences share this interface.
void MirsaKeyboardBarConfigure(NSDictionary *config){
    if(![config isKindOfClass:NSDictionary.class])return;
    NSMutableDictionary *p=KBPrefs();
    if([config[@"enabled"] isKindOfClass:NSNumber.class])p[@"enabled"]=@([config[@"enabled"] boolValue]);
    if([@[@"tools",@"emoji",@"both"] containsObject:config[@"mode"]])p[@"mode"]=config[@"mode"];
    if([config[@"chosen"] isKindOfClass:NSArray.class]){
        NSMutableArray *c=[NSMutableArray array];
        for(id e in config[@"chosen"]){if(c.count>=KBMaxChosen)break;if(KBValidEmoji(e)&&![c containsObject:e])[c addObject:e];}
        p[@"chosen"]=c;
    }
    if([config[@"toolOrder"] isKindOfClass:NSArray.class])p[@"toolOrder"]=KBValidatedTools(config[@"toolOrder"],YES);
    if([config[@"enabledTools"] isKindOfClass:NSArray.class])p[@"enabledTools"]=KBValidatedTools(config[@"enabledTools"],NO);
    if([@[@"single",@"double"] containsObject:config[@"layout"]])p[@"layout"]=config[@"layout"];
    if([config[@"emojiEnabled"] isKindOfClass:NSNumber.class])p[@"emojiEnabled"]=@([config[@"emojiEnabled"] boolValue]);
    if([@[@"icons",@"text"] containsObject:config[@"displayStyle"]])p[@"displayStyle"]=config[@"displayStyle"];
    if([config[@"autoRecent"] isKindOfClass:NSNumber.class])p[@"autoRecent"]=@([config[@"autoRecent"] boolValue]);
    if([@[@"automatic",@"purple",@"adaptive",@"custom",@"glass"] containsObject:config[@"colorMode"]])p[@"colorMode"]=config[@"colorMode"];
    if(config[@"customColor"])p[@"customColor"]=KBValidatedColor(config[@"customColor"]);
    KBSave();
}

// ---- text operations ----
static id<UITextInput> KBInput(UIResponder *r){return [r conformsToProtocol:@protocol(UITextInput)]?(id<UITextInput>)r:nil;}
static char KBSettingsFieldKey;
static BOOL KBEligible(UIResponder *r){
    if([objc_getAssociatedObject(r,&KBSettingsFieldKey) boolValue])return NO;
    if([r isKindOfClass:UITextField.class])return !((UITextField*)r).secureTextEntry;
    if([r isKindOfClass:UITextView.class])return !((UITextView*)r).secureTextEntry && ((UITextView*)r).isEditable;
    return NO;
}
static void KBMoveCursor(UIResponder *r,int dir){
    id<UITextInput> in=KBInput(r);if(!in)return;
    UITextRange *sel=in.selectedTextRange;if(!sel)return;
    UITextPosition *begin=in.beginningOfDocument;
    NSInteger s=[in offsetFromPosition:begin toPosition:sel.start],e=[in offsetFromPosition:begin toPosition:sel.end];
    NSInteger target;
    if(!sel.empty)target=dir<0?s:e;
    else{
        NSInteger total=[in offsetFromPosition:begin toPosition:in.endOfDocument];
        target=s;
        if(dir<0&&s>0){UITextPosition *a=[in positionFromPosition:begin offset:s-1];UITextRange *rg=[in textRangeFromPosition:a toPosition:sel.start];NSString *ch=rg?[in textInRange:rg]:nil;
            NSInteger len=1;if(ch.length){NSRange cr=[ch rangeOfComposedCharacterSequenceAtIndex:ch.length-1];len=(NSInteger)(ch.length-cr.location);
                if(len>1){UITextPosition *a2=[in positionFromPosition:begin offset:s-len];UITextRange *r2=a2?[in textRangeFromPosition:a2 toPosition:sel.start]:nil;NSString *c2=r2?[in textInRange:r2]:nil;if(c2.length){NSRange full=[c2 rangeOfComposedCharacterSequenceAtIndex:c2.length-1];len=(NSInteger)(c2.length-full.location);}}}
            target=s-MAX(len,1);}
        else if(dir>0&&s<total){UITextPosition *b=[in positionFromPosition:begin offset:MIN(total,s+2)];UITextRange *rg=b?[in textRangeFromPosition:sel.start toPosition:b]:nil;NSString *ch=rg?[in textInRange:rg]:nil;
            NSInteger len=1;if(ch.length)len=(NSInteger)[ch rangeOfComposedCharacterSequenceAtIndex:0].length;target=s+len;}
    }
    UITextPosition *p=[in positionFromPosition:begin offset:MAX(0,target)];
    if(!p)return;
    in.selectedTextRange=[in textRangeFromPosition:p toPosition:p];
}

// ---- bar ----
@interface KBBar : UIView
@property(weak) UIResponder *target;
- (void)reload;
@end
@interface KBSettings : UITableViewController <UIColorPickerViewControllerDelegate>
@property(weak) UIResponder *returnTarget;
@end

static KBBar *KBShared;
static UIResponder *KBActiveField;
static NSTimer *KBStateTimer;

@implementation KBBar {
    UIStackView *_tools;UIScrollView *_emoji;UIStackView *_emojiStack;
    NSMutableDictionary<NSString*,UIButton*> *_buttons;
    UIScrollView *_content; UIView *_toolCap,*_emojiCap; UIButton *_gear,*_hide; UIVisualEffectView *_toolEffect,*_emojiEffect; NSString *_effectKey;
    NSTimer *_repeat;int _repeatDir;
}
- (instancetype)init{
    self=[super initWithFrame:CGRectMake(0,0,320,KBRowHeight+8)];
    if(self){
        self.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        self.backgroundColor=UIColor.clearColor;
        self.accessibilityIdentifier=@"MirsaKeyboardBar";
        self.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
        _buttons=[NSMutableDictionary dictionary];
        [self build];
    }
    return self;
}
- (UIButton *)button:(NSString *)key symbol:(NSString *)sym{
    UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];
    UIImageSymbolConfiguration *c=[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    [b setImage:[UIImage systemImageNamed:sym withConfiguration:c] forState:UIControlStateNormal];
    b.tintColor=UIColor.whiteColor;
    b.accessibilityLabel=KT(key);b.accessibilityIdentifier=key;
    b.translatesAutoresizingMaskIntoConstraints=NO;
    [b.widthAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;
    b.pointerInteractionEnabled=YES;
    _buttons[key]=b;
    return b;
}
- (UIView *)capsule{
    UIView *v=[UIView new];v.backgroundColor=KBBarColor();v.layer.cornerRadius=KBRowHeight/2;v.layer.cornerCurve=kCACornerCurveContinuous;
    v.translatesAutoresizingMaskIntoConstraints=NO;return v;
}
- (void)build{
    _toolCap=[self capsule];_emojiCap=[self capsule];
    [self addSubview:_toolCap];[self addSubview:_emojiCap];
    _content=[UIScrollView new];_content.showsHorizontalScrollIndicator=NO;[_toolCap addSubview:_content];
    _tools=[UIStackView new];_tools.axis=UILayoutConstraintAxisHorizontal;_tools.spacing=2;[_content addSubview:_tools];
    _emoji=[UIScrollView new];_emoji.showsHorizontalScrollIndicator=NO;[_emojiCap addSubview:_emoji];
    _emojiStack=[UIStackView new];_emojiStack.axis=UILayoutConstraintAxisHorizontal;_emojiStack.spacing=2;[_emoji addSubview:_emojiStack];
    NSDictionary *symbols=@{@"selectAll":@"selection.pin.in.out",@"cut":@"scissors",@"copy":@"doc.on.doc",@"paste":@"doc.on.clipboard",@"undo":@"arrow.uturn.backward",@"redo":@"arrow.uturn.forward",@"left":@"chevron.left",@"right":@"chevron.right"};
    for(NSString *key in KBToolKeys()){
        UIButton *button=[self button:key symbol:symbols[key]];
        if([@[@"left",@"right"] containsObject:key]){
            [button addTarget:self action:@selector(cursorDown:) forControlEvents:UIControlEventTouchDown];
            [button addTarget:self action:@selector(cursorUp:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside|UIControlEventTouchCancel|UIControlEventTouchDragExit];
        }else [button addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    }
    _hide=[self button:@"dismiss" symbol:@"chevron.down"];
    [_hide setImage:[UIImage systemImageNamed:@"chevron.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    [_hide addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    _gear=[self button:@"settings" symbol:@"gearshape"];
    [_gear addTarget:self action:@selector(showSettings) forControlEvents:UIControlEventTouchUpInside];
    for(UIButton *button in @[_hide,_gear]){button.translatesAutoresizingMaskIntoConstraints=YES;button.tintColor=KBAccent();[_toolCap addSubview:button];}
    _toolEffect=[[UIVisualEffectView alloc] initWithEffect:nil];_emojiEffect=[[UIVisualEffectView alloc] initWithEffect:nil];
    for(UIVisualEffectView *effect in @[_toolEffect,_emojiEffect]){effect.userInteractionEnabled=NO;effect.clipsToBounds=YES;effect.layer.cornerRadius=22;}
    [_toolCap insertSubview:_toolEffect atIndex:0];[_emojiCap insertSubview:_emojiEffect atIndex:0];
    [self reload];
}
- (void)reload{
    [self stopRepeat];
    NSDictionary *prefs=KBPrefs();
    BOOL single=[prefs[@"layout"] isEqual:@"single"];
    BOOL emoji=[prefs[@"enabled"] boolValue]&&[prefs[@"emojiEnabled"] boolValue]&&![prefs[@"mode"] isEqual:@"tools"];
    BOOL tools=[prefs[@"enabled"] boolValue]&&![prefs[@"mode"] isEqual:@"emoji"];
    for(UIView *view in _tools.arrangedSubviews){[_tools removeArrangedSubview:view];[view removeFromSuperview];}
    for(UIView *view in _emojiStack.arrangedSubviews){[_emojiStack removeArrangedSubview:view];[view removeFromSuperview];}
    if(tools)for(NSString *key in prefs[@"toolOrder"]){if([prefs[@"enabledTools"] containsObject:key]){
        UIButton *button=_buttons[key];BOOL text=[prefs[@"displayStyle"] isEqual:@"text"];
        button.titleLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];button.titleLabel.adjustsFontForContentSizeCategory=YES;
        [button setTitle:text?KT(key):nil forState:UIControlStateNormal];
        button.imageView.hidden=text;button.contentEdgeInsets=UIEdgeInsetsMake(0,10,0,10);
        [_tools addArrangedSubview:button];
    }}
    NSMutableArray *list=[NSMutableArray array];
    if([prefs[@"autoRecent"] boolValue])for(NSString *e in prefs[@"recent"])[list addObject:e];
    for(NSString *e in prefs[@"chosen"])if(![list containsObject:e])[list addObject:e];
    if(emoji)for(NSString *e in list){
        UIButton *button=[UIButton buttonWithType:UIButtonTypeCustom];button.titleLabel.font=[UIFont systemFontOfSize:24];[button setTitle:e forState:UIControlStateNormal];
        button.accessibilityLabel=e;button.accessibilityTraits=UIAccessibilityTraitKeyboardKey;
        [button.widthAnchor constraintEqualToConstant:44].active=YES;
        [button addTarget:self action:@selector(emojiTap:) forControlEvents:UIControlEventTouchUpInside];
        [(single?_tools:_emojiStack) addArrangedSubview:button];
    }
    _emojiCap.hidden=single||!emoji||!list.count;
    CGFloat height=(_emojiCap.hidden?1:2)*(KBRowHeight+4)+4;
    CGRect frame=self.frame;frame.size.height=height;self.frame=frame;
    [self invalidateIntrinsicContentSize];[self setNeedsLayout];[self.superview setNeedsLayout];[self updateStates];
}
- (void)layoutSubviews{
    [super layoutSubviews];
    // Read only host content, never the accessory bar's own tint.
    UIView *host=(UIView*)self.target;
    if([host isKindOfClass:UIView.class])KBHostTint=host.tintColor?:host.window.tintColor;
    if([self.target conformsToProtocol:@protocol(UITextInputTraits)])KBHostAppearance=((id<UITextInputTraits>)self.target).keyboardAppearance;
    UIUserInterfaceStyle style=KBHostAppearance==UIKeyboardAppearanceDark?UIUserInterfaceStyleDark:KBHostAppearance==UIKeyboardAppearanceLight?UIUserInterfaceStyleLight:UIUserInterfaceStyleUnspecified;
    self.overrideUserInterfaceStyle=style;
    BOOL glass=[KBPrefs()[@"colorMode"] isEqual:@"glass"]&&!UIAccessibilityIsReduceTransparencyEnabled();
    NSString *effectKey=[NSString stringWithFormat:@"%d/%ld",glass,(long)self.traitCollection.userInterfaceStyle];
    if(![_effectKey isEqual:effectKey]){
        _effectKey=effectKey;UIVisualEffect *effect=nil;
        if(glass){
            effect=[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_0
            if(@available(iOS 26.0,*)){effect=[UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];}
#endif
        }
        _toolEffect.effect=effect;_emojiEffect.effect=effect;
    }
    _toolCap.backgroundColor=KBBarColor();_emojiCap.backgroundColor=KBBarColor();
    UIColor *foreground=KBForeground(self.traitCollection);
    for(UIButton *button in _buttons.allValues){button.tintColor=foreground;[button setTitleColor:foreground forState:UIControlStateNormal];}
    CGFloat width=MAX(0,self.bounds.size.width-12),y=4;
    if(!_emojiCap.hidden){_emojiCap.frame=CGRectMake(6,y,width,KBRowHeight);y+=KBRowHeight+4;}
    _toolCap.frame=CGRectMake(6,y,width,KBRowHeight);
    _toolEffect.frame=_toolCap.bounds;_emojiEffect.frame=_emojiCap.bounds;
    _gear.frame=CGRectMake(MAX(0,width-44),0,44,KBRowHeight);
    _hide.frame=CGRectMake(MAX(0,width-88),0,44,KBRowHeight);
    _content.frame=CGRectMake(4,0,MAX(0,width-92),KBRowHeight);
    _emoji.frame=CGRectMake(4,0,MAX(0,width-8),KBRowHeight);
    for(UIStackView *stack in @[_tools,_emojiStack]){
        CGFloat contentWidth=0;
        for(UIView *view in stack.arrangedSubviews)contentWidth+=MAX(44,[view intrinsicContentSize].width)+2;
        stack.frame=CGRectMake(0,0,contentWidth,KBRowHeight);
        ((UIScrollView*)stack.superview).contentSize=CGSizeMake(contentWidth,KBRowHeight);
        stack.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous{[super traitCollectionDidChange:previous];[self setNeedsLayout];}
- (CGSize)intrinsicContentSize{return CGSizeMake(UIViewNoIntrinsicMetric,self.frame.size.height);}
- (void)updateStates{
    [self setNeedsLayout];
    UIResponder *r=self.target;if(!r)return;
    id<UITextInput> in=KBInput(r);
    BOOL has=in.selectedTextRange&&!in.selectedTextRange.empty;
    BOOL editable=KBEligible(r);
    _buttons[@"copy"].enabled=has;
    _buttons[@"cut"].enabled=has&&editable;
    _buttons[@"paste"].enabled=editable&&[r canPerformAction:@selector(paste:) withSender:nil];
    _buttons[@"selectAll"].enabled=[r canPerformAction:@selector(selectAll:) withSender:nil];
    NSUndoManager *um=r.undoManager;
    _buttons[@"undo"].enabled=um.canUndo;_buttons[@"redo"].enabled=um.canRedo;
    for(UIButton *b in _buttons.allValues)b.alpha=b.enabled?1:.35;
}
- (void)tap:(UIButton *)b{
    UIResponder *r=self.target;if(!r)return;
    NSString *k=b.accessibilityIdentifier;
    if([k isEqual:@"selectAll"]){if([r canPerformAction:@selector(selectAll:) withSender:nil])[(id)r selectAll:nil];}
    else if([k isEqual:@"cut"]){if([r canPerformAction:@selector(cut:) withSender:nil])[(id)r cut:nil];}
    else if([k isEqual:@"copy"]){if([r canPerformAction:@selector(copy:) withSender:nil])[(id)r copy:nil];}
    else if([k isEqual:@"paste"]){if([r canPerformAction:@selector(paste:) withSender:nil])[(id)r paste:nil];}
    else if([k isEqual:@"undo"]){if(r.undoManager.canUndo)[r.undoManager undo];}
    else if([k isEqual:@"redo"]){if(r.undoManager.canRedo)[r.undoManager redo];}
    else if([k isEqual:@"dismiss"]){[r resignFirstResponder];}
        [self updateStates];
}
- (void)emojiTap:(UIButton *)b{
    UIResponder *r=self.target;NSString *e=[b titleForState:UIControlStateNormal];
    if(!r||!KBEligible(r)||!KBValidEmoji(e)||![r conformsToProtocol:@protocol(UIKeyInput)])return;
    [(id<UIKeyInput>)r insertText:e];
    NSMutableArray *rec=[KBPrefs()[@"recent"] mutableCopy];[rec removeObject:e];[rec insertObject:e atIndex:0];
    while(rec.count>KBMaxRecent)[rec removeLastObject];
    KBPrefs()[@"recent"]=rec;
    [NSUserDefaults.standardUserDefaults setObject:[KBPrefs() copy] forKey:KBDefaultsKey]; // no reload while the user taps
}
- (void)cursorDown:(UIButton *)b{
    [self stopRepeat];
    _repeatDir=[b.accessibilityIdentifier isEqual:@"left"]?-1:1;
    UIResponder *r=self.target;if(r)KBMoveCursor(r,_repeatDir);
    __weak KBBar *weakSelf=self;
    _repeat=[NSTimer scheduledTimerWithTimeInterval:0.4 repeats:NO block:^(NSTimer *t){(void)t;KBBar *s=weakSelf;if(!s)return;
        s->_repeat=[NSTimer scheduledTimerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *t2){(void)t2;KBBar *s2=weakSelf;UIResponder *rr=s2.target;if(!s2||!rr||!rr.isFirstResponder){[s2 stopRepeat];return;}KBMoveCursor(rr,s2->_repeatDir);}];}];
}
- (void)cursorUp:(id)x{(void)x;[self stopRepeat];[self updateStates];}
- (void)stopRepeat{[_repeat invalidate];_repeat=nil;}
- (void)willMoveToWindow:(UIWindow *)w{if(!w)[self stopRepeat];[super willMoveToWindow:w];}
- (void)openSettings:(UILongPressGestureRecognizer *)g{
    if(g.state!=UIGestureRecognizerStateBegan)return;
    [self showSettings];
}
- (void)showSettings{
    [self stopRepeat];
    UIResponder *r=self.target;UIViewController *top=nil;
    for(UIScene *sc in UIApplication.sharedApplication.connectedScenes){if(![sc isKindOfClass:UIWindowScene.class])continue;for(UIWindow *w in ((UIWindowScene*)sc).windows)if(w.isKeyWindow){top=w.rootViewController;break;}if(top)break;}
    while(top.presentedViewController)top=top.presentedViewController;
    if(!top)return;
    KBSettings *settings=[[KBSettings alloc] initWithStyle:UITableViewStyleInsetGrouped];settings.returnTarget=r;
    [r resignFirstResponder];
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:settings];
    nav.view.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    [top presentViewController:nav animated:YES completion:nil];
}
@end

// ---- settings UI (in the target app) ----
@implementation KBSettings
- (void)viewDidLoad{
    [super viewDidLoad];
    self.title=KT(@"title");
    self.view.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:KT(@"done") style:UIBarButtonItemStyleDone target:self action:@selector(close)];
    self.navigationController.navigationBar.tintColor=KBAccent();
    self.tableView.rowHeight=UITableViewAutomaticDimension;self.tableView.estimatedRowHeight=56;
    self.tableView.editing=YES;self.tableView.allowsSelectionDuringEditing=YES;
    self.tableView.backgroundColor=[UIColor colorWithRed:0.09 green:0.06 blue:0.16 alpha:1];
    self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
}
- (void)close{UIResponder *target=self.returnTarget;[self dismissViewControllerAnimated:YES completion:^{[target becomeFirstResponder];}];}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t{(void)t;return 4;}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s{(void)t;
    if(s==0)return 7;if(s==3)return (NSInteger)KBToolKeys().count;if(s==1)return (NSInteger)[KBPrefs()[@"chosen"] count]+1;return 1;}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s{(void)t;return s==0?KT(@"mode"):s==1?KT(@"chosen"):s==3?KT(@"toolOrder"):nil;}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section{(void)table;return section==0?KT(@"settingsHint"):nil;}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip{
    UITableViewCell *c=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;c.contentView.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;c.backgroundColor=KBPurple();c.textLabel.textColor=UIColor.whiteColor;
    c.textLabel.numberOfLines=0;c.textLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];c.textLabel.adjustsFontForContentSizeCategory=YES;
    if(ip.section==3){
        NSString *key=KBPrefs()[@"toolOrder"][(NSUInteger)ip.row];c.textLabel.text=KT(key);
        UISwitch *toggle=[UISwitch new];toggle.tag=ip.row;toggle.on=[KBPrefs()[@"enabledTools"] containsObject:key];toggle.accessibilityLabel=KT(key);
        [toggle addTarget:self action:@selector(toolChanged:) forControlEvents:UIControlEventValueChanged];c.editingAccessoryView=toggle;
    }else if(ip.section==0&&ip.row==6){
        c.textLabel.text=[NSString stringWithFormat:@"%@ · %@",KT(@"color"),KT(KBPrefs()[@"colorMode"])];
    }else if(ip.section==0&&(ip.row==3||ip.row==5)){
        NSString *key=ip.row==3?@"enabled":@"autoRecent";c.textLabel.text=KT(key);
        UISwitch *toggle=[UISwitch new];toggle.on=[KBPrefs()[key] boolValue];toggle.tag=ip.row;toggle.accessibilityLabel=KT(key);
        [toggle addTarget:self action:@selector(preferenceChanged:) forControlEvents:UIControlEventValueChanged];c.editingAccessoryView=toggle;
    }else if(ip.section==0&&ip.row==4){
        c.textLabel.text=[NSString stringWithFormat:@"%@ · %@",KT(@"style"),KT(KBPrefs()[@"displayStyle"])];
    }else if(ip.section==0&&ip.row==2){
        c.textLabel.text=KT(@"emojiEnabled");UISwitch *toggle=[UISwitch new];toggle.on=[KBPrefs()[@"emojiEnabled"] boolValue];toggle.accessibilityLabel=KT(@"emojiEnabled");
        [toggle addTarget:self action:@selector(emojiChanged:) forControlEvents:UIControlEventValueChanged];c.editingAccessoryView=toggle;
    }else if(ip.section==0&&ip.row==1){
        c.textLabel.text=KT(@"layout");c.detailTextLabel.text=nil;
        c.textLabel.text=[NSString stringWithFormat:@"%@ · %@",KT(@"layout"),KT([KBPrefs()[@"layout"] isEqual:@"single"]?@"single":@"double")];
        c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
    }else if(ip.section==0){
        c.textLabel.text=[NSString stringWithFormat:@"%@ · %@",KT(@"mode"),KT(KBPrefs()[@"mode"])];
    }else if(ip.section==1){
        NSArray *ch=KBPrefs()[@"chosen"];
        if((NSUInteger)ip.row<ch.count){c.textLabel.text=ch[(NSUInteger)ip.row];c.textLabel.font=[UIFont systemFontOfSize:26];}
        else{c.textLabel.text=KT(@"add");c.textLabel.textColor=KBAccent();}
    }else{c.textLabel.text=KT(@"clearRecent");c.textLabel.textColor=KBAccent();}
    return c;
}
- (void)preferenceChanged:(UISwitch *)toggle{KBPrefs()[toggle.tag==3?@"enabled":@"autoRecent"]=@(toggle.on);KBSave();}
- (void)toolChanged:(UISwitch *)toggle{
    NSString *key=KBPrefs()[@"toolOrder"][(NSUInteger)toggle.tag];NSMutableArray *tools=[KBPrefs()[@"enabledTools"] mutableCopy];
    [tools removeObject:key];if(toggle.on)[tools addObject:key];KBPrefs()[@"enabledTools"]=tools;KBSave();
}
- (void)emojiChanged:(UISwitch *)toggle{KBPrefs()[@"emojiEnabled"]=@(toggle.on);KBSave();}
- (void)modeChanged:(UISegmentedControl *)sc{KBPrefs()[@"mode"]=@[@"tools",@"emoji",@"both"][(NSUInteger)sc.selectedSegmentIndex];KBSave();}
- (UITableViewCellEditingStyle)tableView:(UITableView *)t editingStyleForRowAtIndexPath:(NSIndexPath *)ip{(void)t;
    if(ip.section==1)return (NSUInteger)ip.row<[KBPrefs()[@"chosen"] count]?UITableViewCellEditingStyleDelete:UITableViewCellEditingStyleInsert;
    return UITableViewCellEditingStyleNone;}
- (BOOL)tableView:(UITableView *)t shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)ip{(void)t;return ip.section==1;}
- (BOOL)tableView:(UITableView *)t canMoveRowAtIndexPath:(NSIndexPath *)ip{(void)t;return ip.section==3||(ip.section==1&&(NSUInteger)ip.row<[KBPrefs()[@"chosen"] count]);}
- (NSIndexPath *)tableView:(UITableView *)t targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from toProposedIndexPath:(NSIndexPath *)to{(void)t;
    if(from.section==3)return to.section==3?to:from;
    if(to.section!=1)return from;NSInteger n=(NSInteger)[KBPrefs()[@"chosen"] count];return to.row>=n?[NSIndexPath indexPathForRow:n-1 inSection:1]:to;}
- (void)tableView:(UITableView *)t moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to{(void)t;
    if(from.section==3){NSMutableArray *order=[KBPrefs()[@"toolOrder"] mutableCopy];NSString *key=order[(NSUInteger)from.row];[order removeObjectAtIndex:(NSUInteger)from.row];[order insertObject:key atIndex:(NSUInteger)to.row];KBPrefs()[@"toolOrder"]=order;KBSave();[t reloadData];return;}
    NSMutableArray *ch=[KBPrefs()[@"chosen"] mutableCopy];NSString *e=ch[(NSUInteger)from.row];[ch removeObjectAtIndex:(NSUInteger)from.row];[ch insertObject:e atIndex:(NSUInteger)to.row];KBPrefs()[@"chosen"]=ch;KBSave();}
- (void)tableView:(UITableView *)t commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip{
    if(style==UITableViewCellEditingStyleDelete){NSMutableArray *ch=[KBPrefs()[@"chosen"] mutableCopy];[ch removeObjectAtIndex:(NSUInteger)ip.row];KBPrefs()[@"chosen"]=ch;KBSave();[t deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic];}
    else if(style==UITableViewCellEditingStyleInsert)[self addEmoji];
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip{
    [t deselectRowAtIndexPath:ip animated:YES];
    if(ip.section==0&&ip.row==0){NSArray *modes=@[@"tools",@"emoji",@"both"];NSUInteger next=([modes indexOfObject:KBPrefs()[@"mode"]]+1)%modes.count;KBPrefs()[@"mode"]=modes[next];KBSave();[t reloadData];}
    if(ip.section==0&&ip.row==6)[self chooseColor:ip];
    if(ip.section==0&&ip.row==4){KBPrefs()[@"displayStyle"]=[KBPrefs()[@"displayStyle"] isEqual:@"text"]?@"icons":@"text";KBSave();[t reloadData];}
    if(ip.section==0&&ip.row==1){KBPrefs()[@"layout"]=[KBPrefs()[@"layout"] isEqual:@"single"]?@"double":@"single";KBSave();[t reloadData];}
    if(ip.section==1&&(NSUInteger)ip.row==[KBPrefs()[@"chosen"] count])[self addEmoji];
    if(ip.section==2){KBPrefs()[@"recent"]=[NSMutableArray array];KBSave();}
}
- (void)chooseColor:(NSIndexPath *)index{
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:KT(@"color") message:KT(@"glassHint") preferredStyle:UIAlertControllerStyleActionSheet];
    __weak KBSettings *weakSelf=self;
    for(NSString *mode in @[@"automatic",@"purple",@"custom",@"glass"])[sheet addAction:[UIAlertAction actionWithTitle:KT(mode) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){(void)action;
        KBPrefs()[@"colorMode"]=mode;KBSave();[weakSelf.tableView reloadData];
        if([mode isEqual:@"custom"]){UIColorPickerViewController *picker=[UIColorPickerViewController new];picker.supportsAlpha=NO;picker.selectedColor=KBBarColor();picker.delegate=weakSelf;[weakSelf presentViewController:picker animated:YES completion:nil];}
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:KT(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView=self.tableView;
    sheet.popoverPresentationController.sourceRect=[self.tableView rectForRowAtIndexPath:index];
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)picker{
    CGFloat r=0,g=0,b=0,a=1;if(![picker.selectedColor getRed:&r green:&g blue:&b alpha:&a])return;
    KBPrefs()[@"customColor"]=KBValidatedColor(@[@(r),@(g),@(b)]);KBPrefs()[@"colorMode"]=@"custom";KBSave();
}
- (void)addEmoji{
    UIAlertController *a=[UIAlertController alertControllerWithTitle:KT(@"add") message:KT(@"keyboardHint") preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f){objc_setAssociatedObject(f,&KBSettingsFieldKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);f.placeholder=KT(@"addHint");f.autocorrectionType=UITextAutocorrectionTypeNo;f.spellCheckingType=UITextSpellCheckingTypeNo;}];
    [a addAction:[UIAlertAction actionWithTitle:KT(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak KBSettings *ws=self;__weak UIAlertController *wa=a;
    [a addAction:[UIAlertAction actionWithTitle:KT(@"done") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){(void)x;
        NSString *s=[wa.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSMutableArray *ch=[KBPrefs()[@"chosen"] mutableCopy];
        if(KBValidEmoji(s)&&![ch containsObject:s]&&ch.count<KBMaxChosen){[ch addObject:s];KBPrefs()[@"chosen"]=ch;KBSave();[ws.tableView reloadData];}
        else{UIAlertController *m=[UIAlertController alertControllerWithTitle:KT(@"invalid") message:nil preferredStyle:UIAlertControllerStyleAlert];[m addAction:[UIAlertAction actionWithTitle:KT(@"done") style:UIAlertActionStyleCancel handler:nil]];[ws presentViewController:m animated:YES completion:nil];}}]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

// ---- install / lifecycle ----
@interface KBController : NSObject
@end
@implementation KBController
+ (void)attach:(UIResponder *)r{
    if(!KBEligible(r))return; // Disabled content retains settings access; module removal remains signing-only.
    UIView *v=(UIView*)r;
    if(v.inputAccessoryView!=nil && v.inputAccessoryView!=KBShared)return; // custom bars are never overridden
    if(!KBShared)KBShared=[KBBar new];
    KBShared.target=r;KBActiveField=r;
    [KBShared reload];
    CGRect f=KBShared.frame;f.size.width=v.window?v.window.bounds.size.width:UIScreen.mainScreen.bounds.size.width;KBShared.frame=f;
    if(v.inputAccessoryView!=KBShared){
        if([r isKindOfClass:UITextField.class])((UITextField*)r).inputAccessoryView=KBShared;else ((UITextView*)r).inputAccessoryView=KBShared;
        [v reloadInputViews];
    }
    [KBStateTimer invalidate];
    KBStateTimer=[NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(NSTimer *t){(void)t;if(!KBActiveField||!KBActiveField.isFirstResponder){[KBController detach:nil];return;}[KBShared updateStates];}];
}
+ (void)detach:(UIResponder *)r{
    if(r&&r!=KBActiveField)return;
    UIResponder *f=KBActiveField;
    if(f&&KBShared&&((UIView*)f).inputAccessoryView==KBShared){
        if([f isKindOfClass:UITextField.class])((UITextField*)f).inputAccessoryView=nil;else if([f isKindOfClass:UITextView.class])((UITextView*)f).inputAccessoryView=nil;
    }
    [KBShared stopRepeat];
    KBShared.target=nil;KBActiveField=nil;
    [KBStateTimer invalidate];KBStateTimer=nil;
}
+ (void)began:(NSNotification *)n{[self attach:n.object];}
+ (void)ended:(NSNotification *)n{[self detach:n.object];}
+ (void)background:(NSNotification *)n{(void)n;[self detach:nil];}
+ (void)configChanged:(NSNotification *)n{(void)n;[KBShared reload];}
@end

__attribute__((constructor)) static void MirsaKeyboardBarInit(void){
    dispatch_async(dispatch_get_main_queue(),^{
        NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
        [nc addObserver:KBController.class selector:@selector(began:) name:UITextFieldTextDidBeginEditingNotification object:nil];
        [nc addObserver:KBController.class selector:@selector(began:) name:UITextViewTextDidBeginEditingNotification object:nil];
        [nc addObserver:KBController.class selector:@selector(ended:) name:UITextFieldTextDidEndEditingNotification object:nil];
        [nc addObserver:KBController.class selector:@selector(ended:) name:UITextViewTextDidEndEditingNotification object:nil];
        [nc addObserver:KBController.class selector:@selector(background:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:KBController.class selector:@selector(configChanged:) name:MirsaKeyboardBarConfigDidChange object:nil];
        [nc addObserver:KBController.class selector:@selector(configChanged:) name:UIContentSizeCategoryDidChangeNotification object:nil];
        [nc addObserver:KBController.class selector:@selector(configChanged:) name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    });
}
