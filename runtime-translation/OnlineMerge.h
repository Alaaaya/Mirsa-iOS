#import <Foundation/Foundation.h>
#include <math.h>
#import <os/lock.h>
// Requires onlinePositive, onlineMeta, onlineUncovered, onlineLock declared before inclusion.
// Monotonic merge, atomic under the lock. Reviewed text (Kat or Muse) is never replaced by
// Gemini, regardless of arrival order (cached, in-flight, late). Gemini only wins with a
// strictly newer version. The server returns Muse corrections with provenance 'muse';
// they are reviewed text and must win over Gemini the same way Kat's do.
// Caller holds onlineLock.
static BOOL MergeOnlineLocked(NSString *source,NSString *value,NSInteger version,NSString *prov) {
 NSDictionary *old=onlineMeta[source];
 BOOL newReviewed=[prov isEqual:@"kat"] || [prov isEqual:@"muse"];
 if(old){
  BOOL oldReviewed=[old[@"p"] isEqual:@"kat"] || [old[@"p"] isEqual:@"muse"];NSInteger ov=[old[@"v"] integerValue];
  if(oldReviewed && !newReviewed)return NO;
  if(oldReviewed==newReviewed && version<=ov)return NO;
  if(oldReviewed && newReviewed && version<=ov)return NO;
 }
 // No entry-count cap: the dictionary arrives in pages and merges in full
 // (a 50k-entry dictionary is 50k merged entries). The only bounds are the
 // 8MiB per-page transport cap and the cache storage cap.
 onlinePositive[source]=value;onlineMeta[source]=@{@"v":@(version),@"p":prov?:@"gemini"};
 [onlineUncovered removeObject:source];return YES;
}
static BOOL ProvenanceValid(id p){return [p isEqual:@"kat"] || [p isEqual:@"muse"] || [p isEqual:@"gemini"];}
static BOOL VersionValid(id v){return [v isKindOfClass:NSNumber.class] && [v doubleValue]>=0 && [v doubleValue]<=9007199254740991.0 && floor([v doubleValue])==[v doubleValue];}
