// state.h -- the box's state as one JSON tree, addressed by paths
// ("fixtures/12", "playbacks/1/cues/2"), with a revision number that goes
// up on every change (DLED2_PROTOCOL.md 4). Portable C++17 + ArduinoJson 7,
// no Arduino calls: the same code runs on the box and in the PC tests.

#pragma once

#include <ArduinoJson.h>

#include <stdint.h>

#include <functional>
#include <string>
#include <vector>

namespace dled {

// The show's memory: PSRAM where the board has it (the S3: 8 MB), else the
// normal heap (the WT32, the PC).
ArduinoJson::Allocator *showAllocator();

// A fixture type (library/<id>, the box's library): "" when it is one, else
// the field that is wrong. An id: 1-64 characters, no '/'.
std::string checkLibraryType(JsonVariantConst v);
bool validLibraryId(const std::string &id);

class StateStore {
 public:
  StateStore();

  uint32_t rev() const { return rev_; }
  // The show changed (dirty, and counted: the box's own copy in flash
  // follows this count, not the dirty flag, which SAVE clears).
  void markEdited() {
    doc_["show"]["dirty"] = true;
    edits_++;
  }
  uint32_t edits() const { return edits_; }
  JsonDocument &doc() { return doc_; }
  const JsonDocument &doc() const { return doc_; }

  // The value at [path] (null when absent). Arrays take 1-based indexes.
  JsonVariantConst get(const std::string &path) const;

  // Merge the fields of [v] into the object at [path] (created when
  // absent; a non-object [v] replaces the value). [fromClient]: only the
  // paths a client may edit, with their checks. Returns "" or an error
  // code (DLED2_PROTOCOL.md 7); errorField() names the field.
  std::string set(const std::string &path, JsonVariantConst v, bool fromClient);
  std::string del(const std::string &path, bool fromClient);

  // Replace the whole show part (fixtures, groups, playbacks ...) with
  // [show]; box / live / programmer stay. One revision.
  void loadShow(JsonVariantConst show);
  // The show part only (GET /api/show).
  void showJson(JsonDocument &out) const;
  // The same JSON, written out in pieces as it is made (no copy of the
  // state, no big string: the WT32 has no block that large); [name]: the
  // show's name in it ("" = as it is). False when [out] fails.
  using ByteOut = std::function<bool(const uint8_t *data, size_t n)>;
  bool writeShow(const ByteOut &out, const std::string &name = "") const;

  const std::string &errorField() const { return field_; }

  // The paths changed by the last set / del, in order (the edited path,
  // and "live" when the address lock changed). The caller pushes them.
  const std::vector<std::string> &changed() const { return changed_; }

  // Fixtures whose DMX channels overlap another fixture's (R35).
  std::vector<int> clashes() const;

  // The patched fixture slots, ascending.
  std::vector<int> fixtureSlots() const;

  // The revision counts the changes sent to the clients (Protocol::push
  // bumps it, one per push): a set that also changes live/clashes and
  // live/locked is three pushes, rev +1 each (DLED2_PROTOCOL.md 4).
  void bump();

 private:
  JsonVariant walk(const std::string &path, bool create);
  bool check(const std::string &path, JsonVariantConst v);
  void updateLock();

  JsonDocument doc_{showAllocator()};  // in PSRAM where the board has it (the S3)
  uint32_t edits_ = 0;
  uint32_t rev_ = 1;
  std::string field_;
  std::vector<std::string> changed_;
};

// "fixtures/12" -> {"fixtures", "12"}
std::vector<std::string> splitPath(const std::string &path);

}  // namespace dled
