/* Disconnected Security.framework adapter. Not in any build phase or runtime.
 * No SecItemUpdate. No globals containing credentials. Explicit access group
 * must be supplied from verified installed entitlements, never request input.
 * Apple SDK compile/link is a remaining gate, not claimed by Linux cargo tests. */
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "item_key.h"
#define LIMIT 262144
static CFStringRef string(const char *s) {
    if (!s || strlen(s)>256) return NULL;
    return CFStringCreateWithCString(NULL,s,kCFStringEncodingASCII);
}
static CFMutableDictionaryRef query(const char *group,const char *name) {
    CFStringRef g=string(group), n=name?string(name):NULL;
    if (!g || (name&&!n)) {if(g)CFRelease(g);if(n)CFRelease(n);return NULL;}
    CFMutableDictionaryRef q=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    if(q){
        CFDictionarySetValue(q,kSecClass,kSecClassGenericPassword);
        CFDictionarySetValue(q,kSecAttrService,CFSTR("MirsaNativeRefresh.retained.v1.disconnected"));
        CFDictionarySetValue(q,kSecAttrAccessGroup,g);
        CFDictionarySetValue(q,kSecAttrSynchronizable,kCFBooleanFalse);
        CFDictionarySetValue(q,kSecUseDataProtectionKeychain,kCFBooleanTrue);
        CFDictionarySetValue(q,kSecUseAuthenticationUI,kSecUseAuthenticationUIFail);
        if(n)CFDictionarySetValue(q,kSecAttrAccount,n);
    }
    CFRelease(g);if(n)CFRelease(n);return q;
}
int32_t mirsa_retained_add(const char *group,const char *key,const uint8_t *bytes,size_t size){
    if(!mirsa_retained_item_key_valid(key)||!bytes||size>LIMIT)return errSecParam;
    CFMutableDictionaryRef q=query(group,key);if(!q)return errSecParam;
    CFDataRef data=CFDataCreate(NULL,bytes,(CFIndex)size);
    if(!data){CFRelease(q);return errSecAllocate;}
    CFDictionarySetValue(q,kSecAttrAccessible,kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly);
    CFDictionarySetValue(q,kSecValueData,data);
    OSStatus status=SecItemAdd(q,NULL);CFRelease(data);CFRelease(q);return status;
}
int32_t mirsa_retained_read(const char *group,const char *key,uint8_t **out,size_t *size){
    if(!out||!size)return errSecParam;*out=NULL;*size=0;
    if(!mirsa_retained_item_key_valid(key))return errSecParam;
    CFMutableDictionaryRef q=query(group,key);if(!q)return errSecParam;
    CFDictionarySetValue(q,kSecReturnData,kCFBooleanTrue);
    CFDictionarySetValue(q,kSecReturnAttributes,kCFBooleanTrue);
    CFDictionarySetValue(q,kSecMatchLimit,kSecMatchLimitOne);
    CFTypeRef result=NULL;OSStatus status=SecItemCopyMatching(q,&result);CFRelease(q);
    if(status!=errSecSuccess){if(result)CFRelease(result);return status;}
    if(!result||CFGetTypeID(result)!=CFDictionaryGetTypeID()){if(result)CFRelease(result);return errSecDecode;}
    CFDictionaryRef d=(CFDictionaryRef)result;
    CFTypeRef accessible=CFDictionaryGetValue(d,kSecAttrAccessible);
    CFTypeRef sync=CFDictionaryGetValue(d,kSecAttrSynchronizable);
    CFTypeRef data=CFDictionaryGetValue(d,kSecValueData);
    if(!accessible||!CFEqual(accessible,kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
       || !sync || !CFEqual(sync,kCFBooleanFalse) || !data || CFGetTypeID(data)!=CFDataGetTypeID()
       || CFDataGetLength(data)>LIMIT){CFRelease(result);return errSecDecode;}
    *size=(size_t)CFDataGetLength(data);*out=malloc(*size?*size:1);
    if(!*out){CFRelease(result);return errSecAllocate;}
    if(*size)memcpy(*out,CFDataGetBytePtr(data),*size);
    CFRelease(result);return errSecSuccess;
}
int32_t mirsa_retained_delete(const char *group,const char *key){
    if(!mirsa_retained_item_key_valid(key))return errSecParam;
    CFMutableDictionaryRef q=query(group,key);if(!q)return errSecParam;
    OSStatus status=SecItemDelete(q);CFRelease(q);return status;
}
/* Canonical accounts separated by NUL. Caller strictly validates key grammar.
 * Enumeration obtains attributes only, never all credential bytes. */
int32_t mirsa_retained_keys(const char *group,uint8_t **out,size_t *size){
    if(!out||!size)return errSecParam;*out=NULL;*size=0;
    CFMutableDictionaryRef q=query(group,NULL);if(!q)return errSecParam;
    CFDictionarySetValue(q,kSecReturnAttributes,kCFBooleanTrue);
    CFDictionarySetValue(q,kSecMatchLimit,kSecMatchLimitAll);
    CFTypeRef result=NULL;OSStatus status=SecItemCopyMatching(q,&result);CFRelease(q);
    if(status==errSecItemNotFound)return errSecSuccess;
    if(status!=errSecSuccess){if(result)CFRelease(result);return status;}
    if(!result||CFGetTypeID(result)!=CFArrayGetTypeID()){if(result)CFRelease(result);return errSecDecode;}
    CFIndex count=CFArrayGetCount(result);
    if(count>4096){CFRelease(result);return errSecDecode;}
    uint8_t *buf=malloc(LIMIT);if(!buf){CFRelease(result);return errSecAllocate;}
    size_t used=0;
    for(CFIndex i=0;i<count;i++){
        CFTypeRef item=CFArrayGetValueAtIndex(result,i);
        if(!item||CFGetTypeID(item)!=CFDictionaryGetTypeID()){status=errSecDecode;break;}
        CFTypeRef name=CFDictionaryGetValue(item,kSecAttrAccount);
        char s[128];
        if(!name||CFGetTypeID(name)!=CFStringGetTypeID()||!CFStringGetCString(name,s,sizeof(s),kCFStringEncodingASCII)
           || used+strlen(s)+1>LIMIT){status=errSecDecode;break;}
        size_t n=strlen(s)+1;memcpy(buf+used,s,n);used+=n;
    }
    CFRelease(result);
    if(status!=errSecSuccess){free(buf);return status;}
    *out=buf;*size=used;return errSecSuccess;
}
void mirsa_retained_free(uint8_t *bytes,size_t size){
    if(bytes){volatile uint8_t *p=bytes;while(size--)*p++=0;free(bytes);}
}
