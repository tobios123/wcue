// proto.h -- the WCUE LED protocol on the box (WCUE_PROTOCOL.md): sessions,
// JSON commands, pushes with revisions, binary frames, ping. Portable C++17
// + ArduinoJson 7: the transport (WebSocket) and the engine are outside and
// plug in through Sink and the hooks, so the PC tests and a PC build use
// the same code as the box.

#pragma once

#include <ArduinoJson.h>

#include <deque>
#include <functional>
#include <map>
#include <stdint.h>
#include <string>
#include <vector>

#include "state.h"

namespace wcue {

constexpr int kProtoVersion = 1;
constexpr uint32_t kPingEveryMs = 5000, kDropAfterMs = 15000;
// The last pushes kept for a client that comes back (hello "resume"): at
// most this many bytes and entries; a bigger push is not kept.
constexpr size_t kHistoryBytes = 16384, kHistoryEntries = 256, kHistoryOne = 4096;

// A `lib` command's reply (fixlib.h): a JSON object's text, and after an
// add the makers that changed and the library's revision.
struct LibReply {
  std::string body;
  std::vector<std::string> changed;
  uint32_t rev = 0;
};

// The transport: one id per connected client.
struct Sink {
  virtual ~Sink() = default;
  virtual void text(int client, const std::string &msg) = 0;
  virtual void binary(int client, const uint8_t *data, size_t n) = 0;
  virtual void close(int client) = 0;
};

struct BoxInfo {
  std::string name = "WCUE LED Box", fw = "0.0.0", board = "-", mac = "";
  std::vector<std::string> caps = {"dmx", "universes:4", "gdtf"};
  // This start of the box (random): a client resumes only with the same one
  // (0: made from the clock).
  uint32_t epoch = 0;
};

// Binary frame types (WCUE_PROTOCOL.md 8).
enum Frame : uint8_t { kFaders = 0x01, kLive = 0x02, kDmx = 0x03, kView = 0x04, kAudio = 0x05 };

// One playback's fast state for the 0x02 frame.
struct LiveLevel {
  uint16_t pb, level;
  int16_t speed;
  uint16_t cue;
  uint8_t flags;  // 1 running, 2 flashing, 4 fading
};

class Protocol {
 public:
  Protocol(Sink &sink, BoxInfo info);

  // Transport events. [now] in ms.
  void opened(int client, uint32_t now);
  void closed(int client);
  void onText(int client, const char *data, size_t n, uint32_t now);
  void onBinary(int client, const uint8_t *data, size_t n, uint32_t now);
  // Ping, drop silent clients. Call often (every loop).
  void tick(uint32_t now);

  StateStore &state() { return state_; }
  int clients() const { return (int)sessions_.size(); }

  // From the box / engine: change the state and tell every client.
  void change(const std::string &path, JsonVariantConst v);
  // From the box: remove [path] and tell every client.
  void remove(const std::string &path);
  // After a whole new show (PUT /api/show): every client gets a snapshot.
  void resync();
  // Fast data, only to the clients that subscribed (6).
  void sendLive(const std::vector<LiveLevel> &levels);
  void sendDmx(uint8_t universe, const uint8_t dmx[512]);
  void sendAudio(uint8_t volume, uint8_t peak, uint8_t beat, const uint8_t bands[16], uint16_t peakHz = 0,
                 float agcGain = 1);
  // A matrix's live view (0x04, from its node) to the clients watching it.
  bool wantsView(const std::string &path) const;
  void sendView(const std::string &path, const uint8_t *frame, size_t n);

  // Fader / speed levels from the clients' 0x01 frames (65535 = full).
  uint16_t fader(int pb) const;
  uint16_t speedKnob(int pb) const;

  // Hooks to the engine and the box. Return "" or an error code. When a
  // hook is not set, the protocol keeps the state itself (a stand-in
  // engine, enough for the apps and the tests).
  // The engine takes the commands it knows (pb, blackout, colour, palette,
  // effect) before the stand-in: true when handled, [err] "" or a code.
  std::function<bool(const std::string &t, JsonVariantConst cmd, uint32_t now, std::string &err)> onCommand;
  std::function<void(int pb, uint8_t kind, uint16_t value)> onFader;
  // Some client has EDIT open (the programmer shows on the output) or none.
  std::function<void(bool editing)> onEditing;
  // A path changed and was pushed ("" = a whole new show).
  std::function<void(const std::string &path)> onChange;
  // Also told of every changed path ("" = a whole new show), for the box's
  // fixture library (LibFeed: the show's types go into it too).
  std::function<void(const std::string &path)> onPushed;
  // A box setting changed (box/..., input, the PIN): time to save box.json.
  std::function<void()> onSettings;
  // hello's `time` (s since 1970, UTC) and `tz` (minutes east of UTC): the box's clock.
  std::function<void(uint32_t epoch, int tzMinutes)> onClock;
  // Whether a `set` of [bytes] JSON still fits in memory (the box: free heap);
  // no: the client gets `full` and the show stays as it was.
  std::function<bool(size_t bytes)> roomFor;
  // Whether a message of [bytes] can be made and sent (the box: one block
  // that big, and the web server's copy); no: it is left out and the
  // clients get a snapshot later (resyncMissed).
  std::function<bool(size_t bytes)> canSend;
  // The state's size as JSON (a snapshot is this big).
  size_t stateBytes() const;
  // [client] missed a message (the box could not send it): a snapshot is owed.
  void markMissed(int client) {
    auto it = sessions_.find(client);
    if (it != sessions_.end()) it->second.missed = true;
  }
  // Clients that missed a change get a snapshot, when there is room.
  void resyncMissed() {
    for (auto &s : sessions_)
      if (s.second.welcomed && s.second.missed && room(stateBytes() + 64)) snapshot(s.first);
  }
  // One client gets the whole state again (it fell behind: changes were left out).
  void resyncClient(int client) { snapshot(client); }

  // R118: an optional PIN for PATCH and OPTIONS (setup: the patch, library,
  // outputs, matrices, groups, layout, box, audio, input; show files; the
  // box itself). PLAYBACK and EDIT stay free. A client unlocks with
  // {"t":"pin","pin":"1234"}; {"t":"box","do":"pin","pin":"..."} sets it
  // ("" = none). box/pinSet tells the apps.
  void setPin(const std::string &pin);
  const std::string &pin() const { return pin_; }
  // A PIN try (the pin command, the HTTP uploads' X-WCUE-PIN header): true
  // when no PIN is set or it is right. After 5 wrong tries in a row every
  // try is refused for 30 s (guessing a 4-digit PIN takes days).
  bool pinOk(const std::string &p, uint32_t now);
  std::function<std::string(JsonVariantConst cmd)> onShow;      // show files
  std::function<std::string(JsonVariantConst cmd)> onBox;       // restart, identify
  // The box's fixture library (fixlib.h): "" or an error code; [r] the
  // reply (sent as {"t":"lib","id":...,<its fields>}). Not set: `lib` gets
  // "busy". The box runs `lib` itself, without the lock (libAllowed, then
  // the library, then libReply): only the web server's task uses the
  // library, and reading the flash must not hold up the frame.
  std::function<std::string(JsonVariantConst cmd, LibReply &r)> onLib;
  // Whether [client] may send this `lib` command now: "" or the error
  // code its reply gets (not welcomed: "hello"; adding with a PIN set and
  // not unlocked: "pin"). [now]: the client was heard.
  std::string libAllowed(int client, JsonVariantConst cmd, uint32_t now);
  // The same for a `show` command, which the box also runs without the lock
  // (showCommand's [locked]), and its reply.
  std::string showAllowed(int client, JsonVariantConst cmd, uint32_t now);
  void showReply(int client, JsonVariantConst id, const std::string &err);
  // The reply to a `lib` command, and libChanged to every client when it changed something.
  void libReply(int client, JsonVariantConst id, const std::string &err, const LibReply &r);
  // The library changed (an add, POST /api/lib): every client is told
  // {"t":"libChanged","rev":..,"makers":[...]}.
  void libChanged(uint32_t rev, const std::vector<std::string> &makers);

  // RDM on the DMX port (lib/rdm): {"t":"rdm","do":"find" / "identify" /
  // "set" / "get"}. "" or an error code; [body] a JSON object's text for the
  // reply ({"t":"rdm","id":...,<its fields>}: the list, for "get"). Not
  // set: `rdm` gets "busy". Run under the lock, as the other commands.
  std::function<std::string(JsonVariantConst cmd, std::string &body)> onRdm;
  // The RDM list or its progress changed: every client is told
  // {"t":"rdm",<body's fields>} (body: {"busy":..,"devices":[...]}).
  void rdmChanged(const std::string &body);

 private:
  struct Session {
    bool welcomed = false;
    uint32_t lastSeen = 0, lastPing = 0;
    bool live = true, audio = false, editing = false, unlocked = false, gotLive = false;
    bool missed = false;  // a change was left out (no memory): a snapshot is owed
    std::vector<int> dmx;
    std::string view;
  };

  std::map<uint16_t, LiveLevel> lastLive_;  // what the clients have of each playback (sendLive)
  int liveRepeat_ = 0;
  // the last pushes (rev, message), in order without a gap, for a resume
  std::deque<std::pair<uint32_t, std::string>> history_;
  size_t historyBytes_ = 0;
  uint32_t epoch_ = 0;
  void remember(uint32_t rev, const std::string &msg);
  void forget();
  bool room(size_t bytes) const;
  bool hasAttr(int slot, const char *attr) const;
  bool knownWithout(int slot, const char *a, const char *b) const;
  std::string withValue(const JsonDocument &head, const char *key, JsonVariantConst v, size_t &n) const;
  void reply(int client, JsonVariantConst id, const std::string &err, const std::string &field = "");
  // {"t":<type>,"id":..,<body's fields>} to [client] (or the error)
  void typedReply(int client, JsonVariantConst id, const std::string &err, const char *type, const std::string &body);
  void push(const std::string &path);
  void pushAll(const std::vector<std::string> &paths);
  void sendJson(int client, const JsonDocument &d);
  void broadcast(const JsonDocument &d);
  void snapshot(int client, const char *type = "snapshot");
  void editingChanged();

  std::string cmdSel(JsonVariantConst c);
  std::string cmdProg(JsonVariantConst c);
  std::string cmdProgrammer(const char *field, JsonVariantConst v);
  std::string cmdFx(JsonVariantConst c);
  std::string cmdCue(JsonVariantConst c);
  std::string cmdPos(JsonVariantConst c);
  std::string cmdPlayback(JsonVariantConst c);

  Sink &sink_;
  BoxInfo info_;
  StateStore state_;
  std::map<int, Session> sessions_;
  std::map<int, uint16_t> faders_, speeds_;
  bool editing_ = false;
  std::string pin_;
  int pinMisses_ = 0;
  uint32_t pinBlockedUntil_ = 0;
  bool guarded(const std::string &t, JsonVariantConst c) const;
};

}  // namespace wcue
