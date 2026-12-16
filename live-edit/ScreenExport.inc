// Read-only screen geometry export. Never reads text or accessibility labels.
static id LEXRect(CGRect r) { return @[@(r.origin.x),@(r.origin.y),@(r.size.width),@(r.size.height)]; }
static id LEXColor(UIColor *c, UITraitCollection *traits) {
    if(!c)return NSNull.null;
    c=[c resolvedColorWithTraitCollection:traits];
    CGFloat r=0,g=0,b=0,a=0;
    if(![c getRed:&r green:&g blue:&b alpha:&a])return NSNull.null;
    CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef converted=CGColorCreateCopyByMatchingToColorSpace(space,kCGRenderingIntentDefault,c.CGColor,NULL);
    CGColorSpaceRelease(space);
    if(converted){
        UIColor *srgb=[UIColor colorWithCGColor:converted];
        [srgb getRed:&r green:&g blue:&b alpha:&a];
        CGColorRelease(converted);
    }
    r=isfinite(r)?fmin(1,fmax(0,r)):0;g=isfinite(g)?fmin(1,fmax(0,g)):0;
    b=isfinite(b)?fmin(1,fmax(0,b)):0;a=isfinite(a)?fmin(1,fmax(0,a)):0;
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X",(unsigned)lround(r*255),(unsigned)lround(g*255),(unsigned)lround(b*255),(unsigned)lround(a*255)];
}
static NSArray *LEXChain(id obj) {
    NSMutableArray *a=[NSMutableArray array];
    for(Class c=[obj class];c;c=class_getSuperclass(c))[a addObject:NSStringFromClass(c)];
    return a;
}
static NSArray *LEXTransform(CATransform3D t) {
    return @[@(t.m11),@(t.m12),@(t.m13),@(t.m14),@(t.m21),@(t.m22),@(t.m23),@(t.m24),@(t.m31),@(t.m32),@(t.m33),@(t.m34),@(t.m41),@(t.m42),@(t.m43),@(t.m44)];
}
static NSDictionary *LEXLayer(CALayer *l,CALayer *root,UITraitCollection *traits) {
    NSMutableDictionary *d=[@{@"classChain":LEXChain(l),@"frameRelative":LEXRect(l.frame),@"bounds":LEXRect(l.bounds),@"position":@[@(l.position.x),@(l.position.y)],@"anchorPoint":@[@(l.anchorPoint.x),@(l.anchorPoint.y)],@"alpha":@(l.opacity),@"hidden":@(l.hidden),@"cornerRadius":@(l.cornerRadius),@"masksToBounds":@(l.masksToBounds),@"zPosition":@(l.zPosition),@"transform":LEXTransform(l.transform),@"sublayerTransform":LEXTransform(l.sublayerTransform),@"shadowOpacity":@(l.shadowOpacity),@"shadowRadius":@(l.shadowRadius),@"shadowOffset":@[@(l.shadowOffset.width),@(l.shadowOffset.height)],@"hasShadowPath":@(l.shadowPath!=NULL)} mutableCopy];
    d[@"frameWindow"]=LEXRect([l convertRect:l.bounds toLayer:root]);
    d[@"backgroundColor"]=LEXColor(l.backgroundColor?[UIColor colorWithCGColor:l.backgroundColor]:nil,traits);
    d[@"shadowColor"]=LEXColor(l.shadowColor?[UIColor colorWithCGColor:l.shadowColor]:nil,traits);
    d[@"borderColor"]=LEXColor(l.borderColor?[UIColor colorWithCGColor:l.borderColor]:nil,traits);
    d[@"borderWidth"]=@(l.borderWidth);
    NSMutableArray *children=[NSMutableArray array];
    for(CALayer *child in l.sublayers)if(![child.delegate isKindOfClass:UIView.class])[children addObject:LEXLayer(child,root,traits)];
    if(children.count)d[@"sublayers"]=children;
    if(l.mask)d[@"mask"]=LEXLayer(l.mask,root,traits);
    for(NSString *key in [d.allKeys copy])if(d[key]==NSNull.null)[d removeObjectForKey:key];
    if(l.opacity==1)[d removeObjectForKey:@"alpha"];
    if(!l.hidden)[d removeObjectForKey:@"hidden"];
    if(!l.cornerRadius)[d removeObjectForKey:@"cornerRadius"];
    if(!l.masksToBounds)[d removeObjectForKey:@"masksToBounds"];
    if(!l.zPosition)[d removeObjectForKey:@"zPosition"];
    if(!l.borderWidth){[d removeObjectForKey:@"borderWidth"];[d removeObjectForKey:@"borderColor"];}
    if(CATransform3DIsIdentity(l.transform))[d removeObjectForKey:@"transform"];
    if(CATransform3DIsIdentity(l.sublayerTransform))[d removeObjectForKey:@"sublayerTransform"];
    if(!l.shadowPath)[d removeObjectForKey:@"hasShadowPath"];
    if(!l.shadowOpacity)for(NSString *key in @[@"shadowOpacity",@"shadowRadius",@"shadowOffset",@"shadowColor"])[d removeObjectForKey:key];
    return d;
}
static NSDictionary *LEXView(UIView *v,UIWindow *w) {
    NSMutableDictionary *d=[@{@"classChain":LEXChain(v),@"frameRelative":LEXRect(v.frame),@"frameWindow":LEXRect([v convertRect:v.bounds toView:w]),@"bounds":LEXRect(v.bounds),@"alpha":@(v.alpha),@"hidden":@(v.hidden),@"accessibilityIdentifier":v.accessibilityIdentifier?:@"",@"clipsToBounds":@(v.clipsToBounds),@"transform":@[@(v.transform.a),@(v.transform.b),@(v.transform.c),@(v.transform.d),@(v.transform.tx),@(v.transform.ty)]} mutableCopy];
    d[@"backgroundColor"]=LEXColor(v.backgroundColor,v.traitCollection);
    d[@"tintColor"]=LEXColor(v.tintColor,v.traitCollection);
    UIFont *font=nil;UIColor *textColor=nil;
    if([v isKindOfClass:UILabel.class]){font=((UILabel *)v).font;textColor=((UILabel *)v).textColor;}
    else if([v isKindOfClass:UITextField.class]){font=((UITextField *)v).font;textColor=((UITextField *)v).textColor;}
    else if([v isKindOfClass:UITextView.class]){font=((UITextView *)v).font;textColor=((UITextView *)v).textColor;}
    if(font)d[@"font"]=@{@"name":font.fontName,@"pointSize":@(font.pointSize),@"traits":@(font.fontDescriptor.symbolicTraits)};
    if(textColor)d[@"textColor"]=LEXColor(textColor,v.traitCollection);
    if([v isKindOfClass:UIImageView.class]){UIImage *i=((UIImageView *)v).image;if(i)d[@"image"]=@{@"size":@[@(i.size.width),@(i.size.height)],@"scale":@(i.scale),@"orientation":@(i.imageOrientation)};}
    if([v isKindOfClass:UIVisualEffectView.class]){UIVisualEffect *e=((UIVisualEffectView *)v).effect;d[@"effectClass"]=e?NSStringFromClass(e.class):@"";}
    d[@"layer"]=LEXLayer(v.layer,w.layer,v.traitCollection);
    NSMutableArray *children=[NSMutableArray array];
    for(UIView *child in v.subviews)[children addObject:LEXView(child,w)];
    if(children.count)d[@"subviews"]=children;
    for(NSString *key in [d.allKeys copy])if(d[key]==NSNull.null)[d removeObjectForKey:key];
    if(v.alpha==1)[d removeObjectForKey:@"alpha"];
    if(!v.hidden)[d removeObjectForKey:@"hidden"];
    if(!v.clipsToBounds)[d removeObjectForKey:@"clipsToBounds"];
    if(!v.accessibilityIdentifier.length)[d removeObjectForKey:@"accessibilityIdentifier"];
    if(CGAffineTransformIsIdentity(v.transform))[d removeObjectForKey:@"transform"];
    return d;
}
static NSDictionary *LEXScreen(void) {
    NSOrderedSet *windows;
    NSMutableOrderedSet *all=[NSMutableOrderedSet orderedSetWithArray:UIApplication.sharedApplication.windows];
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if([scene isKindOfClass:UIWindowScene.class])[all addObjectsFromArray:((UIWindowScene *)scene).windows];
    windows=[all copy];
    NSMutableArray *result=[NSMutableArray array];
    for(UIWindow *w in windows){
        @try{[result addObject:@{@"windowLevel":@(w.windowLevel),@"isKeyWindow":@(w.isKeyWindow),@"sceneIdentifier":w.windowScene.session.persistentIdentifier?:@"",@"tree":LEXView(w,w)}];}
        @catch(NSException *e){[result addObject:@{@"error":@"Window traversal failed",@"exceptionClass":NSStringFromClass(e.class)}];}
    }
    return @{@"schema":@"mirsa.screen.v2",@"windows":result,@"omittedDefaults":@"Missing properties use UIKit/CALayer defaults. Shadow details omitted when shadowOpacity is zero.",@"ordering":@"Window enumeration order; subviews and sublayers are back-to-front sibling order, combined with layer zPosition.",@"privacy":@"Text contents, accessibility labels, image pixels and network data are not collected."};
}
