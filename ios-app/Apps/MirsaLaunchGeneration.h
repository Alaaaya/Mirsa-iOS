#ifndef MIRSA_LAUNCH_GENERATION_H
#define MIRSA_LAUNCH_GENERATION_H
#include <stdint.h>
#include <stdbool.h>
/* Main-queue confined. Preparing may be canceled on background; committed
   self-relaunch survives its own background transition, never explicit navigation. */
typedef struct { uint64_t token; bool active; bool committed; } MirsaLaunchGeneration;
static inline bool MirsaLaunchCurrent(MirsaLaunchGeneration *s, uint64_t token) {
    return token != 0 && s->active && s->token == token;
}
static inline uint64_t MirsaLaunchBegin(MirsaLaunchGeneration *s) {
    s->token++; if (!s->token) s->token++;
    s->active = true; s->committed = false; return s->token;
}
static inline bool MirsaLaunchCommit(MirsaLaunchGeneration *s, uint64_t token) {
    if (!MirsaLaunchCurrent(s, token)) return false;
    s->committed = true; return true;
}
static inline bool MirsaLaunchInvalidate(MirsaLaunchGeneration *s, uint64_t token, bool background) {
    if (!MirsaLaunchCurrent(s, token) || (background && s->committed)) return false;
    s->active = false; return true;
}
#endif
