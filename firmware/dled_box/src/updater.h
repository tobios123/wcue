// Updates by themselves (README "Updates from GitHub"): a task of its own
// looks for a release at the start of the box and never later (only when the
// box's channel says so: "off" until it is set), puts newer firmware in the
// other app slot at full speed and restarts the box into it; after that start
// it brings the web app to the running version's.
//
// No task and no code without DLED_RELEASE_URL and DLED_RELEASE_KEY:
//   DLED_RELEASE_URL  ".../releases/" of the repository with the releases
//   DLED_RELEASE_KEY  the public key's base64 lines, in one, without the
//                     BEGIN / END lines (tools/release_sign.py keygen)
//
// It never takes protoLock.
#pragma once

#include <ArduinoJson.h>

namespace updater {

// [version]: what runs now; [netUp]: the network has an address.
// [restart]: saves the show and restarts the box.
// Call it when the running firmware has proved itself (main.cpp proveBuild).
void begin(const char *version, bool (*netUp)(), void (*restart)());
// "off", "stable" or "test" (test releases too: the bench box, not a bar's),
// kept over updates and restarts; counts from the next start on. False: not one of these.
bool setChannel(const char *channel);
// It is at work: no other update may start meanwhile.
bool busy();
// {"channel":"...","state":"...","version":"...","error":"..."} for /api/status
void status(JsonObject o);

}  // namespace updater
