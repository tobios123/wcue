// shows.cpp -- see shows.h.

#include "shows.h"

#include <algorithm>
#include <cctype>
#include <cstring>

namespace wcue {

bool validShowName(const std::string &n) {
  if (n.empty() || n.size() > 32 || n[0] == '.' || n[0] == ' ') return false;
  for (char c : n)
    if (!(std::isalnum((unsigned char)c) || c == ' ' || c == '-' || c == '_' || c == '.' || c == '(' || c == ')'))
      return false;
  return true;
}

void publishShows(Protocol &p, ShowFiles &files, const StateLock &locked) {
  std::vector<std::string> names = files.list();
  std::sort(names.begin(), names.end());
  JsonDocument d;
  JsonArray a = d["shows"].to<JsonArray>();
  for (auto &n : names) a.add(n);
  JsonObject sz = d["showSizes"].to<JsonObject>();  // bytes, per show
  for (auto &n : names) sz[n] = files.size(n);
  JsonObject dt = d["showDates"].to<JsonObject>();  // saved, s since 1970 (UTC); 0: not known
  for (auto &n : names) dt[n] = files.saved(n);
  locked([&] { p.change("box", d.as<JsonVariantConst>()); });
}

std::string showCommand(Protocol &p, ShowFiles &files, JsonVariantConst c, const StateLock &locked) {
  std::string what = c["do"] | "";
  std::string name = c["name"] | "";
  StateStore &st = p.state();  // used only in locked(); [files] outside it
  uint32_t saved = 0;          // st.edits() of what saveAs wrote
  auto saveAs = [&](const std::string &n) {
    std::string data;
    bool copied = false, ok = false;
    locked([&] {
      saved = st.edits();
      size_t bytes = p.stateBytes();
      if (files.roomFor(bytes)) {
        data.reserve(bytes + 64);
        copied = st.writeShow([&](const uint8_t *d, size_t len) { return data.append((const char *)d, len), true; }, n);
      } else {
        ok = files.writeStream(n, [&](const StateStore::ByteOut &out) { return st.writeShow(out, n); });
      }
    });
    return copied ? files.write(n, data) : ok;
  };
  auto setName = [&](const std::string &n, bool dirty) {
    JsonDocument d;
    d["name"] = n;
    d["dirty"] = dirty;
    p.change("show", d.as<JsonVariantConst>());
  };
  // the show's file is [n] now; changed while it was written: still dirty
  auto savedAs = [&](const std::string &n) { locked([&] { setName(n, st.edits() != saved); }); };
  auto current = [&] {
    std::string cur;
    locked([&] { cur = st.get("show/name") | "Untitled"; });
    return cur;
  };
  if (what == "new") {
    JsonDocument empty;
    empty["name"] = name.empty() ? "Untitled" : name;
    locked([&] {
      st.loadShow(empty.as<JsonVariantConst>());
      st.markEdited();
      p.resync();
    });
    return "";
  }
  if (what == "save") {
    std::string cur = current();
    if (!validShowName(cur)) return "value";
    if (!saveAs(cur)) return "full";
    savedAs(cur);
    publishShows(p, files, locked);
    return "";
  }
  // the current show is what the file [n] has
  auto isIn = [&](const std::string &n) {
    std::string data;
    if (!files.read(n, data)) return false;
    size_t at = 0;
    bool same = false;
    locked([&] {
      saved = st.edits();
      same = st.writeShow(
          [&](const uint8_t *d, size_t len) {
            if (data.size() - at < len || std::memcmp(data.data() + at, d, len)) return false;
            at += len;
            return true;
          },
          n);
    });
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
    std::string cur = current();
    if (!validShowName(cur)) cur = "Untitled";
    if (saveFree(cur, " kept").empty()) return "full";
    publishShows(p, files, locked);
    return "";
  }
  if (!validShowName(name)) return "value";
  if (what == "save_as") {
    if (c["free"] | false) name = saveFree(name, "");
    else if (!saveAs(name)) name = "";
    if (name.empty()) return "full";
    savedAs(name);
    publishShows(p, files, locked);
    return "";
  }
  if (what == "open") {
    std::string data;
    if (!files.read(name, data)) return "path";
    JsonDocument d(wcue::showAllocator());  // big: PSRAM where there is
    if (deserializeJson(d, data)) return "value";
    d["name"] = name;
    locked([&] {
      st.loadShow(d.as<JsonVariantConst>());
      st.markEdited();  // becomes the box's current show
      p.resync();
    });
    return "";
  }
  if (what == "remove") {
    if (!files.remove(name)) return "path";
    publishShows(p, files, locked);
    return "";
  }
  if (what == "rename") {
    std::string to = c["to"] | "";
    if (!validShowName(to)) return "value";
    if (!files.rename(name, to)) return "path";
    locked([&] {
      if ((st.get("show/name") | "") == name) setName(to, st.get("show/dirty") | false);
    });
    publishShows(p, files, locked);
    return "";
  }
  return "value";
}

}  // namespace wcue
