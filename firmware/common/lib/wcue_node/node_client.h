// node_client.h -- a WCUE LED Node's conversation with its box over
// ws://<box>/node (WCUE_PROTOCOL.md 9): hello, setup, looks, own palettes,
// the clock (ping with the box's time, the best round trip wins), stats,
// live view frames, IDENTIFY and TEST. Drives a NodeCore. Portable: the
// ESP32 firmware and the PC node give it their WebSocket.

#pragma once

#include <stdint.h>

#include <string>
#include <vector>

#include "node_core.h"

namespace wcue {

class NodeClient {
 public:
  struct Link {
    virtual ~Link() = default;
    virtual void text(const std::string &msg) = 0;
    virtual void binary(const uint8_t *data, size_t n) = 0;
  };
  NodeClient(Link &link, std::string id, std::string fw) : link_(link), id_(std::move(id)), fw_(std::move(fw)) {}

  // The WebSocket to the box opened / closed. The node keeps its last look
  // (and keeps playing it on its own clock) while the box is away (R60d).
  void connected(uint32_t now);
  void disconnected() { connected_ = false; }
  bool isConnected() const { return connected_; }
  void onText(const char *data, size_t n, uint32_t now);

  // One frame at local time [now] (ms): clock pings, stats, the picture
  // (or IDENTIFY / TEST), the live view. Then send core().frame() out.
  void frame(uint32_t now);

  NodeCore &core() { return core_; }
  uint32_t boxNow(uint32_t now) const { return now + offset_; }
  int matrix() const { return matrix_; }
  int fps() const { return fps_; }
  // Extra fields for the stats (the IP address, ...).
  std::string ip;
  std::string link;  // "cable" or "Wi-Fi" (OPTIONS > BOX & NODES)
  // The board's own numbers for the stats: a frame's work (render and
  // output) in us, the free heap in bytes; the worst of each 2 s goes out.
  void work(uint32_t us, uint32_t outUs) {
    workSum_ += us, workN_++;
    if (us > workMax_) workMax_ = us;
    if (outUs > outMax_) outMax_ = outUs;
  }
  uint32_t heapFree = 0;
  uint32_t audioAt = 0;  // local time of the box's last audio packet (0: none yet)

 private:
  void send(const char *json) { link_.text(json); }

  Link &link_;
  std::string id_, fw_;
  NodeCore core_;
  bool connected_ = false, view_ = false;
  int matrix_ = 0, fps_ = 0, frames_ = 0;
  int32_t offset_ = 0;
  uint32_t bestRtt_ = 0xFFFFFFFF;
  uint32_t lastPing_ = 0, lastStat_ = 0, lastView_ = 0, fpsAt_ = 0, workMax_ = 0, outMax_ = 0, workSum_ = 0, workN_ = 0;
  uint32_t identifyUntil_ = 0, testStart_ = 0;
  bool testing_ = false;
  std::string testMode_ = "all";
  uint32_t clockEpoch_ = 0, clockAt_ = 0;  // local time of day, from the box
};

}  // namespace wcue
