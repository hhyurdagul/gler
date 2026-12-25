package gler_tests

import "core:testing"
import "../gler"

// Fonts whose 'GPOS' leaves out anchors: a base, a ligature's component or a
// mark that takes no mark of a class, a cursive glyph nothing joins on one
// side. OpenType writes such an anchor as offset 0: the glyphs then stay
// where they are. kb_text_shape read through a null pointer for a
// ligature's (nix/kbts-null-anchor.patch): the Khmer word "ផ៉ៅ" in Noto
// Sans Khmer crashed the app, and so does the ligature case here without
// the patch.

@(private = "file")
put :: proc(b: ^[dynamic]byte, values: ..int) {
	for v in values do synthetic_put16(b, v)
}

// "=" (glyph 1, of 'GDEF' class `class`) and ">" (glyph 2, a base), 600 wide,
// and three combining marks without an advance: U+0301 (glyph 3), U+0302
// (glyph 4) and U+0303 (glyph 5); with one 'GPOS' lookup of `type` in
// `feature`, whose subtable is `subtable`.
@(private = "file")
anchor_font :: proc(feature: string, type, class: int, subtable: []byte) -> []byte {
	cmap := synthetic_buf(64)
	put(&cmap, 0, 1, 3, 1)
	synthetic_put32(&cmap, 12)
	put(&cmap, 4, 16 + 8 * 3, 0, 6, 0, 0, 0) // format 4, three segments
	put(&cmap, 0x3E, 0x303, 0xFFFF, 0) // endCode, reservedPad
	put(&cmap, 0x3D, 0x301, 0xFFFF) // startCode
	put(&cmap, (1 - 0x3D) & 0xFFFF, (3 - 0x301) & 0xFFFF, 1) // idDelta
	put(&cmap, 0, 0, 0) // idRangeOffset
	hhea := synthetic_buf(36)
	synthetic_put32(&hhea, 0x00010000)
	put(&hhea, 800, (-200) & 0xFFFF, 0, 600, 0, 0, 600, 1, 0, 0, 0, 0, 0, 0, 0, 6) // ...numberOfHMetrics 6
	hmtx := synthetic_buf(24)
	put(&hmtx, 600, 0, 600, 0, 600, 0, 0, 0, 0, 0, 0, 0)
	maxp := synthetic_buf(32)
	synthetic_put32(&maxp, 0x00010000)
	put(&maxp, 6, 4, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0)
	loca := synthetic_buf(14)
	put(&loca, 0, 0, 0, 0, 0, 0, 0) // no glyph has an outline
	gdef := synthetic_buf(28)
	put(&gdef, 1, 0, 12, 0, 0, 0) // version 1.0, GlyphClassDef at 12
	put(&gdef, 1, 1, 5, class, 1, 3, 3, 3) // ClassDef format 1 from glyph 1
	gpos := synthetic_buf(56 + len(subtable))
	put(&gpos, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	put(&gpos, 1)
	append(&gpos, 'D', 'F', 'L', 'T')
	put(&gpos, 8, 4, 0) // Script: default LangSys 4 on
	put(&gpos, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	put(&gpos, 1)
	append(&gpos, ..transmute([]byte)feature)
	put(&gpos, 8, 0, 1, 0) // Feature: lookup 0
	put(&gpos, 1, 4) // LookupList: lookup at 4
	put(&gpos, type, 0, 1, 8) // Lookup: subtable 8 on
	append(&gpos, ..subtable)
	return synthetic_glyf_font_with(0x3D, {"cmap", "hhea", "hmtx", "maxp", "loca", "GDEF", "GPOS"}, {cmap[:], hhea[:], hmtx[:], maxp[:], loca[:], gdef[:], gpos[:]})
}

// A subtable attaching U+0301 (class 0) and U+0302 (class 1) by their (100,
// 800) to glyph `base`, which has an anchor, (300, 700), for class 0 alone.
// `ligature`: MarkLigPosFormat1, of one component; else MarkBasePosFormat1
// (or MarkMarkPosFormat1, the same).
@(private = "file")
attach :: proc(base: int, ligature := false) -> []byte {
	b := synthetic_buf(64)
	put(&b, 1, 12, 20, 2, 26, 42) // coverages, two classes, arrays
	put(&b, 1, 2, 3, 4) // mark coverage
	put(&b, 1, 1, base) // base coverage
	put(&b, 2, 0, 10, 1, 10, 1, 100, 800) // MarkArray: classes 0 and 1, their anchor
	if ligature do put(&b, 1, 4) // LigatureArray: its LigatureAttach, laid out as a BaseArray of components
	put(&b, 1, 6, 0, 1, 300, 700) // BaseArray: an anchor, none, and the anchor
	return b[:]
}

// CursivePosFormat1: "=" has an exit, (500, 100), and no entry; ">" an entry,
// (50, 0), and no exit.
@(private = "file")
cursive :: proc() -> []byte {
	b := synthetic_buf(34)
	put(&b, 1, 14, 2) // coverage, two glyphs
	put(&b, 0, 22, 28, 0) // entry and exit of each
	put(&b, 1, 2, 1, 2) // coverage
	put(&b, 1, 500, 100)
	put(&b, 1, 50, 0)
	return b[:]
}

@(test)
font_without_some_anchors_shapes :: proc(t: ^testing.T) {
	Glyph :: struct {
		id:     u16,
		x:      f32,
		offset: [2]f32,
	}
	// The mark's anchor on the base's, from the pen after its 600.
	ON_BASE :: [2]f32{300 - 100 - 600, 700 - 800}
	// (On another mark: no advance between them.)
	ON_MARK :: [2]f32{300 - 100, 700 - 800}
	Case :: struct {
		name, text: string,
		glyphs:     []Glyph,
	}
	for font in ([?]struct {
		data:  []byte,
		cases: []Case,
	} {
		{anchor_font("mark", 5, 2, attach(1, ligature = true)), {
			{"mark to ligature", "=\u0301", {{1, 0, {}}, {3, 600, ON_BASE}}},
			{"mark to ligature, no anchor", "=\u0302", {{1, 0, {}}, {4, 600, {}}}},
		}},
		{anchor_font("mark", 4, 1, attach(1)), {
			{"mark to base", "=\u0301", {{1, 0, {}}, {3, 600, ON_BASE}}},
			{"mark to base, no anchor", "=\u0302", {{1, 0, {}}, {4, 600, {}}}},
		}},
		{anchor_font("mkmk", 6, 1, attach(5)), {
			{"mark to mark", "=\u0303\u0301", {{1, 0, {}}, {5, 600, {}}, {3, 600, ON_MARK}}},
			{"mark to mark, no anchor", "=\u0303\u0302", {{1, 0, {}}, {5, 600, {}}, {4, 600, {}}}},
		}},
		{anchor_font("curs", 3, 1, cursive()), {
			{"cursive", "=>", {{1, 0, {}}, {2, 500, {-50, 100}}}},
			{"cursive, no entry", "==", {{1, 0, {}}, {1, 600, {}}}},
			{"cursive, no exit", ">>", {{2, 0, {}}, {2, 600, {}}}},
			{"cursive, neither", ">=", {{2, 0, {}}, {1, 600, {}}}},
		}},
	}) {
		ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		defer gler.destroy(ui)
		testing.expect_value(t, gler.add_font(ui, "Anchors", font.data), "")
		gler.add_stylesheet(ui, "t.css", `text { font-family: Anchors }`)
		for c in font.cases {
			gler.mount(ui, gler.text(c.text))
			gler.update(ui)
			shaped := false
			for key, s in ui.fonts.shaped do if key.text == c.text {
				shaped = true
				if !testing.expectf(t, len(s.glyphs) == len(c.glyphs), "%s: %d glyphs", c.name, len(s.glyphs)) do continue
				for g, k in s.glyphs {
					testing.expectf(t, Glyph{g.id, g.x, g.offset} == c.glyphs[k], "%s: glyph %d is %d at %v, offset %v, not %v", c.name, k, g.id, g.x, g.offset, c.glyphs[k])
				}
			}
			testing.expectf(t, shaped, "%s: not shaped", c.name)
		}
	}
}
