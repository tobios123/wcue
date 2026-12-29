// box_settings.cpp -- see box_settings.h.

#include "box_settings.h"

namespace wcue {

void boxSettingsJson(Protocol &p, JsonDocument &out) {
  out.clear();
  JsonVariantConst b = p.state().get("box");
  for (const char *k : {"name", "dhcp", "ip", "mask", "randomSecs", "fps", "nodeNames", "rdmLinks"})
    if (!b[k].isNull()) out[k] = b[k];
  if (!p.state().get("input").isNull()) out["input"].set(p.state().get("input"));
  if (!p.pin().empty()) out["pin"] = p.pin();
}

void loadBoxSettings(Protocol &p, JsonVariantConst s) {
  JsonDocument b;
  for (const char *k : {"name", "dhcp", "ip", "mask", "randomSecs", "fps", "nodeNames", "rdmLinks"})
    if (!s[k].isNull()) b[k] = s[k];
  if (b.size()) p.change("box", b.as<JsonVariantConst>());
  if (s["input"].is<JsonObjectConst>()) p.change("input", s["input"]);
  p.setPin(s["pin"] | "");
}

void resetNetworkAndPin(Protocol &p) {
  JsonDocument b;
  b["dhcp"] = true;
  p.change("box/dhcp", b["dhcp"]);
  p.setPin("");
  if (p.onSettings) p.onSettings();
}

void backupJson(Protocol &p, ShowFiles &files, JsonDocument &out) {
  out.clear();
  out["wcueBackup"] = 1;
  out["dledBackup"] = 1;  // for a box of 2.1.6 or before
  JsonDocument b;
  boxSettingsJson(p, b);
  b.remove("pin");  // a backup file may travel: no PIN in it
  out["box"].set(b.as<JsonVariantConst>());
  JsonDocument show(wcue::showAllocator());  // big: PSRAM where there is
  p.state().showJson(show);
  out["show"].set(show.as<JsonVariantConst>());
  JsonObject saved = out["shows"].to<JsonObject>();
  for (const std::string &n : files.list()) {
    std::string data;
    JsonDocument d(wcue::showAllocator());  // big: PSRAM where there is
    if (files.read(n, data) && !deserializeJson(d, data)) saved[n].set(d.as<JsonVariantConst>());
  }
}

std::string restoreBackup(Protocol &p, ShowFiles &files, JsonVariantConst b) {
  if (!(b["wcueBackup"] | b["dledBackup"] | 0)) return "value";
  for (JsonPairConst kv : b["shows"].as<JsonObjectConst>()) {
    if (!validShowName(kv.key().c_str())) continue;
    std::string out;
    serializeJson(kv.value(), out);
    files.write(kv.key().c_str(), out);
  }
  JsonDocument settings;
  settings.set(b["box"]);
  settings["pin"] = p.pin();  // the PIN stays as it is on this box
  loadBoxSettings(p, settings.as<JsonVariantConst>());
  if (b["show"].is<JsonObjectConst>()) {
    p.state().loadShow(b["show"]);
    p.state().markEdited();
  }
  publishShows(p, files);
  p.resync();
  return "";
}

}  // namespace wcue
