// Connects an app's window to the core. Everything is UTF-8 JSON.
// The commands and events are listed in src/lib.rs.
#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LanDrop LanDrop;

// Called from any thread. `event` is only valid during the call.
typedef void (*LanDropCallback)(void *context, const char *event);

// Returns null if it could not start, after sending a "trouble" event that says why.
// `context` must stay valid, and usable from any thread, until lan_drop_stop returns.
LanDrop *lan_drop_start(const char *config, LanDropCallback callback, void *context);

// Returns false if the command made no sense.
bool lan_drop_do(const LanDrop *app, const char *command);

// Call once. `app` can't be used afterwards.
void lan_drop_stop(LanDrop *app);

#ifdef __cplusplus
}
#endif
