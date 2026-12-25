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
    is the (r, g, b) of a px. Edges fall on other px at another scale, so two things
    are looked at around points of the picture: where it is of one color, that the
    screen has it, for each color by itself (a small button counts as much as the
    background); where it is not (text, icons), that the screen is not either."""
    w, h, rows = decode_png(png)

    def around(x, y):
        return [bytes(rows[y + dy][(x + dx) * 4:(x + dx) * 4 + 3]) for dx in (-2, 0, 2) for dy in (-2, 0, 2)]

    def there(x, y):
        return screen(int((x + 0.5) * scale) + place[0], int((y + 0.5) * scale) + place[1])

    def spread(colors):
        return max(max(c[k] for c in colors) - min(c[k] for c in colors) for k in range(3))
    colors, detail, lost = {}, 0, 0  # color: [points, those the screen has otherwise, the first of them]
    for y in range(3, h - 3, 5):
        for x in range(3, w - 3, 5):
            near = around(x, y)
            if len(set(near)) == 1:
                c, got = colors.setdefault(near[0], [0, 0, '']), there(x, y)
                c[0] += 1
                if max(abs(a - b) for a, b in zip(got, near[0])) > 8:
                    c[1] += 1
                    c[2] = c[2] or f'({x},{y}) is {got}, not {tuple(near[0])}'
            elif spread(near) > 60:
                detail += 1
                lost += spread([there(x + dx, y + dy) for dx in (-2, -1, 0, 1, 2) for dy in (-2, -1, 0, 1, 2)]) < 30
    if len(colors) < 3 or detail < 5:
        return f'the picture has {len(colors)} plain colors and {detail} points of detail: too little to tell it by'
    points, off = sum(c[0] for c in colors.values()), sum(c[1] for c in colors.values())
    if off > points * 0.01:
        return f'{off} of {points} points differ, the first: {next(c[2] for c in colors.values() if c[2])}'
    for n, wrong, first in colors.values():
        if n >= 4 and wrong > n * 0.5:
            return f'{wrong} of the {n} points of one color differ, the first: {first}'
    return f'{lost} of {detail} points of text and edges are plain' if lost > detail * 0.2 else ''
