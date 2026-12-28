// shows.cpp -- see shows.h.

#include "shows.h"

#include <algorithm>
#include <cctype>
#include <cstring>

namespace dled {

bool validShowName(const std::string &n) {
  if (n.empty() || n.size() > 32 || n[0] == '.' || n[0] == ' ') return false;
  for (char c : n)
    if (!(std::isalnum((unsigned char)c) || c == ' ' || c == '-' || c == '_' || c == '.' || c == '(' || c == ')'))
      return false;
  return true;
}

void publishShows(Protocol &p, ShowFiles &files) {
  std::vector<std::string> names = files.list();
  std::sort(names.begin(), names.end());
  JsonDocument d;
  JsonArray a = d["shows"].to<JsonArray>();
  for (auto &n : names) a.add(n);
  JsonObject sz = d["showSizes"].to<JsonObject>();  // bytes, per show
  for (auto &n : names) sz[n] = files.size(n);
  JsonObject dt = d["showDates"].to<JsonObject>();  // saved, s since 1970 (UTC); 0: not known
  for (auto &n : names) dt[n] = files.saved(n);
  p.change("box", d.as<JsonVariantConst>());
}

std::string showCommand(Protocol &p, ShowFiles &files, JsonVariantConst c) {
  std::string what = c["do"] | "";
  std::string name = c["name"] | "";
  StateStore &st = p.state();
  auto saveAs = [&](const std::string &n) {
    return files.writeStream(n, [&](const StateStore::ByteOut &out) { return st.writeShow(out, n); });
  };
  auto setName = [&](const std::string &n, bool dirty) {
    JsonDocument d;
    d["name"] = n;
    d["dirty"] = dirty;
    p.change("show", d.as<JsonVariantConst>());
  };
  if (what == "new") {
    JsonDocument empty;
    empty["name"] = name.empty() ? "Untitled" : name;
    st.loadShow(empty.as<JsonVariantConst>());
    st.markEdited();
    p.resync();
    return "";
  }
  if (what == "save") {
    std::string cur = st.get("show/name") | "Untitled";
    if (!validShowName(cur)) return "value";
    if (!saveAs(cur)) return "full";
    setName(cur, false);
    publishShows(p, files);
    return "";
  }
  // the current show is what the file [n] has
  auto isIn = [&](const std::string &n) {
    std::string data;
    if (!files.read(n, data)) return false;
    size_t at = 0;
    bool same = st.writeShow(
        [&](const uint8_t *d, size_t len) {
          if (data.size() - at < len || std::memcmp(data.data() + at, d, len)) return false;
          at += len;
          return true;
        },
        n);
    return same && at == data.size();
  };
  // Saves it as [n], or as "[n][tail]", "[n][tail] (2)" ... when that is another
  // show's; a file that has it already is enough. "" when it can't be written.
  auto saveFree = [&](const std::string &n, const std::string &tail) -> std::string {
    std::vector<std::string> names = files.list();
    for (int i = 0;; i++) {
      std::string end = i == 0 ? "" : i == 1 ? tail : tail + " (" + std::to_string(i) + ")";
      if (i == 1 && tail.empty()) continue;
      std::string to = n.substr(0, 32 - end.size()) + end;
      if (std::find(names.begin(), names.end(), to) == names.end()) return saveAs(to) ? to : "";
      if (isIn(to)) return to;
    }
  };
  if (what == "keep") {
    std::string cur = st.get("show/name") | "Untitled";
    if (!validShowName(cur)) cur = "Untitled";
    if (saveFree(cur, " kept").empty()) return "full";
    publishShows(p, files);
    return "";
  }
  if (!validShowName(name)) return "value";
  if (what == "save_as") {
    if (c["free"] | false) name = saveFree(name, "");
    else if (!saveAs(name)) name = "";
    if (name.empty()) return "full";
    setName(name, false);
    publishShows(p, files);
    return "";
  }
  if (what == "open") {
    std::string data;
    if (!files.read(name, data)) return "path";
    JsonDocument d(dled::showAllocator());  // big: PSRAM where there is
    if (deserializeJson(d, data)) return "value";
    d["name"] = name;
    st.loadShow(d.as<JsonVariantConst>());
    st.markEdited();  // becomes the box's current show
    p.resync();
    return "";
  }
  if (what == "remove") {
    if (!files.remove(name)) return "path";
    publishShows(p, files);
    return "";
  }
  if (what == "rename") {
    std::string to = c["to"] | "";
    if (!validShowName(to)) return "value";
    if (!files.rename(name, to)) return "path";
    if ((st.get("show/name") | "") == name) setName(to, st.get("show/dirty") | false);
    publishShows(p, files);
    return "";
  }
  return "value";
}

}  // namespace dled
