package gler

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import kbts "vendor:kb_text_shape"

// Text shaping with kb_text_shape: ligatures, kerning and mark positioning
// from the font's OpenType tables, and Unicode grapheme clusters for carets.
// A line is shaped once per face and cached: widths and wrapping read its
// logical `edges`, carets and hit testing its visual `carets`, painting its
// glyphs. Graphemes the face lacks go to fallback faces (fallback.odin).
// Bidi (UAX #9): kb_text_shape resolves directions; pieces of one face and
// level are shaped in their direction and reordered for display (L2).

@(private)
Shaped_Glyph :: struct {
	id:      u16,
	face:    u16,    // the face it comes from (a fallback's, or the shaped face)
	x:       f32,    // pen position from the start of the text, font units
	offset:  [2]f32, // GPOS offset, font units (y up)
	cluster: i32,    // byte offset of the first character it shows
}

@(private)
Shaped :: struct {
	// x: visual position. nil once wrapping found the text too long for one
	// line (`lean`, shape_drop_glyphs): only its lines paint.
	glyphs: []Shaped_Glyph,
	// Logical advance before every byte offset (len(text) + 1 values), font
	// units: widths and wrapping. Grapheme boundaries inside a ligature
	// split its advance evenly; a byte inside a grapheme has the grapheme's
	// start.
	edges:  []f32,
	// The caret's x at every byte offset as the text shows (bidi reordered):
	// `edges` itself for left-to-right text.
	carets: []f32,
	rtl:    []bool, // per byte: in a right-to-left run (nil for left-to-right text)
	width:  f32, // font units
	used:   u64, // the frame that last asked for it (cache eviction)
	masks:  ^[2]Line_Masks, // what paint_line last drew it with, two ways (a line and its shadow; one label twice) (paint_text.odin); nil until drawn, as most of a long document's
	// The faces its glyphs come from other than the shaped one (face index
	// + 1; 0 ends), in the order the glyphs first show them, as many as fit
	// (add_faces): what a node's line height takes from its text.
	faces:  [MAX_FONT_LIST - 1]u16,
	lean:   bool, // its glyphs were dropped (shape_drop_glyphs)
}

// Adds the faces of `from` (a list as Shaped.faces) that `to` lacks, in
// order, while it has room.
@(private)
add_faces :: proc(to: ^[MAX_FONT_LIST - 1]u16, from: [MAX_FONT_LIST - 1]u16) {
	next: for f in from {
		if f == 0 do return
		for &t in to {
			if t == f do continue next
			if t == 0 {
				t = f
				continue next
			}
		}
		return
	}
}

// Frees the glyphs of a cached shape (and the masks paint kept for them)
// whose text wrapping broke into several lines: it is only measured (its
// edges, width, carets and faces stay), each of its lines is shaped and
// painted on its own. A long document's paragraphs then keep no glyphs
// but those of the lines painted. paint_line shapes a lean entry again.
@(private)
shape_drop_glyphs :: proc(ui: ^UI, s: ^Shaped) {
	if s.lean do return
	before := shaped_cost(s)
	delete(s.glyphs, ui.allocator)
	s.glyphs = nil
	shape_masks_free(ui, s)
	s.lean = true
	ui.fonts.shape_bytes += shaped_cost(s) - before
}

@(private)
shape_masks_free :: proc(ui: ^UI, s: ^Shaped) {
	if s.masks == nil do return
	for m in s.masks do delete(m.glyphs, ui.allocator)
	free(s.masks, ui.allocator)
	s.masks = nil
}

@(private)
Shape_Key :: struct {
	face: int,
	text: string,
	opts: Shape_Opts,
}

// What a style changes in shaping: OpenType features (font-variant-*,
// font-feature-settings), letter- and word-spacing, tab stops, and the
// faces of its other font-family entries (fallbacks).
@(private)
Shape_Opts :: struct {
	numeric:    Numeric_Variants,
	ligatures:  Ligatures,
	caps:       Font_Caps,
	east_asian: u8, // font-variant-east-asian, packed (text_style.odin)
	position:   Font_Position,
	features:   Feature_Ref, // font-feature-settings (ui.fonts.feature_lists, interned: equal lists, equal refs)
	spacing:    f32, // letter-spacing in font units, added after every grapheme
	word:       f32, // word-spacing (and a justified line's share) in font units, added after every space
	tab:        f32, // the tab stop interval in font units (tab-size)
	tab_origin: f32, // font units from the line's start (where tab stops count from) to this text's start
	fallbacks:  [MAX_FONT_LIST - 1]u16, // face index + 1; 0 ends
	rtl:        bool, // a right-to-left paragraph (direction: rtl)
	vertical:   u8, // vertical text: 1 mixed orientation, 2 upright ('vert'; upright glyphs advance vertically)
	v_unit:     f32, // vertical text: px per font unit (synthesized vertical advances round to whole px)
	// The style's font-weight and font-stretch when a face it uses is of a
	// composite (unicode-range pieces), whose other pieces are instanced at
	// them (face_for_cluster); else 0 (so shapes of other weights that use
	// the same faces share their cache entry).
	weight:     u16,
	stretch:    f32,
}

@(private)
shape_opts :: proc(ui: ^UI, face: ^Font_Face, s: ^Style) -> Shape_Opts {
	o := Shape_Opts {
		numeric    = s.font_numeric,
		ligatures  = s.font_ligatures,
		caps       = s.font_caps,
		east_asian = s.font_east_asian,
		position   = s.font_position,
		fallbacks  = list_fallbacks(ui, s),
		rtl        = s.text_dir == .Rtl,
	}
	composite := face.composite
	for fb in o.fallbacks do if fb != 0 && ui.fonts.faces[fb - 1].composite do composite = true
	if composite do o.weight, o.stretch = s.font_weight, s.font_stretch
	if s.writing_mode == .Vertical_Rl || s.writing_mode == .Vertical_Lr {
		switch s.text_orientation {
		case .Mixed:    o.vertical = 1
		case .Upright:  o.vertical = 2
		case .Sideways:
		}
	}
	if int(s.font_features) < len(ui.fonts.feature_lists) do o.features = s.font_features
	if s.font_size <= 0 do return o
	unit := face.em_scale * s.font_size // px per font unit
	o.spacing = s.letter_spacing / unit
	o.word = s.word_spacing / unit
	if o.vertical != 0 do o.v_unit = unit
	if s.tab_size.unit == .Auto {
		// A number of spaces, each as wide as it shows (spacing included).
		o.tab = s.tab_size.value * (f32(face.space) + o.spacing + o.word)
	} else {
		o.tab = s.tab_size.value / unit
	}
	return o
}

// An OpenType feature turned on or off while shaping.
@(private)
Feature :: struct {
	tag:   kbts.feature_tag,
	value: i32,
}

// The features `opts` asks for: font-variant-* first, then
// font-feature-settings, which overrides them tag by tag. Letter-spacing
// turns optional ligatures and contextual alternates off (CSS: spaced letters
// must not join; `->` is not Inter's arrow then), as Chromium.
@(private)
shape_features :: proc(ui: ^UI, opts: Shape_Opts) -> []Feature {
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
	@(static) EAST := [?]kbts.feature_tag{.jp78, .jp83, .jp90, .jp04, .smpl, .trad}
	out := make([dynamic]Feature, 0, 16, context.temp_allocator)
	for v in opts.numeric do append(&out, Feature{TAGS[v], 1})
	if opts.spacing != 0 || .No_Common in opts.ligatures do append(&out, Feature{.liga, 0}, Feature{.clig, 0})
	if .Discretionary in opts.ligatures do append(&out, Feature{.dlig, 1})
	if .Historical in opts.ligatures do append(&out, Feature{.hlig, 1})
	if opts.spacing != 0 || .No_Contextual in opts.ligatures do append(&out, Feature{.calt, 0})
	if opts.vertical != 0 do append(&out, Feature{.vert, 1})
	switch opts.caps {
	case .Normal:
	case .Small_Caps:      append(&out, Feature{.smcp, 1})
	case .All_Small_Caps:  append(&out, Feature{.smcp, 1}, Feature{.c2sc, 1})
	case .Petite_Caps:     append(&out, Feature{.pcap, 1})
	case .All_Petite_Caps: append(&out, Feature{.pcap, 1}, Feature{.c2pc, 1})
	case .Unicase:         append(&out, Feature{.unic, 1})
	case .Titling_Caps:    append(&out, Feature{.titl, 1})
	}
	if v := opts.east_asian & 7; v != 0 do append(&out, Feature{EAST[v - 1], 1})
	switch (opts.east_asian >> 3) & 3 {
	case 1: append(&out, Feature{.fwid, 1})
	case 2: append(&out, Feature{.pwid, 1})
	}
	if opts.east_asian & 0x20 != 0 do append(&out, Feature{.ruby, 1})
	switch opts.position {
	case .Normal:
	case .Sub:   append(&out, Feature{.subs, 1})
	case .Super: append(&out, Feature{.sups, 1})
	}
	list := &ui.fonts.feature_lists[opts.features]
	for k in 0 ..< int(list.count) {
		tag := kbts.feature_tag(list.tags[k])
		for j := len(out) - 1; j >= 0; j -= 1 do if out[j].tag == tag do ordered_remove(&out, j)
		append(&out, Feature{tag, list.values[k]})
	}
	return out[:]
}

// The shape cache holds at most this many entries and bytes (a long text
// edited leaves one entry a keystroke, each many times its size; bytes of
// texts out of use alone, else one long text shown would push out all others
// at every update), and the
// break cache this many text bytes, before the next update frees the entries
// asked for least recently (down to half): never one a recent frame asked
// for (the last layout's working set stays, so a layout bigger than the cap
// still hits). `Fonts.shape_limit` and `break_limit` start at these.
@(private)
SHAPE_CACHE_MAX :: 4096
@(private)
SHAPE_CACHE_BYTES :: 4 << 20
// The last entries out of use that bytes alone do not free: a few texts of
// megabytes, taken up in turns, are not shaped anew at every turn.
@(private)
SHAPE_CACHE_KEPT :: 4
@(private)
BREAK_CACHE_BYTES :: 1 << 20

// kb_text_shape is built without the C runtime: it allocates through this,
// on the allocator `data` points to (the face's `heap`, the UI's allocator,
// so leak checks cover it). Frees carry no size, so each block starts with
// its own.
@(private)
kbts_heap :: proc "c" (data: rawptr, op: ^kbts.allocator_op) {
	context = runtime.default_context()
	allocator := (^runtime.Allocator)(data)^
	HEADER :: 16
	#partial switch op.Kind {
	case .ALLOCATE:
		size := int(op.Allocate.Size) + HEADER
		block, err := runtime.mem_alloc_non_zeroed(size, HEADER, allocator)
		if err != nil do return
		(^int)(raw_data(block))^ = size
		op.Allocate.Pointer = rawptr(uintptr(raw_data(block)) + HEADER)
	case .FREE:
		if op.Free.Pointer == nil do return
		base := rawptr(uintptr(op.Free.Pointer) - HEADER)
		runtime.mem_free_with_size(base, (^int)(base)^, allocator)
	}
}

@(private)
shaper_init :: proc(face: ^Font_Face) -> bool {
	font, index, made := shaper_font_data(face.data, face.start, face.index_in_file, face.heap^)
	face.shaper = kb_new(font, index, face.heap)
	if made do delete(font, face.heap^) // the shaper copied its tables
	return face.shaper != nil
}

@(private)
shaper_free :: proc(face: ^Font_Face) {
	kb_free(face.shaper)
	face.shaper = nil
}

// The shaper of a face loaded lazily (bundled fonts): made at first shaping.
@(private)
shaper_of :: proc(face: ^Font_Face) -> ^kbts.shape_context {
	if face.shaper == nil {
		ok := shaper_init(face)
		assert(ok, "gler: the text shaper cannot read a bundled font")
	}
	return face.shaper
}

// The bytes entry `s` holds, its text (one byte per edge but the last)
// included.
@(private)
shaped_cost :: proc(s: ^Shaped) -> int {
	n := len(s.glyphs) * size_of(Shaped_Glyph) + len(s.edges) * (size_of(f32) + 1) + len(s.rtl)
	if raw_data(s.carets) != raw_data(s.edges) do n += len(s.carets) * size_of(f32)
	if s.masks != nil {
		n += size_of(s.masks^)
		for m in s.masks do n += len(m.glyphs) * size_of(Line_Mask)
	}
	return n
}

@(private)
shaped_free :: proc(ui: ^UI, key: Shape_Key, s: Shaped) {
	s := s
	ui.fonts.shape_bytes -= shaped_cost(&s)
	delete(key.text, ui.allocator)
	delete(s.glyphs, ui.allocator)
	shape_masks_free(ui, &s)
	if raw_data(s.carets) != raw_data(s.edges) do delete(s.carets, ui.allocator)
	delete(s.edges, ui.allocator)
	delete(s.rtl, ui.allocator)
}

@(private)
shape_cache_clear :: proc(ui: ^UI) {
	for k, s in ui.fonts.shaped do shaped_free(ui, k, s)
	clear(&ui.fonts.shaped)
}

// Whether an entry last asked for in frame `used` is out of use at the start
// of the next update: not asked for in the last frame or the one before (what
// the last layout and the paint after it used).
@(private)
cache_stale :: proc(ui: ^UI, used: u64) -> bool {
	return used + 1 < ui.frame
}

// Called at the start of `update`, when no shapes or glyph masks are in use:
// over its limit, a cache frees its stale entries, least recently used first,
// until it is back to half.
@(private)
shape_cache_trim :: proc(ui: ^UI) {
	glyph_cache_trim(ui)
	f := &ui.fonts
	if f.shapes_stale {
		shape_cache_clear(ui)
		f.shapes_stale = false
	}
	Stale :: struct {
		used: u64,
		key:  Shape_Key,
	}
	if len(f.shaped) > f.shape_limit || f.shape_bytes > max(f.shape_mark, SHAPE_CACHE_BYTES) || (f.shape_bytes > SHAPE_CACHE_BYTES && ui.frame >= f.shape_look) {
		old := make([dynamic]Stale, 0, len(f.shaped), context.temp_allocator)
		stale := 0 // bytes: a long text in use takes no room from the rest
		for key, &s in f.shaped do if cache_stale(ui, s.used) {
			append(&old, Stale{s.used, key})
			stale += shaped_cost(&s)
		}
		many, heavy := len(f.shaped) > f.shape_limit, stale > SHAPE_CACHE_BYTES
		if many || heavy do sort_by(old[:], proc(a, b: Stale) -> bool {return a.used < b.used})
		for e, k in old {
			if (!many || len(f.shaped) <= f.shape_limit / 2) && (!heavy || stale <= SHAPE_CACHE_BYTES / 2 || k >= len(old) - SHAPE_CACHE_KEPT) do break
			key, s := delete_key(&f.shaped, e.key)
			stale -= shaped_cost(&s)
			shaped_free(ui, key, s)
		}
		// (Not looked through again at every update while a long text is in use.)
		f.shape_mark = f.shape_bytes + SHAPE_CACHE_BYTES / 2
		f.shape_look = ui.frame + 64
	}
	if f.break_bytes > f.break_limit {
		Stale_Breaks :: struct {
			used: u64,
			text: string,
		}
		old := make([dynamic]Stale_Breaks, 0, len(f.breaks), context.temp_allocator)
		for text, tb in f.breaks do if cache_stale(ui, tb.used) do append(&old, Stale_Breaks{tb.used, text})
		sort_by(old[:], proc(a, b: Stale_Breaks) -> bool {return a.used < b.used})
		for e in old {
			if f.break_bytes <= f.break_limit / 2 do break
			text, tb := delete_key(&f.breaks, e.text)
			f.break_bytes -= len(text)
			delete(text, ui.allocator)
			free(raw_data(tb.grapheme), ui.allocator) // `line` shares the allocation
			delete(tb.hyphens, ui.allocator)
		}
	}
}

// `text` shaped with `face` (one line: no '\n'), laid out as one line:
// bidi runs reordered for display (UAX #9 L2), right-to-left runs shaped
// right to left.
@(private)
shape :: proc(ui: ^UI, face: ^Font_Face, text: string, opts := Shape_Opts{}) -> Shaped {
	return shaped_entry(ui, face, text, opts)^
}

// shape's cache entry, valid until the next line is shaped (an empty one for
// ""). With `painted`, a lean entry (shape_drop_glyphs) is shaped again for
// its glyphs; without, its `glyphs` may be nil.
@(private)
shaped_entry :: proc(ui: ^UI, face: ^Font_Face, text: string, opts := Shape_Opts{}, painted := false) -> ^Shaped {
	@(static) empty_edges := [1]f32{0}
	if text == "" {
		ui.fonts.no_text = Shaped{edges = empty_edges[:], carets = empty_edges[:]}
		return &ui.fonts.no_text
	}
	key := Shape_Key{face.index, text, opts}
	if s, ok := &ui.fonts.shaped[key]; ok {
		if !s.lean || !painted {
			s.used = ui.frame
			return s
		}
		old_key, old := delete_key(&ui.fonts.shaped, key)
		shaped_free(ui, old_key, old)
	}

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// Pieces: runs of graphemes of one face and bidi level, each shaped in
	// its direction (glyph x from the piece's left edge).
	Piece :: struct {
		start, end:  int,
		level:       u8,
		first, last: int, // its glyphs
		width, x:    f32, // x: where it shows
	}
	bounds := grapheme_bounds(ui, text)
	levels := bidi_levels(text, opts.rtl)
	fallbacks := opts.fallbacks
	glyphs := make([dynamic]Shaped_Glyph, 0, len(text), ui.allocator)
	pieces := make([dynamic]Piece, context.temp_allocator)
	add_piece :: proc(ui: ^UI, pieces: ^[dynamic]Piece, glyphs: ^[dynamic]Shaped_Glyph, face, run_face: ^Font_Face, text: string, a, b: int, level: u8, opts: Shape_Opts) {
		first := len(glyphs)
		w := shape_run(ui, face, run_face, text[a:b], a, opts, level & 1 == 1, glyphs)
		append(pieces, Piece{start = a, end = b, level = level, first = first, last = len(glyphs), width = w})
	}
	run_start, run_face, run_level := 0, -1, u8(0)
	g0 := 0
	for g0 < len(text) {
		g1 := g0 + 1
		for g1 < len(text) && !bounds[g1] do g1 += 1
		f := cluster_face(ui, face.index, fallbacks[:], text[g0:g1], opts.weight, opts.stretch)
		lv := levels[g0] if levels != nil else 0
		if run_face < 0 do run_face, run_level = f, lv
		if f != run_face || lv != run_level {
			add_piece(ui, &pieces, &glyphs, face, ui.fonts.faces[run_face], text, run_start, g0, run_level, opts)
			run_start, run_face, run_level = g0, f, lv
		}
		g0 = g1
	}
	add_piece(ui, &pieces, &glyphs, face, ui.fonts.faces[run_face], text, run_start, len(text), run_level, opts)
	if opts.vertical != 0 {
		// Upright glyphs of vertical text advance by their vertical advance
		// (vertical.odin), so lines measure as they show.
		for &pc in pieces {
			x: f32
			for k in pc.first ..< pc.last {
				g := &glyphs[k]
				right := glyphs[k + 1].x if k + 1 < pc.last else pc.width
				adv := right - g.x
				cp, _ := utf8.decode_rune_in_string(text[g.cluster:])
				if adv != 0 && (opts.vertical == 2 || upright_rune(cp)) {
					gf := ui.fonts.faces[g.face]
					adv = vertical_advance(gf, g.id, opts.v_unit * gf.em_scale / face.em_scale) * gf.em_scale / face.em_scale
				}
				g.x = x
				x += adv
			}
			pc.width = x
		}
	}

	// Logical edges: each cluster's advance (its glyphs', whatever their
	// order) spread over the graphemes it covers, in reading order.
	advance := make([]f32, len(text) + 1, context.temp_allocator)
	shown := make([]bool, len(text) + 1, context.temp_allocator)
	for pc in pieces {
		for k in pc.first ..< pc.last {
			right := glyphs[k + 1].x if k + 1 < pc.last else pc.width
			advance[glyphs[k].cluster] += right - glyphs[k].x
			shown[glyphs[k].cluster] = true
		}
	}
	edges := make([]f32, len(text) + 1, ui.allocator)
	pen: f32
	c := 0
	for c < len(text) {
		next_c := c + 1
		for next_c < len(text) && !shown[next_c] do next_c += 1
		if next_c == c + 1 {
			edges[c] = pen
			pen += advance[c]
			c = next_c
			continue
		}
		m := 0
		for p in c ..< next_c do if bounds[p] do m += 1
		m = max(m, 1)
		seen := 0
		for p in c ..< next_c {
			if bounds[p] && p > c do seen += 1
			edges[p] = pen + advance[c] * f32(seen) / f32(m)
		}
		pen += advance[c]
		c = next_c
	}
	edges[len(text)] = pen
	if opts.spacing != 0 || opts.word != 0 {
		// letter-spacing after every grapheme, word-spacing after every
		// space, in reading order, so edges (carets, wrapping) and glyphs
		// move together; the last one's counts in the width. A space a mark
		// combines with is a symbol, not a space (space_grapheme).
		passed := make([]f32, len(text) + 1, context.temp_allocator) // spacing before byte p
		n: f32 = 0
		grapheme := 0
		for p in 0 ..= len(text) {
			if p > 0 && bounds[p] {
				n += opts.spacing
				if space_grapheme(text[grapheme:p]) do n += opts.word
				grapheme = p
			}
			passed[p] = n
		}
		for &e, p in edges do e += passed[p]
		for &pc in pieces {
			for k in pc.first ..< pc.last {
				g := &glyphs[k]
				if pc.level & 1 == 0 {
					g.x += passed[g.cluster] - passed[pc.start]
				} else {
					// Right to left, the spacing after a grapheme is on its
					// left: a glyph has its own graphemes' (all of a
					// ligature's) and those after it on its left.
					g.x += passed[pc.end] - passed[g.cluster]
				}
			}
			pc.width += passed[pc.end] - passed[pc.start]
		}
		pen = edges[len(text)]
	}
	if opts.tab > 0 && strings.index_byte(text, '\t') >= 0 {
		// Tabs reach the next tab stop, counted along the logical line (as
		// wrap_paragraph does, so lines measure as they show).
		shift := make([]f32, len(text) + 1, context.temp_allocator) // added before byte p
		extra: f32
		for p in 0 ..< len(text) {
			shift[p] = extra
			if text[p] != '\t' do continue
			at := opts.tab_origin + edges[p] + extra
			stop := (math.floor(at / opts.tab + 0.001) + 1) * opts.tab
			extra += (stop - at) - (edges[p + 1] - edges[p])
		}
		shift[len(text)] = extra
		for &e, p in edges do e += shift[p]
		for &pc in pieces {
			for k in pc.first ..< pc.last {
				g := &glyphs[k]
				if pc.level & 1 == 0 {
					g.x += shift[g.cluster] - shift[pc.start]
				} else {
					// Right to left, what is logically after a glyph is on its left.
					g.x += shift[pc.end] - shift[g.cluster]
				}
			}
			pc.width += shift[pc.end] - shift[pc.start]
		}
		pen += extra
	}

	piece_levels := make([]u8, len(pieces), context.temp_allocator)
	for pc, k in pieces do piece_levels[k] = pc.level
	x: f32
	for o in visual_order(piece_levels) {
		pieces[o].x = x
		x += pieces[o].width
	}
	for pc in pieces do for k in pc.first ..< pc.last do glyphs[k].x += pc.x
	carets := edges
	rtl_bytes: []bool
	if levels != nil {
		carets = make([]f32, len(text) + 1, ui.allocator)
		rtl_bytes = make([]bool, len(text), ui.allocator)
		for pc in pieces {
			rtl := pc.level & 1 == 1
			for p in pc.start ..= pc.end {
				if p == pc.end && p < len(text) do break // the next piece's start
				o := edges[p] - edges[pc.start]
				carets[p] = pc.x + pc.width - o if rtl else pc.x + o
				if p < len(text) do rtl_bytes[p] = rtl
			}
		}
	}
	s := Shaped{glyphs = glyphs[:], edges = edges, carets = carets, rtl = rtl_bytes, width = pen, used = ui.frame}
	used := 0
	faces: for g in glyphs {
		if int(g.face) == face.index do continue
		for f in s.faces[:used] do if int(f) == int(g.face) + 1 do continue faces
		s.faces[used] = g.face + 1
		used += 1
		if used == len(s.faces) do break
	}
	ui.fonts.shape_bytes += shaped_cost(&s)
	return map_insert(&ui.fonts.shaped, Shape_Key{face.index, clone(text, ui.allocator), opts}, s)
}

// Shapes `sub` (the text from byte `base`; one direction, right to left
// when `rtl`) with `run_face`, appending its glyphs in visual order with x
// from its left edge, in `face`'s font units; returns its width. A long
// run is shaped in pieces cut after spaces (shape_split.odin).
@(private)
shape_run :: proc(ui: ^UI, face, run_face: ^Font_Face, sub: string, base: int, opts: Shape_Opts, rtl: bool, glyphs: ^[dynamic]Shaped_Glyph) -> f32 {
	features := shape_features(ui, opts)
	// kb_text_shape's runs (by script) come in reading order, each one's
	// glyphs in the piece's visual order (a piece of neutrals alone too:
	// nix/kbts-start-direction.patch): right to left, the runs go right to
	// left.
	first := len(glyphs)
	runs := make([dynamic]Kb_Run, context.temp_allocator)
	if len(sub) > ui.fonts.segment_bytes {
		// In pieces (shape_split.odin), in reading order: right to left,
		// their runs are placed in reverse below with the rest.
		for at := 0; at < len(sub); {
			end := shape_segment_end(shaper_of(run_face), sub, at, ui.fonts.segment_bytes, features, rtl)
			if end < len(sub) do ui.fonts.shape_cuts += 1
			whole := at == 0 && end == len(sub)
			if whole || rtl || run_face != face || opts.rtl || opts.vertical != 0 || !shape_piece(ui, face, sub[at:end], base + at, opts, glyphs) {
				shape_segment(face, run_face, sub[at:end], base + at, features, rtl, glyphs, &runs)
			}
			at = end
		}
	} else {
		shape_segment(face, run_face, sub, base, features, rtl, glyphs, &runs)
	}
	if rtl && len(runs) > 1 {
		laid := make([]Shaped_Glyph, len(glyphs) - first, context.temp_allocator)
		at := 0
		for r := len(runs) - 1; r >= 0; r -= 1 {
			copy(laid[at:], glyphs[runs[r].first:runs[r].last])
			at += runs[r].last - runs[r].first
		}
		copy(glyphs[first:], laid)
	}
	// x held each glyph's advance: make it the pen position.
	x: f32
	for &g in glyphs[first:] {
		adv := g.x
		g.x = x
		x += adv
	}
	return x
}

// shape_segment for a piece of a long text, from the shape cache: a keystroke
// in the text shapes again only the pieces it changes. Not ok (nothing
// appended) for a piece whose glyphs alone would not be those it has here.
@(private)
shape_piece :: proc(ui: ^UI, face: ^Font_Face, piece: string, base: int, opts: Shape_Opts, glyphs: ^[dynamic]Shaped_Glyph) -> bool {
	if face.coords != nil do return false // advances that are not whole units would add up otherwise
	o := opts
	if o.spacing != 0 do o.ligatures += {.No_Common}
	o.spacing, o.word, o.tab, o.tab_origin = 0, 0, 0, 0
	s := shaped_entry(ui, face, piece, o, painted = true)
	if s.rtl != nil do return false
	for g, k in s.glyphs {
		right := s.glyphs[k + 1].x if k + 1 < len(s.glyphs) else s.width
		append(glyphs, Shaped_Glyph{id = g.id, face = g.face, x = right - g.x, offset = g.offset, cluster = g.cluster + i32(base)})
	}
	return true
}

// A run kb_text_shape shaped: its glyphs in a `glyphs` array, in visual
// order.
@(private)
Kb_Run :: struct {
	first, last: int,
}

// One kb_text_shape pass over `sub` (in a paragraph right to left when
// `rtl`): appends its glyphs, each one's x its advance, and each of kbts'
// runs to `runs`.
@(private)
shape_segment :: proc(face, run_face: ^Font_Face, sub: string, base: int, features: []Feature, rtl: bool, glyphs: ^[dynamic]Shaped_Glyph, runs: ^[dynamic]Kb_Run) {
	// Byte offset of each codepoint: kb_text_shape reports codepoint indices.
	starts := make([dynamic]i32, 0, len(sub), context.temp_allocator)
	invalid := false
	latin := latin_run(sub) && !rtl
	if latin && len(sub) == utf8.rune_count_in_string(sub) {
		for off in 0 ..< len(sub) do append(&starts, i32(base + off))
	} else {
		for cp, off in sub {
			append(&starts, i32(base + off))
			invalid ||= cp == utf8.RUNE_ERROR
		}
	}
	text := sub
	if invalid {
		// Bytes that are no UTF-8 show as U+FFFD, each (kb_text_shape drops
		// them, and takes some for characters: its indices would not be ours).
		b := strings.builder_make(0, len(sub) + 64, context.temp_allocator)
		for cp in sub do strings.write_rune(&b, cp)
		text = strings.to_string(b)
	}
	k := run_face.em_scale / face.em_scale
	ctx := shaper_of(run_face)
	kb_shape(ctx, text, features, rtl, latin)
	run: kbts.run
	for kb_run(ctx, &run) {
		from := len(glyphs)
		for g in kb_glyph(&run) {
			cp := clamp(int(g.UserIdOrCodepointIndex), 0, len(starts) - 1)
			adv := f32(g.AdvanceX)
			if run_face.coords != nil {
				// kb_text_shape measures the default instance: move to the
				// face's (its GPOS adjustments kept).
				adv += face_h_advance(run_face, int(g.Id)) - f32(face_advance(run_face, int(g.Id)))
			}
			off := [2]f32{f32(g.OffsetX) * k, f32(g.OffsetY) * k}
			if sub[int(starts[cp]) - base] < 0x20 {
				// A control character paints nothing (paint_line): it takes no
				// room either (a tab gets its width from its tab stop).
				adv, off = 0, {}
			}
			append(glyphs, Shaped_Glyph{id = g.Id, face = u16(run_face.index), x = adv * k, offset = off, cluster = starts[cp]})
		}
		append(runs, Kb_Run{from, len(glyphs)})
	}
}

// Whether `text`, in a left-to-right paragraph, is one run of Latin to
// kb_text_shape: an ASCII letter among printable ASCII, the Latin blocks up
// to U+024F and general punctuation (dashes, quotes, bullets), all of whose
// characters are Latin or join any script. The middle dot is not: other
// scripts use it as theirs.
@(private)
latin_run :: proc(text: string) -> bool {
	letter := false
	for cp in text {
		switch cp {
		case 'a' ..= 'z', 'A' ..= 'Z':                                        letter = true
		case ' ' ..= '~', 0xA0 ..= 0xB6, 0xB8 ..= 0x24F, 0x2010 ..= 0x2027:
		case:                                                                 return false
		}
	}
	return letter
}

// Whether grapheme `g` is a space word-spacing and justification widen
// (U+0020, U+00A0). One a mark (or a joiner) combines with is not: it is a
// symbol showing the mark (CSS Text: a grapheme cluster with a space
// separator for base is a modifier symbol), which neither hangs at a wrap
// nor grows.
@(private)
space_grapheme :: #force_inline proc(g: string) -> bool {
	return g == " " || g == "\u00A0"
}

// kb_text_shape's breaks of `text` (UTF-8): one entry per byte offset
// 0..len(text) that has any, in the order the offsets first came up, their
// flags merged (the last direction and script win). Temp-allocated. What
// kbts.BreakEntireString returns, without its search of every earlier break
// for each new one (quadratic in the text's length): the position table
// finds them at once.
@(private)
kb_breaks :: proc(text: string) -> []kbts.break_type {
	out := make([dynamic]kbts.break_type, 0, len(text) + 1, context.temp_allocator)
	at := make([]i32, len(text) + 1, context.temp_allocator) // index + 1 in `out` of the break at each offset
	state: kbts.break_state
	kb_break_begin(&state)
	pos := 0
	for pos < len(text) {
		// As shape_segment reads it: a byte that is no UTF-8 is U+FFFD.
		cp, size := rune(text[pos]), 1
		if cp >= utf8.RUNE_SELF do cp, size = utf8.decode_rune_in_string(text[pos:])
		pos += size
		kb_break_add(&state, cp, size, pos >= len(text))
		b: kbts.break_type
		for kb_break_next(&state, &b) {
			if b.Position < 0 || int(b.Position) > len(text) do continue
			if k := at[b.Position]; k != 0 {
				e := &out[k - 1]
				e.Flags += b.Flags
				if .SCRIPT in b.Flags do e.Script = b.Script
				if .DIRECTION in b.Flags do e.Direction = b.Direction
			} else {
				append(&out, b)
				at[b.Position] = i32(len(out))
			}
		}
	}
	return out[:]
}

// The segmentation of one text, from one kb_text_shape pass: grapheme
// cluster boundaries (grapheme[p] for byte offsets 0..len; 0 and len always)
// and line break opportunities (line[p]: line_breaks with word-break
// normal; UAX #14's soft breaks, only between graphemes, never at 0,
// always at len). Cached per UI by text (layout re-segments every
// paragraph otherwise) and trimmed with the shape cache; read-only, valid
// until the next update.
@(private)
Text_Breaks :: struct {
	grapheme, line: []bool, // one allocation, `grapheme` first
	hyphens:        []bool, // hyphens: auto's points (hyphen_points), once asked for; else nil
	hyph_lang:      i32,    // ...by the patterns of this language (Hyph.lang)
	used:           u64, // the frame that last asked for it (cache eviction)
}

@(private)
text_breaks :: proc(ui: ^UI, text: string) -> Text_Breaks {
	return text_breaks_entry(ui, text)^
}

// text_breaks' cache entry, valid until another text is segmented.
@(private)
text_breaks_entry :: proc(ui: ^UI, text: string) -> ^Text_Breaks {
	if tb, ok := &ui.fonts.breaks[text]; ok {
		tb.used = ui.frame
		return tb
	}
	n := len(text) + 1
	both := make([]bool, 2 * n, ui.allocator)
	tb := Text_Breaks{grapheme = both[:n], line = both[n:], used = ui.frame}
	tb.grapheme[0] = true
	tb.grapheme[len(text)] = true
	tb.line[len(text)] = true
	if !prose_breaks(text, &tb) {
		found := kb_breaks(text)
		for b in found do if .GRAPHEME in b.Flags do tb.grapheme[int(b.Position)] = true
		// A space a mark (or a joiner) combines with is one grapheme with
		// it, a symbol (space_grapheme), which UAX #14 would break inside
		// (LB10: a mark after a space reads as a letter, after a break
		// opportunity). The grapheme breaks as that letter: the line breaks
		// are those of the text with such spaces read as letters.
		lb_text: []byte
		for p in 0 ..< len(text) - 1 do if text[p] == ' ' && !tb.grapheme[p + 1] {
			if lb_text == nil do lb_text = transmute([]byte)clone(text, context.temp_allocator)
			lb_text[p] = 'A'
		}
		if lb_text != nil do found = kb_breaks(string(lb_text))
		for b in found {
			p := int(b.Position)
			if .LINE_SOFT not_in b.Flags || p <= 0 || p >= len(text) || !tb.grapheme[p] do continue
			before, _ := utf8.decode_last_rune_in_string(text[:p])
			next, _ := utf8.decode_rune_in_string(text[p:])
			if before == '/' && alnum(next) || ascii_joined(before, next) do continue
			// After a soft hyphen: a hyphenation point (hyphen_points), not a plain break.
			if p >= len(SOFT_HYPHEN) && text[p - len(SOFT_HYPHEN):p] == SOFT_HYPHEN do continue
			tb.line[p] = true
		}
		if len(ui.word_lists) > 0 do word_list_breaks(ui, text, &tb)
	}
	ui.fonts.break_bytes += len(text)
	return map_insert(&ui.fonts.breaks, clone(text, ui.allocator), tb)
}

// The breaks of plain English prose without the Unicode state machine: words
// of ASCII letters and digits, spaces, and an apostrophe inside a word or a
// full stop or comma at its end. Every character is a grapheme, and a line
// breaks after spaces alone. Not ok (and `tb` unchanged) for any other text.
@(private)
prose_breaks :: proc(text: string, tb: ^Text_Breaks) -> (ok: bool) {
	word :: #force_inline proc(c: byte) -> bool {
		return c | 0x20 >= 'a' && c | 0x20 <= 'z' || c >= '0' && c <= '9'
	}
	for p in 0 ..< len(text) {
		c := text[p]
		if c == ' ' || word(c) do continue
		if p == 0 || !word(text[p - 1]) do return false
		last := p + 1 == len(text)
		switch c {
		case '.', ',': if !last && text[p + 1] != ' ' do return false
		case '\'':     if last || !word(text[p + 1]) do return false
		case:          return false
		}
	}
	for p in 1 ..< len(text) {
		tb.grapheme[p] = true
		tb.line[p] = text[p - 1] == ' ' && text[p] != ' '
	}
	return true
}

@(private)
breaks_clear :: proc(ui: ^UI) {
	for k, tb in ui.fonts.breaks {
		delete(k, ui.allocator)
		free(raw_data(tb.grapheme), ui.allocator) // `line` shares the allocation
		delete(tb.hyphens, ui.allocator)
	}
	clear(&ui.fonts.breaks)
	ui.fonts.break_bytes = 0
}

// Grapheme cluster boundaries of `text`: bounds[p] for byte offsets 0..len
// (cached: read-only). 0 and len(text) are always boundaries.
@(private)
grapheme_bounds :: proc(ui: ^UI, text: string) -> []bool {
	return text_breaks(ui, text).grapheme
}

// Line break opportunities of `text` (Unicode line breaking, UAX #14):
// breaks[p] when a line may start at byte offset p (never at 0, always at
// len(text); read-only: word-break normal's are the cached
// Text_Breaks.line, the other modes' temp-allocated). As Chromium (ICU),
// a slash does not break before a letter or digit (paths and URLs stay
// whole), nor do ASCII symbols that UAX #14 breaks after (`C++`, `a||b`, `100%%`:
// ascii_joined). Thai, Lao, Khmer and Myanmar break between the words of the lists
// the app added (word_list.odin). word-break break-all adds every grapheme boundary between two
// letters or digits (they break as ideographs do; no-break spaces,
// punctuation and soft hyphens keep their rules); keep-all drops the ones
// between two letters or digits (CJK words stay whole). `bounds`:
// grapheme_bounds(text), from the same lookup.
@(private)
line_breaks :: proc(ui: ^UI, text: string, mode := Word_Break.Normal) -> (out, bounds: []bool) {
	tb := text_breaks(ui, text)
	bounds = tb.grapheme
	if mode == .Normal do return tb.line, bounds
	out = clone_slice(tb.line, context.temp_allocator)
	for p in 1 ..< len(text) {
		if mode == .Break_All && tb.grapheme[p] {
			// The grapheme before: its base letter, past combining marks.
			q := p
			before, size := utf8.decode_last_rune_in_string(text[:q])
			for unicode.is_combining(before) && q > size {
				q -= size
				before, size = utf8.decode_last_rune_in_string(text[:q])
			}
			next, _ := utf8.decode_rune_in_string(text[p:])
			if alnum(before) && alnum(next) do out[p] = true
		} else if mode == .Keep_All && out[p] {
			before, _ := utf8.decode_last_rune_in_string(text[:p])
			next, _ := utf8.decode_rune_in_string(text[p:])
			// (Between a list's words a line may break as at a space.)
			if alnum(before) && alnum(next) && (spaceless(before) == .None || spaceless(next) == .None) do out[p] = false
		}
	}
	return
}

// Whether a line does not break between two ASCII characters where UAX #14
// lets it, as Chromium: only a space, a hyphen or a question mark is broken
// after, and an opening bracket or `<` before.
@(private = "file")
ascii_joined :: proc(before, next: rune) -> bool {
	if before <= ' ' || before >= 0x7F || next <= ' ' || next >= 0x7F do return false
	if before == '/' || before == '$' do return true
	return before != '-' && before != '?' && next != '(' && next != '[' && next != '{' && next != '<'
}

// A letter or digit: what word-break and slashes look at around a break.
@(private = "file")
alnum :: proc(r: rune) -> bool {
	return unicode.is_letter(r) || unicode.is_digit(r)
}

// The grapheme boundary before (or after) byte offset `at`.
@(private)
prev_grapheme :: proc(ui: ^UI, text: string, at: int) -> int {
	if at <= 0 do return 0
	if text[at - 1] == '\n' do return at - 2 if at > 1 && text[at - 2] == '\r' else at - 1
	start, end := line_around(text, at)
	return start + grapheme_before(grapheme_bounds(ui, text[start:end]), at - start)
}

@(private)
next_grapheme :: proc(ui: ^UI, text: string, at: int) -> int {
	if at >= len(text) do return len(text)
	if text[at] == '\n' do return at + 1
	if text[at] == '\r' && at + 1 < len(text) && text[at + 1] == '\n' do return at + 2
	start, end := line_around(text, at)
	return start + grapheme_after(grapheme_bounds(ui, text[start:end]), at - start)
}
