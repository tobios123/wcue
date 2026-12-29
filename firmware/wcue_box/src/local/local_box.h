// local_box.h -- the WCUE LED Box inside the WCUE LED app ("THIS DEVICE"): the box's
// own protocol and show engine (lib/proto, lib/show_engine) as a library the
// app calls through dart:ffi, so a show is made without a box, the same way
// as on one. No network: the app hands it the messages it would send over
// the WebSocket and takes back what the box would send. No light output and
// no fixture library of its own (PERSONALITY uses the app's library).
//
// One box per process. Every call comes from the app's one thread.
//
// The folder given to wcue_local_open holds:
//   show.json      the current show (saved 2 s after the last change)
//   wcue_box.json  the box settings
//   shows/         the show files (OPTIONS > SHOW FILES)

#pragma once

#include <stdint.h>

#ifdef _WIN32
#define WCUE_LOCAL_API extern "C" __declspec(dllexport)
#else
#define WCUE_LOCAL_API extern "C" __attribute__((visibility("default")))
#endif

// Starts the box on [dir] (UTF-8) and opens the app's session. 0: done.
WCUE_LOCAL_API int wcue_local_open(const char *dir);

// Saves the show and stops the box.
WCUE_LOCAL_API void wcue_local_close(void);

// A message from the app: text (JSON) or binary (faders).
WCUE_LOCAL_API void wcue_local_text(const char *data, int n);
WCUE_LOCAL_API void wcue_local_binary(const uint8_t *data, int n);

// Runs the box: pings, the engine (40 frames / s), the DMX monitor and the
// live levels (10 / s), saving. Call every 10-25 ms.
WCUE_LOCAL_API void wcue_local_tick(void);

// The next message to the app: its length, or -1 when there is none.
// [kind]: 1 text, 2 binary, 8 the box closed the session. [data] stays
// valid until the next call.
WCUE_LOCAL_API int wcue_local_next(int *kind, const uint8_t **data);

// The box's HTTP API (GET / PUT /api/show, GET / PUT /api/backup): the
// status code; [out] / [outLen]: the reply's body, valid until the next call.
WCUE_LOCAL_API int wcue_local_api(const char *method, const char *path, const char *body, int n, const char **out,
                                  int *outLen);
