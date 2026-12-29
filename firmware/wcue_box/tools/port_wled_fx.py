"""Ports WLED's effects into WCUE LED's effect library (R66, R67b): wled00/FX.cpp
(1D, 2D and sound effects; not the particle system ones), WLED's 2D drawing
functions (FX_2Dfcn.cpp), plus the math, colour and simulated-sound helpers
they use from util.cpp and colors.cpp, nearly unchanged. They run on WCUE LED's WLED layer (wled_compat.h).
The ported files keep WLED's licence notice (EUPL-1.2, combined work under
GPL-3.0, WCUE_REQUIREMENTS.md 4.15).

    python tools/port_wled_fx.py <WLED wled00 folder>

Writes ../common/lib/wcue_fx/wled_effects.cpp and wled_util.cpp.
"""

import os
import shutil
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "..", "common", "lib", "wcue_fx")

# effects that need more of WLED than a segment (other segments, files,
# fonts, the particle system) or are left for later
SKIP_EFFECTS = {"mode_copy_segment", "mode_image"}

# Effects taken from the soulmatelights gallery state no licence there; the
# owner decided (2026-11-11) to include them anyway (WCUE_REQUIREMENTS.md
# 4.15). Set to True to leave them out again.
SKIP_GALLERY = False
GALLERY = "soulmatelights"

HEADER = """// {name} -- PORTED FROM WLED (https://github.com/wled/WLED), {src},
// by tools/port_wled_fx.py. Do not edit: change the port script or the
// WLED layer (wled_compat.h) instead.
//
// Original notice of WLED's FX.cpp:
//   Copyright (c) 2016  Harm Aldick
//   Licensed under the EUPL v. 1.2 or later
//   Adapted from code originally licensed under the MIT license
//   Modified heavily for WLED
// WLED is licensed under the EUPL v. 1.2 or later; parts derived from FastLED
// are MIT. WCUE LED distributes the combined work under GPL-3.0 (EUPL-1.2's
// compatibility clause; WCUE_REQUIREMENTS.md 4.15).

#include "wled_compat.h"

"""


def functions(src, names):
    """The full definitions of the named top-level functions in [src]."""
    out = []
    for name in names:
        m = re.search(r"^[^\n;{}]*?\b" + re.escape(name) + r"\s*\([^;{]*\)\s*(const\s*)?\{", src, re.M)
        if not m:
            raise SystemExit(f"not found: {name}")
        i, depth = m.end(), 1
        while depth:
            depth += {"{": 1, "}": -1}.get(src[i], 0)
            i += 1
        out.append(src[m.start():i])
    return "\n\n".join(out)


def span(src, start, last_fn):
    """From the line starting with [start] to the end of the function whose
    definition starts with [last_fn]."""
    a = src.index("\n" + start) + 1
    m = src.index("\n" + last_fn, a - 1) + 1
    i = src.index("{", m) + 1
    depth = 1
    while depth:
        depth += {"{": 1, "}": -1}.get(src[i], 0)
        i += 1
    return src[a:i]


# no file system for fonts: a file that never opens
FONT_NO_FILES = """namespace {
struct NoFile {
  explicit operator bool() const { return false; }
  size_t read(uint8_t *, size_t) { return 0; }
  bool seek(uint32_t) { return false; }
  void close() {}
};
struct NoFs {
  NoFile open(const char *, const char *) { return NoFile(); }
} WLED_FS;
}  // namespace

"""


def main(wled):
    fx = open(os.path.join(wled, "FX.cpp"), encoding="utf-8").read().split("\n")
    # from the helper functions to the end of the effects (before WLED's registry)
    start = next(i for i, l in enumerate(fx) if l.startswith("static uint8_t sin_gap"))
    end = next(i for i, l in enumerate(fx) if l.startswith("static const char _data_RESERVED"))
    body = "\n".join(fx[start:end])
    # sound: the box's audio when there is one (R74), else WLED's simulated sound
    body = re.sub(r"static um_data_t\* getAudioData\(\) \{.*?\n\}\n",
                  "static um_data_t* getAudioData() { return audioData(); }\n", body, count=1, flags=re.S)
    # fixes for small segments (WCUE LED runs effects on a few heads too)
    fixes = [
        # PS Dancing Shadows: sprayEmit gives -1 when no particle is free
        ("      uint32_t partidx = PartSys->sprayEmit(PartSys->sources[0]);\n      PartSys->particles[partidx].ttl = ttl;",
         "      int32_t partidx = PartSys->sprayEmit(PartSys->sources[0]);\n"
         "      if (partidx >= 0) PartSys->particles[partidx].ttl = ttl;  // WCUE LED: no free particle on a short strip"),
    ]
    for old, new in fixes:
        assert old in body, old[:50]
        body = body.replace(old, new)
    # leave out: the skipped ones, and the gallery ones
    skip = set(SKIP_EFFECTS)
    lines = body.split("\n")
    for i, l in enumerate(lines):
        if not SKIP_GALLERY or GALLERY not in l:
            continue
        for j in range(i, min(i + 12, len(lines))):
            m = re.match(r"(?:static )?void (mode_\w+)\s*\(", lines[j])
            if m:
                skip.add(m.group(1))
                break
    for name in sorted(skip):
        m = re.search(r"\n(?:static )?void " + name + r"\s*\([^)]*\)\s*\{", body)
        if not m:
            continue
        i, depth = m.end(), 1
        while depth:
            depth += {"{": 1, "}": -1}.get(body[i], 0)
            i += 1
        body = body[:m.start()] + "\n" + body[i:]
    # the registry: WLED's addEffect lines, for the effects that are here
    reg = [("FX_MODE_STATIC", "mode_static", "_data_FX_MODE_STATIC")]  # WLED adds it first, by itself
    for m in re.finditer(r"addEffect\((FX_MODE_\w+),\s*&(mode_\w+),\s*(_data_FX_MODE_\w+)\);", "\n".join(fx)):
        if re.search(r"\bvoid " + m.group(2) + r"\s*\(", body) and m.group(2) not in skip:
            reg.append((m.group(1), m.group(2), m.group(3)))
    # the effect numbers some effects compare against (FX.h)
    fxh = open(os.path.join(wled, "FX.h"), encoding="utf-8").read()
    modes = re.findall(r"^#define (FX_MODE_\w+)\s+(\d+)", fxh, re.M)
    with open(os.path.join(OUT, "wled_effects.cpp"), "w", encoding="utf-8", newline="\n") as f:
        f.write(HEADER.format(name="wled_effects.cpp", src="wled00/FX.cpp (1D, 2D and sound effects)"))
        f.write("// left out: " + ", ".join(sorted(skip)) + "\n\n")
        f.write("#define WLED_PS_DONT_REPLACE_1D_FX\n#define WLED_PS_DONT_REPLACE_2D_FX\n\n")
        f.write('#include "wled_particles.h"\n#include "wled_font.h"\n\n')
        f.write("namespace wled {\n\n")
        for n, v in modes:
            f.write(f"#define {n} {v}\n")
        f.write("\nstatic PRNG prng(0x1234);\n\n")
        f.write(body)
        f.write("\n\n// --- the registry (WCUE LED's: WLED's addEffect lines, these effects only)\n\n")
        f.write("const EffectEntry kWledEffects[] = {\n")
        for _, fn, data in reg:
            f.write(f"  {{{fn}, {data}}},\n")
        f.write("};\nconst int kWledEffectCount = sizeof kWledEffects / sizeof *kWledEffects;\n\n}  // namespace wled\n")
    # helpers from util.cpp, wled_math.cpp and colors.cpp
    util = open(os.path.join(wled, "util.cpp"), encoding="utf-8").read()
    math_ = open(os.path.join(wled, "wled_math.cpp"), encoding="utf-8").read()
    colors = open(os.path.join(wled, "colors.cpp"), encoding="utf-8").read()
    with open(os.path.join(OUT, "wled_util.cpp"), "w", encoding="utf-8", newline="\n") as f:
        f.write(HEADER.format(name="wled_util.cpp", src="wled00/util.cpp, wled_math.cpp and colors.cpp (helpers)"))
        f.write("namespace wled {\n\n")
        f.write(functions(colors, ["color_blend", "color_add", "color_fade", "ColorFromPalette"]))
        f.write("\n\n")
        f.write(span(util, "uint16_t beat88(", "uint8_t beatsin8_t("))
        f.write("\n\n")
        f.write(span(util, "uint8_t get_random_wheel_index(", "int32_t hw_random(int32_t lowerlimit"))
        f.write("\n\n")
        f.write(span(util, "#define PERLIN_SHIFT", "uint8_t perlin8(uint16_t x, uint16_t y, uint16_t z)"))
        f.write("\n\n")
        f.write(span(math_, "// Taylor series approximations", "uint32_t sqrt32_bw("))
        f.write("\n\n")
        f.write(span(util, "#define UTF8_LEN(c)", "size_t utf8_strlen("))
        f.write("\n\n")
        f.write(span(util, "um_data_t* simulateSound(", "um_data_t* simulateSound("))
        f.write("\n\n}  // namespace wled\n")
    # WLED's particle system (FXparticleSystem.h / .cpp, Damian Schneider)
    psh = open(os.path.join(wled, "FXparticleSystem.h"), encoding="utf-8").read()
    psc = open(os.path.join(wled, "FXparticleSystem.cpp"), encoding="utf-8").read()
    psh = psh.replace('#include "wled.h"', '#include "wled_compat.h"\nnamespace wled {', 1)
    psh = psh[:psh.rindex("#endif")] + "}  // namespace wled\n" + psh[psh.rindex("#endif"):]
    psc = re.sub(r'#include "[^"]+"\n', "", psc)
    first = psc.index("\n#if !(defined(WLED_DISABLE_PARTICLESYSTEM2D)")
    last = psc.rindex("#endif")
    psc = psc[:first] + '\n#include "wled_particles.h"\n' + psc[first:last] + psc[last:]
    psc = psc.replace('#include "wled_particles.h"\n#if', '#include "wled_particles.h"\n#if', 1)
    note = ("// PORTED FROM WLED (https://github.com/wled/WLED), wled00/FXparticleSystem, by\n"
            "// tools/port_wled_fx.py. Do not edit. Copyright (c) 2024 Damian Schneider,\n"
            "// EUPL-1.2 or later (combined work under GPL-3.0, WCUE_REQUIREMENTS.md 4.15).\n\n")
    with open(os.path.join(OUT, "wled_particles.h"), "w", encoding="utf-8", newline="\n") as f:
        f.write(note + psh)
    # the .cpp: its body inside namespace wled
    body_start = psc.index("\n", psc.index("#if !(defined(WLED_DISABLE_PARTICLESYSTEM2D)")) + 1
    psc = psc[:body_start] + "namespace wled {\n" + psc[body_start:psc.rindex("#endif")] + "}  // namespace wled\n" + \
        psc[psc.rindex("#endif"):]
    with open(os.path.join(OUT, "wled_particles.cpp"), "w", encoding="utf-8", newline="\n") as f:
        f.write(note + psc)
    # WLED's 2D drawing (blur, move, circles, lines)
    fx2 = open(os.path.join(wled, "FX_2Dfcn.cpp"), encoding="utf-8").read()
    with open(os.path.join(OUT, "wled_2d.cpp"), "w", encoding="utf-8", newline="\n") as f:
        f.write(HEADER.format(name="wled_2d.cpp", src="wled00/FX_2Dfcn.cpp (2D drawing; Copyright (c) 2022 Blaz "
                              "Kristan, EUPL-1.2 or later)"))
        f.write("namespace wled {\n\n")
        f.write(span(fx2, "void Segment::blur2D(", "void Segment::wu_pixel("))
        f.write("\n\n}  // namespace wled\n")
    # the font manager for Scrolling Text (Damian Schneider): flash fonts
    # only (no font files on the box); the five fonts as they are
    fmh = open(os.path.join(wled, "fontmanager.h"), encoding="utf-8").read()
    fmc = open(os.path.join(wled, "fontmanager.cpp"), encoding="utf-8").read()
    fmh = fmh.replace("#include <stddef.h>\n", "#include <stddef.h>\n\nnamespace wled {\n", 1) + "\n}  // namespace wled\n"
    fmc = fmc.replace('#include "wled.h"\n#include "fontmanager.h"\n', '#include "wled_compat.h"\n#include "wled_font.h"\n'
                      '#include "pgm_compat.h"\n', 1)
    fmc = fmc.replace('#include "src/font/', '#include "fonts/')
    first = fmc.index("// get metadata pointer")
    fmc = fmc[:first] + FONT_NO_FILES + "namespace wled {\n\n" + fmc[first:] + "\n}  // namespace wled\n"
    # no file system: no font files are found, so the flash fonts are used
    a = fmc.index("void FontManager::getFontFileName(")
    b = fmc.index("// scan file system for available fonts", a)
    fmc = fmc[:a] + ("void FontManager::getFontFileName(uint8_t, char* buffer, bool scanAll) {  // WCUE LED: no font files\n"
                     "  SegmentFontMetadata* meta = getMetadata();\n"
                     "  if (scanAll && meta) meta->availableFonts = 0;\n"
                     "  buffer[0] = '\\0';\n}\n\n") + fmc[b:]
    fmc = fmc.replace("  File file;\n", "  NoFile file;\n", 1)
    fmc = re.sub(r"\s*#ifdef CONFIG_IDF_TARGET_ESP32C3\n.*?#endif", "", fmc, flags=re.S)
    note = ("// PORTED FROM WLED (https://github.com/wled/WLED), wled00/fontmanager, by\n"
            "// tools/port_wled_fx.py. Do not edit. (c) 2026 Damian Schneider (@dedehai),\n"
            "// EUPL-1.2 or later (combined work under GPL-3.0, WCUE_REQUIREMENTS.md 4.15).\n\n")
    with open(os.path.join(OUT, "wled_font.h"), "w", encoding="utf-8", newline="\n") as f:
        f.write(note + fmh)
    with open(os.path.join(OUT, "wled_font.cpp"), "w", encoding="utf-8", newline="\n") as f:
        f.write(note + fmc)
    os.makedirs(os.path.join(OUT, "fonts"), exist_ok=True)
    for n in os.listdir(os.path.join(wled, "font")):
        if n.endswith(".h"):
            shutil.copy(os.path.join(wled, "font", n), os.path.join(OUT, "fonts", n))
    print(len(reg), "effects ported")


if __name__ == "__main__":
    main(sys.argv[1])
