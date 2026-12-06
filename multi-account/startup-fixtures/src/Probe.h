#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <sqlite3.h>
#include <stdlib.h>
#include <dlfcn.h>
/* Symbols resolved from trusted bootstrap, not linked guest dependencies. */
static int MirsaFixtureAuthorized(void) {
 int (*authorized)(void)=(int (*)(void))dlsym(RTLD_DEFAULT,"MirsaFixtureAuthorized");
 if(!authorized) abort();
 return authorized();
}
static void MirsaFixtureRecord(const char *phase,int valid) {
 void (*record)(const char *,int)=(void (*)(const char *,int))dlsym(RTLD_DEFAULT,"MirsaFixtureRecord");
 if(!record) abort();
 record(phase,valid);
}
static void probe(const char *phase) {
 @autoreleasepool {
    NSString *root = @(getenv("MIRSA_FIXTURE_ROOT") ?: "");
    NSData *data = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"sentinel"]];
    sqlite3 *db = NULL;
    int sql = sqlite3_open_v2([[root stringByAppendingPathComponent:@"fixture.sqlite"] fileSystemRepresentation],
                            &db, SQLITE_OPEN_READONLY, NULL);
    sqlite3_stmt *stmt = NULL;
    BOOL row = sql == SQLITE_OK && sqlite3_prepare_v2(db,"SELECT value FROM proof",-1,&stmt,NULL)==SQLITE_OK
      && sqlite3_step(stmt)==SQLITE_ROW && strcmp((const char *)sqlite3_column_text(stmt,0),"fixture-only")==0;
    sqlite3_finalize(stmt); if(db) sqlite3_close(db);
    NSDictionary *query = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
       (__bridge id)kSecAttrService:@"com.mirsa.startupproof.fixture",
       (__bridge id)kSecAttrAccount:@"fixture-only",
       (__bridge id)kSecReturnData:@YES};
    CFTypeRef result=NULL;
    OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)query,&result);
    BOOL key = status==errSecSuccess && [(__bridge NSData *)result isEqualToData:[@"fixture-only" dataUsingEncoding:NSUTF8StringEncoding]];
    if(result) CFRelease(result);
    BOOL valid = MirsaFixtureAuthorized() && [data isEqualToData:[@"fixture-only" dataUsingEncoding:NSUTF8StringEncoding]] && row && key;
    MirsaFixtureRecord(phase,valid);
 }
}
