"""Closed-loop check of the COLOUR FX workflows on the PC box: what a user does
on the COLOUR page (FX on, a palette, another palette, C1-C3, the count),
step by step, with the DMX the box sends read back after each step.

    python colour_fx_check.py            (the PC box on 127.0.0.1:8090: it replaces the show)
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import colour_show_check as t  # noqa: E402  (the same show: PARs, BAR 8 x RGB, SPOT)

FULL = 65535
fails = 0


def check(name, ok, got=''):
    global fails
    fails += 0 if ok else 1
    print(('ok   ' if ok else 'FAIL ') + name + ('' if ok else f'\n       got {got}'))


def cells(x, wait=0.4):
    x.w.pump(wait)
    return t.bar(x.dmx())


def frames(x, n=6, gap=0.35):  # the BAR's colours over a few moments
    out = []
    for _ in range(n):
        out += cells(x, gap)
    return out


def fx(x, name, **kw):
    x.tell(dict({'t': 'fx', 'kind': 'colour', 'fx': name, 'size': FULL, 'speed': 0, 'phase': FULL}, **kw))


x = t.Box()
t.build(x)
x.cmd({'t': 'edit', 'on': True})


def fresh():
    x.cmd({'t': 'prog', 'do': 'clear_all'})
    x.tell({'t': 'palette', 'id': -1})
    x.cmd({'t': 'sel', 'fixtures': [t.BAR]})


green = lambda c: c[1] > c[0] + 40 and c[1] > c[2] + 20  # noqa: E731
reddish_or_blue = lambda c: c[1] < 60  # noqa: E731

# 1. FADE 2 from the palette Red & Blue, then another palette (Forest): the FX follows it
fresh()
x.tell({'t': 'palette', 'id': 16, 'spread': 'all'})
fx(x, 'fade', **{'from': 'palette', 'pal': 16, 'count': 2, 'speed': 20000})
b = frames(x)
check('FADE 2 on Red & Blue: reds and blues, no green', all(reddish_or_blue(c) for c in b), b[:4])
x.tell({'t': 'palette', 'id': 10, 'spread': 'all'})
b = frames(x)
check('then palette Forest: the FADE takes it (greens)', sum(green(c) for c in b) > len(b) // 2, b[:4])
x.tell({'t': 'palette', 'id': 16, 'spread': 'all'})
b = frames(x)
check('and back to Red & Blue: no green again', all(reddish_or_blue(c) for c in b), b[:4])

# 2. STEPS from C1 C2 (2 colours), then C2 changed: the new colour shows
fresh()
t.c1(x, 255, 0, 0)
t.c1(x, 0, 0, 255, 'C2')
fx(x, 'steps', **{'from': 'slots', 'count': 2})
s = set(cells(x, 0.6))
check('STEPS 2 from C1 C2: red and blue', s == {(255, 0, 0), (0, 0, 255)}, s)
t.c1(x, 0, 255, 0, 'C2')
s = set(cells(x, 0.6))
check('then C2 green: red and green', s == {(255, 0, 0), (0, 255, 0)}, s)

# 3. SNAP from C1 C2 C3: only those three, hard (no in-between colours)
fresh()
t.c1(x, 255, 255, 0)
t.c1(x, 0, 255, 255, 'C2')
t.c1(x, 255, 0, 255, 'C3')
fx(x, 'snap', **{'from': 'slots', 'count': 3, 'speed': 30000})
s = set(frames(x))
check('SNAP from C1 C2 C3: yellow, cyan, magenta only', s <= {(255, 255, 0), (0, 255, 255), (255, 0, 255)} and len(s) >= 2, s)

# 4. SNAP from the palette, 4 colours
fresh()
x.tell({'t': 'palette', 'id': 11, 'spread': 'all'})
fx(x, 'snap', **{'from': 'palette', 'pal': 11, 'count': 4})
s = set(cells(x, 0.6))
check('SNAP 4 from Rainbow: 4 colours, the palette stays on', len(s) == 4 and t.Box and True, s)
st = None
x.w.texts.clear()
x.w.send({'t': 'get', 'what': 'programmer/palette'})
m = x.w.wait(lambda m: m.get('t') == 'value', 3)
check('  (SNAP does not switch the palette off)', ((m or {}).get('v') or {}).get('id') == 11, m)

# 5. STEPS 6 from Rainbow: 6 colours
fresh()
x.tell({'t': 'palette', 'id': 11, 'spread': 'all'})
fx(x, 'steps', **{'from': 'palette', 'pal': 11, 'count': 6})
s = set(cells(x, 0.6))
check('STEPS 6 from Rainbow: 6 colours on the 8 cells', len(s) == 6, s)

# 6. Direction changed: still the same colours (it only changes the order)
fx(x, 'steps', **{'from': 'palette', 'pal': 11, 'count': 6, 'dir': 'back'})
s2 = set(cells(x, 0.6))
check('  direction back: the same 6 colours', s2 == s, s2)

# 7. RAINBOW and FULL SINES are different: RAINBOW full colours (one channel off), SINES soft mixes
fresh()
fx(x, 'rainbow', speed=20000)
b = frames(x)
check('RAINBOW: saturated (always one of R G B near 0)', all(min(c) < 10 for c in b), b[:4])
fresh()
fx(x, 'sines', speed=20000)
b = frames(x)
check('FULL SINES: softer mixes (often all three on)', sum(min(c) > 30 for c in b) > len(b) // 4, b[:4])

x.cmd({'t': 'prog', 'do': 'clear_all'})
x.cmd({'t': 'edit', 'on': False})
print('fails', fails)
sys.exit(1 if fails else 0)
