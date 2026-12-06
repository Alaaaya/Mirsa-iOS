#import "Probe.h"
__attribute__((constructor)) static void initialize(void) { probe("later-ctor"); }
@interface MirsaFixtureLater : NSObject @end
@implementation MirsaFixtureLater
+ (void)load { probe("later-load"); }
@end
