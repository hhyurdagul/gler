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
	opts: Shape_Opts,
}

// What a style changes in shaping: OpenType numeric features
// (font-variant-numeric) and letter-spacing.
@(private)
Shape_Opts :: struct {
	numeric: Numeric_Variants,
	spacing: f32, // letter-spacing in font units, added after every grapheme
}

@(private)
shape_opts :: proc(face: ^Font_Face, s: ^Style) -> Shape_Opts {
	spacing: f32
	if s.letter_spacing != 0 && s.font_size > 0 do spacing = s.letter_spacing / (face.em_scale * s.font_size)
	return {s.font_numeric, spacing}
}

// An OpenType feature turned on or off while shaping.
@(private)
Feature :: struct {
	tag:   kbts.feature_tag,
	value: i32,
}

// The features `opts` asks for. Letter-spacing turns optional ligatures off
// (CSS: spaced letters must not join).
@(private)
shape_features :: proc(opts: Shape_Opts) -> []Feature {
	@(static) TAGS := [Numeric_Variant]kbts.feature_tag {
		.Lining             = .lnum,
		.Oldstyle           = .onum,
		.Proportional       = .pnum,
		.Tabular            = .tnum,
		.Diagonal_Fractions = .frac,
		.Stacked_Fractions  = .afrc,
		.Ordinal            = .ordn,
		.Slashed_Zero       = .zero,
	}
	out := make([dynamic]Feature, 0, 10, context.temp_allocator)
	for v in opts.numeric do append(&out, Feature{TAGS[v], 1})
	if opts.spacing != 0 do append(&out, Feature{.liga, 0}, Feature{.clig, 0})
	return out[:]
}

// Cached shapes beyond this are dropped at the start of the next update.
@(private)
SHAPE_CACHE_MAX :: 4096

// kb_text_shape is built without the C runtime: it allocates through this.
// Frees carry no size, so each block starts with its own.
@(private)
kbts_heap :: proc "c" (data: rawptr, op: ^kbts.allocator_op) {
	context = runtime.default_context()
	HEADER :: 16
	#partial switch op.Kind {
	case .ALLOCATE:
		size := int(op.Allocate.Size) + HEADER
		block, err := runtime.mem_alloc_non_zeroed(size, HEADER)
		if err != nil do return
		(^int)(raw_data(block))^ = size
		op.Allocate.Pointer = rawptr(uintptr(raw_data(block)) + HEADER)
	case .FREE:
		if op.Free.Pointer == nil do return
		base := rawptr(uintptr(op.Free.Pointer) - HEADER)
		runtime.mem_free_with_size(base, (^int)(base)^)
	}
}

@(private)
shaper_init :: proc(face: ^Font_Face) -> bool {
	face.shaper = kb_new(face.data)
	return face.shaper != nil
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
shape :: proc(ui: ^UI, face: ^Font_Face, text: string, opts := Shape_Opts{}) -> Shaped {
	@(static) empty_edges := [1]f32{0}
	if text == "" do return Shaped{edges = empty_edges[:]}
	key := Shape_Key{face.index, text, opts}
	if s, ok := ui.fonts.shaped[key]; ok do return s

	// Byte offset of each codepoint: kb_text_shape reports codepoint indices.
	starts := make([dynamic]i32, 0, len(text), context.temp_allocator)
	for _, off in text do append(&starts, i32(off))

	ctx := face.shaper
	kb_shape(ctx, text, shape_features(opts))
	glyphs := make([dynamic]Shaped_Glyph, 0, len(starts), ui.allocator)
	pen: f32
	run: kbts.run
	for kb_run(ctx, &run) {
		for g in kb_glyph(&run) {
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
	if opts.spacing != 0 {
		// letter-spacing: after every grapheme, so edges (carets, wrapping)
		// and glyphs move together; the last one's counts in the width.
		passed := make([]f32, len(text) + 1, context.temp_allocator) // spacing before byte p
		n: f32 = 0
		for p in 0 ..= len(text) {
			if p > 0 && bounds[p] do n += 1
			passed[p] = n * opts.spacing
		}
		for &e, p in edges do e += passed[p]
		for &g in glyphs do g.x += passed[g.cluster]
		pen = edges[len(text)]
	}
	s := Shaped{glyphs = glyphs[:], edges = edges, width = pen}
	if ui.fonts.shaped == nil do ui.fonts.shaped = make(map[Shape_Key]Shaped, ui.allocator)
	ui.fonts.shaped[Shape_Key{face.index, clone(text, ui.allocator), opts}] = s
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
	breaks := make([]kbts.break_type, 4 * len(text) + 8, context.temp_allocator)
	for b in breaks[:min(kb_breaks(text, breaks), len(breaks))] {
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
