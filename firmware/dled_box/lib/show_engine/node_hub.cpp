// node_hub.cpp -- see node_hub.h.

#include "node_hub.h"

#include <cmath>
#include <cstdlib>

namespace dled {

namespace {
int c8(float v) { return v <= 0 ? 0 : v >= 1 ? 255 : (int)std::lround(v * 255.f); }
}  // namespace

void NodeHub::send(int conn, const JsonDocument &d) {
  std::string out;
  serializeJson(d, out);
  sink_.text(conn, out);
}

void NodeHub::opened(int conn, uint32_t now) {
  Node n;
  n.lastSeen = n.lastPing = now;
  nodes_[conn] = n;
}

void NodeHub::closed(int conn) {
  auto it = nodes_.find(conn);
  if (it == nodes_.end()) return;
  if (it->second.hello) status(it->second, false);
  nodes_.erase(it);
}

int NodeHub::matrixOf(const std::string &id) const {
  for (JsonPairConst kv : p_.state().get("matrices").as<JsonObjectConst>())
    if (id == (kv.value()["node"] | "")) return std::atoi(kv.key().c_str());
  return 0;
}

void NodeHub::status(const Node &n, bool online, JsonVariantConst extra) {
  JsonDocument d;
  for (JsonPairConst kv : extra.as<JsonObjectConst>()) d[kv.key()] = kv.value();
  d["online"] = online;
  if (!n.fw.empty()) d["fw"] = n.fw;
  d["matrix"] = n.matrix;
  p_.change("nodes/" + n.id, d.as<JsonVariantConst>());
}

void NodeHub::onText(int conn, const char *data, size_t len, uint32_t now) {
  auto it = nodes_.find(conn);
  if (it == nodes_.end()) return;
  Node &n = it->second;
  n.lastSeen = now;
  JsonDocument m;
  if (deserializeJson(m, data, len)) return;
  std::string t = m["t"] | "";
  if (t == "node_hello") {
    n.id = m["id"] | "";
    if (n.id.empty() || n.id.size() > 32) {
      sink_.close(conn);
      return;
    }
    n.fw = m["fw"] | "";
    n.hello = true;
    n.matrix = matrixOf(n.id);
    JsonDocument w;
    w["t"] = "welcome";
    w["box"] = now;
    send(conn, w);
    status(n, true);
  } else if (t == "time") {  // the node's clock ping: the box's time back
    JsonDocument r;
    r["t"] = "time";
    r["t0"] = m["t0"];
    r["box"] = now;
    send(conn, r);
  } else if (t == "stat" && n.hello) {  // fps, offset, current, every few seconds
    JsonDocument s;
    for (const char *k : {"fps", "offset", "ma", "limited", "ip", "leds", "link", "ms", "avgMs", "outMs", "heap", "audio"})
      if (!m[k].isNull()) s[k] = m[k];
    status(n, true, s.as<JsonVariantConst>());
  } else if (t == "pong") {
  }
}

void NodeHub::onBinary(int conn, const uint8_t *data, size_t n) {
  auto it = nodes_.find(conn);
  if (it == nodes_.end() || n < 4 || data[0] != kView) return;
  p_.sendView("matrices/" + std::to_string(data[1]), data, n);
}

void NodeHub::clock(uint32_t epoch, int tz, uint32_t now) {
  static uint32_t last = 0;
  static size_t told = 0;
  if (told == nodes_.size() && (int32_t)(now - last) < 60000) return;
  last = now;
  told = nodes_.size();
  JsonDocument d;
  d["t"] = "clock";
  d["epoch"] = epoch;
  d["tz"] = tz;
  for (auto &kv : nodes_)
    if (kv.second.hello) send(kv.first, d);
}

bool NodeHub::command(JsonVariantConst c, std::string &err) {
  std::string what = c["do"] | "";
  if (what == "forget") {  // OPTIONS > BOX & NODES: a node that is gone for good
    std::string id = c["node"] | "";
    for (auto &kv : nodes_)
      if (kv.second.hello && kv.second.id == id) return err = "value", true;  // still online
    if (id.empty() || p_.state().get("nodes/" + id).isNull()) return err = "path", true;
    p_.remove("nodes/" + id);
    err = "";
    return true;
  }
  if (what != "identify" && what != "test") return false;
  std::string node = c["node"] | "";
  int matrix = c["matrix"] | 0;
  if (node.empty() && !matrix) return false;  // the box itself
  err = "path";
  for (auto &kv : nodes_) {
    Node &n = kv.second;
    if (!n.hello || (!node.empty() && n.id != node) || (matrix && n.matrix != matrix)) continue;
    JsonDocument d;
    d["t"] = what;  // identify: the node blinks; test: MATRIX > TEST
    if (!c["mode"].isNull()) d["mode"] = c["mode"];
    send(kv.first, d);
    err = "";
  }
  return true;
}

void NodeHub::tick(uint32_t now) {
  std::string pal;
  serializeJson(p_.state().get("palettes"), pal);
  const auto &looks = e_.matrixLooks();
  std::vector<int> drop;
  for (auto &kv : nodes_) {
    int conn = kv.first;
    Node &n = kv.second;
    if ((int32_t)(now - n.lastSeen) > (int32_t)kDropAfterMs) {
      drop.push_back(conn);
      continue;
    }
    if ((int32_t)(now - n.lastPing) >= (int32_t)kPingEveryMs) {
      n.lastPing = now;
      sink_.text(conn, "{\"t\":\"ping\"}");
    }
    if (!n.hello) continue;
    // the matrix that names this node, and its setup
    int matrix = matrixOf(n.id);
    std::string setup;
    if (matrix) serializeJson(p_.state().get("matrices/" + std::to_string(matrix)), setup);
    if (!n.setupDone || matrix != n.matrix || setup != n.setupSent) {
      n.setupDone = true;
      n.matrix = matrix;
      n.setupSent = setup;
      n.lookSent.clear();
      JsonDocument d;
      d["t"] = "setup";
      d["matrix"] = matrix;
      if (matrix) d["m"].set(p_.state().get("matrices/" + std::to_string(matrix)));
      send(conn, d);
      status(n, true);
    }
    if (!matrix) continue;
    if (pal != n.palSent) {
      n.palSent = pal;
      JsonDocument d;
      d["t"] = "palettes";
      d["own"].set(p_.state().get("palettes"));
      send(conn, d);
    }
    // the looks of this matrix's tiles
    for (auto &lk : looks) {
      const Engine::MatrixLook &m = lk.second;
      if (m.matrix != matrix) continue;
      JsonDocument d;
      d["t"] = "look";
      d["seg"] = m.seg;
      d["fx"] = m.look.fx;
      d["sx"] = m.look.sx;
      d["ix"] = m.look.ix;
      d["c1"] = m.look.c1;
      d["c2"] = m.look.c2;
      d["c3"] = m.look.c3;
      d["o1"] = m.look.o1;
      d["o2"] = m.look.o2;
      d["o3"] = m.look.o3;
      if (!m.look.text.empty()) d["text"] = m.look.text;
      if (m.look.cw > 0) {  // R110: its part of the layout's canvas
        JsonArray cv = d["canvas"].to<JsonArray>();
        for (int v : {m.look.cw, m.look.ch, m.look.ox, m.look.oy, m.look.ow, m.look.oh}) cv.add(v);
      }
      d["pal"] = m.look.pal;
      JsonArray cols = d["cols"].to<JsonArray>();
      for (const Colour &c : m.look.cols) {
        JsonArray a = cols.add<JsonArray>();
        a.add(c8(c.r)), a.add(c8(c.g)), a.add(c8(c.b)), a.add(c8(c.w));
      }
      d["bri"] = c8(m.bri);
      d["start"] = m.start;
      std::string out;
      serializeJson(d, out);
      std::string &sent = n.lookSent[m.seg];
      if (out != sent) {
        sent = out;
        sink_.text(conn, out);
      }
    }
    // the live view while someone watches this matrix
    bool want = p_.wantsView("matrices/" + std::to_string(matrix));
    if (want != n.view) {
      n.view = want;
      JsonDocument d;
      d["t"] = "view";
      d["on"] = want;
      send(conn, d);
    }
  }
  for (int c : drop) {
    closed(c);
    sink_.close(c);
  }
}

}  // namespace dled
