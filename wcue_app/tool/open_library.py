"""Builds WCUE LED's open fixture library from the QLC+ fixture definitions
(Apache-2.0) and the Open Fixture Library (MIT), with every channel's DMX
ranges, the wheel slots (colours, gobos), the defaults and the physical data
(WCUE_PROTOCOL.md 4, library/<id>). The result may be in Git and in every
build: assets/library/library.open.json.gz (OPEN_LIBRARY.md: the licences).

    git clone --depth 1 https://github.com/mcallegari/qlcplus
    git clone --depth 1 https://github.com/OpenLightingProject/open-fixture-library
    python tool/open_library.py --qlc qlcplus/resources/fixtures --ofl open-fixture-library/fixtures

A model in both: the Open Fixture Library's (its channels are typed), unless
QLC+'s has more modes. Reads XML and JSON only.

Removals: every (maker, id) the library had before and this build lacks (a
maker spelled otherwise, a model gone) gets a removal in
assets/library/library.gone.json, so the apps and boxes drop their copies
(WCUE_PROTOCOL.md 5, the fixture library). Without --qlc / --ofl it only
works these out, from --gone-from (an older library.open.json.gz) to the
current one:

    git show <commit>:wcue_app/assets/library/library.open.json.gz > old.json.gz
    python tool/open_library.py --gone-from old.json.gz

How a channel becomes an attribute: each source channel gets a kind (Dimmer,
a colour emitter, a wheel ...); the numbered ones (Color, Gobo, Shutter,
Effects ...) are numbered per mode in channel order, so a mode with only a
fixture's second colour wheel still has Color1 (the app's COLOUR page and the
engine look for Color1). A wheel's rotation follows its wheel's number. CMY
is ColorAdd_ in a mode with red, green or blue emitters, else ColorSub_.
"""
import argparse, glob, gzip, json, os, re, struct, sys
from decimal import Decimal
import xml.etree.ElementTree as ET

# The library's version ("ver" in every type): a box or app replaces an
# open type of an older version with this one (fixlib.h FixLib::better).
# Raise it (to the day's date, or one more) whenever this script makes
# different types.
# (Only the types whose "preset" ranges were wrongly marked as a reset, and
# library_fixes.json's, have 20261228 so far; the rest of the file is 20261202.)
VERSION = 20261228

OUT = os.path.join(os.path.dirname(__file__), '..', 'assets', 'library', 'library.open.json.gz')
GONE = os.path.join(os.path.dirname(__file__), '..', 'assets', 'library', 'library.gone.json')

PIXEL = re.compile(r'^(Dimmer|ColorAdd_\w+|ColorSub_\w+)$')
# attributes whose single full range says nothing (a fader 0-255)
PLAIN = re.compile(r'^(Dimmer|ColorAdd_\w+|ColorSub_\w+|Pan|Tilt|Zoom|Focus\d|Iris|HSB_\w+|CTO|CTC|CTB|PositionMSpeed)$')
# numbered per mode: Color1, Color2 ...
NUMBERED = ('Color', 'ColorMacro', 'Gobo', 'Prism', 'Shutter', 'Effects', 'Control')


def clean(s):
    return re.sub(r'^-|-$', '', re.sub(r'[^a-z0-9]+', '-', s.lower()))


# One spelling per maker: makers that differ only in case, spaces or
# punctuation (QLC+ "beamZ", OFL "cameo", "Pro-Lights" / "Prolights") are one
# maker, so PERSONALITY lists it once and its types get the same ids (a model
# in both sources meets itself, and WCUE LED's converted library's). MAKERS: the
# spelling to use, the converted library's; any other: the one most types have.
MAKERS = {
    'beamz': 'BeamZ', 'cameo': 'Cameo', 'dialighting': 'Dialighting', 'elumen8': 'eLumen8',
    'eurolite': 'Eurolite', 'flashbutrym': 'Flash Butrym', 'fungeneration': 'Fun Generation', 'gtd': 'GTD',
    'imgstageline': 'IMG Stageline', 'ipix': 'Ipix', 'isolution': 'Isolution', 'jblighting': 'JB Lighting',
    'jbsystems': 'JBSystems', 'kam': 'KAM', 'ledj': 'LEDJ', 'light4me': 'Light4Me', 'lightmaxx': 'Lightmaxx',
    'lightsky': 'Light Sky', 'marq': 'Marq', 'megalite': 'Mega Lite', 'oxo': 'Oxo', 'prlighting': 'PR Lighting',
    'prolights': 'Pro Lights', 'silverstar': 'SilverStar', 'soundlight': 'Soundlight', 'stageright': 'Stage right',
    'swit': 'SWIT', 'uking': 'Uking', 'varilite': 'Varilite', 'xstatic': 'X-Static',
}


def maker_key(maker):
    return re.sub(r'[^a-z0-9]', '', maker.lower())


def one_spelling(found):
    """[found]: the types read; each maker's spelling made one."""
    counts = {}
    for t in found:
        counts.setdefault(maker_key(t['maker']), {}).setdefault(t['maker'], 0)
        counts[maker_key(t['maker'])][t['maker']] += 1
    for t in found:
        k = maker_key(t['maker'])
        t['maker'] = MAKERS.get(k) or max(sorted(counts[k]), key=lambda m: counts[k][m])


def type_id(maker, model):
    s = f'{clean(maker)}--{clean(model)}'
    return s[:64]


def num(s):
    """A number from the source; whole ones as int (the app and the box
    write 75.0 differently, and a type's hash must match on both)."""
    try:
        v = float(s)
    except (TypeError, ValueError):
        return None
    return int(v) if v == int(v) else v


# What a box writes back for a number (ArduinoJson 7.4, which the box parses
# and writes a type with): 8.9 is parsed as a 32-bit float and written as
# 8.900001, so the type's hash on the box would differ from the app's. A port
# of its parseNumber / make_float / setFloat / writeFloat; checked against
# ArduinoJson itself on every number of the library.
_F32_POS = [0x41200000, 0x42c80000, 0x461c4000, 0x4cbebc20, 0x5a0e1bca, 0x749dc5ae]
_F32_NEG = [0x3dcccccd, 0x3c23d70a, 0x38d1b717, 0x322bcc77, 0x24e69595, 0x0a4fb11f]
_F64_POS = [0x4024000000000000, 0x4059000000000000, 0x40C3880000000000, 0x4197D78400000000, 0x4341C37937E08000,
            0x4693B8B5B5056E17, 0x4D384F03E93FF9F5, 0x5A827748F9301D32, 0x75154FDD7F73BF3C]
_F64_NEG = [0x3FB999999999999A, 0x3F847AE147AE147B, 0x3F1A36E2EB1C432D, 0x3E45798EE2308C3A, 0x3C9CD2B297D889BC,
            0x3949F623D5A8A733, 0x32A50FFD44F4A73D, 0x255BBA08CF8C979D, 0x0AC8062864AC6F43]


def _f32(x):
    return struct.unpack('<f', struct.pack('<f', x))[0]


_F32_POS, _F32_NEG = ([struct.unpack('<f', struct.pack('<I', b))[0] for b in t] for t in (_F32_POS, _F32_NEG))
_F64_POS, _F64_NEG = ([struct.unpack('<d', struct.pack('<Q', b))[0] for b in t] for t in (_F64_POS, _F64_NEG))


def box_number(text):
    """The text a box writes for the JSON number [text] (with a '.' or 'e')."""
    s, neg = text, text.startswith('-')
    if neg:
        s = s[1:]
    i, mantissa, offset, top = 0, 0, 0, (1 << 52) - 1
    while i < len(s) and s[i].isdigit() and mantissa <= (2**64 - 1) // 10:
        mantissa = mantissa * 10 + int(s[i])
        i += 1
    while mantissa > top:
        mantissa //= 10
        offset += 1
    while i < len(s) and s[i].isdigit():
        offset += 1
        i += 1
    if i < len(s) and s[i] == '.':
        i += 1
        while i < len(s) and s[i].isdigit():
            if mantissa < top // 10:
                mantissa = mantissa * 10 + int(s[i])
                offset -= 1
            i += 1
    exponent = int(s[i + 1:]) if i < len(s) and s[i] in 'eE' else 0
    exponent += offset
    if exponent < -38 or exponent > 38 or mantissa > (1 << 23) - 1:  # a double
        v, table = float(mantissa), _F64_POS if exponent > 0 else _F64_NEG
        e = abs(exponent)
        for k in range(len(table)):
            if e & 1:
                v *= table[k]
            e >>= 1
        stored_float = _f32(v) == v if abs(v) < 3.4e38 else False
    else:
        v, table = _f32(float(mantissa)), _F32_POS if exponent > 0 else _F32_NEG
        e = abs(exponent)
        for k in range(len(table)):
            if e & 1:
                v = _f32(v * table[k])
            e >>= 1
        stored_float = True
    out = '-' if neg and v != 0 else ''
    places = 6 if stored_float else 9
    # normalize (double)
    exp10, index, bit = 0, 8, 1 << 8
    if v >= 1e7:
        while index >= 0:
            if v >= _F64_POS[index]:
                v *= _F64_NEG[index]
                exp10 += bit
            bit >>= 1
            index -= 1
    if 0 < v <= 1e-5:
        while index >= 0:
            if v < _F64_NEG[index] * 10:
                v *= _F64_POS[index]
                exp10 -= bit
            bit >>= 1
            index -= 1
    top_dec = 10**places
    integral = int(v)
    t = integral
    while t >= 10:
        top_dec //= 10
        places -= 1
        t //= 10
    rest = (v - float(integral)) * float(top_dec)
    decimal = int(rest)
    rest -= float(decimal)
    decimal += int(rest * 2)
    if decimal >= top_dec:
        decimal, integral = 0, integral + 1
        if exp10 and integral >= 10:
            exp10, integral = exp10 + 1, 1
    while decimal % 10 == 0 and places > 0:
        decimal //= 10
        places -= 1
    out += str(integral)
    if places:
        out += '.' + str(decimal).rjust(places, '0')
    if exp10:
        out += 'e' + str(exp10)
    return out


def dart_text(v):
    """How the app (Dart's jsonEncode) writes the double [v]: its shortest
    digits, plain from 1e-6 up to 1e21, else 1.5e-7 / 1e+21."""
    d = Decimal(repr(v))
    e = d.adjusted()
    if -7 < e < 21:
        t = format(d, 'f')
        return t if '.' in t else t + '.0'
    sign, digits, _ = d.as_tuple()
    m = str(digits[0]) + ('.' + ''.join(map(str, digits[1:])) if len(digits) > 1 else '')
    return ('-' if sign else '') + m + 'e' + ('+' if e > 0 else '') + str(e)


def box_safe(v):
    """[v], or the nearest number the box writes as the app does (8.9 ->
    8.900001: a millionth off), so a type's hash is the same on both."""
    for _ in range(4):
        if v == int(v):
            return int(v)
        text = dart_text(v)
        back = box_number(text)
        if back == text:
            return v
        v = float(back)
    raise ValueError(f'no number near {v} that the box writes as the app does')


def tidy(v):
    if isinstance(v, float) and v == int(v):
        return int(v)
    if isinstance(v, float):
        try:
            return box_safe(v)
        except ValueError:  # far out of a fixture's numbers: as it is
            return v
    if isinstance(v, list):
        return [tidy(x) for x in v]
    if isinstance(v, dict):
        return {k: tidy(x) for k, x in v.items()}
    return v


def kind_of(text, preset=''):
    """A range's kind from its preset (QLC+) or its text."""
    p, t = preset.lower(), text.lower().replace('preset', '')  # "Color Preset 1" is no reset
    for key, k in (('shutteropen', 'open'), ('shutterclose', 'closed'), ('lampon', 'lampon'), ('lampoff', 'lampoff'),
                   ('reset', 'reset'), ('random', 'random'), ('pulse', 'pulse'), ('rampup', 'rampup'),
                   ('rampdown', 'rampdown'), ('strobe', 'strobe'), ('shake', 'shake'), ('rotation', 'rotate'),
                   ('macro', 'slot'), ('prismeffecton', 'on'), ('prismeffectoff', 'off'), ('nofunction', 'none')):
        if key in p:
            return k
    if not t.strip() or 'no function' in t:
        return 'none' if t.strip() else ''
    for key, k in (('open', 'open'), ('closed', 'closed'), ('blackout', 'closed'), ('random', 'random'),
                   ('pulse', 'pulse'), ('strobe', 'strobe'), ('shake', 'shake'), ('rotat', 'rotate'),
                   ('scroll', 'rotate'), ('rainbow', 'rotate'), ('spin', 'rotate'), ('reset', 'reset'),
                   ('sound', 'sound'), ('music', 'sound'), ('auto', 'auto')):
        if key in t:
            return k
    return ''


def chan(kind, ranges=None, default=0, coarse=None, of=None, letter=None, wheel=None):
    """One source channel. [kind]: a fixed attribute ('Dimmer', 'Pan' ...), a
    NUMBERED base, 'Rot' (the rotation of wheel [of]), 'CMY' ([letter]), or ''.
    [coarse]: for a fine byte, its coarse channel's key."""
    return {'kind': kind, 'ranges': ranges or [], 'default': default, 'coarse': coarse, 'of': of, 'letter': letter,
            'wheel': wheel}


def finish(maker, model, source, kind, chans, modes, phys):
    """[chans]: key -> chan(); [modes]: [(name, [channel key or None], heads)].
    The WCUE LED type: its channels' ranges once in `ranges`, each mode's `ranges`
    the index per channel (the wheel slots, `sets`, are read from them:
    WCUE_PROTOCOL.md 4)."""
    table, index, out_modes = [], {}, []
    for name, keys, heads in modes:
        present = [k for k in keys if k in chans]
        additive = any(chans[k]['kind'] in ('ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B') for k in present)
        named, count = {}, {}
        for k in present:  # coarse channels first, in channel order
            c = chans[k]
            if c['coarse'] is not None or c['kind'] == 'Rot' or k in named:
                continue
            if c['kind'] in NUMBERED:
                count[c['kind']] = count.get(c['kind'], 0) + 1
                named[k] = f"{c['kind']}{count[c['kind']]}"
            elif c['kind'] == 'CMY':
                named[k] = ('ColorAdd_' if additive else 'ColorSub_') + c['letter']
            else:
                named[k] = c['kind']
        rots = {}
        for k in present:  # then rotations: their wheel's number, else numbered per mode (gobo / prism)
            c = chans[k]
            if c['kind'] == 'Rot' and k not in named:
                w = named.get(c['of'])
                base = c['wheel'] or 'Gobo'
                while not w or f'{w}PosRotate' in named.values():  # the next free one
                    rots[base] = rots.get(base, 0) + 1
                    w = f'{base}{rots[base]}'
                named[k] = f'{w}PosRotate'
        attrs, refs, defaults = [], [], {}
        for k in keys:
            c = chans.get(k) if k is not None else None
            if c is None:
                attrs.append('')
                refs.append(None)
                continue
            if c['coarse'] is not None:
                co = chans.get(c['coarse'])
                base = named.get(c['coarse']) or (co['kind'] if co else '')
                if base in NUMBERED:
                    base = base + '1'
                elif base == 'Rot':
                    base = 'Gobo1PosRotate'
                elif base == 'CMY':
                    base = ('ColorAdd_' if additive else 'ColorSub_') + (co['letter'] or 'C')
                attrs.append(f'{base}.fine' if base else '')
                refs.append(None)
                continue
            a = named[k]
            attrs.append(a)
            r = c['ranges']
            if not a or not r or (len(r) <= 1 and PLAIN.match(a)):
                refs.append(None)
            else:
                key = json.dumps(r, separators=(',', ':'), ensure_ascii=False)
                if key not in index:
                    index[key] = len(table)
                    table.append(r)
                refs.append(index[key])
            d = c['default']
            if a.startswith('Shutter') and not d:  # resting closed gives no light: rest on its first open range
                at0 = next((x for x in r if x[0] == 0), None)
                if at0 is None or (len(at0) < 4 or at0[3].get('k') != 'open'):
                    op = next((x for x in r if len(x) > 3 and x[3].get('k') == 'open'), None)
                    if op:
                        d = op[0]
            if a and d and a not in ('Pan', 'Tilt') and a not in defaults:
                defaults[a] = min(65535, d << 8)
        seen, cells = {}, 1
        for a in attrs:
            if a and PIXEL.match(a):
                seen[a] = seen.get(a, 0) + 1
        colours = [n for a, n in seen.items() if a != 'Dimmer']
        cells = max(colours) if colours else seen.get('Dimmer', 1)
        m = {'name': name or f'{len(attrs)} ch', 'channels': len(attrs), 'attrs': attrs,
             'cells': max(cells, heads or 1, 1)}
        if defaults:
            m['defaults'] = defaults
        if any(r is not None for r in refs):
            m['ranges'] = refs
        out_modes.append(m)
    t = {'maker': maker, 'model': model, 'source': source, 'ver': VERSION, 'modes': out_modes}
    if table:
        t['ranges'] = table
    if kind:
        t['kind'] = kind
    if phys:
        t['phys'] = tidy(phys)
    return t


# the kinds of range a wheel keeps as slots (WCUE_PROTOCOL.md 4): not its
# rotation, shake, random or strobe ranges
WHEEL = re.compile(r'^(Color\d|Gobo\d)$')
SLOT = re.compile(r'^(Color\d|Gobo\d|Prism\d|Shutter\d|Frost\d|Effects\d)$')


def slot_ok(attr, x):
    k = x.get('k', '')
    if k == 'none':
        return False
    return not WHEEL.match(attr) or k in ('', 'slot', 'open')


def slots_of(t, m):
    """A mode's wheel slots from its ranges, as the app and the engine read them."""
    sets = {}
    for a, ref in zip(m['attrs'], m.get('ranges', [])):
        if ref is None or not SLOT.match(a) or a in sets:
            continue
        out = []
        for rg in t['ranges'][ref]:
            x = rg[3] if len(rg) > 3 else {}
            if rg[2] and slot_ok(a, x) and not any(s['name'] == rg[2] for s in out):
                out.append({'name': rg[2], 'v': rg[0] << 8, **({'rgb': x['rgb']} if x.get('rgb') and a.startswith('Color') else {})})
        if out:
            sets[a] = out
    return sets


# --- QLC+ ---------------------------------------------------------------------------

Q = '{http://www.qlcplus.org/FixtureDefinition}'
COLOURS = {'red': 'ColorAdd_R', 'green': 'ColorAdd_G', 'blue': 'ColorAdd_B', 'white': 'ColorAdd_W',
           'amber': 'ColorAdd_RY', 'uv': 'ColorAdd_UV', 'lime': 'ColorAdd_GY', 'warmwhite': 'ColorAdd_WW',
           'coldwhite': 'ColorAdd_CW', 'coolwhite': 'ColorAdd_CW'}
CMY = {'cyan': 'C', 'magenta': 'M', 'yellow': 'Y'}


def qlc_kind(ch, group, preset, colour, caps):
    """(kind, letter, fine) of a QLC+ channel; kind as chan()."""
    name = (ch.get('Name') or '').lower()
    g = ch.find(Q + 'Group')
    fine = preset.endswith('Fine') or (g is not None and g.get('Byte') == '1')
    p = preset[:-4] if preset.endswith('Fine') else preset
    if p:
        if p in ('IntensityMasterDimmer', 'IntensityDimmer'):
            return 'Dimmer', None, fine
        if p.startswith('Intensity'):
            c = p[9:].lower()
            if c in COLOURS:
                return COLOURS[c], None, fine
            if c in CMY:
                return 'CMY', CMY[c], fine
            if c in ('hue', 'saturation', 'lightness', 'value'):
                return {'hue': 'HSB_Hue', 'saturation': 'HSB_Saturation'}.get(c, 'HSB_Brightness'), None, fine
            return '', None, fine
        if p.startswith('PositionPan') or p == 'PositionXAxis':
            return 'Pan', None, fine
        if p.startswith('PositionTilt') or p == 'PositionYAxis':
            return 'Tilt', None, fine
        if p.startswith('Speed'):
            return 'PositionMSpeed', None, fine
        if p in ('ColorWheel', 'ColorWheelIndex'):
            return 'Color', None, fine
        if p in ('ColorMacro', 'ColorRGBMixer'):
            return 'ColorMacro', None, fine
        if p.startswith('ColorCT'):
            return p[5:8], None, fine  # CTO, CTC, CTB
        if p == 'GoboWheel':
            return 'Gobo', None, fine
        if p == 'GoboIndex':
            return 'Rot', None, fine
        if p.startswith('ShutterStrobe'):
            return 'Shutter', None, fine
        if p.startswith('ShutterIris'):
            return 'Iris', None, fine
        if p.startswith('BeamFocus'):
            return 'Focus1', None, fine
        if p.startswith('BeamZoom'):
            return 'Zoom', None, fine
        if p.startswith('PrismRotation'):
            return 'Rot', None, fine
        if p == 'NoFunction':
            return '', None, fine
    if group == 'Intensity':
        c = (colour or '').lower().replace(' ', '')
        if c in COLOURS:
            return COLOURS[c], None, fine
        if c in CMY:
            return 'CMY', CMY[c], fine
        return 'Dimmer', None, fine
    if group in ('Pan', 'Tilt'):
        return group, None, fine
    if group == 'Colour':
        if not fine and ('macro' in name or 'mix' in name or 'program' in name):
            return 'ColorMacro', None, fine
        if 'cto' in name or 'temperature' in name:
            return 'CTO', None, fine
        return 'Color', None, fine
    if group == 'Gobo':
        # a gobo wheel has gobo slots (pictures, gobo macros), however it is
        # named ("Rotating gobo wheel"); else a rotation / index channel
        slots = sum(1 for c in caps if c.get('Res') or c.get('Res1') or (c.get('Preset') or '').startswith('Gobo'))
        if not fine and slots < 2 and any(w in name for w in ('rot', 'index', 'spin')):
            return 'Rot', None, fine
        return 'Gobo', None, fine
    if group == 'Prism':
        return ('Rot' if 'rot' in name and not fine else 'Prism'), None, fine
    if group == 'Shutter':
        return ('Iris' if 'iris' in name else 'Shutter'), None, fine
    if group == 'Beam':
        for key, a in (('zoom', 'Zoom'), ('focus', 'Focus1'), ('frost', 'Frost1'), ('iris', 'Iris')):
            if key in name:
                return a, None, fine
        return 'Function', None, fine
    if group == 'Speed':
        if any(k in name for k in ('pan', 'tilt', 'p/t', 'movement', 'motor')):
            return 'PositionMSpeed', None, fine
        return 'Function', None, fine
    if group == 'Effect':
        return 'Effects', None, fine
    if group == 'Maintenance':
        return 'Control', None, fine
    return '', None, fine


def qlc_type(path):
    r = ET.parse(path).getroot()
    maker, model = (r.findtext(Q + 'Manufacturer') or '').strip(), (r.findtext(Q + 'Model') or '').strip()
    if not maker or not model:
        return None
    chans, last = {}, {}  # last: kind -> the key of its last coarse channel (a fine byte's coarse, a rotation's wheel)
    for ch in r.findall(Q + 'Channel'):
        g = ch.find(Q + 'Group')
        group = (g.text or '').strip() if g is not None else ''
        caps = ch.findall(Q + 'Capability')
        kind, letter, fine = qlc_kind(ch, group, ch.get('Preset') or '', ch.findtext(Q + 'Colour'), caps)
        key = ch.get('Name')
        if fine:
            look = {'Rot': 'Rot'}.get(kind, kind) if kind != 'CMY' else 'CMY' + (letter or '')
            chans[key] = chan(kind, coarse=last.get(look))
            continue
        ranges = []
        for c in caps:
            lo, hi = int(c.get('Min', 0)), int(c.get('Max', 255))
            text = (c.text or '').strip()
            k = kind_of(text, c.get('Preset') or '')
            x = {}
            if k:
                x['k'] = k
            res = c.get('Res1') or c.get('Res') or ''
            rgb = c.get('Color') or (res if re.match(r'^#[0-9a-fA-F]{6}$', res) else '')
            if rgb and re.match(r'^#?[0-9a-fA-F]{6}$', rgb):
                x['rgb'] = rgb.lstrip('#').lower()
                if x.get('k') in (None, 'slot'):
                    x['k'] = 'slot'
            elif res and kind == 'Gobo':
                x['gobo'] = os.path.splitext(res.replace('\\', '/'))[0]
                x['k'] = x.get('k') or 'slot'
            ranges.append([lo, hi, text] + ([x] if x else []))
        if not ranges:
            ranges = [[0, 255, key or '']]
        d = num(ch.get('Default'))
        of = wheel = None
        if kind == 'Rot':
            wheel = 'Prism' if group == 'Prism' or (ch.get('Preset') or '').startswith('Prism') else 'Gobo'
            digit = re.search(r'(\d)', key or '')
            mine = [k for k, v in chans.items() if v['kind'] == wheel and v['coarse'] is None]
            of = mine[int(digit.group(1)) - 1] if digit and 1 <= int(digit.group(1)) <= len(mine) else last.get(wheel)
        chans[key] = chan(kind, ranges, int(d) if d else 0, of=of, letter=letter, wheel=wheel)
        last['CMY' + letter if kind == 'CMY' else kind] = key
    modes = []
    for m in r.findall(Q + 'Mode'):
        keys = [None] * len(m.findall(Q + 'Channel'))
        for c in m.findall(Q + 'Channel'):
            n = int(c.get('Number', 0))
            if 0 <= n < len(keys):
                keys[n] = c.text
        if 1 <= len(keys) <= 512:
            modes.append((m.get('Name') or '', keys, len(m.findall(Q + 'Head'))))
    if not modes:
        return None
    phys = {}
    p = r.find(Q + 'Physical')
    if p is not None:
        def at(tag, a):
            e = p.find(Q + tag)
            return num(e.get(a)) if e is not None else None
        for key, tag, a in (('pan', 'Focus', 'PanMax'), ('tilt', 'Focus', 'TiltMax'), ('weight', 'Dimensions', 'Weight'),
                            ('power', 'Technical', 'PowerConsumption'), ('lumens', 'Bulb', 'Lumens'),
                            ('kelvin', 'Bulb', 'ColourTemperature')):
            v = at(tag, a)
            if v:
                phys[key] = v
        lo, hi = at('Lens', 'DegreesMin'), at('Lens', 'DegreesMax')
        if lo or hi:
            phys['beam'] = [lo or hi, hi or lo]
        size = [at('Dimensions', k) for k in ('Width', 'Height', 'Depth')]
        if all(size):
            phys['size'] = size
        b = p.find(Q + 'Bulb')
        if b is not None and (b.get('Type') or '').strip() and b.get('Type') != 'Other':
            phys['bulb'] = b.get('Type').strip()
    return finish(maker, model, 'qlcplus', (r.findtext(Q + 'Type') or '').strip(), chans, modes, phys)


# --- Open Fixture Library -----------------------------------------------------------

OFL_COLOURS = {'Red': 'ColorAdd_R', 'Green': 'ColorAdd_G', 'Blue': 'ColorAdd_B', 'White': 'ColorAdd_W',
               'Amber': 'ColorAdd_RY', 'UV': 'ColorAdd_UV', 'Lime': 'ColorAdd_GY', 'Warm White': 'ColorAdd_WW',
               'Cold White': 'ColorAdd_CW'}


def deg(s):
    m = re.match(r'^(-?[\d.]+)deg$', str(s or ''))
    return float(m.group(1)) if m else None


def caps_of(ch):
    return ch.get('capabilities') or ([ch['capability']] if 'capability' in ch else [])


def wheel_of(c, chname):
    """A wheel capability's wheel: its own `wheel`, else the channel's name (OFL's rule)."""
    w = c.get('wheel', chname)
    return w[0] if isinstance(w, list) and w else w


def ofl_text(c, wheels, chname):
    """A capability's name, as OFL's own fixture pages word it (short)."""
    if c.get('comment'):
        return c['comment']
    t = c.get('type', '')
    if t == 'WheelSlot':
        sl = wheels.get(wheel_of(c, chname), {}).get('slots', [])
        n = c.get('slotNumber')
        if isinstance(n, (int, float)) and n == int(n) and 1 <= n <= len(sl):
            s = sl[int(n) - 1]
            return s.get('name') or (s.get('colors') and 'Colour') or s.get('type', '')
        if isinstance(n, (int, float)) and 1 <= n < len(sl):
            a, b = sl[int(n) - 1], sl[int(n)]
            return f"{a.get('name') or a.get('type')} / {b.get('name') or b.get('type')}"
        return 'Slot'
    if t == 'ShutterStrobe':
        e = c.get('shutterEffect', '')
        sp = c.get('speedStart') or c.get('speed')
        return f"{e} {sp}{' to ' + c['speedEnd'] if c.get('speedEnd') else ''}".strip() if sp else e
    if t == 'ColorIntensity':
        return c.get('color', '')
    if t == 'NoFunction':
        return 'No function'
    words = re.sub(r'(?<!^)(?=[A-Z])', ' ', t)
    for k in ('speed', 'speedStart', 'angle', 'angleStart', 'brightness', 'brightnessStart'):
        if k in c:
            end = c.get(k.replace('Start', 'End')) if k.endswith('Start') else None
            words += f' {c[k]}' + (f' to {end}' if end else '')
            break
    return words


def ofl_kind(ch, wheels, chname):
    """(kind, letter) of an OFL channel; kind as chan(). The channel's main
    capability: a wheel's when it has one, else the widest range's."""
    caps = [c for c in caps_of(ch) if c.get('type') != 'NoFunction']
    if not caps:
        return '', None
    wheel = next((c for c in caps if c.get('type') in ('WheelSlot', 'WheelShake', 'WheelRotation')), None)
    if wheel:
        c0 = wheel
    else:
        c0 = max(caps, key=lambda c: (c.get('dmxRange') or [0, 255])[1] - (c.get('dmxRange') or [0, 255])[0])
    t = c0.get('type')
    if t == 'Intensity':
        return 'Dimmer', None
    if t == 'ColorIntensity':
        col = c0.get('color', '')
        if col in OFL_COLOURS:
            return OFL_COLOURS[col], None
        if col in ('Cyan', 'Magenta', 'Yellow'):
            return 'CMY', col[0]
        return '', None
    if t in ('Pan', 'PanContinuous'):
        return 'Pan', None
    if t in ('Tilt', 'TiltContinuous'):
        return 'Tilt', None
    if t == 'PanTiltSpeed':
        return 'PositionMSpeed', None
    if t in ('WheelSlot', 'WheelShake', 'WheelRotation'):
        slots = wheels.get(wheel_of(c0, chname), {}).get('slots', [])
        if any(s.get('type') == 'Color' for s in slots):
            return 'Color', None
        if any(s.get('type', '').startswith('Gobo') for s in slots):
            return 'Gobo', None
        if any(s.get('type') == 'Prism' for s in slots):
            return 'Prism', None
        return 'Effects', None
    if t == 'WheelSlotRotation':
        return 'Rot', None
    if t == 'ShutterStrobe':
        return 'Shutter', None
    if t == 'StrobeSpeed':
        return 'StrobeRate', None
    if t == 'StrobeDuration':
        return 'StrobeDuration', None
    if t == 'ColorPreset':
        return 'ColorMacro', None
    if t == 'ColorTemperature':
        return 'CTO', None
    if t == 'Prism':
        return 'Prism', None
    if t == 'PrismRotation':
        return 'Rot', None
    if t in ('Zoom', 'BeamAngle'):
        return 'Zoom', None
    if t == 'Focus':
        return 'Focus1', None
    if t in ('Iris', 'IrisEffect'):
        return 'Iris', None
    if t in ('Frost', 'FrostEffect'):
        return 'Frost1', None
    if t in ('Effect', 'EffectSpeed', 'EffectDuration', 'EffectParameter', 'SoundSensitivity'):
        return 'Effects', None
    if t == 'Maintenance':
        return 'Control', None
    return 'Function', None


def shift_of(ch):
    """OFL's DMX values are in the channel's resolution: by default as many
    bytes as it has (its fine aliases), else as dmxValueResolution says."""
    r = ch.get('dmxValueResolution')
    if r in ('8bit', '16bit', '24bit'):
        return {'8bit': 0, '16bit': 8, '24bit': 16}[r]
    return 8 * min(2, len(ch.get('fineChannelAliases', [])))


def ofl_ranges(ch, wheels, chname, sh):
    caps = caps_of(ch)
    if 'capability' in ch and not ch.get('capabilities'):
        caps = [dict(ch['capability'], dmxRange=[0, (256 << sh) - 1])]
    out = []
    for c in caps:
        lo, hi = c.get('dmxRange', [0, (256 << sh) - 1])
        lo, hi = lo >> sh, hi >> sh
        x = {}
        t = c.get('type', '')
        k = {'ShutterStrobe': {'Open': 'open', 'Closed': 'closed', 'Strobe': 'strobe', 'Pulse': 'pulse',
                               'RampUp': 'rampup', 'RampDown': 'rampdown', 'RampUpDown': 'pulse',
                               'Lightning': 'random', 'Spikes': 'random', 'Burst': 'strobe'}.get(c.get('shutterEffect')),
             'WheelSlot': 'slot', 'WheelShake': 'shake', 'WheelRotation': 'rotate', 'WheelSlotRotation': 'rotate',
             'PrismRotation': 'rotate', 'Maintenance': 'reset' if 'reset' in str(c.get('comment', '')).lower() else '',
             'SoundSensitivity': 'sound', 'NoFunction': 'none'}.get(t, '')
        if c.get('randomTiming'):
            k = 'random'
        if k:
            x['k'] = k
        if t == 'WheelSlot':
            sl = wheels.get(wheel_of(c, chname), {}).get('slots', [])
            n = c.get('slotNumber')
            if isinstance(n, (int, float)) and n == int(n) and 1 <= n <= len(sl):
                s = sl[int(n) - 1]
                if s.get('colors'):
                    x['rgb'] = s['colors'][0].lstrip('#').lower()
                if isinstance(s.get('resource'), str):
                    x['gobo'] = s['resource']
        if t == 'ColorPreset' and c.get('colors'):
            x['rgb'] = c['colors'][0].lstrip('#').lower()
        out.append([lo, hi, ofl_text(c, wheels, chname)] + ([x] if x else []))
    return out


def ofl_type(path, makers):
    d = json.load(open(path, encoding='utf-8'))
    mk = os.path.basename(os.path.dirname(path))
    maker = makers.get(mk, {}).get('name', mk).strip()
    wheels = d.get('wheels', {})
    avail = dict(d.get('availableChannels', {}))
    # matrix: the template channels for each pixel and pixel group
    keys = []
    mx = d.get('matrix', {})
    if 'pixelKeys' in mx:
        keys = [k for z in mx['pixelKeys'] for y in z for k in y if k]
    elif 'pixelCount' in mx:
        x, y, z = mx['pixelCount']
        keys = [str(i + 1) for i in range(x * y * z)]
    groups = list(mx.get('pixelGroups', {}))  # "Master", "Half 1" ...: a template channel each too
    fine_of = {}
    for tname, t in d.get('templateChannels', {}).items():
        for k in keys + groups:
            n = tname.replace('$pixelKey', k)
            avail[n] = t
            for f in t.get('fineChannelAliases', []):
                fine_of[f.replace('$pixelKey', k)] = n
    for n, ch in list(avail.items()):
        for f in ch.get('fineChannelAliases', []):
            if '$pixelKey' not in f:
                fine_of[f] = n
    chans, last = {}, {}
    for n, ch in avail.items():
        if 'switchChannels' in ch:
            continue
        kind, letter = ofl_kind(ch, wheels, n)
        sh = shift_of(ch)
        dv = ch.get('defaultValue')
        dflt = (dv >> sh) if isinstance(dv, int) else 0
        of = None
        if kind == 'Rot':
            c0 = next((c for c in caps_of(ch) if c.get('type') in ('WheelSlotRotation', 'PrismRotation')), {})
            of = next((k for k, v in chans.items() if v['kind'] in ('Gobo', 'Prism') and
                       wheel_of(next((c for c in caps_of(avail[k]) if c.get('type') == 'WheelSlot'), {}), k) ==
                       wheel_of(c0, n)), last.get('Prism' if c0.get('type') == 'PrismRotation' else 'Gobo'))
        wheel = None
        if kind == 'Rot':
            wheel = 'Prism' if c0.get('type') == 'PrismRotation' else 'Gobo'
        chans[n] = chan(kind, ofl_ranges(ch, wheels, n, sh), dflt, of=of, letter=letter, wheel=wheel)
        last[kind] = n
    for f, coarse in fine_of.items():
        if coarse in chans:
            chans[f] = chan(chans[coarse]['kind'], coarse=coarse)
    modes = []
    for m in d.get('modes', []):
        keys_m = []
        for c in m.get('channels', []):
            if isinstance(c, dict) and c.get('insert') == 'matrixChannels':
                rep = c.get('repeatFor')
                if isinstance(rep, str):
                    pix = groups if rep == 'eachPixelGroup' else keys
                else:
                    pix = [p for p in rep if p in keys or p in groups]
                tmpl = c.get('templateChannels', [])
                if c.get('channelOrder') == 'perChannel':
                    keys_m += [t.replace('$pixelKey', p) if t else None for t in tmpl for p in pix]
                else:
                    keys_m += [t.replace('$pixelKey', p) if t else None for p in pix for t in tmpl]
            else:
                keys_m.append(c if isinstance(c, str) else None)
        if 1 <= len(keys_m) <= 512:
            modes.append((m.get('name', ''), keys_m, 0))
    if not modes:
        return None
    phys, p = {}, d.get('physical', {})
    for k in ('weight', 'power'):
        if p.get(k):
            phys[k] = p[k]
    if p.get('dimensions'):
        phys['size'] = p['dimensions']
    if p.get('lens', {}).get('degreesMinMax'):
        phys['beam'] = p['lens']['degreesMinMax']
    if p.get('bulb', {}).get('type'):
        phys['bulb'] = p['bulb']['type']
    if p.get('bulb', {}).get('lumens'):
        phys['lumens'] = p['bulb']['lumens']
    if p.get('bulb', {}).get('colorTemperature'):
        phys['kelvin'] = p['bulb']['colorTemperature']
    for key, types in (('pan', ('Pan',)), ('tilt', ('Tilt',))):
        a = [deg(c.get(k)) for ch in d.get('availableChannels', {}).values()
             for c in caps_of(ch) if c.get('type') in types
             for k in ('angleStart', 'angleEnd', 'angle')]
        a = [v for v in a if v is not None]
        if a:
            phys[key] = max(a) - min(a)
    cats = d.get('categories', [])
    return finish(maker, d.get('name', '').strip(), 'ofl', cats[0] if cats else '', chans, modes, phys)


def read_library(path):
    with gzip.open(path, 'rb') as f:
        return json.loads(f.read().decode('utf-8'))


def removal(t, ver):
    """A type's removal, as the app makes it (lib_sums.dart libRemoval):
    maker, model, source (the same rank), a version past the type's."""
    g = {'maker': t['maker']}
    if isinstance(t.get('model'), str):
        g['model'] = t['model']
    if isinstance(t.get('source'), str):
        g['source'] = t['source']
    g['ver'] = max(ver, int(t.get('ver') or 0) + 1)
    g['gone'] = True
    return g


def update_gone(before, after, path=GONE):
    """The removals: the ones before (unless their pair is back) and one for
    every (maker, id) of [before] that [after] lacks. [[id, removal], ...]."""
    gone = {}
    if os.path.exists(path):
        for i, g in json.load(open(path, encoding='utf-8')):
            gone[(g['maker'], i)] = g
    for i, t in before.items():
        g = removal(t, VERSION)
        k = (t['maker'], i)
        if k not in gone or gone[k]['ver'] < g['ver']:
            gone[k] = g
    have = {(t['maker'], i) for i, t in after.items()}
    out = [[i, g] for (m, i), g in sorted(gone.items()) if (m, i) not in have]
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('[\n' + ',\n'.join(json.dumps(e, ensure_ascii=False, separators=(',', ':')) for e in out) + '\n]\n')
    return len(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--qlc', help='QLC+ resources/fixtures')
    ap.add_argument('--ofl', help="the Open Fixture Library's fixtures folder")
    ap.add_argument('--out', default=OUT)
    ap.add_argument('--gone', default=GONE, help='the removals (library.gone.json)')
    ap.add_argument('--gone-from', help='the library before (default: --out as it is now)')
    a = ap.parse_args()
    if not a.qlc and not a.ofl:
        if not a.gone_from:
            ap.error('--qlc / --ofl to build the library, or --gone-from for its removals only')
        n = update_gone(read_library(a.gone_from), read_library(a.out), a.gone)
        print(f'{n} removals -> {a.gone}')
        return
    before = read_library(a.gone_from or a.out) if os.path.exists(a.gone_from or a.out) else {}
    types, bad, n = {}, [], {'qlcplus': 0, 'ofl': 0}
    found = []  # QLC+'s, then OFL's
    if a.qlc:
        for f in sorted(glob.glob(os.path.join(a.qlc, '*', '*.qxf'))):
            try:
                t = qlc_type(f)
            except Exception as e:  # a broken file: noted, the rest goes on
                bad.append(f'{f}: {e}')
                continue
            if t and len(t['maker'].encode()) <= 64:
                n['qlcplus'] += 1
                found.append(t)
    if a.ofl:
        makers = json.load(open(os.path.join(a.ofl, 'manufacturers.json'), encoding='utf-8'))
        for f in sorted(glob.glob(os.path.join(a.ofl, '*', '*.json'))):
            try:
                t = ofl_type(f, makers)
            except Exception as e:
                bad.append(f'{f}: {e}')
                continue
            if not t or len(t['maker'].encode()) > 64:
                continue
            n['ofl'] += 1
            found.append(t)
    one_spelling(found)
    for t in found:
        i = type_id(t['maker'], t['model'])
        old = types.get(i)
        if old is None or t['source'] == 'qlcplus' or len(t['modes']) >= len(old['modes']):
            types[i] = t
    # our own corrections and types (checked against the makers' manuals), over both
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'library_fixes.json'), encoding='utf-8') as f:
        for i, t in json.load(f).items():
            types[i] = {**t, 'ver': max(VERSION, t['ver'])}
    raw = json.dumps(types, separators=(',', ':'), ensure_ascii=False, sort_keys=True).encode()
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    with open(a.out, 'wb') as f, gzip.GzipFile(fileobj=f, mode='wb', mtime=0, filename='') as g:
        g.write(raw)  # the same input, the same file (no time stamp)
    src = {}
    for t in types.values():
        src[t['source']] = src.get(t['source'], 0) + 1
    wheels = sum(1 for t in types.values() if any(k.startswith(('Color', 'Gobo')) for m in t['modes'] for k in slots_of(t, m)))
    print(f'read QLC+ {n["qlcplus"]}, OFL {n["ofl"]}; {len(types)} types ({src}), {wheels} with wheel slots; '
          f'{len(raw) / 1e6:.2f} MB, {os.path.getsize(a.out) / 1e6:.2f} MB gzipped -> {a.out}')
    print(f'{update_gone(before, types, a.gone)} removals -> {a.gone}')
    for b in bad[:10]:
        print('  not read:', b, file=sys.stderr)
    if len(bad) > 10:
        print(f'  ... {len(bad)} not read', file=sys.stderr)


if __name__ == '__main__':
    main()
