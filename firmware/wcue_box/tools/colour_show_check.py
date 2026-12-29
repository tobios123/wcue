"""Closed-loop test of the COLOUR page: builds a show of 19 cues that use every
colour option (C1-C3, the basic colours, white mode, palettes with each spread,
the C1-C3 palettes, colour FX with a count, own-colour FX, WLED effects with a
palette, intensity FX, a colour wheel with auto match), records them from the
programmer as the app does, then plays them with GO and checks the DMX the box
sends against what each cue should give.

    python colour_show_check.py [host:port]        (default 127.0.0.1:8090, the PC box)
    python colour_show_check.py load N             LOAD cue N into the programmer (for screenshots)

It replaces the show on that box: only the PC box unless --any-box is given.
"""
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import box_check as b  # noqa: E402

args = [a for a in sys.argv[1:] if not a.startswith('--')]
TARGET = args[0] if args and ':' in args[0] else '127.0.0.1:8090'
HOST, PORT = TARGET.split(':')[0], int(TARGET.split(':')[1])
if HOST not in ('127.0.0.1', 'localhost') and '--any-box' not in sys.argv:
    sys.exit('this replaces the show: only the PC box (127.0.0.1) unless --any-box')
_orig = socket.create_connection
socket.create_connection = lambda a, timeout=5: _orig((HOST, PORT), timeout=timeout)

LIB = {
    'library/par': {'maker': 'T', 'model': 'RGBW Par', 'modes': [{'name': '5 ch', 'channels': 5, 'attrs': [
        'Dimmer', 'ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B', 'ColorAdd_W']}]},
    'library/bar': {'maker': 'T', 'model': 'Pixel Bar', 'modes': [{'name': '24 ch', 'channels': 24, 'cells': 8,
                                                                   'attrs': ['ColorAdd_R', 'ColorAdd_G', 'ColorAdd_B'] * 8}]},
    'library/spot': {'maker': 'T', 'model': 'Wheel Spot', 'modes': [{
        'name': '2 ch', 'channels': 2, 'attrs': ['Dimmer', 'Color1'],
        'sets': {'Color1': [{'v': 0, 'name': 'Open', 'rgb': 'ffffff'}, {'v': 8192, 'name': 'Red', 'rgb': 'ff0000'},
                            {'v': 16384, 'name': 'Blue', 'rgb': '0000ff'}, {'v': 24576, 'name': 'Green', 'rgb': '00ff00'},
                            {'v': 32768, 'name': 'Yellow', 'rgb': 'ffff00'}, {'v': 40960, 'name': 'Magenta', 'rgb': 'ff00ff'},
                            {'v': 49152, 'name': 'CTO', 'rgb': 'ffb74d'}, {'v': 57344, 'name': 'UV', 'rgb': '7c4dff'}]}}]},
}
PARS = [1, 2, 3, 4]
PAR_AT = {1: 0, 2: 5, 3: 10, 4: 15}  # 0-based DMX: Dimmer R G B W
BAR, BAR_AT = 5, 20                   # 8 x RGB
SPOT, SPOT_AT = 6, 49                 # Dimmer, Color1
FULL = 65535


def rgb(r, g, b_):
    return [r * 257, g * 257, b_ * 257]


class Box:
    def __init__(self):
        self.w = b.Ws()
        self.w.hello()
        self.w.send({'t': 'sub', 'dmx': [1]})

    def cmd(self, m):  # with a request id: not for palette (its 'id' is the palette)
        return self.w.cmd(m)

    def tell(self, m, wait=0.15):
        self.w.send(m)
        self.w.pump(wait)

    def dmx(self, secs=0.3):
        return b.dmx_of(self.w, 1, secs)


def par(d, f):
    a = PAR_AT[f]
    return tuple(d[a:a + 5])


def bar(d):
    return [tuple(d[BAR_AT + 3 * i: BAR_AT + 3 * i + 3]) for i in range(8)]


# --- the cues: (label, programmer setup, check of the DMX in playback, what it should give)
def prog_dim(x, fixtures):
    x.cmd({'t': 'prog', 'set': {str(f): {'Dimmer': FULL} for f in fixtures}})


def c1(x, r, g, b_, slot='C1'):
    x.tell({'t': 'colour', 'rgb': rgb(r, g, b_), 'slot': slot})


def cue_red(x):
    x.cmd({'t': 'sel', 'fixtures': PARS}); prog_dim(x, PARS); c1(x, 255, 0, 0)


def cue_white(x):
    x.cmd({'t': 'sel', 'fixtures': PARS}); prog_dim(x, PARS); c1(x, 255, 255, 255)


def cue_blue_all(x):
    x.cmd({'t': 'sel', 'fixtures': PARS + [BAR, SPOT]}); prog_dim(x, PARS + [SPOT])
    x.tell({'t': 'wheel', 'match': True}); c1(x, 0, 0, 255)


def cue_rainbow_all(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'palette', 'id': 11, 'spread': 'all'})


def cue_rainbow_groups(x):
    x.cmd({'t': 'sel', 'fixtures': PARS + [BAR], 'groups': [1]}); prog_dim(x, PARS)
    x.tell({'t': 'palette', 'id': 11, 'spread': 'group'})


def cue_rainbow_solid(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'palette', 'id': 11, 'spread': 'solid'})


def cue_color1_green(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'palette', 'id': 2, 'spread': 'all'}); c1(x, 0, 255, 0)


def cue_steps3(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]})
    c1(x, 255, 0, 0); c1(x, 0, 255, 0, 'C2'); c1(x, 0, 0, 255, 'C3')
    x.tell({'t': 'fx', 'kind': 'colour', 'fx': 'steps', 'from': 'slots', 'count': 3, 'size': FULL, 'speed': 0, 'phase': FULL})


def cue_fade2_palette(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'palette', 'id': 16, 'spread': 'all'})
    x.tell({'t': 'fx', 'kind': 'colour', 'fx': 'fade', 'from': 'palette', 'pal': 16, 'count': 2, 'size': FULL,
            'speed': 20000, 'phase': FULL})


def cue_rainbow_fx(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'palette', 'id': 16, 'spread': 'all'})
    x.tell({'t': 'fx', 'kind': 'colour', 'fx': 'rainbow', 'size': FULL, 'speed': 30000, 'phase': FULL})


def cue_pulse_orange(x):
    x.cmd({'t': 'sel', 'fixtures': PARS}); prog_dim(x, PARS); c1(x, 255, 128, 0)
    x.tell({'t': 'fx', 'kind': 'colour', 'fx': 'pulse', 'size': FULL, 'speed': 30000, 'phase': 0})


def cue_effect_lava(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'palette', 'id': 8, 'spread': 'all'})
    x.tell({'t': 'effect', 'fx': 'running', 'sx': 200, 'ix': 128, 'pal': 8})


def cue_effect_solid_magenta(x):
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); x.tell({'t': 'effect', 'fx': 'solid', 'pal': 0}); c1(x, 255, 0, 255)


def cue_intensity_sine(x):
    x.cmd({'t': 'sel', 'fixtures': PARS}); prog_dim(x, PARS); c1(x, 255, 0, 0)
    x.tell({'t': 'fx', 'kind': 'intensity', 'fx': 'sine', 'size': FULL, 'speed': 30000, 'phase': FULL})


def cue_spot_red(x):
    x.cmd({'t': 'sel', 'fixtures': [SPOT]}); prog_dim(x, [SPOT]); x.tell({'t': 'wheel', 'match': True}); c1(x, 255, 0, 0)


def cue_solid_then_palette(x):
    # Solid takes colour 1 only (WLED hides the palette there): a palette picked
    # while it runs stops it and shows; started with a palette on, the palette goes off
    x.cmd({'t': 'sel', 'fixtures': [BAR]}); c1(x, 255, 0, 0)
    x.tell({'t': 'palette', 'id': 16, 'spread': 'all'}); x.tell({'t': 'effect', 'fx': 'solid', 'pal': 16})
    x.tell({'t': 'palette', 'id': 11, 'spread': 'all'})


# cues made by selecting a GROUP (as the app: groups only, the box adds their fixtures)
def cue_group_blue(x):
    x.cmd({'t': 'sel', 'fixtures': [], 'groups': [1]}); prog_dim(x, PARS); c1(x, 0, 0, 255)


def cue_group_half_green(x):
    x.cmd({'t': 'sel', 'fixtures': [], 'groups': [2]}); prog_dim(x, [1, 2]); c1(x, 0, 255, 0)


def cue_two_groups_steps(x):
    x.cmd({'t': 'sel', 'fixtures': [], 'groups': [2, 3]}); prog_dim(x, PARS)
    c1(x, 255, 0, 0); c1(x, 0, 0, 255, 'C2')
    x.tell({'t': 'fx', 'kind': 'colour', 'fx': 'steps', 'from': 'slots', 'count': 2, 'size': FULL, 'speed': 0, 'phase': FULL})


def two(x):  # two frames 0.5 s apart
    d1 = x.dmx(0.3)
    time.sleep(0.5)
    return d1, x.dmx(0.3)


CUES = [
    ('Red', cue_red, 'PARs: R 255, G B W 0',
     lambda x: all(par(x.dmx(), f) == (255, 255, 0, 0, 0) for f in PARS), lambda x: par(x.dmx(), 1)),
    ('White', cue_white, 'PARs: white on the W emitter only (accurate)',
     lambda x: all(par(x.dmx(), f) == (255, 0, 0, 0, 255) for f in PARS), lambda x: par(x.dmx(), 1)),
    ('Blue all', cue_blue_all, 'PARs B 255, BAR all blue, SPOT wheel on Blue (64)',
     lambda x: (lambda d: par(d, 1)[3] == 255 and all(c == (0, 0, 255) for c in bar(d)) and d[SPOT_AT + 1] == 64)(x.dmx()),
     lambda x: (lambda d: (par(d, 1), bar(d)[0], d[SPOT_AT + 1]))(x.dmx())),
    ('Rainbow over all', cue_rainbow_all, 'BAR: 8 different hues along the bar',
     lambda x: len(set(bar(x.dmx()))) >= 6, lambda x: bar(x.dmx())[:4]),
    ('Rainbow per group', cue_rainbow_groups, 'PARs one rainbow, BAR its own: PAR 1 = BAR cell 1',
     lambda x: (lambda d: par(d, 1)[1:4] == bar(d)[0] and par(d, 1) != par(d, 4))(x.dmx()),
     lambda x: (lambda d: (par(d, 1), par(d, 4), bar(d)[0]))(x.dmx())),
    ('Rainbow solid', cue_rainbow_solid, 'BAR: every cell the same colour',
     lambda x: len(set(bar(x.dmx()))) == 1, lambda x: bar(x.dmx())[:2]),
    ('* Color 1 green', cue_color1_green, 'BAR: all green (the palette made of C1)',
     lambda x: all(c == (0, 255, 0) for c in bar(x.dmx())), lambda x: bar(x.dmx())[:2]),
    ('Steps 3 C1-C3', cue_steps3, 'BAR: only red, green and blue, all three',
     lambda x: set(bar(x.dmx())) == {(255, 0, 0), (0, 255, 0), (0, 0, 255)}, lambda x: set(bar(x.dmx()))),
    ('Fade 2 Red & Blue', cue_fade2_palette, 'BAR: reds and blues only, no green',
     lambda x: all(c[1] < 40 for c in bar(x.dmx())) and any(c[0] > 100 or c[2] > 100 for c in bar(x.dmx())),
     lambda x: bar(x.dmx())[:4]),
    ('Rainbow FX', cue_rainbow_fx, 'BAR: rainbow that moves (the palette is off)',
     lambda x: (lambda p: bar(p[0]) != bar(p[1]) and len(set(bar(p[1]))) >= 4)(two(x)), lambda x: bar(x.dmx())[:3]),
    ('Pulse orange', cue_pulse_orange, 'PARs: orange (G about half of R) that pulses',
     lambda x: (lambda p: par(p[0], 1) != par(p[1], 1) and all(abs(par(d, 1)[2] * 2 - par(d, 1)[1]) <= 6 for d in p))(two(x)),
     lambda x: par(x.dmx(), 1)),
    ('Effect Running Lava', cue_effect_lava, 'BAR: lava colours (no blue) that move',
     lambda x: (lambda p: bar(p[0]) != bar(p[1]) and all(c[2] < 60 for c in bar(p[1])))(two(x)), lambda x: bar(x.dmx())[:4]),
    ('Effect Solid C1', cue_effect_solid_magenta, 'BAR: all magenta (effect Solid, Default palette = C1)',
     lambda x: all(c == (255, 0, 255) for c in bar(x.dmx())), lambda x: bar(x.dmx())[:2]),
    ('Intensity sine', cue_intensity_sine, 'PARs: red, the dimmer moves',
     lambda x: (lambda p: par(p[0], 1)[0] != par(p[1], 1)[0] and par(p[1], 1)[1] == 255)(two(x)), lambda x: par(x.dmx(), 1)),
    ('Spot red', cue_spot_red, 'SPOT: dimmer 255, wheel on Red (32)',
     lambda x: (lambda d: d[SPOT_AT] == 255 and d[SPOT_AT + 1] == 32)(x.dmx()), lambda x: tuple(x.dmx()[SPOT_AT:SPOT_AT + 2])),
    ('Group ALL PARS blue', cue_group_blue, 'group ALL PARS: the 4 PARs blue',
     lambda x: all(par(x.dmx(), f) == (255, 0, 0, 255, 0) for f in PARS), lambda x: [par(x.dmx(), f) for f in PARS]),
    ('Group PARS 1+2 green', cue_group_half_green, 'group PARS 1+2: PAR 1, 2 green, PAR 3, 4 dark',
     lambda x: (lambda d: par(d, 1)[2] == 255 and par(d, 2)[2] == 255 and par(d, 3)[0] == 0 and par(d, 4)[0] == 0)(x.dmx()),
     lambda x: [par(x.dmx(), f) for f in PARS]),
    ('Groups 1+2 / 3+4 steps', cue_two_groups_steps, 'groups PARS 1+2 and 3+4: STEPS 2, red and blue',
     lambda x: {par(x.dmx(), f)[1:4] for f in PARS} == {(255, 0, 0), (0, 0, 255)}, lambda x: [par(x.dmx(), f) for f in PARS]),
    ('Solid, then Rainbow', cue_solid_then_palette, 'BAR: the Rainbow palette (it stopped effect Solid)',
     lambda x: len(set(bar(x.dmx()))) >= 6, lambda x: bar(x.dmx())[:4]),
]
# the groups each cue was recorded with (LOAD brings them back: EDIT shows them red)
CUE_GROUPS = {5: [1], 16: [1], 17: [2], 18: [2, 3]}


def build(x):
    x.cmd({'t': 'show', 'do': 'new', 'name': 'colour_check'})
    for p, v in LIB.items():
        x.cmd({'t': 'set', 'path': p, 'v': v})
    for f in PARS:
        x.cmd({'t': 'set', 'path': f'fixtures/{f}', 'v': {'type': 'par', 'mode': '5 ch', 'univ': 1, 'addr': PAR_AT[f] + 1, 'label': f'PAR {f}'}})
    x.cmd({'t': 'set', 'path': f'fixtures/{BAR}', 'v': {'type': 'bar', 'mode': '24 ch', 'univ': 1, 'addr': BAR_AT + 1, 'label': 'BAR'}})
    x.cmd({'t': 'set', 'path': f'fixtures/{SPOT}', 'v': {'type': 'spot', 'mode': '2 ch', 'univ': 1, 'addr': SPOT_AT + 1, 'label': 'SPOT'}})
    x.cmd({'t': 'set', 'path': 'groups/1', 'v': {'name': 'ALL PARS', 'fixtures': PARS}})
    x.cmd({'t': 'set', 'path': 'groups/2', 'v': {'name': 'PARS 1+2', 'fixtures': [1, 2]}})
    x.cmd({'t': 'set', 'path': 'groups/3', 'v': {'name': 'PARS 3+4', 'fixtures': [3, 4]}})
    x.cmd({'t': 'set', 'path': 'playbacks/1', 'v': {'label': 'Colour test'}})
    x.cmd({'t': 'edit', 'on': True})
    for n, (label, setup, *_rest) in enumerate(CUES, 1):
        x.cmd({'t': 'prog', 'do': 'clear_all'})
        x.tell({'t': 'palette', 'id': -1})
        x.tell({'t': 'wheel', 'match': False})
        setup(x)
        x.w.pump(0.2)
        x.cmd({'t': 'cue', 'pb': 1, 'do': 'record', 'cue': n})
        x.cmd({'t': 'set', 'path': f'playbacks/1/cues/{n}', 'v': {'label': label, 'fade': 0}})
    x.cmd({'t': 'prog', 'do': 'clear_all'})
    x.cmd({'t': 'edit', 'on': False})


def play(x):
    fails = 0
    x.cmd({'t': 'pb', 'pb': 1, 'do': 'release'})
    x.w.pump(0.3)
    for n, (label, _setup, expect, ok, seen) in enumerate(CUES, 1):
        x.cmd({'t': 'pb', 'pb': 1, 'do': 'go'})
        x.w.pump(0.6)
        good = ok(x)
        fails += 0 if good else 1
        print(f"{'ok  ' if good else 'FAIL'} cue {n:2} {label:20} {expect}" + ('' if good else f'\n       got {seen(x)}'))
    x.cmd({'t': 'pb', 'pb': 1, 'do': 'release'})
    return fails


def load_back(x):
    """LOAD each cue into the programmer (EDIT): it must give the same output."""
    fails = 0
    x.cmd({'t': 'edit', 'on': True})
    for n, (label, _setup, expect, ok, seen) in enumerate(CUES, 1):
        x.cmd({'t': 'prog', 'do': 'clear_all'})
        x.cmd({'t': 'cue', 'pb': 1, 'do': 'load', 'cue': n})
        x.w.pump(0.6)
        good = ok(x)
        groups = None
        if n in CUE_GROUPS:  # and its groups selected again (EDIT shows them red)
            x.w.texts.clear()
            x.w.send({'t': 'get', 'what': 'programmer/selection/groups'})
            m = x.w.wait(lambda m: m.get('t') == 'value', 3)
            groups = (m or {}).get('v')
            good = good and groups == CUE_GROUPS[n]
        fails += 0 if good else 1
        print(f"{'ok  ' if good else 'FAIL'} LOAD {n:2} {label:20}" + (f' groups {groups}' if groups is not None else '')
              + ('' if good else f'\n       got {seen(x)}'))
    x.cmd({'t': 'prog', 'do': 'clear_all'})
    x.cmd({'t': 'edit', 'on': False})
    return fails


if __name__ == '__main__':
    x = Box()
    if args and args[0] == 'load':
        x.cmd({'t': 'edit', 'on': True})
        x.cmd({'t': 'cue', 'pb': 1, 'do': 'load', 'cue': int(args[1])})
        print('loaded cue', args[1])
        sys.exit(0)
    build(x)
    f = play(x) + load_back(x)
    print(f'{2 * len(CUES) - f} of {2 * len(CUES)} checks as expected (play and LOAD)')
    sys.exit(1 if f else 0)
