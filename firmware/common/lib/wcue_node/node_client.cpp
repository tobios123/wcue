// node_client.cpp -- see node_client.h.

#include "node_client.h"

#include <ArduinoJson.h>

#include <cstdio>

namespace wled {
extern uint32_t localTime;  // wled_segment.cpp: the clock effects
}

namespace wcue {

static float f8(JsonVariantConst v) { return (v | 0) / 255.f; }

void NodeClient::connected(uint32_t now) {
  connected_ = true;
  bestRtt_ = 0xFFFFFFFF;
  JsonDocument d;
  d["t"] = "node_hello";
  d["id"] = id_;
  d["fw"] = fw_;
  std::string out;
  serializeJson(d, out);
  link_.text(out);
  lastPing_ = 0;  // a clock ping at the next frame
  (void)now;
}

void NodeClient::onText(const char *data, size_t n, uint32_t now) {
  JsonDocument m;
  if (deserializeJson(m, data, n)) return;
  std::string t = m["t"] | "";
  if (t == "ping") {
    send("{\"t\":\"pong\"}");
  } else if (t == "time") {  // our ping back with the box's time
    uint32_t t0 = m["t0"] | 0, box = m["box"] | 0;
    uint32_t rtt = now - t0;
    // the shortest round trip gives the best offset; it slowly ages so a
    // changed network is followed
    if (rtt <= bestRtt_ + 2) {
      bestRtt_ = rtt;
      offset_ = (int32_t)(box + rtt / 2 - now);
    } else {
      bestRtt_ += 1;
    }
  } else if (t == "welcome") {
    offset_ = (int32_t)((m["box"] | 0) - now);
  } else if (t == "setup") {
    matrix_ = m["matrix"] | 0;
    if (matrix_) core_.setup(m["m"]);
    else core_.clear();  // the matrix was removed or given to another node
  } else if (t == "palettes") {
    core_.ownPalettes(m["own"]);
  } else if (t == "look") {
    EffectLook l;
    l.fx = m["fx"] | "solid";
    l.sx = m["sx"] | 128;
    l.ix = m["ix"] | 128;
    l.c1 = m["c1"] | 128;
    l.c2 = m["c2"] | 128;
    l.c3 = m["c3"] | 16;
    l.o1 = m["o1"] | false;
    l.o2 = m["o2"] | false;
    l.o3 = m["o3"] | false;
    l.text = m["text"] | "";
    JsonVariantConst cv = m["canvas"];  // R110: the part of the layout's canvas
    if (cv.size() == 6) {
      l.cw = cv[0] | 0, l.ch = cv[1] | 0, l.ox = cv[2] | 0, l.oy = cv[3] | 0, l.ow = cv[4] | 0, l.oh = cv[5] | 0;
    }
    l.pal = m["pal"] | 0;
    for (int i = 0; i < 3; i++) {
      JsonVariantConst c = m["cols"][i];
      l.cols[i].r = f8(c[0]), l.cols[i].g = f8(c[1]), l.cols[i].b = f8(c[2]), l.cols[i].w = f8(c[3]);
    }
    core_.look(m["seg"] | 0, l, f8(m["bri"]), m["start"] | 0);
  } else if (t == "clock") {  // the time of day, from the box (Scrolling Text #TIME)
    clockEpoch_ = (m["epoch"] | 0u) + (int32_t)(m["tz"] | 0) * 60;
    clockAt_ = now;
  } else if (t == "view") {
    view_ = m["on"] | false;
  } else if (t == "identify") {
    identifyUntil_ = now + 3000;
  } else if (t == "test") {  // MATRIX > TEST: mode order / corners / panels / all, or off
    testMode_ = m["mode"] | "all";
    testing_ = testMode_ != "off";
    testStart_ = now;
  }
}

void NodeClient::frame(uint32_t now) {
  if (connected_ && (int32_t)(now - lastPing_) >= 2000) {  // the clock, every 2 s
    lastPing_ = now;
    char b[48];
    std::snprintf(b, sizeof b, "{\"t\":\"time\",\"t0\":%lu}", (unsigned long)now);
    send(b);
  }
  frames_++;
  if ((int32_t)(now - fpsAt_) >= 1000) {
    fps_ = frames_;
    frames_ = 0;
    fpsAt_ = now;
  }
  if (connected_ && (int32_t)(now - lastStat_) >= 2000) {
    lastStat_ = now;
    JsonDocument d;
    d["t"] = "stat";
    d["fps"] = fps_;
    d["offset"] = offset_;
    d["ma"] = core_.currentMa();
    d["limited"] = core_.limited();
    d["leds"] = (int)core_.frame().size();
    if (!ip.empty()) d["ip"] = ip;
    if (!link.empty()) d["link"] = link;
    d["ms"] = (workMax_ + 500) / 1000;
    d["outMs"] = (outMax_ + 500) / 1000;  // of it: the LED output
    d["avgMs"] = workN_ ? (int)(workSum_ / workN_ / 100) / 10.0 : 0;  // a frame on average
    workMax_ = outMax_ = workSum_ = workN_ = 0;
    if (heapFree) d["heap"] = heapFree;
    d["audio"] = audioAt && now - audioAt < 1000;  // the box's sound comes in (R74)
    std::string out;
    serializeJson(d, out);
    link_.text(out);
  }
  if (clockEpoch_) wled::localTime = clockEpoch_ + (now - clockAt_) / 1000;
  if (testing_) {
    testing_ = core_.test(now - testStart_, testMode_);
  } else {
    core_.render(boxNow(now), now);
  }
  if (now < identifyUntil_) {  // IDENTIFY: everything blinks white
    bool on = ((identifyUntil_ - now) / 250) % 2;
    core_.test(0);  // clears the frame
    if (on) {
      std::vector<uint32_t> &f = const_cast<std::vector<uint32_t> &>(core_.frame());
      for (uint32_t &p : f) p = 0x00808080;
    }
  }
  if (connected_ && view_ && matrix_ && (int32_t)(now - lastView_) >= 100) {  // the live view, 10 / s
    lastView_ = now;
    std::vector<uint8_t> rgb;
    int w, h;
    core_.view(rgb, w, h);
    std::vector<uint8_t> b(4 + rgb.size());
    b[0] = 0x04, b[1] = (uint8_t)matrix_, b[2] = (uint8_t)w, b[3] = (uint8_t)h;
    std::copy(rgb.begin(), rgb.end(), b.begin() + 4);
    link_.binary(b.data(), b.size());
  }
}

}  // namespace wcue
