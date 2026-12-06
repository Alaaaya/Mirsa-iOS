#include "MirsaAdMatch.h"
#include <ctype.h>
#include <stdlib.h>
#include <string.h>

#define MAXHOST 253
typedef struct { char host[MAXHOST + 1]; int exact; } Entry;
static Entry *gEntries; static size_t gCount;

static int looksLikeIP(const char *h) {
    int dots = 0, digits = 1, colon = 0;
    for (const char *p = h; *p; p++) {
        if (*p == ':') colon = 1;
        else if (*p == '.') dots++;
        else if (!isdigit((unsigned char)*p)) digits = 0;
    }
    return colon || (digits && dots == 3);
}

size_t MirsaAdNormalizeHost(const char *host, char *out, size_t cap) {
    if (!host || !out || cap < 2) return 0;
    size_t n = 0;
    const char *p = host;
    if (*p == '[') { out[0] = 0; return 0; }
    for (; *p && *p != ':' && *p != '/' && n + 1 < cap && n < MAXHOST; p++) {
        unsigned char c = (unsigned char)*p;
        if (!(isalnum(c) || c == '-' || c == '.' || c == '_')) { out[0] = 0; return 0; }
        out[n++] = (char)tolower(c);
    }
    if (*p && *p != ':' && *p != '/') { out[0] = 0; return 0; }
    while (n && out[n - 1] == '.') n--;
    out[n] = 0;
    if (n == 0 || out[0] == '.' || strstr(out, "..") || looksLikeIP(out)) { out[0] = 0; return 0; }
    return n;
}

size_t MirsaAdLoadList(const char *text) {
    if (!text) return 0;
    size_t cap = 16, n = 0;
    Entry *list = calloc(cap, sizeof(Entry));
    if (!list) return 0;
    const char *p = text;
    while (*p) {
        const char *e = strchr(p, '\n'); size_t len = e ? (size_t)(e - p) : strlen(p);
        char line[MAXHOST + 4]; 
        if (len < sizeof line) {
            memcpy(line, p, len); line[len] = 0;
            char *s = line; while (isspace((unsigned char)*s)) s++;
            size_t l = strlen(s); while (l && isspace((unsigned char)s[l - 1])) s[--l] = 0;
            int exact = 0;
            if (*s == '=') { exact = 1; s++; }
            char norm[MAXHOST + 1];
            if (*s && *s != '#' && strchr(s, '.') && MirsaAdNormalizeHost(s, norm, sizeof norm) && !strchr(s, ':')) {
                if (n == cap) { cap *= 2; Entry *g = realloc(list, cap * sizeof(Entry)); if (!g) break; list = g; }
                strcpy(list[n].host, norm); list[n].exact = exact; n++;
            }
        }
        if (!e) break; p = e + 1;
    }
    Entry *old = gEntries; gEntries = list; gCount = n; free(old);
    return n;
}

int MirsaAdHostBlocked(const char *host) {
    char h[MAXHOST + 1];
    size_t hl = MirsaAdNormalizeHost(host, h, sizeof h);
    if (!hl) return 0;
    Entry *list = gEntries; size_t count = gCount;
    for (size_t i = 0; i < count; i++) {
        size_t el = strlen(list[i].host);
        if (hl == el && memcmp(h, list[i].host, el) == 0) return 1;
        if (!list[i].exact && hl > el + 1 && h[hl - el - 1] == '.' && memcmp(h + hl - el, list[i].host, el) == 0) return 1;
    }
    return 0;
}
