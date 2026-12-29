// node_core.h -- what a WCUE LED Node does with its matrix (WCUE_REQUIREMENTS.md
// 4.7 and 4.12, R60-R66b): the setup from the box (outputs, panels, ledmap,
// segments), the look per segment (effect, palette, colours, brightness,
// start time on the box's clock), and each frame: effects into the
// segments, segments onto the canvas (WLED's segment options and 1D-on-2D
// mapping), the canvas into wiring order, white mode, brightness, power
// limit (WLED's ABL) and gamma. Portable C++17: the node firmware, the PC
// node and the tests share it.

#pragma once

#include <ArduinoJson.h>
#include <stdint.h>

#include <string>
#include <vector>

#include "effect_runner.h"
#include "palette.h"

namespace wcue {

struct NodeOutput {
  int gpio = 0, clock = -1, count = 0, start = 0;  // clock: APA102's clock pin
  // WS2812B / WS2815 / WS2811 (and the older name WS281x): WS281x timing, RGB
  std::string type = "WS2812B", order = "GRB";
  bool rgbw() const { return type.find("RGBW") != std::string::npos || type == "SK6812 RGBW" || cct(); }
  bool cct() const { return type.find("CCT") != std::string::npos; }  // WS2805: R G B + warm + cold white
};

struct NodeSegment {
  int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
  int grouping = 1, spacing = 0, offset = 0, bri = 100;
  bool on = true, reverse = false, reverseY = false, mirror = false, mirrorY = false, transpose = false, freeze = false;
  std::string map1d = "pixels";
};

class NodeCore {
 public:
  // matrices/<n> of the show (WCUE_PROTOCOL.md 4). False when it isn't one.
  bool setup(JsonVariantConst m);
  bool ready() const { return w_ > 0 && h_ > 0; }
  // No matrix names this node any more: no outputs, nothing drawn.
  void clear();

  // The look of segment [seg] (1-based; 0 = every segment, a matrix patched
  // as one tile). [start]: box clock time the effect counts from.
  void look(int seg, const EffectLook &l, float bri, uint32_t start);
  // Own palettes (palettes/<id> of the show) for the looks.
  void ownPalettes(JsonVariantConst palettes);

  // Renders the frame for box clock time [boxNow]. While a pixel stream
  // comes in ([localNow] within 2.5 s of the last packet) the stream is
  // shown instead (R121).
  void render(uint32_t boxNow, uint32_t localNow = 0);

  // A pixel stream (DDP / Art-Net): RGB bytes from [byteOffset] in wiring
  // order, received at local time [now].
  void streamPixels(int byteOffset, const uint8_t *rgb, int len, uint32_t now);
  bool streaming(uint32_t now) const { return streamAt_ && now - streamAt_ < 2500; }
  // The first Art-Net universe of a stream in (setup "streamIn": {"universe": n});
  // -1 (no streamIn): Art-Net is not taken as pixels (the box's own DMX goes
  // out as Art-Net on the same network and would black the screen out).
  int streamUniverse() const { return streamUniverse_; }

  // The frame in wiring order: one 0xWWRRGGBB per LED (white mode,
  // brightness, power limit and gamma applied).
  const std::vector<uint32_t> &frame() const { return out_; }
  const std::vector<NodeOutput> &outputs() const { return outputs_; }
  int width() const { return w_; }
  int height() const { return h_; }
  // The estimated current of the last frame (mA) and whether ABL cut it.
  int currentMa() const { return ma_; }
  bool limited() const { return limited_; }

  // The live view (R108): the canvas scaled down to at most 1,024 pixels,
  // RGB bytes; [vw] x [vh].
  void view(std::vector<uint8_t> &rgb, int &vw, int &vh) const;

  // TEST (R105, MATRIX > TEST): [mode] "order" lights the pixels one by one
  // in wiring order, "corners" the 4 corners (red, green, blue, white),
  // "panels" each panel in turn (in data order, a colour each), "all" (the
  // default) order then corners; [ms] since the test started; false when
  // the test is over.
  bool test(uint32_t ms, const std::string &mode = "all");

  // Where canvas pixel (x, y) is in the wiring (-1: no LED).
  int wiring(int x, int y) const;

 private:
  struct Seg {
    NodeSegment s;
    EffectLook look;
    float bri = 0;
    uint32_t start = 0;
    bool hasLook = false;
    bool is2d = false;  // twoD(), worked out once a frame
    int map = 0;        // map1d: 0 pixels, 1 bar, 2 arc, 3 corner, 4 pinwheel
    EffectRunner runner;
    std::vector<uint32_t> px;   // 0xWWRRGGBB (8 bits: a node holds thousands of pixels)
  };
  int virtualLength(const Seg &g) const;
  int wiringOf(int x, int y) const;  // wiring() worked out (setup fills wire_ with it)
  bool twoD(const Seg &g) const;  // a 2D effect on a 2D segment: drawn as a picture
  void place(const Seg &g, std::vector<uint32_t> &canvas) const;

  int w_ = 0, h_ = 0, pw_ = 16, ph_ = 16, cols_ = 1, rows_ = 1;
  std::string corner_ = "tl", white_ = "accurate";
  bool vertical_ = false, serpentine_ = false, gamma_ = true;
  int maPerLed_ = 55, maxMa_ = 5000, ma_ = 0;
  bool limited_ = false;
  std::vector<int> ledmap_;
  std::vector<int> gapMap_;
  std::vector<int> wire_;      // wiring() of every canvas pixel, row by row
  std::vector<uint8_t> rgbw_;  // per LED: its output has a white channel
  int whiteMode_ = 0;          // white_: 0 accurate, 1 brighter / dual, 2 max, 3 none
  float bri_ = 1;  // R104: place in wiring order -> LED (-1: none / dark)
  std::vector<NodeOutput> outputs_;
  std::vector<Seg> segs_;
  std::vector<uint32_t> canvas_;  // 0xWWRRGGBB, row by row
  std::vector<uint32_t> out_;
  Palettes pal_;
  int total_ = 0;
  std::vector<uint8_t> stream_;
  uint32_t streamAt_ = 0;
  int streamUniverse_ = -1;
};

}  // namespace wcue
