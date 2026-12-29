// show_engine.h -- the WCUE LED Box's engine (WCUE_REQUIREMENTS.md 4.2-4.5, 4.8,
// 4.13): playbacks with cue lists, fades, delays and follows; HTP intensity
// and LTP for the rest; the programmer on top while EDIT is open; colour
// mixing per fixture (RGB / W / A / UV / CMY / wheel); palettes spread over
// groups; FX; EFFECTS on the heads and cells; DMX out of up to 4 universes.
//
// It reads the show from the protocol's state (StateStore) and writes the
// playbacks' live state back through [change]. Portable C++17: time is
// passed in (ms), so the box, the PC build and the tests run the same code.

#pragma once

#include <ArduinoJson.h>
#include <stdint.h>

#include <functional>
#include <algorithm>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "effect_runner.h"
#include "fx.h"
#include "palette.h"
#include "proto.h"
#include "state.h"

namespace wcue {

constexpr int kUniverses = 4;

class Engine {
 public:
  using ChangeFn = std::function<void(const std::string &path, JsonVariantConst v)>;
  Engine(StateStore &state, ChangeFn change);

  // Wires the engine into the protocol's hooks (commands, faders, edit,
  // state changes).
  void attach(Protocol &p);

  // Commands it handles: pb, blackout, colour, palette, effect. True when
  // handled; [err] is "" or an error code.
  bool command(const std::string &t, JsonVariantConst c, uint32_t now, std::string &err);
  void fader(int pb, uint8_t kind, uint16_t v);

  // R82: what plays survives a restart. The playbacks running (not fading
  // out, not flashed) with their cue in GO order, the faders, the speed
  // knobs and blackout; resume() starts them again with the cue's own fade.
  struct Resume {
    std::vector<std::pair<int, int>> cues;  // playback, cue
    std::map<int, uint16_t> faders, knobs;
    bool blackout = false;
  };
  Resume resumeState() const;
  void resume(const Resume &r, uint32_t now);
  // PROPS > "On at start": what plays after a power-on instead of [last], when
  // the show has such playbacks: only those, from their first cue, at full
  // fader and normal speed, no blackout. The other faders stay as they were.
  // [last] itself when the show has none. Flash / Solo never start by themselves.
  Resume startLook(Resume last);
  // Counts what was changed by hand (GO, RELEASE, a fader, blackout, another
  // show), not the cues that follow by themselves: when to save resumeState.
  uint32_t liveEdits() const { return liveEdits_; }

  // The box's sound (R15, R74): level 0..1, 16 bands 0..1, a beat now.
  // Playbacks that listen (PROPS > SOUND) GO on beats or take their fader /
  // speed from the level; the sound effects get it too.
  struct Audio {
    float level = 0;
    float bands[16] = {};
    bool beat = false;
    float peakHz = 0;
  };
  void audio(const Audio &a, uint32_t now);
  void setEditing(bool on) { editing_ = on; }
  // A part of the state changed ("" = everything, after a new show).
  void dirty(const std::string &path);

  // Follows, waits, fade ends: call every frame before render().
  void tick(uint32_t now);
  // The DMX frame of every universe at [now].
  void render(uint32_t now, uint8_t dmx[kUniverses][512]);
  // The playbacks' fast state for the 0x02 frame.
  std::vector<LiveLevel> live(uint32_t now) const;

  // For the tests: the last rendered value of [attr] of fixture [slot]
  // (0-65535, before the DMX scaling), -1 when it has none.
  int valueOf(int slot, const std::string &attr) const;

  // What each matrix tile (PATCH AS) shows after the last frame: the effect
  // (or "palette" for a still palette, "solid" for one colour), its
  // brightness, and the box clock time the effect counts from (R63, R64).
  struct MatrixLook {
    int matrix = 0, seg = 0;  // seg 0: the whole matrix
    EffectLook look;
    float bri = 0;
    uint32_t start = 0;
  };
  const std::map<int, MatrixLook> &matrixLooks() const { return mlooks_; }

 private:
  using Vals = std::map<std::string, float>;  // attribute -> 0..65535

  struct WheelSet {
    std::string name;
    float v;  // 0..65535
    bool hasRgb = false;
    Colour c;
  };
  struct Fix {
    int slot = 0, univ = 1, addr = 1, cells = 1;
    std::vector<std::pair<std::string, int>> chans;  // per channel: attr ("" none, "x.fine"), cell
    std::map<std::string, float> defaults;
    std::map<std::string, float> idle;  // a frame's start: every channel attribute 0, pan / tilt centre, the defaults
    std::map<std::string, std::vector<WheelSet>> sets;
    std::set<std::string> jump;  // lamp on / off, reset: never faded (a fade would pass through them)
    bool hasDimmer = false, virt = false, invPan = false, invTilt = false, swapPT = false;
    bool rgb = false, cmy = false, w = false, wwcw = false, amber = false, uv = false;
    int matrix = 0, seg = 0;  // a matrix tile: no DMX, its look goes to the node
    int pw = 0, ph = 0;       // a matrix tile: its size in pixels
    int lw = 1, lh = 1;       // a matrix tile in LAYOUT: its size in layout cells (R110)
    bool placed = false;      // LAYOUT: where its cells are (2D effects, R67)
    int lx = 0, ly = 0, rot = 0;
    bool flip = false;
    void cellAt(int c, int &x, int &y) const;
    std::string whiteMode = "accurate";
    std::map<std::string, float> cal;  // R46: emitter strength 0..1 (ColorAdd_R ...)
    bool amberFromColour = true;
    bool has(const std::string &a) const;
  };
  struct FxLayer {
    std::string kind, fx, from, attr;
    float size = 1, phase = 0;
    uint16_t speed = 32768;
    int pal = 0;
    bool smooth = false;
    bool ccw = false;
    std::string dir = "fwd";      // colour / intensity / beam FX: fwd, back, out (from the middle)
    float fade = 0, depth = 1;    // colour / beam FX: crossfade at each step; colour depth (saturation)
    float width = 1, height = 1;  // position FX: the figure's width and height
    int count = 3;                // colour STEPS / FADE: how many colours (2-8)  // position FX: the other way round (POSITIONS > Direction)
    std::vector<int> fixtures;
    std::map<int, float> offsets;  // a fixture's own place in the cycle (0-1), as the LPU keeps it (imported shows)
    // an FX from Classic / an LPU: its own waveform, size and speed byte, run
    // with the LPU's maths (lpd/DMX_ENGINE.md 4-7, the LPD-1's engine)
    int lpuWave = 0, lpuSpeed = 0, lpuSize = 0;
    std::vector<float> slots;  // beam steps: the levels to step through
  };
  struct Look {  // a cue's content, or the programmer's
    std::map<int, Vals> values;
    std::vector<FxLayer> fx;
    bool palette = false;
    int palId = 0;
    std::string spread = "group";
    std::vector<std::vector<int>> parts;
    bool effect = false;
    bool effLayout = true;  // EFFECTS > use LAYOUT positions: a 2D effect over the layout
    EffectLook eff;
    std::vector<int> effFixtures;
    Colour slots[3];
    bool slotEmpty[3] = {false, false, false};  // emptied: black, and the FX from C1 C2 C3 skip it
    bool wheelMatch = false;
    // R14: fade times per attribute group (intensity, colour, position,
    // beam) where a cue has them; the cue's own times otherwise
    std::map<std::string, uint32_t> fades, delays;
    bool touches(int slot) const;
  };
  struct Cue {
    Look look;
    int number = 0;
    uint32_t fade = 0, delay = 0, wait = 0;
    std::string cond = "halt";
  };
  struct Pb {
    std::vector<Cue> cues;
    std::string go = "go", repeat = "loop";
    bool background = false, exclusive = false;
    bool start = false;  // PROPS > On at start
    int group = 0;  // 1-10 (or higher): a colour group, one on at a time (0: none)
    float intensity = 1;
    float speed = 0;  // PROPS > Speed: -1..1 (x 1/4 .. x 4), on top of the knob
    // R15: PROPS > SOUND
    std::string listen = "off", band = "all", drives = "go";
    float sens = 0.6f;
    // "htp": every attribute HTP against the other playbacks, as the LPU (shows
    // imported from Classic / an LPU); else LTP (the later playback wins)
    bool htp = false;
  };
  struct Run {  // a playback's live state
    bool running = false, releasing = false, flashing = false, flashStarted = false;
    int cue = 0, dir = 1;  // 1-based
    uint32_t start = 0, relStart = 0, relFade = 0, fxT0 = 0, order = 0;
    uint32_t lastTick = 0;  // follow / wait cues: the knob scales the cue clock (start moves)
    double fxClock = 0;     // the FX clock in s since GO, the knob scaling it as it runs (no jump)
    uint32_t fxLast = 0;
    float shift = 0;        //   ms not yet moved
    bool doneFollow = false;
    std::map<int, Vals> from;        // LTP values at GO, per slot
    std::map<int, float> dimFrom;    // this playback's intensity per slot at GO
    std::map<int, float> dimNow;     // and now (the next GO fades from here)
    // an LPU show: what this playback gives now (before the merge), and what
    // the last cue gave that the new one does not (it fades out to idle)
    std::map<int, Vals> cur, fadeOut;
    std::map<int, float> memory;     // an LPU show: the intensity of the cue it was on (the next GO fades from it)
    bool pushedRunning = false, pushedFlash = false, pushedReleasing = false;
    int pushedCue = -1;
  };
  struct Out {  // one fixture while a frame is built
    Vals v;
    std::vector<Vals> cell;
    float dim = 0;
    bool dimSet = false;
    std::vector<std::string> fromPb;  // the attributes a playback set this frame (HTP; a few, no set: no allocation each frame)
    bool from(const std::string &a) const { return std::find(fromPb.begin(), fromPb.end(), a) != fromPb.end(); }
  };

  void compile();
  void compileFixtures();
  void compileLook(JsonVariantConst j, Look &l);
  void compileProgrammer();
  void compilePlaybacks();
  void compilePb(int n);
  Colour colourOf(JsonVariantConst j) const;

  std::string cmdPlayback(JsonVariantConst c, uint32_t now);
  std::string cmdColour(JsonVariantConst c);
  std::string cmdPalette(JsonVariantConst c);
  std::string cmdEffect(JsonVariantConst c);

  void startCue(int pb, int cue, uint32_t now, uint32_t fadeOverride = UINT32_MAX);
  void next(int pb, int dir, uint32_t now);
  void release(int pb, uint32_t now, bool instant);
  void pushLive(int pb);
  float progress(const Run &r, const Cue &q, uint32_t now) const;

  void mix(const Fix &f, const Colour &c, Vals &out, bool wheelMatch) const;
  void applyLook(const Look &l, std::map<int, Out> &outs, float p, Run *run, uint32_t now, float fxTime,
                 float master, const std::string &layer, bool htp = false);
  void applyFx(const Look &l, std::map<int, Out> &outs, uint32_t now, float fxTime, float master = 1);
  void applyLpuFx(const FxLayer &x, std::map<int, Out> &outs, float fxTime, float master);
  void colourTo(const Fix &f, Out &o, int cell, const Colour &c, bool wheelMatch);
  Colour colourNow(const Fix &f, const Out &o, int cell) const;
  float fader01(int pb) const;
  float speedFactor(int pb) const;
  float cueFactor(int pb) const;  // follow / wait cues: the knob as the LPU
  float lpuKnob(int pb) const;    // an LPU show's FX: the knob as the LPU / LPD-1

  StateStore &st_;
  ChangeFn change_;
  bool dirtyFix_ = true, dirtyProg_ = true, dirtyPb_ = true, dirtyPal_ = true;
  bool dirtyPbAll_ = true;       // every playback compiled again
  bool stopAll_ = false;         // a new show: stop every playback
  std::set<int> dirtyPbIds_;     // or only these
  bool editing_ = false;
  std::map<int, Fix> fix_;
  std::map<int, Pb> pbs_;
  std::map<int, Run> run_;
  Look prog_;
  uint32_t progFxT0_ = 0;
  std::string progFxKey_;
  std::map<int, uint16_t> faders_, knobs_;
  std::map<int, float> soundFader_, soundKnob_;  // from the sound, per playback (R15)
  std::map<int, uint32_t> lastBeatGo_;
  uint32_t audioAt_ = 0;
  float fadeOf(const Run &r, const Cue &q, const std::string &group, uint32_t now) const;
  uint32_t orderCount_ = 0;
  uint32_t liveEdits_ = 0;
  Palettes pal_;
  std::map<int, Vals> lastLtp_;  // the merged values of the last frame
  std::map<int, Out> lastOut_, frame_;  // the last frame; the one being built (kept: its maps are reused, not allocated each frame)
  void resetOut(const Fix &f, Out &o);
  std::map<std::string, EffectRunner> runners_;  // per look layer ("prog", "pb<n>")
  std::map<int, MatrixLook> mlooks_;
};

}  // namespace wcue
