#ifndef MIRSA_AD_MATCH_H
#define MIRSA_AD_MATCH_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Normalizes host (lowercase, strips brackets, port, trailing dots). Returns length or 0 if unusable/IP literal. */
size_t MirsaAdNormalizeHost(const char *host, char *out, size_t cap);
/* Replaces the active list from newline separated text ("=" prefix = exact). Returns entry count. */
size_t MirsaAdLoadList(const char *text);
/* 1 if host is exactly an entry or a subdomain of one (label boundary). Never matches IPs, empty, or substrings. */
int MirsaAdHostBlocked(const char *host);
#ifdef __cplusplus
}
#endif
#endif
