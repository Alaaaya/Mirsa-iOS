// Approved bounded per-artifact proof. This key is copyable with the IPA, not a device identity.
static NSDictionary *bootstrapConfig;
static SecKeyRef bootstrapKey;
static NSTimeInterval bootstrapNextAttempt;
static NSUInteger bootstrapAttempts;
#if defined(MIRSA_BOOTSTRAP_TESTING)
static NSDictionary *(*bootstrapTestPost)(NSDictionary *);
#endif
static BOOL BootstrapUUID(id v) {
 return [v isKindOfClass:NSString.class] && [v length]==36 && [v isEqual:[v lowercaseString]] && [[NSUUID alloc] initWithUUIDString:v]!=nil;
}
static NSString *BootstrapDataHash(NSData *d) {
 unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(d.bytes,(CC_LONG)d.length,digest);
 NSMutableString *s=[NSMutableString string];for(NSUInteger i=0;i<sizeof(digest);i++)[s appendFormat:@"%02x",digest[i]];return s;
}
static BOOL BootstrapHex(id s,NSUInteger length) {
 if(![s isKindOfClass:NSString.class] || [s length]!=length)return NO;
 return [s rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location==NSNotFound;
}
static NSData *BootstrapSPKI(NSData *pkcs1) {
 // RSA2048, exponent65537 exported by Security. No general ASN.1 parser or crypto implementation.
 if(pkcs1.length!=270)return nil;
 const unsigned char prefix[]={0x30,0x82,0x01,0x22,0x30,0x0d,0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01,0x05,0x00,0x03,0x82,0x01,0x0f,0x00};
 NSMutableData *der=[NSMutableData dataWithBytes:prefix length:sizeof(prefix)];[der appendData:pkcs1];return der;
}
static BOOL BootstrapConfigure(id c) {
 if(![c isKindOfClass:NSDictionary.class] || ![c[@"version"] isEqual:@1] || !BootstrapUUID(c[@"intentId"]) ||
    !BootstrapUUID(c[@"installationId"]) || ![c[@"bundleId"] isEqual:NSBundle.mainBundle.bundleIdentifier] ||
    !BootstrapHex(c[@"revision"],64) || !BootstrapHex(c[@"keyThumbprint"],64))return NO;
 for(NSString *k in @[@"endpoint",@"privateKey",@"publicKey"])if(![c[k] isKindOfClass:NSString.class] || ![c[k] length] || [c[k] length]>4096)return NO;
 NSURL *url=[NSURL URLWithString:c[@"endpoint"]];
 if(![url.scheme isEqual:@"https"] || !url.host.length || url.user || url.password || url.query || url.fragment)return NO;
 NSData *privateData=[[NSData alloc] initWithBase64EncodedString:c[@"privateKey"] options:0];
 NSData *publicData=[[NSData alloc] initWithBase64EncodedString:c[@"publicKey"] options:0];
 if(!privateData || !publicData || privateData.length>2048 || publicData.length>1024 ||
    ![BootstrapDataHash(publicData) isEqual:c[@"keyThumbprint"]])return NO;
 SecKeyRef key=SecKeyCreateWithData((__bridge CFDataRef)privateData,(__bridge CFDictionaryRef)@{
  (__bridge id)kSecAttrKeyType:(__bridge id)kSecAttrKeyTypeRSA,(__bridge id)kSecAttrKeyClass:(__bridge id)kSecAttrKeyClassPrivate,
  (__bridge id)kSecAttrKeySizeInBits:@2048},NULL);
 if(!key)return NO;
 SecKeyRef pub=SecKeyCopyPublicKey(key);
 NSData *raw=pub?CFBridgingRelease(SecKeyCopyExternalRepresentation(pub,NULL)):nil;
 if(pub)CFRelease(pub);
 if(![BootstrapSPKI(raw) isEqual:publicData]){CFRelease(key);return NO;}
 if(bootstrapKey)CFRelease(bootstrapKey);bootstrapKey=key;bootstrapConfig=[c copy];return YES;
}
static NSMutableDictionary *BootstrapRequest(NSString *action) {
 NSMutableDictionary *r=[@{@"version":@1,@"action":action,@"consent":@YES} mutableCopy];
 for(NSString *k in @[@"intentId",@"bundleId",@"revision",@"installationId"])r[k]=bootstrapConfig[k];return r;
}
static NSDictionary *BootstrapPost(NSDictionary *body) {
#if defined(MIRSA_BOOTSTRAP_TESTING)
 if(bootstrapTestPost)return bootstrapTestPost(body);
#endif
 NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:bootstrapConfig[@"endpoint"]]
   cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5];
 request.HTTPMethod=@"POST";[request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
 request.HTTPBody=[NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
 NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
 config.timeoutIntervalForRequest=5;config.timeoutIntervalForResource=5;config.HTTPShouldSetCookies=NO;
 config.HTTPCookieStorage=nil;config.URLCache=nil;config.URLCredentialStorage=nil;
 MirsaNoRedirect *delegate=[MirsaNoRedirect new];delegate.maximumBodyBytes=16384;
 NSOperationQueue *callbacks=[NSOperationQueue new];callbacks.maxConcurrentOperationCount=1;
 NSURLSession *session=[NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:callbacks];
 @try {
  NSURLSessionDataTask *task=[session dataTaskWithRequest:request];[task resume];
  if(dispatch_semaphore_wait(delegate.finished,dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC))!=0){[task cancel];return nil;}
  if(delegate.error || delegate.response.statusCode!=200 || delegate.body.length>16384)return nil;
  id result=[NSJSONSerialization JSONObjectWithData:delegate.body options:0 error:NULL];
  return [result isKindOfClass:NSDictionary.class]?result:nil;
 } @finally {[session invalidateAndCancel];}
}
static NSMutableDictionary *BootstrapCacheQuery(void) {
 return [@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
  (__bridge id)kSecAttrService:@"app.mirsa.translation.bootstrap.v1",
  (__bridge id)kSecAttrAccount:[NSString stringWithFormat:@"%@.%@",bootstrapConfig[@"intentId"],bootstrapConfig[@"keyThumbprint"]]} mutableCopy];
}
static void BootstrapSave(NSDictionary *capability) {
 NSData *data=[NSJSONSerialization dataWithJSONObject:capability options:0 error:NULL];if(!data || data.length>16384)return;
 NSMutableDictionary *q=BootstrapCacheQuery();NSDictionary *attrs=@{(__bridge id)kSecValueData:data};
 OSStatus status=SecItemUpdate((__bridge CFDictionaryRef)q,(__bridge CFDictionaryRef)attrs);
 if(status==errSecItemNotFound){q[(__bridge id)kSecValueData]=data;q[(__bridge id)kSecAttrAccessible]=(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;SecItemAdd((__bridge CFDictionaryRef)q,NULL);}
}
static NSDictionary *BootstrapLoad(void) {
 NSMutableDictionary *q=BootstrapCacheQuery();q[(__bridge id)kSecReturnData]=@YES;
 CFTypeRef value=NULL;if(SecItemCopyMatching((__bridge CFDictionaryRef)q,&value)!=errSecSuccess)return nil;
 NSData *data=CFBridgingRelease(value);if(![data isKindOfClass:NSData.class] || data.length>16384)return nil;
 id cap=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];return [cap isKindOfClass:NSDictionary.class]?cap:nil;
}
static BOOL BootstrapScope(NSDictionary *capability) {
 for(NSString *k in @[@"bundleId",@"revision",@"installationId",@"endpoint"])if(![capability[k] isEqual:bootstrapConfig[k]])return NO;
 return YES;
}
static NSString *BootstrapMessage(NSDictionary *challenge) {
 if(![challenge isKindOfClass:NSDictionary.class] || ![challenge[@"version"] isEqual:@1] ||
    ![challenge[@"intentId"] isEqual:bootstrapConfig[@"intentId"]] || ![challenge[@"keyThumbprint"] isEqual:bootstrapConfig[@"keyThumbprint"]] ||
    !BootstrapHex(challenge[@"nonce"],64) || ![challenge[@"nonceExpiresAt"] isKindOfClass:NSString.class])return nil;
 for(NSString *field in @[@"bundleId",@"revision",@"installationId"])
  if(![challenge[field] isEqual:bootstrapConfig[field]])return nil;
 NSTimeInterval expiry=OnlineExpiry(challenge[@"nonceExpiresAt"]),now=OnlineNow();
 if(expiry<=now || expiry>now+90)return nil;
 // Reconstruct the complete domain-separated message. Never sign arbitrary server bytes.
 NSArray *lines=@[@"mirsa-runtime-bootstrap-v1",@"POST",bootstrapConfig[@"endpoint"],@"bootstrap_redeem",
  bootstrapConfig[@"intentId"],bootstrapConfig[@"bundleId"],bootstrapConfig[@"revision"],bootstrapConfig[@"installationId"],
  bootstrapConfig[@"keyThumbprint"],challenge[@"nonce"],challenge[@"nonceExpiresAt"]];
 NSString *message=[lines componentsJoinedByString:@"\n"];
 return [message isEqual:challenge[@"message"]]?message:nil;
}
static void BootstrapTry(void) {
 if(!bootstrapConfig || !bootstrapKey || OnlineUsable())return;
 NSTimeInterval now=OnlineNow();if(now<bootstrapNextAttempt)return;
 bootstrapAttempts=MIN(bootstrapAttempts+1,(NSUInteger)4);
 bootstrapNextAttempt=now+(bootstrapAttempts==1?60:bootstrapAttempts==2?300:900);
 NSDictionary *cached=BootstrapLoad();
 if(BootstrapScope(cached) && ConfigureOnlineCapability(cached))return;
 NSDictionary *reply=BootstrapPost(BootstrapRequest(@"bootstrap_nonce"));
 NSDictionary *challenge=[reply[@"bootstrap"] isKindOfClass:NSDictionary.class]?reply[@"bootstrap"]:nil;
 NSString *message=BootstrapMessage(challenge);if(!message)return;
 NSData *bytes=[message dataUsingEncoding:NSUTF8StringEncoding];
 NSData *signature=CFBridgingRelease(SecKeyCreateSignature(bootstrapKey,kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,(__bridge CFDataRef)bytes,NULL));
 if(signature.length!=256)return;
 NSMutableDictionary *request=BootstrapRequest(@"bootstrap_redeem");
 request[@"nonce"]=challenge[@"nonce"];request[@"nonceExpiresAt"]=challenge[@"nonceExpiresAt"];request[@"signature"]=[signature base64EncodedStringWithOptions:0];
 NSDictionary *redeemed=BootstrapPost(request);
 NSDictionary *capability=[redeemed[@"online"] isKindOfClass:NSDictionary.class]?redeemed[@"online"]:nil;
 if(BootstrapScope(capability) && ConfigureOnlineCapability(capability)){BootstrapSave(capability);bootstrapAttempts=0;}
}
