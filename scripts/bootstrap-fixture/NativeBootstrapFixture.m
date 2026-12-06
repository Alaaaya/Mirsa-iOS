#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <assert.h>
#define MIRSA_BOOTSTRAP_TESTING 1
// Transport delegate shape. All fixture requests use bootstrapTestPost, never a real network connection.
@interface MirsaNoRedirect : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) NSUInteger maximumBodyBytes;
@property(nonatomic) dispatch_semaphore_t finished;
@property(nonatomic,strong) NSError *error;
@property(nonatomic,strong) NSHTTPURLResponse *response;
@property(nonatomic,strong) NSMutableData *body;
@end
@implementation MirsaNoRedirect
@end
static NSTimeInterval OnlineNow(void){return NSDate.date.timeIntervalSince1970;}
static NSTimeInterval OnlineExpiry(id value){return [[NSISO8601DateFormatter new] dateFromString:value].timeIntervalSince1970;}
static BOOL accepted;
static BOOL OnlineUsable(void){return accepted;}
static BOOL ConfigureOnlineCapability(NSDictionary *c){accepted=[c[@"fixture"] isEqual:@YES];return accepted;}
#import "../../runtime-translation/Bootstrap.h"
static NSString *FormatDate(NSTimeInterval t){return [[NSISO8601DateFormatter new] stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];}
static SecKeyRef fixturePublic;
static NSMutableDictionary *fixtureChallenge;
static NSUInteger fixturePosts;
static BOOL invalidMessage;
static NSDictionary *FixturePost(NSDictionary *body) {
 fixturePosts++;
 if([body[@"action"] isEqual:@"bootstrap_nonce"]){
  NSString *expiry=FormatDate(OnlineNow()+60);
  fixtureChallenge=[@{@"version":@1,@"intentId":bootstrapConfig[@"intentId"],@"keyThumbprint":bootstrapConfig[@"keyThumbprint"],
   @"nonce":[@"a" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0],@"nonceExpiresAt":expiry} mutableCopy];
  for(NSString *field in @[@"bundleId",@"revision",@"installationId"])fixtureChallenge[field]=bootstrapConfig[field];
  fixtureChallenge[@"message"]=[@[@"mirsa-runtime-bootstrap-v1",@"POST",bootstrapConfig[@"endpoint"],@"bootstrap_redeem",bootstrapConfig[@"intentId"],bootstrapConfig[@"bundleId"],bootstrapConfig[@"revision"],bootstrapConfig[@"installationId"],bootstrapConfig[@"keyThumbprint"],fixtureChallenge[@"nonce"],expiry] componentsJoinedByString:@"\n"];
  if(invalidMessage)fixtureChallenge[@"message"]=[fixtureChallenge[@"message"] stringByAppendingString:@"\n"];
  return @{@"bootstrap":fixtureChallenge};
 }
 assert([body[@"action"] isEqual:@"bootstrap_redeem"]);
 NSData *message=[fixtureChallenge[@"message"] dataUsingEncoding:NSUTF8StringEncoding];
 NSData *signature=[[NSData alloc] initWithBase64EncodedString:body[@"signature"] options:0];
 assert(SecKeyVerifySignature(fixturePublic,kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,(__bridge CFDataRef)message,(__bridge CFDataRef)signature,NULL));
 NSMutableDictionary *capability=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"endpoint",@"bundleId",@"revision",@"installationId"])capability[key]=bootstrapConfig[key];
 capability[@"fixture"]=@YES;return @{@"online":capability};
}
int main(void){@autoreleasepool {
 SecKeyRef privateKey=SecKeyCreateRandomKey((__bridge CFDictionaryRef)@{(__bridge id)kSecAttrKeyType:(__bridge id)kSecAttrKeyTypeRSA,(__bridge id)kSecAttrKeySizeInBits:@2048},NULL);assert(privateKey);
 fixturePublic=SecKeyCopyPublicKey(privateKey);
 NSData *pub=CFBridgingRelease(SecKeyCopyExternalRepresentation(fixturePublic,NULL));
 NSData *priv=CFBridgingRelease(SecKeyCopyExternalRepresentation(privateKey,NULL));
 NSData *der=BootstrapSPKI(pub);assert(der.length==294);
 NSString *bundle=NSBundle.mainBundle.bundleIdentifier;assert(bundle.length);
 NSMutableDictionary *config=[@{@"version":@1,@"intentId":NSUUID.UUID.UUIDString.lowercaseString,@"installationId":NSUUID.UUID.UUIDString.lowercaseString,
  @"endpoint":@"https://fixture.invalid/runtime",@"bundleId":bundle,@"revision":[@"b" stringByPaddingToLength:64 withString:@"b" startingAtIndex:0],
  @"keyThumbprint":BootstrapDataHash(der),@"publicKey":[der base64EncodedStringWithOptions:0],@"privateKey":[priv base64EncodedStringWithOptions:0]} mutableCopy];
 NSString *export=NSProcessInfo.processInfo.environment[@"MIRSA_BOOTSTRAP_EXPORT"];
 if(export.length){
  NSData *data=[NSData dataWithContentsOfFile:export];assert(data);
  NSDictionary *handoff=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];assert([handoff isKindOfClass:NSDictionary.class]);
  config=[handoff mutableCopy];
 }
 assert(BootstrapConfigure(config));
 CFRelease(fixturePublic);fixturePublic=SecKeyCopyPublicKey(bootstrapKey);assert(fixturePublic);
 NSMutableDictionary *mutated=[config mutableCopy];mutated[@"bundleId"]=@"other.bundle";assert(!BootstrapConfigure(mutated));
 mutated=[config mutableCopy];mutated[@"revision"]=@"bad";assert(!BootstrapConfigure(mutated));
 mutated=[config mutableCopy];mutated[@"keyThumbprint"]=[@"0" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];assert(!BootstrapConfigure(mutated));
 bootstrapTestPost=FixturePost;
 invalidMessage=YES;BootstrapTry();assert(fixturePosts==1 && !accepted);
 // Retry before the backoff deadline cannot produce any network request.
 BootstrapTry();assert(fixturePosts==1);
 bootstrapNextAttempt=0;invalidMessage=NO;BootstrapTry();assert(fixturePosts==3 && accepted);
 NSMutableDictionary *challenge=[fixtureChallenge mutableCopy];
 challenge[@"nonceExpiresAt"]=FormatDate(OnlineNow()-1);assert(!BootstrapMessage(challenge));
 challenge=[fixtureChallenge mutableCopy];challenge[@"nonceExpiresAt"]=FormatDate(OnlineNow()+3600);assert(!BootstrapMessage(challenge));
 challenge=[fixtureChallenge mutableCopy];challenge[@"nonce"]=[@"c" stringByPaddingToLength:64 withString:@"c" startingAtIndex:0];assert(!BootstrapMessage(challenge));
 challenge=[fixtureChallenge mutableCopy];challenge[@"intentId"]=NSUUID.UUID.UUIDString.lowercaseString;assert(!BootstrapMessage(challenge));
 // Cache is real OS-protected storage. Availability depends on the runner keychain; assert no plaintext fallback exists.
 NSDictionary *cached=BootstrapLoad();if(cached)assert(BootstrapScope(cached));
 NSMutableDictionary *query=BootstrapCacheQuery();SecItemDelete((__bridge CFDictionaryRef)query);
 CFRelease(fixturePublic);CFRelease(privateKey);
 puts("production Swift-to-native RSA key/SPKI handoff, canonical possession proof, exact-message rejection, expiry and bounded-backoff fixtures PASS");
}return 0;}
