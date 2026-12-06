#ifndef MIRSA_CONTAINER_POLICY_H
#define MIRSA_CONTAINER_POLICY_H
#include <stddef.h>
/* Pure policy, not a filesystem sandbox. No IO, hooks, allocation or globals. */
typedef enum {
    MC_INVALID = -1, MC_UNCHANGED = 0, MC_REDIRECT = 1,
    MC_DENY = 2
} MCDecision;
typedef struct {
    char home[1024];
    char identifier[37];
    int ready;
} MCContext;
/* Canonical lowercase UUID only. Labels must never enter paths or key names. */
int mc_identifier_valid(const char *identifier);
/* Home must already be a trusted, symlink-resolved absolute sandbox root. */
int mc_context_init(MCContext *context, const char *home, const char *identifier);
/* Lexical plan only. The caller MUST enforce openat/O_NOFOLLOW for every
 * directory component and forbid app groups and external container APIs.
 * Absolute Documents, Library and tmp are redirected. Other home paths deny.
 * Relative paths deny until an fd-aware runtime can resolve the working dir.
 * Access to policy metadata and sibling namespaces always denies. */
MCDecision mc_path(const MCContext *context, const char *path,
                   char *output, size_t capacity);
/* Distinct strings never collide, including embedded separators. Caller
 * supplies exact UTF-8 byte length; embedded NUL is rejected. Output is hex. */
int mc_key(const MCContext *context, const unsigned char *value, size_t length,
           char *output, size_t capacity);
#endif
