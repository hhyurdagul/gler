package skald

import "core:unicode"
import "core:unicode/utf8"
import kbts "vendor:kb_text_shape"

// Long runs of text shape in pieces. kb_text_shape sorts the glyphs a GSUB
// or GPOS lookup is to visit with an insertion sort, and the glyphs several
// lookups hand on to a later one arrive interleaved: shaping a run takes
// time quadratic in its length (35 KB of prose: 0.3 s, 70 KB: 1.6 s, all
// inside kbts' ShapeRun). Browsers cut text at word boundaries before
// shaping (Chromium's word cache) when the font has no kerning or ligature
// with a space. Here the font is asked at the cut itself: a cut after a
// space is taken only where the glyphs around it come out the same shaped
// together and shaped apart (`cut_is_free`: kerning, ligatures and the
// contextual alternates of Inter's "A - B" all show up as a difference), so
// the glyphs of a run cut there are the glyphs of the whole run. Text
// shorter than SHAPE_SEGMENT_BYTES (every normal paragraph) is shaped
// whole, as before.

// A run is cut at the first free cut this many bytes after the last one
// (`Fonts.segment_bytes` starts at this).
@(private)
SHAPE_SEGMENT_BYTES :: 1024

// Codepoints of context each side of a cut that are shaped to test it: more
// than any lookup of a font reaches (Inter's longest context is 12 glyphs).
@(private = "file")
CUT_CONTEXT :: 32

// Free cuts tried (spaces with a letter or digit after) before a run goes
// on whole to its end.
@(private = "file")
CUT_TRIES :: 16

@(private = "file")
Probe_Glyph :: struct {
	id:      u16,
	advance: i32,
	offset:  [2]i32,
}

// `text` shaped, as the glyphs it comes to (not where they came from).
@(private = "file")
probe_glyphs :: proc(ctx: ^kbts.shape_context, text: string, features: []Feature, out: ^[dynamic]Probe_Glyph) {
	kb_shape(ctx, text, features, false)
	run: kbts.run
	for kb_run(ctx, &run) {
		for g in kb_glyph(&run) {
			append(out, Probe_Glyph{g.Id, i32(g.AdvanceX), {i32(g.OffsetX), i32(g.OffsetY)}})
		}
	}
}

// The byte offset `n` codepoints from `at` in `text` (not past its ends).
@(private = "file")
step_runes :: proc(text: string, at, n: int) -> int {
	p := at
	if n >= 0 {
		for _ in 0 ..< n {
			if p >= len(text) do break
			p += 1
			for p < len(text) && !utf8.rune_start(text[p]) do p += 1
		}
	} else {
		for _ in 0 ..< -n {
			if p <= 0 do break
			p -= 1
			for p > 0 && !utf8.rune_start(text[p]) do p -= 1
		}
	}
	return p
}

// Whether `text` can be cut at byte offset `p` (after a space) with `ctx`'s
// font and `features`, its two sides shaped apart: the glyphs of the text
// around the cut are the same shaped whole as shaped in two.
@(private = "file")
cut_is_free :: proc(ctx: ^kbts.shape_context, text: string, p: int, features: []Feature) -> bool {
	lo, hi := step_runes(text, p, -CUT_CONTEXT), step_runes(text, p, CUT_CONTEXT)
	whole := make([dynamic]Probe_Glyph, 0, hi - lo, context.temp_allocator)
	probe_glyphs(ctx, text[lo:hi], features, &whole)
	apart := make([dynamic]Probe_Glyph, 0, hi - lo, context.temp_allocator)
	probe_glyphs(ctx, text[lo:p], features, &apart)
	probe_glyphs(ctx, text[p:hi], features, &apart)
	if len(whole) != len(apart) do return false
	for g, k in whole do if g != apart[k] do return false
	return true
}

// The end of the piece of `text` that starts at `from` when it is shaped
// with `ctx`'s font and `features`: the first free cut at least
// `segment` bytes on, or len(text). A cut lies after a space and before
// a letter, digit or punctuation mark that is not a combining or joining
// character (it would attach to the space).
@(private)
shape_segment_end :: proc(ctx: ^kbts.shape_context, text: string, from, segment: int, features: []Feature) -> int {
	tries := 0
	for p := from + segment; p < len(text) && tries < CUT_TRIES; p += 1 {
		if text[p - 1] != ' ' || text[p] == ' ' do continue
		if text[p] < utf8.RUNE_SELF {
			if text[p] <= ' ' do continue
		} else {
			r, _ := utf8.decode_rune_in_string(text[p:])
			if !(unicode.is_letter(r) || unicode.is_digit(r)) || unicode.is_combining(r) do continue
		}
		if cut_is_free(ctx, text, p, features) do return p
		tries += 1
	}
	return len(text)
}
