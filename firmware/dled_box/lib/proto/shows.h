// shows.h -- show files on the box (OPTIONS > SHOW FILES, DLED2_PROTOCOL.md 5):
// the `show` command (new / open / save / save_as / rename / remove) over a
// small file interface, so the box (LittleFS) and the PC build (a folder)
// share the logic. The list of saved shows is in the state at box/shows.

#pragma once

#include <functional>
#include <string>
#include <vector>

#include "proto.h"

namespace dled {

struct ShowFiles {
  virtual ~ShowFiles() = default;
  virtual std::vector<std::string> list() = 0;  // names, without ".json"
  virtual bool read(const std::string &name, std::string &out) = 0;
  virtual bool write(const std::string &name, const std::string &data) = 0;
  virtual bool remove(const std::string &name) = 0;
  virtual bool rename(const std::string &from, const std::string &to) = 0;
  // When it was saved (s since 1970, UTC); 0 when not known.
  virtual uint32_t saved(const std::string &) { return 0; }
  // Its size in bytes (OPTIONS > SHOW FILES); 0 when not known.
  virtual size_t size(const std::string &name) {
    std::string s;
    return read(name, s) ? s.size() : 0;
  }
  // Writes [name] from pieces ([produce] calls its argument for each);
  // a file system writes them straight into the file.
  virtual bool writeStream(const std::string &name, const std::function<bool(const StateStore::ByteOut &)> &produce) {
    std::string s;
    if (!produce([&](const uint8_t *d, size_t n) { return s.append((const char *)d, n), true; })) return false;
    return write(name, s);
  }
  // Room in memory for a copy of a show of [bytes]: it is written from the
  // copy, without the lock; else straight from the state, with it.
  virtual bool roomFor(size_t) { return true; }
};

// Runs its argument with the protocol's lock held. The box passes its own:
// the flash takes seconds for a big show, and the frame needs that lock. The
// default is for a caller that holds the lock already, or needs none.
using StateLock = std::function<void(const std::function<void()> &)>;
inline void lockedAlready(const std::function<void()> &f) { f(); }

// A show name that is safe as a file name: letters, digits, space, - _ . ( ),
// 1-32 characters.
bool validShowName(const std::string &name);

// Handles a `show` command. `keep`: the current show into a show file when its
// own isn't the same (show/dirty can't tell: it is false after a restart), under
// a free name ("Friday kept"), so nothing is written over; the current show and
// its name stay as they are (sent by the apps 2.1.5 and 2.1.6 before a synced show). `save_as` with
// `free`: never over another show's file either ("Friday (2)"). Returns "" or an error code.
std::string showCommand(Protocol &p, ShowFiles &files, JsonVariantConst cmd, const StateLock &locked = lockedAlready);

// Puts the list of saved shows into box/shows (call at start and after changes).
void publishShows(Protocol &p, ShowFiles &files, const StateLock &locked = lockedAlready);

}  // namespace dled
