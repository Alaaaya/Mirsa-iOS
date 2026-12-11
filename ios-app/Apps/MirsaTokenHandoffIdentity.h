#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// Runtime entitlement query only. No embedded profile/plist fallback or attestation claim.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable MirsaTokenHandoffRuntimeEntitlements(void);
NS_ASSUME_NONNULL_END
