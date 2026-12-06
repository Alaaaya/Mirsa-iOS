// Pure C lifecycle/grace state machine for the app lock add-on. No UIKit, time is injected.
#ifndef MIRSA_APPLOCK_CORE_H
#define MIRSA_APPLOCK_CORE_H
#include <stdbool.h>
#include <stdint.h>

#define AL_NS_PER_SEC 1000000000ULL

typedef enum { AL_POLICY_OK = 0, AL_POLICY_NO_PASSCODE = 1, AL_POLICY_UNAVAILABLE = 2 } ALPolicyStatus;

typedef struct {
    uint64_t graceNs;        // 0, 60s or 300s. Anything else is treated as 0 (strictest).
    bool enabled;            // false when configured off, or failed open after a policy problem
    bool locked;             // true until a real system authentication succeeds
    bool resigned;           // inactive (switcher, system sheet, control centre)
    bool authInFlight;       // system sheet currently shown
    bool autoPromptSuppressed; // set after cancel/failure so the sheet does not loop
    bool haveBackground;
    uint64_t backgroundAtNs;
    ALPolicyStatus disabledReason;
} ALState;

static inline uint64_t al_grace_from_seconds(long seconds) {
    return (seconds == 60 || seconds == 300) ? (uint64_t)seconds * AL_NS_PER_SEC : 0;
}
static inline void al_init(ALState *s, bool enabled, long graceSeconds) {
    *s = (ALState){0};
    s->enabled = enabled;
    s->graceNs = al_grace_from_seconds(graceSeconds);
    s->locked = enabled; // a fresh launch is always locked
}
// Policy check result from LAContext canEvaluatePolicy. Anything but OK fails open, never traps.
static inline void al_policy_result(ALState *s, ALPolicyStatus st) {
    if (st != AL_POLICY_OK) { s->enabled = false; s->locked = false; s->disabledReason = st; s->autoPromptSuppressed = false; }
}
static inline void al_will_resign(ALState *s) { s->resigned = true; }
static inline void al_did_background(ALState *s, uint64_t nowNs) {
    s->resigned = true;
    if (!s->haveBackground || !s->locked) { s->haveBackground = true; s->backgroundAtNs = nowNs; }
    s->autoPromptSuppressed = false;
}
// Called on didBecomeActive. Returns true when the system authentication prompt should start now.
static inline bool al_did_become_active(ALState *s, uint64_t nowNs) {
    s->resigned = false;
    if (!s->enabled) return false;
    if (s->haveBackground && !s->locked) {
        // Backwards or equal clock readings count as expired (fail closed).
        if (nowNs <= s->backgroundAtNs || nowNs - s->backgroundAtNs >= s->graceNs) s->locked = true;
    }
    s->haveBackground = false;
    if (s->graceNs == 0 && s->locked == false) { /* nothing */ }
    return s->locked && !s->authInFlight && !s->autoPromptSuppressed;
}
static inline void al_auth_started(ALState *s) { s->authInFlight = true; }
// success true only for a real LAContext success. Cancel/failure keeps the lock.
static inline void al_auth_finished(ALState *s, bool success) {
    s->authInFlight = false;
    if (success) { s->locked = false; s->autoPromptSuppressed = false; }
    else { s->locked = s->enabled; s->autoPromptSuppressed = true; }
}
// Manual retry button: allowed whenever locked and no sheet is up.
static inline bool al_manual_retry(const ALState *s) { return s->enabled && s->locked && !s->authInFlight; }
// The privacy cover is wanted for every scene (including scenes created later) in these cases.
static inline bool al_cover_wanted(const ALState *s) { return s->enabled && (s->locked || s->resigned); }
// With grace 0 the cover must hide content as soon as the app leaves the foreground.
static inline bool al_grace_expired(const ALState *s, uint64_t nowNs) {
    return s->haveBackground && (nowNs <= s->backgroundAtNs || nowNs - s->backgroundAtNs >= s->graceNs);
}
#endif
