# Makes the WOFF2 collection fixtures of tests/formats_test.odin:
# collection.ttc, three subsets of Inter (Regular; a twin of it with another
# OS/2 weight and name, sharing its other tables; Bold), each made canonical
# by fontTools and saved together by fontTools' TTCollection (the
# reference), and its WOFF2 encodings (collection.woff2: glyf and loca
# transformed; collection-hmtx.woff2: hmtx too). fontTools has no WOFF2
# collection encoder: this one takes its glyf and hmtx transforms and
# Brotli. Run from the repository root, with fontTools and brotli:
#   nix shell --impure --expr 'let p = (builtins.getFlake "nixpkgs").legacyPackages.x86_64-linux;
#     in p.python3.withPackages (ps: [ps.fonttools ps.brotli])' -c python3 tests/data/formats/woff2_collection.py tests/data/formats
import io, struct, sys
import brotli
from fontTools.ttLib import TTFont, TTCollection, woff2
from fontTools.ttLib.woff2 import WOFF2GlyfTable, WOFF2LocaTable, WOFF2HmtxTable, packBase128, pack255UShort, getKnownTagIndex
from fontTools import subset

def ft_compress(data, tables=None):
    out = io.BytesIO(); woff2.compress(io.BytesIO(data), out, transform_tables=tables); return out.getvalue()
def ft_decompress(data):
    out = io.BytesIO(); woff2.decompress(io.BytesIO(data), out); return out.getvalue()
def canon(data): return ft_decompress(ft_compress(data))

def subset_of(path, text):
    opts = subset.Options(); opts.layout_features = ['*']; opts.name_IDs = ['*']
    f = TTFont(path); s = subset.Subsetter(opts); s.populate(text=text); s.subset(f)
    b = io.BytesIO(); f.save(b); return canon(b.getvalue())

def ttc_of(fonts):
    c = TTCollection(); c.fonts = [TTFont(io.BytesIO(d), recalcBBoxes=False, recalcTimestamp=False) for d in fonts]
    b = io.BytesIO(); c.save(b); return b.getvalue()

def ft_ttc_resave(data):
    c = TTCollection(io.BytesIO(data), recalcBBoxes=False, recalcTimestamp=False)
    b = io.BytesIO(); c.save(b); return b.getvalue()

def parse_ttc(data):
    n = struct.unpack('>I', data[8:12])[0]
    fonts = []
    for k in range(n):
        off = struct.unpack('>I', data[12 + 4*k:16 + 4*k])[0]
        flavor, nt = struct.unpack('>IH', data[off:off+6])
        tabs = []
        for i in range(nt):
            tag, cs, o, l = struct.unpack('>4sIII', data[off+12+16*i:off+28+16*i])
            tabs.append((tag.decode('latin1'), o, l))
        fonts.append((flavor, tabs))
    return fonts

def encode(ttc, transform=True, hmtx=False):
    fonts = parse_ttc(ttc)
    unique = []   # (tag, offset, length, font index)
    seen = {}
    for fi, (flavor, tabs) in enumerate(fonts):
        tags = {t: (o, l) for t, o, l in tabs}
        for t, o, l in sorted(tabs):
            if t == 'loca': continue
            if o not in seen:
                seen[o] = len(unique); unique.append((t, o, l, fi))
                if t == 'glyf' and 'loca' in tags:
                    lo, ll = tags['loca']
                    assert lo not in seen
                    seen[lo] = len(unique); unique.append(('loca', lo, ll, fi))
    body = b''; directory = b''
    for t, o, l, fi in unique:
        raw = ttc[o:o+l]
        data, version, transformed = raw, 0, False
        if transform and t in ('glyf', 'loca'):
            font = TTFont(io.BytesIO(ttc), fontNumber=fi, recalcBBoxes=False, recalcTimestamp=False)
            if t == 'glyf':
                font['maxp']; font['head']
                loca = WOFF2LocaTable(); loca.decompile(font.reader['loca'], font); font.tables['loca'] = loca
                g = WOFF2GlyfTable(); g.decompile(raw, font); font.tables['glyf'] = g
                data = g.transform(font)
            else:
                data = b''
            transformed = True
        elif t in ('glyf', 'loca'):
            version = 3
        elif hmtx and t == 'hmtx':
            font = TTFont(io.BytesIO(ttc), fontNumber=fi, recalcBBoxes=False, recalcTimestamp=False)
            for d in ('maxp', 'head', 'hhea', 'loca', 'glyf'): font[d]
            h = WOFF2HmtxTable(); h.decompile(raw, font); font.tables['hmtx'] = h
            d = h.transform(font)
            if d is not None: data, version, transformed = d, 1, True
        flags = getKnownTagIndex(t) | (version << 6)
        e = bytes([flags])
        if flags & 63 == 63: e += t.encode('latin1')
        e += packBase128(l)
        if transformed: e += packBase128(len(data))
        directory += e; body += data
    coll = struct.pack('>I', 0x00010000) + pack255UShort(len(fonts))
    for flavor, tabs in fonts:
        coll += pack255UShort(len(tabs)) + struct.pack('>I', flavor)
        for t, o, l in tabs: coll += pack255UShort(seen[o])
    comp = brotli.compress(body, mode=brotli.MODE_FONT)
    head_len = 48 + len(directory) + len(coll)
    total = head_len + len(comp); padded = (total + 3) & ~3
    hdr = struct.pack('>4s4sIHHIIHHIIIII', b'wOF2', b'ttcf', padded, len(unique), 0, len(ttc), len(comp), 1, 0, 0, 0, 0, 0, 0)
    out = hdr + directory + coll + comp
    return out + b'\0' * (padded - len(out))

inter = 'assets/fonts/Inter-Regular.ttf'
bold = 'assets/fonts/Inter-Bold.ttf'
a = subset_of(inter, 'Salad k éÅfi 12')
b = subset_of(bold, 'Salad k éÅfi 12')
# A twin of a with another OS/2 weight: it shares a's other tables.
f = TTFont(io.BytesIO(a)); f['OS/2'].usWeightClass = 500; f['name'].setName('Gler Twin', 1, 3, 1, 0x409)
bb = io.BytesIO(); f.save(bb); twin = canon(bb.getvalue())
ttc = ttc_of([a, twin, b])
assert ft_ttc_resave(ttc) == ttc, 'not a fixed point'
out = sys.argv[1]
open(out + '/collection.ttc', 'wb').write(ttc)
open(out + '/collection.woff2', 'wb').write(encode(ttc))
open(out + '/collection-hmtx.woff2', 'wb').write(encode(ttc, hmtx=True))
for n in ('collection.ttc', 'collection.woff2', 'collection-hmtx.woff2'):
    print(n, len(open(out + '/' + n, 'rb').read()))
