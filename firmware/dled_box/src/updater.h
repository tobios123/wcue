// Updates by themselves (README "Updates from GitHub"): a task of its own
// looks for a release a while after the start and then once a day (only when
// the box's channel says so: "off" until it is set), puts
// newer firmware in the other app slot in the background (it runs from the
// next start on), and brings the web app to the running version's.
//
// No task and no code without DLED_RELEASE_URL and DLED_RELEASE_KEY:
//   DLED_RELEASE_URL  ".../releases/" of the repository with the releases
//   DLED_RELEASE_KEY  the public key's base64 lines, in one, without the
//                     BEGIN / END lines (tools/release_sign.py keygen)
//
// It never takes protoLock and never restarts the box.
#pragma once

#include <ArduinoJson.h>

namespace updater {

// [version]: what runs now; [netUp]: the network has an address.
// Call it when the running firmware has proved itself (main.cpp proveBuild).
void begin(const char *version, bool (*netUp)());
// "off", "stable" or "test" (test releases too: the bench box, not a bar's),
// kept over updates and restarts; looks at once. False: not one of these.
bool setChannel(const char *channel);
// Writing the other app slot: no other update may start meanwhile.
bool busy();
// {"channel":"...","state":"...","version":"...","error":"..."} for /api/status
void status(JsonObject o);

}  // namespace updater
