#ifndef MIRSA_AD_BLOCK_H
#define MIRSA_AD_BLOCK_H
#ifdef __cplusplus
extern "C" {
#endif
/* Explicit configure interface for the coordinator or a loader.
   json: {"enabled":true|false,"allow":["host.example",...]}  (allow = user exceptions, label boundary match)
   Returns 1 if applied. Disabling takes effect for new requests immediately in-process; the signing UI
   should still describe it as applying from the next launch. NULL or invalid JSON leaves state unchanged. */
int MirsaAdBlockConfigure(const char *json);
/* Number of requests refused since launch. No URLs or identifiers are stored. */
unsigned long MirsaAdBlockBlockedCount(void);
#ifdef __cplusplus
}
#endif
#endif
