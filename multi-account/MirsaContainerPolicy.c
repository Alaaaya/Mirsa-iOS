#include "MirsaContainerPolicy.h"
#include <string.h>
#include <stdint.h>

int mc_identifier_valid(const char *s) {
    if (!s || strlen(s) != 36) return 0;
    for (size_t i = 0; i < 36; ++i) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (s[i] != '-') return 0;
        } else if (!((s[i] >= '0' && s[i] <= '9') ||
                     (s[i] >= 'a' && s[i] <= 'f'))) return 0;
    }
    return 1;
}
/* Reject noncanonical spelling instead of normalizing to an unexpected path.
 * This accepts UTF-8 opaque filename bytes, but never control characters. */
static int clean(const char *s) {
    if (!s || s[0] != '/' || !s[1]) return 0;
    const char *segment = s + 1;
    for (const char *p = segment;; ++p) {
        unsigned char c = (unsigned char)*p;
        if (c && (c < 32 || c == 127 || c == '\\')) return 0;
        if (!c || c == '/') {
            size_t n = (size_t)(p - segment);
            if (!n || (n == 1 && segment[0] == '.') ||
                (n == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
            if (!c) return 1;
            segment = p + 1;
        }
    }
}
int mc_context_init(MCContext *c, const char *home, const char *id) {
    if (!c) return 0;
    memset(c, 0, sizeof(*c));
    if (!clean(home) || strlen(home) >= sizeof(c->home) ||
        !mc_identifier_valid(id)) return 0;
    memcpy(c->home, home, strlen(home) + 1);
    memcpy(c->identifier, id, sizeof(c->identifier));
    c->ready = 1;
    return 1;
}
static int prefix(const char *s, const char *base) {
    size_t n = strlen(base);
    return strncmp(s, base, n) == 0 && (s[n] == 0 || s[n] == '/');
}
MCDecision mc_path(const MCContext *c, const char *path, char *out, size_t cap) {
    if (out && cap) out[0] = 0;
    if (!c || !c->ready || !out || !cap || !clean(path)) return MC_INVALID;
    /* /private/var and /var aliases need a trusted runtime canonicalizer.
     * Never mistake an unrecognized external path for safe app storage. */
    if (!prefix(path, c->home)) return MC_DENY;
    const char *tail = path + strlen(c->home);
    if (*tail != '/') return MC_DENY;
    ++tail;
    if (!(prefix(tail, "Documents") || prefix(tail, "Library") ||
          prefix(tail, "tmp"))) return MC_DENY;
    const char middle[] = "/.mirsa-containers/";
    size_t a = strlen(c->home), b = sizeof(middle) - 1;
    size_t d = strlen(c->identifier), e = strlen(tail);
    if (a + b + d + 1 + e + 1 > cap) return MC_INVALID;
    memcpy(out, c->home, a);
    memcpy(out + a, middle, b);
    memcpy(out + a + b, c->identifier, d);
    out[a + b + d] = '/';
    memcpy(out + a + b + d + 1, tail, e + 1);
    return MC_REDIRECT;
}
int mc_key(const MCContext *c, const unsigned char *value, size_t n,
           char *out, size_t cap) {
    if (out && cap) out[0] = 0;
    const size_t fixed = 3 + 36 + 1;
    if (!c || !c->ready || !out || !value ||
        n > (SIZE_MAX - fixed - 1) / 2 || cap < fixed + 2*n + 1) return 0;
    for (size_t i = 0; i < n; ++i) if (!value[i]) return 0;
    memcpy(out, "mc:", 3);
    memcpy(out + 3, c->identifier, 36);
    out[39] = ':';
    const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < n; ++i) {
        out[fixed + 2*i] = hex[value[i] >> 4];
        out[fixed + 2*i + 1] = hex[value[i] & 15];
    }
    out[fixed + 2*n] = 0;
    return 1;
}
