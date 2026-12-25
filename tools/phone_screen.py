"""Whether a phone's screen shows what its app means to draw (android_smoke.py,
ios_smoke.py): the app's own `screenshot`, which the CPU draws at one px a logical
px, against the px of the screen."""

import struct
import zlib


def decode_png(data):
    """Width, height and the RGBA rows of an 8 bit RGBA PNG."""
    w, h, depth, kind = struct.unpack('>IIBB', data[16:26])
    assert (depth, kind) == (8, 6), f'a PNG of {depth} bit, type {kind}'
    body, at = b'', 8
    while at < len(data):
        n, name = struct.unpack('>I4s', data[at:at + 8])
        if name == b'IDAT':
            body += data[at + 8:at + 8 + n]
        at += n + 12
    raw, step = zlib.decompress(body), w * 4
    rows, up = [], bytearray(step)
    for y in range(h):
        kind, row = raw[y * (step + 1)], bytearray(raw[y * (step + 1) + 1:(y + 1) * (step + 1)])
        if kind:
            for k in range(step):
                a, b, c = row[k - 4] if k >= 4 else 0, up[k], up[k - 4] if k >= 4 else 0
                if kind == 4:
                    p = a + b - c
                    d = (abs(p - a), abs(p - b), abs(p - c))
                    add = a if d[0] <= d[1] and d[0] <= d[2] else b if d[1] <= d[2] else c
                else:
                    add = (0, a, b, (a + b) // 2)[kind]
                row[k] = (row[k] + add) & 255
        rows.append(row)
        up = row
    return w, h, rows


def shows(png, screen, scale, place):
    """'' when the screen shows the picture `png`, else what is wrong. `screen(x, y)`
    is the (r, g, b) of a px. Only where the picture is one color around a point is
    looked at: text and edges fall on other px at another scale."""
    w, h, rows = decode_png(png)
    colors, points, off, first = set(), 0, 0, ''
    for y in range(3, h - 3, 5):
        for x in range(3, w - 3, 5):
            c = bytes(rows[y][x * 4:x * 4 + 3])
            if any(bytes(rows[y + dy][(x + dx) * 4:(x + dx) * 4 + 3]) != c for dx in (-2, 0, 2) for dy in (-2, 0, 2)):
                continue
            got = screen(int((x + 0.5) * scale) + place[0], int((y + 0.5) * scale) + place[1])
            colors.add(c)
            points += 1
            if max(abs(a - b) for a, b in zip(got, c)) > 8:
                off += 1
                first = first or f'({x},{y}) is {got}, not {tuple(c)}'
    if len(colors) < 3:
        return f'the picture has {len(colors)} plain colors: nothing to tell it by'
    return f'{off} of {points} points differ, the first: {first}' if off > points * 0.01 else ''
