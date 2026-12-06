#import "Probe.h"
__attribute__((constructor)) static void initialize(void) { probe("dependency-ctor"); }
@interface MirsaFixtureDependency : NSObject @end
@implementation MirsaFixtureDependency
+ (void)load { probe("dependency-load"); }
@end
void MirsaFixtureDependencyAnchor(void) {}
