// UIKit fixture. Compile/link with the iOS SDK; execute only in an iOS test host.
#import "LongShot.m"
#include <assert.h>

@interface LSThrowingScroll : UIScrollView
@property(nonatomic) BOOL throwOnRestore;
@end
@implementation LSThrowingScroll
- (void)setContentOffset:(CGPoint)p animated:(BOOL)animated {
    if (self.throwOnRestore) @throw [NSException exceptionWithName:@"TestRestore" reason:nil userInfo:nil];
    [super setContentOffset:p animated:animated];
}
@end

static void testFinish(BOOL throwOnRestore, BOOL throwInObserver, NSString *reason) {
    LSThrowingScroll *sv = [LSThrowingScroll new];
    sv.userInteractionEnabled = NO;
    sv.throwOnRestore = throwOnRestore;
    MirsaLSSession *s = [MirsaLSSession new];
    s.sv = sv; s.originalInteraction = YES; s.originalOffset = CGPointZero;
    s.q = dispatch_queue_create("mirsa.longshot.cleanup-test", DISPATCH_QUEUE_SERIAL);
    s.hud = [UIWindow new];
    s.gen = ++gGeneration; gSession = s; gBusy = YES;
    __block NSUInteger ends = 0;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:MirsaAddonsLongCaptureDidEndNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        ends++;
        assert(s.ended && sv.userInteractionEnabled && !s.hud);
        assert(!gSession && s.gen != gGeneration);
        if (throwOnRestore) assert([n.userInfo[@"result"] isEqual:@"failed"]);
        // Reentrant and stale completion paths cannot send a second DidEnd.
        LSFinish(s, @"stopped");
        if (throwInObserver) @throw [NSException exceptionWithName:@"TestObserver" reason:nil userInfo:nil];
    }];
    LSFinish(s, reason);
    LSFinish(s, @"stopped");
    assert(ends == 1 && s.ended && !gSession);
    if (reason || throwOnRestore || throwInObserver) assert(!gBusy);
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    dispatch_sync(s.q, ^{});
}
int main(void) {
    @autoreleasepool {
        testFinish(NO, NO, @"stopped");
        testFinish(NO, NO, @"failed");
        testFinish(NO, NO, nil);
        testFinish(YES, NO, nil);
        testFinish(NO, YES, nil);
        testFinish(YES, YES, @"stopped");
    }
    return 0;
}
