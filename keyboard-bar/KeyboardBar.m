#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <math.h>

// Mirsa keyboard bar. Original code. Main-thread UIKit only. No network, no selectors from data,
// no automatic pasteboard reads. Paste is the system paste action, run only from a user tap.

NSString * const MirsaKeyboardBarConfigDidChange = @"MirsaKeyboardBarConfigDidChange";
static NSString * const KBDefaultsKey = @"MirsaKeyboardBar.prefs.v1";
static NSString * const KBPlistName = @"MirsaKeyboardBar";
static const NSUInteger KBMaxChosen = 24, KBMaxRecent = 12;
static const CGFloat KBRowHeight = 42;

static UIColor *KBBarColor(void){return [UIColor colorWithRed:0x2A/255.0 green:0x1C/255.0 blue:0x4A/255.0 alpha:1];}
static UIColor *KBAccent(void){return [UIColor colorWithRed:0xB3/255.0 green:0x8C/255.0 blue:0xFF/255.0 alpha:1];}
static UIColor *KBButtonColor(void){return [UIColor colorWithRed:0x3D/255.0 green:0x2B/255.0 blue:0x66/255.0 alpha:1];}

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
    if(![s isKindOfClass:NSString.class] || !s.length || s.length>32)return NO;
    __block NSUInteger n=0;
    [s enumerateSubstringsInRange:NSMakeRange(0,s.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *x,NSRange r,NSRange e,BOOL *stop){(void)x;(void)r;(void)e;if(++n>1)*stop=YES;}];
    if(n!=1)return NO;
    BOOL keycap=[s containsString:@"\u20E3"];
    UTF32Char first=0;
    if(s.length>=2 && CFStringIsSurrogateHighCharacter([s characterAtIndex:0]))first=CFStringGetLongCharacterForSurrogatePair([s characterAtIndex:0],[s characterAtIndex:1]);else first=[s characterAtIndex:0];
    if(keycap)return first=='#'||first=='*'||(first>='0'&&first<='9');
    return first==0xA9||first==0xAE||first==0x203C||first==0x2049||first>=0x2190;
}
static NSArray<NSString*> *KBDefaultEmoji(void){return @[@"😀",@"😂",@"❤️",@"👍",@"🙏",@"😍",@"🔥",@"🎉"];}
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
    return p;
}
static void KBSave(void){
    [NSUserDefaults.standardUserDefaults setObject:[KBPrefs() copy] forKey:KBDefaultsKey];
    [NSNotificationCenter.defaultCenter postNotificationName:MirsaKeyboardBarConfigDidChange object:nil];
}
// Explicit configure interface for the integration owner. Invalid values are ignored.
// Keys: enabled (BOOL), mode (tools|emoji|both), chosen (array of single emoji strings).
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
    KBSave();
}

// ---- text operations ----
static id<UITextInput> KBInput(UIResponder *r){return [r conformsToProtocol:@protocol(UITextInput)]?(id<UITextInput>)r:nil;}
static BOOL KBEligible(UIResponder *r){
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
@interface KBSettings : UITableViewController
@end

static KBBar *KBShared;
static UIResponder *KBActiveField;
static NSTimer *KBStateTimer;
static BOOL KBSwapped; // single-mode temporary swap to the other strip

@implementation KBBar {
    UIStackView *_tools;UIScrollView *_emoji;UIStackView *_emojiStack;
    NSMutableDictionary<NSString*,UIButton*> *_buttons;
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
    [b.widthAnchor constraintGreaterThanOrEqualToConstant:34].active=YES;
    b.pointerInteractionEnabled=YES;
    _buttons[key]=b;
    return b;
}
- (UIView *)capsule{
    UIView *v=[UIView new];v.backgroundColor=KBBarColor();v.layer.cornerRadius=KBRowHeight/2;v.layer.cornerCurve=kCACornerCurveContinuous;
    v.translatesAutoresizingMaskIntoConstraints=NO;return v;
}
- (void)build{
    // Tools strip
    UIView *toolsCap=[self capsule];toolsCap.tag=1;[self addSubview:toolsCap];
    NSArray *spec=@[@[@"selectAll",@"selection.pin.in.out"],@[@"cut",@"scissors"],@[@"copy",@"doc.on.doc"],@[@"paste",@"doc.on.clipboard"],@[@"undo",@"arrow.uturn.backward"],@[@"redo",@"arrow.uturn.forward"]];
    NSMutableArray *views=[NSMutableArray array];
    for(NSArray *s in spec){UIButton *b=[self button:s[0] symbol:s[1]];[b addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];[views addObject:b];}
    for(NSArray *s in @[@[@"left",@"chevron.left"],@[@"right",@"chevron.right"]]){
        UIButton *b=[self button:s[0] symbol:s[1]];
        [b addTarget:self action:@selector(cursorDown:) forControlEvents:UIControlEventTouchDown];
        for(NSNumber *ev in @[@(UIControlEventTouchUpInside),@(UIControlEventTouchUpOutside),@(UIControlEventTouchCancel),@(UIControlEventTouchDragExit)])[b addTarget:self action:@selector(cursorUp:) forControlEvents:(UIControlEvents)ev.unsignedIntegerValue];
        [views addObject:b];
    }
    _tools=[[UIStackView alloc] initWithArrangedSubviews:views];_tools.distribution=UIStackViewDistributionFillEqually;_tools.translatesAutoresizingMaskIntoConstraints=NO;
    UIView *sep=[UIView new];sep.backgroundColor=[KBAccent() colorWithAlphaComponent:.35];sep.translatesAutoresizingMaskIntoConstraints=NO;
    UIButton *hide=[self button:@"dismiss" symbol:@"chevron.down"];hide.backgroundColor=KBButtonColor();hide.layer.cornerRadius=15;hide.tintColor=KBAccent();
    [hide addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *lp=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(openSettings:)];lp.minimumPressDuration=0.7;[hide addGestureRecognizer:lp];
    UIButton *swap=[self button:@"swap" symbol:@"face.smiling"];swap.tintColor=KBAccent();[swap addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    [toolsCap addSubview:_tools];[toolsCap addSubview:sep];[toolsCap addSubview:swap];[toolsCap addSubview:hide];
    [NSLayoutConstraint activateConstraints:@[
        [_tools.leadingAnchor constraintEqualToAnchor:toolsCap.leadingAnchor constant:8],[_tools.topAnchor constraintEqualToAnchor:toolsCap.topAnchor],[_tools.bottomAnchor constraintEqualToAnchor:toolsCap.bottomAnchor],
        [sep.leadingAnchor constraintEqualToAnchor:_tools.trailingAnchor constant:4],[sep.widthAnchor constraintEqualToConstant:1],[sep.heightAnchor constraintEqualToConstant:20],[sep.centerYAnchor constraintEqualToAnchor:toolsCap.centerYAnchor],
        [swap.leadingAnchor constraintEqualToAnchor:sep.trailingAnchor constant:2],[swap.centerYAnchor constraintEqualToAnchor:toolsCap.centerYAnchor],[swap.widthAnchor constraintEqualToConstant:34],
        [hide.leadingAnchor constraintEqualToAnchor:swap.trailingAnchor constant:2],[hide.trailingAnchor constraintEqualToAnchor:toolsCap.trailingAnchor constant:-6],[hide.centerYAnchor constraintEqualToAnchor:toolsCap.centerYAnchor],[hide.widthAnchor constraintEqualToConstant:44],[hide.heightAnchor constraintEqualToConstant:30]]];
    // Emoji strip
    UIView *emojiCap=[self capsule];emojiCap.tag=2;[self addSubview:emojiCap];
    _emoji=[UIScrollView new];_emoji.showsHorizontalScrollIndicator=NO;_emoji.translatesAutoresizingMaskIntoConstraints=NO;_emoji.alwaysBounceHorizontal=YES;
    _emojiStack=[UIStackView new];_emojiStack.axis=UILayoutConstraintAxisHorizontal;_emojiStack.spacing=2;_emojiStack.translatesAutoresizingMaskIntoConstraints=NO;
    [emojiCap addSubview:_emoji];[_emoji addSubview:_emojiStack];
    [NSLayoutConstraint activateConstraints:@[
        [_emoji.leadingAnchor constraintEqualToAnchor:emojiCap.leadingAnchor constant:8],[_emoji.trailingAnchor constraintEqualToAnchor:emojiCap.trailingAnchor constant:-8],[_emoji.topAnchor constraintEqualToAnchor:emojiCap.topAnchor],[_emoji.bottomAnchor constraintEqualToAnchor:emojiCap.bottomAnchor],
        [_emojiStack.leadingAnchor constraintEqualToAnchor:_emoji.contentLayoutGuide.leadingAnchor],[_emojiStack.trailingAnchor constraintEqualToAnchor:_emoji.contentLayoutGuide.trailingAnchor],[_emojiStack.topAnchor constraintEqualToAnchor:_emoji.contentLayoutGuide.topAnchor],[_emojiStack.bottomAnchor constraintEqualToAnchor:_emoji.contentLayoutGuide.bottomAnchor],[_emojiStack.heightAnchor constraintEqualToAnchor:_emoji.frameLayoutGuide.heightAnchor]]];
    [self reload];
}
- (void)reload{
    NSString *mode=KBPrefs()[@"mode"];
    NSArray *chosen=KBPrefs()[@"chosen"],*recent=KBPrefs()[@"recent"];
    BOOL haveEmoji=chosen.count||recent.count;
    BOOL showTools=YES,showEmoji=NO;
    if([mode isEqual:@"both"]){showTools=YES;showEmoji=haveEmoji;}
    else if([mode isEqual:@"emoji"]){showEmoji=haveEmoji;showTools=!haveEmoji;if(KBSwapped&&haveEmoji){showEmoji=NO;showTools=YES;}}
    else{showTools=YES;if(KBSwapped&&haveEmoji){showTools=NO;showEmoji=YES;}}
    BOOL swapAvail=![mode isEqual:@"both"]&&haveEmoji;
    _buttons[@"swap"].hidden=!swapAvail;
    [_buttons[@"swap"].widthAnchor constraintEqualToConstant:34].active=YES;
    for(UIView *v in _emojiStack.arrangedSubviews){[_emojiStack removeArrangedSubview:v];[v removeFromSuperview];}
    NSMutableArray *list=[NSMutableArray array];
    for(NSString *e in recent)[list addObject:e];
    for(NSString *e in chosen)if(![list containsObject:e])[list addObject:e];
    for(NSString *e in list){
        UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];b.titleLabel.font=[UIFont systemFontOfSize:24];[b setTitle:e forState:UIControlStateNormal];
        b.accessibilityLabel=e;b.accessibilityTraits=UIAccessibilityTraitKeyboardKey;
        [b.widthAnchor constraintGreaterThanOrEqualToConstant:40].active=YES;
        [b addTarget:self action:@selector(emojiTap:) forControlEvents:UIControlEventTouchUpInside];[_emojiStack addArrangedSubview:b];
    }
    UIView *tc=[self viewWithTag:1],*ec=[self viewWithTag:2];
    tc.hidden=!showTools;ec.hidden=!showEmoji;
    int rows=(showTools?1:0)+(showEmoji?1:0);if(!rows){tc.hidden=NO;rows=1;}
    CGFloat h=rows*KBRowHeight+(rows+1)*4;
    CGRect f=self.frame;f.size.height=h;self.frame=f;
    [self setNeedsLayout];
    [self.superview setNeedsLayout];
    [self updateStates];
}
- (void)layoutSubviews{
    [super layoutSubviews];
    CGFloat w=self.bounds.size.width-12,y=4;
    for(NSNumber *t in @[@2,@1]){UIView *v=[self viewWithTag:t.integerValue];if(v.hidden)continue;v.translatesAutoresizingMaskIntoConstraints=YES;v.frame=CGRectMake(6,y,w,KBRowHeight);y+=KBRowHeight+4;}
}
- (CGSize)intrinsicContentSize{return CGSizeMake(UIViewNoIntrinsicMetric,self.frame.size.height);}
- (void)updateStates{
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
    else if([k isEqual:@"swap"]){KBSwapped=!KBSwapped;[self reload];}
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
    UIResponder *r=self.target;UIViewController *top=nil;
    for(UIScene *sc in UIApplication.sharedApplication.connectedScenes){if(![sc isKindOfClass:UIWindowScene.class])continue;for(UIWindow *w in ((UIWindowScene*)sc).windows)if(w.isKeyWindow){top=w.rootViewController;break;}if(top)break;}
    while(top.presentedViewController)top=top.presentedViewController;
    if(!top)return;
    [r resignFirstResponder];
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:[[KBSettings alloc] initWithStyle:UITableViewStyleInsetGrouped]];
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
    self.tableView.editing=YES;self.tableView.allowsSelectionDuringEditing=YES;
    self.tableView.backgroundColor=[UIColor colorWithRed:0.09 green:0.06 blue:0.16 alpha:1];
    self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
}
- (void)close{[self dismissViewControllerAnimated:YES completion:nil];}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t{(void)t;return 3;}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s{(void)t;
    if(s==0)return 1;if(s==1)return (NSInteger)[KBPrefs()[@"chosen"] count]+1;return 1;}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s{(void)t;return s==0?KT(@"mode"):s==1?KT(@"chosen"):nil;}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip{
    UITableViewCell *c=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.backgroundColor=KBBarColor();c.textLabel.textColor=UIColor.whiteColor;
    if(ip.section==0){
        UISegmentedControl *sc=[[UISegmentedControl alloc] initWithItems:@[KT(@"tools"),KT(@"emoji"),KT(@"both")]];
        NSUInteger idx=[@[@"tools",@"emoji",@"both"] indexOfObject:KBPrefs()[@"mode"]];sc.selectedSegmentIndex=(NSInteger)(idx==NSNotFound?0:idx);
        sc.selectedSegmentTintColor=KBAccent();[sc setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.blackColor} forState:UIControlStateSelected];
        [sc addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];
        sc.frame=CGRectMake(12,6,c.contentView.bounds.size.width-24,32);sc.autoresizingMask=UIViewAutoresizingFlexibleWidth;[c.contentView addSubview:sc];
        c.accessibilityLabel=KT(@"mode");
    }else if(ip.section==1){
        NSArray *ch=KBPrefs()[@"chosen"];
        if((NSUInteger)ip.row<ch.count){c.textLabel.text=ch[(NSUInteger)ip.row];c.textLabel.font=[UIFont systemFontOfSize:26];}
        else{c.textLabel.text=KT(@"add");c.textLabel.textColor=KBAccent();}
    }else{c.textLabel.text=KT(@"clearRecent");c.textLabel.textColor=KBAccent();}
    return c;
}
- (void)modeChanged:(UISegmentedControl *)sc{KBPrefs()[@"mode"]=@[@"tools",@"emoji",@"both"][(NSUInteger)sc.selectedSegmentIndex];KBSave();}
- (UITableViewCellEditingStyle)tableView:(UITableView *)t editingStyleForRowAtIndexPath:(NSIndexPath *)ip{(void)t;
    if(ip.section==1)return (NSUInteger)ip.row<[KBPrefs()[@"chosen"] count]?UITableViewCellEditingStyleDelete:UITableViewCellEditingStyleInsert;
    return UITableViewCellEditingStyleNone;}
- (BOOL)tableView:(UITableView *)t shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)ip{(void)t;return ip.section==1;}
- (BOOL)tableView:(UITableView *)t canMoveRowAtIndexPath:(NSIndexPath *)ip{(void)t;return ip.section==1&&(NSUInteger)ip.row<[KBPrefs()[@"chosen"] count];}
- (NSIndexPath *)tableView:(UITableView *)t targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from toProposedIndexPath:(NSIndexPath *)to{(void)t;
    if(to.section!=1)return from;NSInteger n=(NSInteger)[KBPrefs()[@"chosen"] count];return to.row>=n?[NSIndexPath indexPathForRow:n-1 inSection:1]:to;}
- (void)tableView:(UITableView *)t moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to{(void)t;
    NSMutableArray *ch=[KBPrefs()[@"chosen"] mutableCopy];NSString *e=ch[(NSUInteger)from.row];[ch removeObjectAtIndex:(NSUInteger)from.row];[ch insertObject:e atIndex:(NSUInteger)to.row];KBPrefs()[@"chosen"]=ch;KBSave();}
- (void)tableView:(UITableView *)t commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip{
    if(style==UITableViewCellEditingStyleDelete){NSMutableArray *ch=[KBPrefs()[@"chosen"] mutableCopy];[ch removeObjectAtIndex:(NSUInteger)ip.row];KBPrefs()[@"chosen"]=ch;KBSave();[t deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic];}
    else if(style==UITableViewCellEditingStyleInsert)[self addEmoji];
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip{
    [t deselectRowAtIndexPath:ip animated:YES];
    if(ip.section==1&&(NSUInteger)ip.row==[KBPrefs()[@"chosen"] count])[self addEmoji];
    if(ip.section==2){KBPrefs()[@"recent"]=[NSMutableArray array];KBSave();}
}
- (void)addEmoji{
    UIAlertController *a=[UIAlertController alertControllerWithTitle:KT(@"add") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f){f.placeholder=KT(@"addHint");}];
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
    if(![KBPrefs()[@"enabled"] boolValue]||!KBEligible(r))return;
    UIView *v=(UIView*)r;
    if(v.inputAccessoryView!=nil && v.inputAccessoryView!=KBShared)return; // custom bars are never overridden
    if(!KBShared)KBShared=[KBBar new];
    KBSwapped=NO;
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
+ (void)configChanged:(NSNotification *)n{(void)n;[KBShared reload];if(![KBPrefs()[@"enabled"] boolValue])[self detach:nil];}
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
    });
}
