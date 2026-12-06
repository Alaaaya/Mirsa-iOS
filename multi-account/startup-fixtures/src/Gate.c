#include "Gate.h"
bool mg_decide(MGate *g, bool authorized) {
    if (!g || g->state != MG_WAITING) return false;
    g->state = authorized ? MG_AUTHORIZED : MG_DENIED;
    return true;
}
bool mg_load(MGate *g, bool (*load)(void *), void *context) {
    if (!g || !load || g->state != MG_AUTHORIZED || g->load_attempts) return false;
    /* Consume before calling dyld. Never reenter authorization from an initializer. */
    g->load_attempts++;
    g->state = MG_FAILED;
    bool ok = load(context);
    g->state = ok ? MG_LOADED : MG_FAILED;
    return ok;
}
