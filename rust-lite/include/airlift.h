#ifndef MIRSA_SETUP_LITE_H
#define MIRSA_SETUP_LITE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef void (*ALLogCallback)(void *, const char *);
typedef void (*ALPairReadyCb)(void *, const char *, uint16_t, const char *const *, const char *const *, size_t);
typedef void (*ALPairPinCb)(const char *, void *);
typedef struct { char *error; char *device_name; char *device_model; char *device_udid; char *pairing_file_path; char *host_alt_irk_hex; } ALPairResult;
typedef struct { void *ctx; char *(*get)(void *,const char *); void (*set)(void *,const char *,const char *); } ALKeyValueStore;
typedef char *(*ALPromptCb)(void *,const char *);
typedef void (*ALProgressCb)(void *,double,const char *);
/* Store get and prompt return malloc-owned strings. Store set is read back.
   All blocking operations must run off the main thread. Free outputs below.
   Session JSON contains credentials and must only be kept in Keychain. */
int32_t al_sl_set_storage(ALKeyValueStore);
int32_t al_sl_login(const char *,const char *,const char *,ALPromptCb,void *,char **,char **);
int32_t al_sl_restore_session(const char *,ALPromptCb,void *,char **,char **);
int32_t al_sl_is_logged_in(void);
void al_sl_logout(void);
int32_t al_sl_install(const char *,const char *,const char *,ALProgressCb,ALLogCallback,void *,char **,char **);
int32_t al_pairing_run_host(const char *,uint16_t,const char *,const char *,const char *,const char *,ALPairReadyCb,ALPairPinCb,void *,ALPairResult *);
void al_pairing_result_free(ALPairResult *);
void al_string_free(char *);
int32_t al_set_target_hosts(const char *const *,size_t);
void al_clear_target_hosts(void);
#ifdef __cplusplus
}
#endif
#endif
