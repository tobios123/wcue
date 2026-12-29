// node_hub.h -- the box's side of its WCUE LED Nodes (WCUE_PROTOCOL.md 9):
// nodes connect to ws://<box>/node and say hello; the hub sends each one the
// setup of the matrix that names it (matrices/<n>/node), the show's own
// palettes, and the look of every segment as the engine works it out
// (Engine::matrixLooks), only when it changes. It answers the node's clock
// pings (box time), keeps nodes/<id> in the state (online, fps, offset,
// current, firmware), asks for the live view while a client watches that
// matrix and passes the frames on (R108), and starts IDENTIFY / TEST.

#pragma once

#include <ArduinoJson.h>
#include <stdint.h>

#include <map>
#include <string>

#include "proto.h"
#include "show_engine.h"

namespace wcue {

class NodeHub {
 public:
  NodeHub(Protocol &proto, Engine &engine, Sink &sink) : p_(proto), e_(engine), sink_(sink) {}

  // Node connections (one id per WebSocket on /node).
  void opened(int conn, uint32_t now);
  void closed(int conn);
  void onText(int conn, const char *data, size_t n, uint32_t now);
  void onBinary(int conn, const uint8_t *data, size_t n);

  // Every frame, after Engine::render: setups, looks, view requests, drops.
  void tick(uint32_t now);

  // `box` commands for nodes: identify (node or matrix), test (matrix).
  // True when it was one; [err] "" or a code.
  // The time of day (from an app), to every node once a minute and to a new one.
  void clock(uint32_t epoch, int tzMinutes, uint32_t now);
  bool command(JsonVariantConst c, std::string &err);

  int count() const { return (int)nodes_.size(); }

 private:
  struct Node {
    std::string id, fw;
    bool hello = false, view = false;
    bool setupDone = false;  // a setup went out on this connection (also "no matrix": the node clears)
    int matrix = 0;
    std::string setupSent, palSent;
    std::map<int, std::string> lookSent;
    uint32_t lastSeen = 0, lastPing = 0;
  };
  void send(int conn, const JsonDocument &d);
  void status(const Node &n, bool online, JsonVariantConst extra = JsonVariantConst());
  int matrixOf(const std::string &id) const;

  Protocol &p_;
  Engine &e_;
  Sink &sink_;
  std::map<int, Node> nodes_;
};

}  // namespace wcue
