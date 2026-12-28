// box_settings.h -- what belongs to the box, not to the show: its name, IP
// settings, the random palette timer, the DMX input map, the PIN (R118);
// kept in the box's flash (box.json), and the backup of everything (R119):
// box settings + the current show + every show file on the box, one JSON.

#pragma once

#include <ArduinoJson.h>

#include <string>

#include "proto.h"
#include "shows.h"

namespace dled {

// The box settings as JSON (to save), and back (at the start). The PIN
// is never in the state the clients see: only box/pinSet.
void boxSettingsJson(Protocol &p, JsonDocument &out);
void loadBoxSettings(Protocol &p, JsonVariantConst s);

// R113: the reset button (held 10 s): the network back to DHCP and no PIN.
// The shows, the library and the rest of the settings stay.
void resetNetworkAndPin(Protocol &p);

// GET /api/backup and PUT /api/backup.
void backupJson(Protocol &p, ShowFiles &files, JsonDocument &out);
std::string restoreBackup(Protocol &p, ShowFiles &files, JsonVariantConst b);

}  // namespace dled
