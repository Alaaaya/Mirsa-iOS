#ifndef MIRSA_STARTUP_GATE_H
#define MIRSA_STARTUP_GATE_H
#include <stdbool.h>
typedef enum { MG_WAITING, MG_AUTHORIZED, MG_DENIED, MG_LOADED, MG_FAILED } MGState;
typedef struct { MGState state; unsigned load_attempts; } MGate;
bool mg_decide(MGate *gate, bool authorized);
bool mg_load(MGate *gate, bool (*load)(void *), void *context);
#endif
