// Connects an app's window to the core. Everything is UTF-8 JSON.
// The commands and events are listed in src/lib.rs.
#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Tachyon Tachyon;

// Called from any thread. `event` is only valid during the call.
typedef void (*TachyonCallback)(void *context, const char *event);

// Returns null if it could not start, after sending a "trouble" event that says why.
// `context` must stay valid, and usable from any thread, until tachyon_stop returns.
Tachyon *tachyon_start(const char *config, TachyonCallback callback, void *context);

// Returns false if the command made no sense.
bool tachyon_do(const Tachyon *app, const char *command);

// Call once. `app` can't be used afterwards.
void tachyon_stop(Tachyon *app);

#ifdef __cplusplus
}
#endif
