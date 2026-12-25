"""phone_screen.shows tells a screen that shows a picture from one that does not."""

import struct
import unittest
import zlib

import phone_screen

W, H, SCALE, PLACE = 120, 90, 2.5, (0, 63)
BACK, BUTTON, INK = (16, 18, 22), (60, 110, 230), (240, 240, 245)


def picture(x, y):
    """A background, a small button and some text (lines 2 px wide)."""
    if 40 <= x < 80 and 50 <= y < 66:
        return BUTTON
    if 30 <= x < 90 and 20 <= y < 36 and x // 2 % 3 == 0:
        return INK
    return (90, 20, 20) if y >= 72 else BACK


def png():
    rows = b''.join(b'\0' + b''.join(bytes(picture(x, y)) + b'\xff' for x in range(W)) for y in range(H))

    def chunk(name, body):
        return struct.pack('>I', len(body)) + name + body + struct.pack('>I', zlib.crc32(name + body))
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')


def screen(show):
    def px(x, y):
        x, y = int((x - PLACE[0]) / SCALE), int((y - PLACE[1]) / SCALE)
        return show(min(max(x, 0), W - 1), min(max(y, 0), H - 1))
    return px


class Shows(unittest.TestCase):
    def check(self, show):
        return phone_screen.shows(png(), screen(show), SCALE, PLACE)

    def test_the_same(self):
        self.assertEqual(self.check(picture), '')

    def test_only_the_background(self):
        self.assertNotEqual(self.check(lambda x, y: BACK), '')

    def test_no_text(self):
        self.assertIn('text', self.check(lambda x, y: BACK if picture(x, y) == INK else picture(x, y)))

    def test_no_button(self):
        self.assertNotEqual(self.check(lambda x, y: BACK if picture(x, y) == BUTTON else picture(x, y)), '')

    def test_black(self):
        self.assertNotEqual(self.check(lambda x, y: (0, 0, 0)), '')


if __name__ == '__main__':
    unittest.main()
