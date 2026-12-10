package skald

import "base:runtime"
import kbts "vendor:kb_text_shape"

// Text shaping with kb_text_shape: ligatures, kerning and mark positioning
// from the font's OpenType tables, and Unicode grapheme clusters for carets.
// A line is shaped once per face and cached; widths, caret positions and hit
// testing read its `edges`, painting reads its glyphs. Left-to-right only:
// right-to-left runs are laid out in logical order (no bidi reordering).

@(private)
Shaped_Glyph :: struct {
	id:      u16,
	x:       f32,    // pen position from the start of the text, font units
	offset:  [2]f32, // GPOS offset, font units (y up)
	cluster: i32,    // byte offset of the first character it shows
}

@(private)
Shaped :: struct {
	glyphs: []Shaped_Glyph,
	// x at every byte offset (len(text) + 1 values), font units. Grapheme
	// boundaries inside a ligature split its advance evenly; a byte inside a
	// grapheme has the grapheme's start.
	edges:  []f32,
	width:  f32, // font units
}

@(private)
Shape_Key :: struct {
	face: int,
	text: string,
}

// Cached shapes beyond this are dropped at the start of the next update.
@(private)
SHAPE_CACHE_MAX :: 4096

// kb_text_shape is built without the C runtime: it allocates through this.
@(private)
kbts_heap :: proc "c" (data: rawptr, op: ^kbts.allocator_op) {
	context = runtime.default_context()
	#partial switch op.Kind {
	case .ALLOCATE: op.Allocate.Pointer = runtime.heap_alloc(int(op.Allocate.Size))
	case .FREE:     runtime.heap_free(op.Free.Pointer)
	}
}

@(private)
shaper_init :: proc(face: ^Font_Face) -> bool {
	face.shaper = kbts.CreateShapeContext(kbts_heap, nil)
	if face.shaper == nil do return false
	font := kbts.ShapePushFontFromMemory(face.shaper, face.data, 0)
	if font == nil || kbts.ShapeError(face.shaper) != .NONE {
		kbts.DestroyShapeContext(face.shaper)
		face.shaper = nil
		return false
	}
	return true
}

@(private)
shape_cache_clear :: proc(ui: ^UI) {
	for k, s in ui.fonts.shaped {
		delete(k.text, ui.allocator)
		delete(s.glyphs, ui.allocator)
		delete(s.edges, ui.allocator)
	}
	clear(&ui.fonts.shaped)
}

// Called at the start of `update`, when no shapes are in use.
@(private)
shape_cache_trim :: proc(ui: ^UI) {
	if len(ui.fonts.shaped) > SHAPE_CACHE_MAX do shape_cache_clear(ui)
}

// `text` shaped with `face` (one line: no '\n').
@(private)
shape :: proc(ui: ^UI, face: ^Font_Face, text: string) -> Shaped {
	@(static) empty_edges := [1]f32{0}
	if text == "" do return Shaped{edges = empty_edges[:]}
	key := Shape_Key{face.index, text}
	if s, ok := ui.fonts.shaped[key]; ok do return s

	// Byte offset of each codepoint: kb_text_shape reports codepoint indices.
	starts := make([dynamic]i32, 0, len(text), context.temp_allocator)
	for _, off in text do append(&starts, i32(off))

	ctx := face.shaper
	kbts.ShapeBegin(ctx, .KBTS_DIRECTION_LTR, .DONT_KNOW)
	kbts.ShapeUtf8(ctx, text, .SOURCE_INDEX)
	kbts.ShapeEnd(ctx)
	glyphs := make([dynamic]Shaped_Glyph, 0, len(starts), ui.allocator)
	pen: f32
	for run in kbts.ShapeRun(ctx) {
		run := run
		for g in kbts.GlyphIteratorNext(&run.Glyphs) {
			cp := clamp(int(g.UserIdOrCodepointIndex), 0, len(starts) - 1)
			append(&glyphs, Shaped_Glyph{id = g.Id, x = pen, offset = {f32(g.OffsetX), f32(g.OffsetY)}, cluster = starts[cp]})
			pen += f32(g.AdvanceX)
		}
	}

	// Edges: walk clusters (runs of glyphs sharing a first character) and
	// spread each one's advance over the graphemes it covers.
	bounds := grapheme_bounds(text)
	edges := make([]f32, len(text) + 1, ui.allocator)
	for &e in edges do e = -1
	k := 0
	for k < len(glyphs) {
		c := int(glyphs[k].cluster)
		x0 := glyphs[k].x
		j := k + 1
		for j < len(glyphs) && int(glyphs[j].cluster) == c do j += 1
		next_c := len(text) if j >= len(glyphs) else int(glyphs[j].cluster)
		x1 := pen if j >= len(glyphs) else glyphs[j].x
		if next_c > c {
			m := 0
			for p in c ..< next_c do if bounds[p] do m += 1
			m = max(m, 1)
			seen := 0
			for p in c ..< next_c {
				if bounds[p] && p > c do seen += 1
				if edges[p] < 0 do edges[p] = x0 + (x1 - x0) * f32(seen) / f32(m)
			}
		}
		k = j
	}
	edges[len(text)] = pen
	// Bytes no cluster covered (reordered glyphs) take the edge before them.
	last: f32
	for &e in edges {
		if e < 0 do e = last
		last = e
	}
	s := Shaped{glyphs = glyphs[:], edges = edges, width = pen}
	if ui.fonts.shaped == nil do ui.fonts.shaped = make(map[Shape_Key]Shaped, ui.allocator)
	ui.fonts.shaped[Shape_Key{face.index, clone(text, ui.allocator)}] = s
	return s
}

// Grapheme cluster boundaries of `text`: bounds[p] for byte offsets 0..len
// (temp-allocated). 0 and len(text) are always boundaries.
@(private)
grapheme_bounds :: proc(text: string) -> []bool {
	bounds := make([]bool, len(text) + 1, context.temp_allocator)
	bounds[0] = true
	bounds[len(text)] = true
	if text == "" do return bounds
	cap := 4 * len(text) + 8
	breaks := make([]kbts.break_type, cap, context.temp_allocator)
	flags := make([]kbts.break_flags, cap, context.temp_allocator)
	nb, nf: i32
	kbts.BreakEntireStringUtf8(.KBTS_DIRECTION_LTR, .NORMAL, {}, text, breaks, &nb, flags, &nf)
	for b in breaks[:min(int(nb), cap)] {
		if .GRAPHEME in b.Flags && b.Position >= 0 && int(b.Position) <= len(text) do bounds[b.Position] = true
	}
	return bounds
}

// The grapheme boundary before (or after) byte offset `at`.
@(private)
prev_grapheme :: proc(text: string, at: int) -> int {
	if at <= 0 do return 0
	bounds := grapheme_bounds(text)
	p := min(at, len(text)) - 1
	for p > 0 && !bounds[p] do p -= 1
	return p
}

@(private)
next_grapheme :: proc(text: string, at: int) -> int {
	if at >= len(text) do return len(text)
	bounds := grapheme_bounds(text)
	p := max(at, 0) + 1
	for p < len(text) && !bounds[p] do p += 1
	return p
}
