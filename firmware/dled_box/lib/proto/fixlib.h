// fixlib.h -- the box's fixture library (DLED2_PROTOCOL.md 5b): every
// fixture type the box has, kept on its flash apart from the show, so a show
// keeps only the types it uses and every app that connects finds the same
// library. The `lib` command browses it (makers, one maker's models, types
// by id) and adds to it; POST /api/lib adds many at once (a whole library).
// Files through ShowFiles (LittleFS /lib on the box, a folder on the PC).
//
// The makers share 64 files (a maker's file name's hash picks one), each
// packed with deflate (zfile.h): a file per maker took a flash block of
// 4 kB at least each, and the open library is ~7 MB unpacked, ~1.6 MB
// packed. The files are lines, so browsing never parses JSON (on the S3,
// ArduinoJson took 2.3 s for a big maker's 155 kB): a reply is lines put
// together.
//   z-NN       types:  <file>/<id> TAB <type JSON>
//   zm-NN      models: <file>/<id> TAB <hash> TAB <rank>[.<ver>][g] TAB {"id","model","modes","hash"[,"gone"]}
//   _index     the makers, plain: "rev" TAB <n>, "fmt" TAB 2, then <file> TAB {"maker","n","digest"[,"gone","all"]}
//   _dirty     there while an add or a clear writes: the index comes last, so
//              a start that finds it (a reset in between) rebuilds _index from
//              the shared files; an add of types already there puts it right too
// <file> is fileFor(maker). A type is as in the show's library/<id>.
// A library from before (a file per maker: <file> and m-<file>) is moved
// into the shared files at start (begin).
//
// Removals (DLED2_PROTOCOL.md 5, the fixture library): a type leaves by a
// removal under its maker and id, {"maker","model","source","ver":<the
// type's + 1>,"gone":true}, added like a type and kept like one (its models
// line's rank field ends in 'g'). By the merge rule it beats the type it
// removed and every older copy, so no app, old build or show brings that
// back; a newer version or a better source does. `makers` / `models` list
// types only unless asked with "gone": true; an index entry with removals
// adds "gone" (how many) and "all" (the digest over types and removals).

#pragma once

#include <ArduinoJson.h>

#include <stdint.h>

#include <functional>
#include <map>
#include <string>
#include <string_view>
#include <vector>

#include "shows.h"

namespace dled {

class FixLib {
 public:
  struct Line {
    std::string key, rest;  // before the first TAB, after it
  };

  explicit FixLib(ShowFiles &files) : files_(files) {}

  // Reads the index (counts for /api/status); moves a library from before
  // into the shared files. Call once at start.
  void begin();

  // The flash's free bytes (slow on LittleFS: it walks the flash), < 0 when
  // not known. With it, adding keeps [reserve] bytes free for the shows.
  std::function<int64_t()> freeSpace;
  int64_t reserve = 1 << 20;
  // Called now and then in a long job (begin's move, packing a big file): the box feeds its watchdog.
  std::function<void()> idle;

  // A `lib` command: makers / models / get / add. Returns "" or an error
  // code; [r] gets the reply (a JSON object's text) and, after an add,
  // the makers whose types changed (the apps are told).
  std::string command(JsonVariantConst cmd, LibReply &r);

  // Adds fixture types ({"<id>": type, ...}, each with its maker), and
  // removals. A type the library has the same: "same"; new: "added"; a
  // better one (better()): "replaced" (a removal of a type: "removed" too);
  // else the library's stays: "kept". "full": the flash is (or would be,
  // past the reserve); the files written before stay.
  std::string add(JsonVariantConst types, LibReply &r);

  // Empties the library (DELETE /api/lib); [r] as after an add, every maker changed.
  std::string clear(LibReply &r);

  int makers() const { return makers_; }
  int types() const { return types_; }
  uint32_t rev() const { return rev_; }

  // The file a maker's types go in: a slug and a hash of the name (<= 27 chars).
  static std::string fileFor(const std::string &maker);
  // A type's content hash (8 hex digits): the same type, the same hash.
  static std::string hashOf(JsonVariantConst type);
  // How good a type's source is: 3 a maker's GDTF, 2 the open library
  // (QLC+ / OFL), 1 converted, 0 a Classic import.
  static int rank(JsonVariantConst type);
  // A type's version ("ver", e.g. 20261201): of two with the same rank,
  // the newer replaces the older (a better made open library).
  static uint32_t ver(JsonVariantConst type);
  // Whether a type of rank / ver replaces one of [oldRank] / [oldVer].
  static bool better(int rank, uint32_t ver, int oldRank, uint32_t oldVer) {
    return rank > oldRank || (rank == oldRank && ver > oldVer);
  }
  // The same with removals: of the same rank and ver, a type beats a removal.
  static bool better(int rank, uint32_t ver, bool gone, int oldRank, uint32_t oldVer, bool oldGone) {
    return better(rank, ver, oldRank, oldVer) || (rank == oldRank && ver == oldVer && oldGone && !gone);
  }
  // Whether [type] is a removal ("gone": true), and one the library takes:
  // {"maker","model"?,"source"?,"ver"?,"gone":true}, nothing else.
  static bool isGone(JsonVariantConst type);
  static bool checkGone(JsonVariantConst type);
  // The shared file a maker's types are in (0-63).
  static int bucketOf(const std::string &file);

 private:
  // A file unpacked whole into [text] (one allocation: PSRAM on the S3);
  // [bytes] its size on the flash. None: empty. False: broken.
  bool readText(const std::string &name, std::string &text, size_t *bytes = nullptr);
  // Packs and writes (empty: removes) [name]; [bytes] its new size.
  bool writeText(const std::string &name, const std::string &text, size_t *bytes = nullptr);
  bool writeIndex(std::vector<Line> makers, uint32_t rev);  // sorted by file
  void readIndex(std::vector<Line> &makers, bool *current = nullptr);
  // The library from before: a file per maker, into the shared files.
  void moveOld(std::vector<Line> &makers);
  // The index again from the shared files (after an add or a clear cut short).
  bool rebuildIndex();
  // Whether [grow] more bytes leave the reserve free (asks freeSpace now and then).
  bool room(int64_t grow, size_t writing);

  ShowFiles &files_;
  int makers_ = 0, types_ = 0;
  uint32_t rev_ = 0;
  int64_t free_ = -1;  // freeSpace's last answer, less what was written since
  int freeAge_ = 0;    // adds since
};

// The fixture types a show brings go into the box's library too, so every
// app on the box finds them (a type an app imported, a Classic import's
// types, a show opened or restored). [seen] runs where the state changes
// (under the lock, Protocol::onPushed); [take] hands the new ones on, as
// {"<id>": type, ...} for FixLib::add, which runs without the lock.
class LibFeed {
 public:
  // [path] changed: "library/<id>", or "" for a whole new show.
  void seen(StateStore &st, const std::string &path);
  // The types seen since the last take (valid ones only); false: none.
  bool take(std::string &types);
  size_t pending() const { return pending_.size(); }

 private:
  void note(const std::string &id, JsonVariantConst type);
  std::map<std::string, std::string> pending_;  // id -> the type's JSON
  std::map<std::string, std::string> known_;    // id -> the hash last handed on
};

}  // namespace dled
