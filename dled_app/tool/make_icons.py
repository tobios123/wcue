"""Draws the app icons of WCUE LED: the W of the logo, two crossing light
beams (packages/dled_ui/lib/dled_logo.dart). Only Python itself is needed.

  cd dled_app && python tool/make_icons.py

Writes the web icons, the Windows .ico and Android's launcher icons. Android 8
and later use the adaptive icon (res/mipmap-anydpi-v26), drawn as a vector.
"""
import os
import struct
import zlib

APP = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
BACK = (0x0E, 0x12, 0x17)
# in a 100 x 100 drawing, later ones on top
W = [((0x29, 0xB6, 0xF6), [(22, 90), (1, 12), (64, 12), (38, 90)]),
     ((0xFF, 0xB0, 0x20), [(62, 90), (36, 12), (99, 12), (78, 90)]),
     ((0xFF, 0xFF, 0xFF), [(36, 12), (64, 12), (50, 54)])]


def inside(poly, x, y):
    odd = False
    for (x0, y0), (x1, y1) in zip(poly, poly[1:] + poly[:1]):
        if (y0 > y) != (y1 > y) and x < x0 + (y - y0) * (x1 - x0) / (y1 - y0):
            odd = not odd
    return odd


def draw(size, scale=0.68, radius=22):
    """RGBA rows; scale: of the W, radius: of the corners (0: a full square)."""
    # the middle of the W (50, 51) in the middle of the icon
    shapes = [(c, [(50 + (x - 50) * scale, 50.68 + (y - 51) * scale) for x, y in p]) for c, p in W]
    if not radius:
        shapes = [(c, [(x, y - 0.68) for x, y in p]) for c, p in shapes]
    n = 8 if size < 100 else 4  # samples a pixel, each way
    rows = []
    for py in range(size):
        row = bytearray()
        for px in range(size):
            r = g = b = a = 0
            for sy in range(n):
                y = (py + (sy + 0.5) / n) * 100 / size
                for sx in range(n):
                    x = (px + (sx + 0.5) / n) * 100 / size
                    dx, dy = max(radius - x, x - 100 + radius, 0), max(radius - y, y - 100 + radius, 0)
                    if dx * dx + dy * dy > radius * radius:
                        continue
                    c = BACK
                    for col, p in shapes:
                        if inside(p, x, y):
                            c = col
                    r, g, b, a = r + c[0], g + c[1], b + c[2], a + 1
            row += bytes([round(r / a), round(g / a), round(b / a), round(255 * a / n / n)]) if a else bytes(4)
        rows.append(bytes(row))
    return rows


def png(rows):
    def chunk(t, d):
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    size = len(rows)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(b''.join(b'\0' + r for r in rows), 9)) + chunk(b'IEND', b''))


def bmp(rows):
    """An .ico entry as Windows wants the small ones: BGRA, bottom up, and an empty mask."""
    size = len(rows)
    px = b''.join(bytes(r[i + k] for i in range(0, len(r), 4) for k in (2, 1, 0, 3)) for r in reversed(rows))
    mask = bytes((size + 31) // 32 * 4 * size)
    return struct.pack('<IiiHHIIiiII', 40, size, size * 2, 1, 32, 0, len(px) + len(mask), 0, 0, 0, 0) + px + mask


def ico(sizes):
    images = [png(draw(s)) if s == 256 else bmp(draw(s)) for s in sizes]
    head, at = struct.pack('<HHH', 0, 1, len(sizes)), 6 + 16 * len(sizes)
    for s, d in zip(sizes, images):
        head += struct.pack('<BBBBHHII', s % 256, s % 256, 0, 0, 1, 32, len(d), at)
        at += len(d)
    return head + b''.join(images)


def write(path, data):
    path = os.path.join(APP, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as f:
        f.write(data)
    print(len(data), os.path.relpath(path, APP))


def adaptive():
    """Android cuts its own shape out of 108 x 108; only a circle of 66 is always seen."""
    s = 0.52
    paths = ''.join(
        '    <path android:fillColor="#%02X%02X%02X" android:pathData="M%sZ"/>\n' %
        (*c, 'L'.join(f'{54 + (x - 50) * s:.2f},{54 + (y - 51) * s:.2f}' for x, y in p)) for c, p in W)
    res = 'android/app/src/main/res/'
    write(res + 'drawable/ic_launcher_foreground.xml', (
        '<?xml version="1.0" encoding="utf-8"?>\n<!-- made by tool/make_icons.py -->\n'
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="108dp" android:height="108dp"\n'
        '    android:viewportWidth="108" android:viewportHeight="108">\n' + paths + '</vector>\n').encode())
    write(res + 'values/ic_launcher_background.xml', (
        '<?xml version="1.0" encoding="utf-8"?>\n<!-- made by tool/make_icons.py -->\n<resources>\n'
        '    <color name="ic_launcher_background">#%02X%02X%02X</color>\n</resources>\n' % BACK).encode())
    write(res + 'mipmap-anydpi-v26/ic_launcher.xml', (
        '<?xml version="1.0" encoding="utf-8"?>\n<!-- made by tool/make_icons.py -->\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n</adaptive-icon>\n').encode())


if __name__ == '__main__':
    write('web/favicon.png', png(draw(32)))
    for s in (192, 512):
        write(f'web/icons/Icon-{s}.png', png(draw(s)))
        # maskable: a full square, the W inside the circle that is always seen
        write(f'web/icons/Icon-maskable-{s}.png', png(draw(s, scale=0.6, radius=0)))
    write('windows/runner/resources/app_icon.ico', ico([16, 20, 24, 32, 40, 48, 64, 128, 256]))
    for name, s in (('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)):
        write(f'android/app/src/main/res/mipmap-{name}/ic_launcher.png', png(draw(s)))
    adaptive()
