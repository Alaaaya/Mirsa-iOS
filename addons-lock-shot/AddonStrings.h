// Five-language strings shared by the add-on modules: en, ar, de, ckb (Sorani), kmr (Kurmanji).
#import <Foundation/Foundation.h>
static inline NSInteger MirsaAddonLangIndex(NSString *forced) {
    NSString *l = forced.length ? forced : (NSLocale.preferredLanguages.firstObject ?: @"en");
    l = l.lowercaseString;
    if ([l hasPrefix:@"ar"]) return 1;
    if ([l hasPrefix:@"de"]) return 2;
    if ([l hasPrefix:@"ckb"]) return 3;
    if ([l hasPrefix:@"ku-arab"] || [l hasPrefix:@"ku_arab"]) return 3;
    if ([l hasPrefix:@"kmr"] || [l hasPrefix:@"ku"]) return 4;
    return 0;
}
