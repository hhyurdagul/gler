package skald

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// CSS Grid: `display: grid` on a container kind. Tracks come from
// grid-template-* (lengths, %, fr, auto, min-content, max-content,
// minmax(), fit-content(), repeat() with a count or auto-fill/auto-fit,
// [line names]) and grid-template-areas; items are placed by grid-row /
// grid-column lines, spans, names and areas, the rest auto-placed
// (grid-auto-flow, dense) into implicit tracks sized by grid-auto-*.

Breadth_Kind :: enum u8 {
	Length, // px or % (Length)
	Fr,
	Auto,
	Min_Content,
	Max_Content,
}

// One end of a track sizing function.
Breadth :: struct {
	kind: Breadth_Kind,
	len:  Length,
	fr:   f32,
}

// minmax(min, max); fit-content(limit) when `fit` (max.len is the limit).
Grid_Track :: struct {
	min, max: Breadth,
	fit:      bool,
}

// A grid-template-rows/-columns or grid-auto-* list, or a
// grid-template-areas map (UI.grid_lists, index + 1).
Grid_Ref :: distinct u32

@(private)
Grid_List :: struct {
	tracks:      []Grid_Track,
	names:       [][]string, // len(tracks) + 1: each line's names
	auto_at:     int,        // where repeat(auto-fill/auto-fit) goes, -1: none
	auto_tracks: []Grid_Track,
	auto_names:  [][]string, // len(auto_tracks) + 1
	auto_fit:    bool,
	// grid-template-areas
	area_rows, area_cols: int,
	areas:       []Grid_Area,
}

@(private)
Grid_Area :: struct {
	name:      string,
	r0, c0:    int, // first row and column (0-based)
	r1, c1:    int, // past the last
}

Grid_Line_Kind :: enum u8 {
	Auto,
	Line, // n (from the end when negative); with a name, the nth line of that name, or n = 0: the name alone
	Span, // span n [name]
}

// One end of grid-row / grid-column (Value variant).
Grid_Line :: struct {
	kind: Grid_Line_Kind,
	n:    i16,
	name: u16, // UI.grid_names index + 1, 0: none
}

Grid_Flow :: enum u8 {
	Column,
	Dense,
}
Grid_Flows :: bit_set[Grid_Flow; u8]

// The most tracks an axis of a grid declares (grid-template-* including
// repeat() and auto-fill/auto-fit, and the areas map), and how far
// explicitly placed lines and spans reach before line 1 and past the
// explicit grid: the clamp CSS Grid allows and Firefox applies (Chromium's
// is 1,000,000). Placement indices stay far below the i32 they are stored in.
@(private)
GRID_MAX_TRACKS :: 10000

// --- storage ----------------------------------------------------------------

@(private)
grid_list :: proc(ui: ^UI, ref: Grid_Ref) -> ^Grid_List {
	if ref == 0 do return nil
	return &ui.grid_lists[ref - 1]
}

@(private)
new_grid_list :: proc(ui: ^UI, l: Grid_List) -> Grid_Ref {
	if ui.grid_lists == nil do ui.grid_lists = make([dynamic]Grid_List, ui.allocator)
	// A value that uses var() is parsed again on every restyle: reuse an
	// equal list instead of growing the UI's storage each time.
	l := l
	h := content_hash(&l)
	if k, found := list_find(&ui.pools.lists.grid, h, ui.grid_lists[:], l, same_grid_list); found do return Grid_Ref(k + 1)
	clone_names :: proc(ui: ^UI, n: [][]string) -> [][]string {
		out := make([][]string, len(n), ui.allocator)
		for names, k in n {
			out[k] = make([]string, len(names), ui.allocator)
			for s, j in names do out[k][j] = clone(s, ui.allocator)
		}
		return out
	}
	c := l
	c.tracks = clone_slice(l.tracks, ui.allocator)
	c.names = clone_names(ui, l.names)
	c.auto_tracks = clone_slice(l.auto_tracks, ui.allocator)
	c.auto_names = clone_names(ui, l.auto_names)
	c.areas = clone_slice(l.areas, ui.allocator)
	for &a in c.areas do a.name = clone(a.name, ui.allocator)
	append(&ui.grid_lists, c)
	list_note(&ui.pools.lists.grid, h, len(ui.grid_lists) - 1, ui.allocator)
	return Grid_Ref(len(ui.grid_lists))
}

@(private)
same_grid_list :: proc(a, b: Grid_List) -> bool {
	same_names :: proc(x, y: [][]string) -> bool {
		if len(x) != len(y) do return false
		for names, k in x do if !same_slice(names, y[k]) do return false
		return true
	}
	return(
		a.auto_at == b.auto_at && a.auto_fit == b.auto_fit && a.area_rows == b.area_rows && a.area_cols == b.area_cols &&
		same_slice(a.tracks, b.tracks) && same_slice(a.auto_tracks, b.auto_tracks) && same_slice(a.areas, b.areas) &&
		same_names(a.names, b.names) && same_names(a.auto_names, b.auto_names)
	)
}

@(private)
grid_destroy :: proc(ui: ^UI) {
	free_names :: proc(ui: ^UI, n: [][]string) {
		for names in n {
			for s in names do delete(s, ui.allocator)
			delete(names, ui.allocator)
		}
		delete(n, ui.allocator)
	}
	for l in ui.grid_lists {
		delete(l.tracks, ui.allocator)
		free_names(ui, l.names)
		delete(l.auto_tracks, ui.allocator)
		free_names(ui, l.auto_names)
		for a in l.areas do delete(a.name, ui.allocator)
		delete(l.areas, ui.allocator)
	}
	delete(ui.grid_lists)
	for s in ui.grid_names do delete(s, ui.allocator)
	delete(ui.grid_names)
}

// A line or area name's index + 1.
@(private)
grid_name :: proc(ui: ^UI, s: string) -> u16 {
	for n, k in ui.grid_names do if n == s do return u16(k + 1)
	if ui.grid_names == nil do ui.grid_names = make([dynamic]string, ui.allocator)
	append(&ui.grid_names, clone(s, ui.allocator))
	return u16(len(ui.grid_names))
}

// --- parsing ----------------------------------------------------------------

@(private)
GRID_PROPS := [?]string {
	"grid", "grid-template", "grid-template-columns", "grid-template-rows", "grid-template-areas",
	"grid-auto-columns", "grid-auto-rows", "grid-auto-flow",
	"grid-row", "grid-column", "grid-area", "grid-row-start", "grid-row-end", "grid-column-start", "grid-column-end",
}

@(private)
is_grid_prop :: proc(name: string) -> bool {
	for p in GRID_PROPS do if p == name do return true
	return false
}

// Grid properties read raw tokens (line names use brackets).
@(private)
parse_grid :: proc(ui: ^UI, name: string, raw: []css.Token, out: ^[dynamic]Prop_Value) -> string {
	toks := make([dynamic]css.Token, context.temp_allocator)
	for t in raw do if t.kind != .Whitespace do append(&toks, t)
	if len(toks) == 0 do return fmt.tprintf("empty value for '%s'", name)
	if len(toks) == 1 && toks[0].kind == .Ident && (toks[0].text == "inherit" || toks[0].text == "initial") {
		g := Global.Inherit if toks[0].text == "inherit" else Global.Initial
		for p in longhands_of(name) do append(out, Prop_Value{p, g})
		return ""
	}
	t := toks[:]
	switch name {
	case "grid-template-columns", "grid-template-rows":
		ref, err := parse_track_list(ui, t, name, true)
		if err != "" do return err
		append(out, Prop_Value{.Grid_Template_Columns if name == "grid-template-columns" else .Grid_Template_Rows, ref})
	case "grid-auto-columns", "grid-auto-rows":
		ref, err := parse_track_list(ui, t, name, false)
		if err != "" do return err
		append(out, Prop_Value{.Grid_Auto_Columns if name == "grid-auto-columns" else .Grid_Auto_Rows, ref})
	case "grid-template-areas":
		ref, err := parse_areas(ui, t)
		if err != "" do return err
		append(out, Prop_Value{.Grid_Template_Areas, ref})
	case "grid-auto-flow":
		flow, err := parse_auto_flow(t)
		if err != "" do return err
		append(out, Prop_Value{.Grid_Auto_Flow, Keyword(transmute(u8)flow)})
	case "grid-row-start", "grid-row-end", "grid-column-start", "grid-column-end":
		line, err := parse_grid_line(ui, t, name)
		if err != "" do return err
		prop: Prop
		switch name {
		case "grid-row-start":    prop = .Grid_Row_Start
		case "grid-row-end":      prop = .Grid_Row_End
		case "grid-column-start": prop = .Grid_Column_Start
		case:                     prop = .Grid_Column_End
		}
		append(out, Prop_Value{prop, line})
	case "grid-row", "grid-column":
		parts := split_slash(t)
		if len(parts) > 2 do return fmt.tprintf("'%s' takes start [/ end]", name)
		a, err := parse_grid_line(ui, parts[0], name)
		if err != "" do return err
		b := Grid_Line{}
		if len(parts) == 2 {
			b, err = parse_grid_line(ui, parts[1], name)
			if err != "" do return err
		} else if a.kind == .Line && a.n == 0 {
			b = a // a name alone: both ends
		}
		row := name == "grid-row"
		append(out, Prop_Value{.Grid_Row_Start if row else .Grid_Column_Start, a}, Prop_Value{.Grid_Row_End if row else .Grid_Column_End, b})
	case "grid-area":
		parts := split_slash(t)
		if len(parts) > 4 do return "'grid-area' takes 1 to 4 lines"
		lines: [4]Grid_Line
		for p, k in parts {
			line, err := parse_grid_line(ui, p, name)
			if err != "" do return err
			lines[k] = line
		}
		// Missing ends copy a name, else auto.
		copy_name :: proc(l: Grid_Line) -> Grid_Line {return l if l.kind == .Line && l.n == 0 else Grid_Line{}}
		if len(parts) < 2 do lines[1] = copy_name(lines[0])
		if len(parts) < 3 do lines[2] = copy_name(lines[0])
		if len(parts) < 4 do lines[3] = copy_name(lines[1])
		append(out, Prop_Value{.Grid_Row_Start, lines[0]}, Prop_Value{.Grid_Column_Start, lines[1]}, Prop_Value{.Grid_Row_End, lines[2]}, Prop_Value{.Grid_Column_End, lines[3]})
	case "grid-template", "grid":
		return parse_grid_template(ui, t, name, out)
	}
	return ""
}

// Splits tokens at top-level '/'.
@(private)
split_slash :: proc(t: []css.Token) -> [][]css.Token {
	parts := make([dynamic][]css.Token, context.temp_allocator)
	start, depth := 0, 0
	for k in 0 ..= len(t) {
		if k < len(t) {
			#partial switch t[k].kind {
			case .Function, .Open_Paren: depth += 1
			case .Close_Paren:           depth -= 1
			}
			if !(t[k].kind == .Delim && t[k].text == "/" && depth == 0) do continue
		}
		append(&parts, t[start:k])
		start = k + 1
	}
	return parts[:]
}

@(private)
parse_auto_flow :: proc(t: []css.Token) -> (flow: Grid_Flows, err: string) {
	have_dir, have_dense := false, false
	for tok in t {
		if tok.kind != .Ident do return {}, "'grid-auto-flow' takes row or column, and dense"
		switch tok.text {
		case "row", "column":
			if have_dir do return {}, "'grid-auto-flow' takes one of row, column"
			have_dir = true
			if tok.text == "column" do flow += {.Column}
		case "dense":
			if have_dense do return {}, "'grid-auto-flow' has dense twice"
			have_dense = true
			flow += {.Dense}
		case:
			return {}, fmt.tprintf("invalid value '%s' for 'grid-auto-flow'", tok.text)
		}
	}
	return
}

// `auto`, `<integer> [name]`, `name [<integer>]`, `span [<integer>] [name]`.
@(private)
parse_grid_line :: proc(ui: ^UI, t: []css.Token, prop: string) -> (line: Grid_Line, err: string) {
	if len(t) == 0 do return {}, fmt.tprintf("missing line in '%s'", prop)
	if len(t) == 1 && t[0].kind == .Ident && t[0].text == "auto" do return {}, ""
	span := false
	n: i16
	has_n := false
	name: string
	for tok in t {
		#partial switch tok.kind {
		case .Ident:
			switch tok.text {
			case "span":
				if span do return {}, fmt.tprintf("'span' twice in '%s'", prop)
				span = true
			case "auto", "inherit", "initial", "unset", "default":
				return {}, fmt.tprintf("'%s' cannot be a line name in '%s'", tok.text, prop)
			case:
				if name != "" do return {}, fmt.tprintf("two line names in '%s'", prop)
				name = tok.text
			}
		case .Number:
			if has_n || tok.num != f64(i64(tok.num)) || tok.num == 0 || abs(tok.num) > 10000 do return {}, fmt.tprintf("invalid line number %v in '%s' (a nonzero integer)", tok.num, prop)
			n, has_n = i16(tok.num), true
		case:
			return {}, fmt.tprintf("unexpected %s in '%s'", css.token_string(tok), prop)
		}
	}
	if span {
		if has_n && n < 0 do return {}, fmt.tprintf("a span is positive in '%s'", prop)
		line = Grid_Line{kind = .Span, n = n if has_n else 1}
	} else {
		if !has_n && name == "" do return {}, fmt.tprintf("missing line in '%s'", prop)
		line = Grid_Line{kind = .Line, n = n}
	}
	if name != "" do line.name = grid_name(ui, name)
	return line, ""
}

// A breadth: length, %, fr, auto, min-content, max-content.
@(private)
parse_breadth :: proc(tok: css.Token, prop: string) -> (b: Breadth, err: string) {
	#partial switch tok.kind {
	case .Ident:
		switch tok.text {
		case "auto":        return Breadth{kind = .Auto}, ""
		case "min-content": return Breadth{kind = .Min_Content}, ""
		case "max-content": return Breadth{kind = .Max_Content}, ""
		}
	case .Dimension:
		if strings.equal_fold(tok.unit, "fr") {
			if tok.num < 0 do return {}, fmt.tprintf("negative fr in '%s'", prop)
			return Breadth{kind = .Fr, fr = f32(tok.num)}, ""
		}
	}
	l, lerr := parse_length(Component{tok = tok}, prop, {.Percent})
	if lerr != "" do return {}, fmt.tprintf("invalid track size %s in '%s'", css.token_string(tok), prop)
	return Breadth{kind = .Length, len = l}, ""
}

// One track size starting at t[k]; returns the tokens it used.
@(private)
parse_track_size :: proc(t: []css.Token, k: int, prop: string) -> (tr: Grid_Track, used: int, err: string) {
	tok := t[k]
	if tok.kind == .Function {
		close := k + 1
		depth := 1
		for close < len(t) && depth > 0 {
			#partial switch t[close].kind {
			case .Function, .Open_Paren: depth += 1
			case .Close_Paren:           depth -= 1
			}
			if depth > 0 do close += 1
		}
		if close >= len(t) do return {}, 0, fmt.tprintf("unclosed '%s(' in '%s'", tok.text, prop)
		args := t[k + 1:close]
		switch strings.to_lower(tok.text, context.temp_allocator) {
		case "minmax":
			if len(args) != 3 || args[1].kind != .Comma do return {}, 0, fmt.tprintf("minmax() takes two sizes in '%s'", prop)
			lo, e1 := parse_breadth(args[0], prop)
			hi, e2 := parse_breadth(args[2], prop)
			if e1 != "" do return {}, 0, e1
			if e2 != "" do return {}, 0, e2
			if lo.kind == .Fr do return {}, 0, fmt.tprintf("minmax() cannot have fr as its minimum in '%s'", prop)
			return Grid_Track{min = lo, max = hi}, close - k + 1, ""
		case "fit-content":
			if len(args) != 1 do return {}, 0, fmt.tprintf("fit-content() takes one length in '%s'", prop)
			b, e := parse_breadth(args[0], prop)
			if e != "" || b.kind != .Length do return {}, 0, fmt.tprintf("fit-content() takes a length or %% in '%s'", prop)
			return Grid_Track{min = {kind = .Auto}, max = b, fit = true}, close - k + 1, ""
		}
		return {}, 0, fmt.tprintf("unexpected '%s()' in '%s'", tok.text, prop)
	}
	b, e := parse_breadth(tok, prop)
	if e != "" do return {}, 0, e
	// A plain fr track is minmax(auto, fr).
	if b.kind == .Fr do return Grid_Track{min = {kind = .Auto}, max = b}, 1, ""
	return Grid_Track{min = b, max = b}, 1, ""
}

// Track lists: `[names]? size [names]? ...` with repeat() (template) or
// plain sizes (grid-auto-*).
@(private)
parse_track_list :: proc(ui: ^UI, t: []css.Token, prop: string, template: bool) -> (Grid_Ref, string) {
	if template && len(t) == 1 && t[0].kind == .Ident && t[0].text == "none" do return 0, ""
	if template && len(t) >= 1 && t[0].kind == .Ident && (t[0].text == "subgrid" || t[0].text == "masonry") do return 0, fmt.tprintf("'%s' is not supported in '%s'", t[0].text, prop)
	l := Grid_List{auto_at = -1}
	tracks := make([dynamic]Grid_Track, context.temp_allocator)
	names := make([dynamic][]string, context.temp_allocator)
	pending := make([dynamic]string, context.temp_allocator)
	auto_tracks := make([dynamic]Grid_Track, context.temp_allocator)
	auto_names := make([dynamic][]string, context.temp_allocator)

	// Reads `[a b]` at t[k]; appends to `into`.
	read_names :: proc(t: []css.Token, k: int, into: ^[dynamic]string, prop: string) -> (int, string) {
		j := k + 1
		for j < len(t) && t[j].kind == .Ident {
			append(into, t[j].text)
			j += 1
		}
		if j >= len(t) || t[j].kind != .Close_Bracket do return 0, fmt.tprintf("expected ']' in '%s'", prop)
		return j + 1, ""
	}
	flush_names :: proc(names: ^[dynamic][]string, pending: ^[dynamic]string) {
		s := make([]string, len(pending), context.temp_allocator)
		copy(s, pending[:])
		append(names, s)
		clear(pending)
	}

	k := 0
	for k < len(t) {
		tok := t[k]
		if tok.kind == .Open_Bracket {
			if !template do return 0, fmt.tprintf("line names are not allowed in '%s'", prop)
			next, err := read_names(t, k, &pending, prop)
			if err != "" do return 0, err
			k = next
			continue
		}
		if template && tok.kind == .Function && strings.equal_fold(tok.text, "repeat") {
			close := k + 1
			depth := 1
			for close < len(t) && depth > 0 {
				#partial switch t[close].kind {
				case .Function, .Open_Paren: depth += 1
				case .Close_Paren:           depth -= 1
				}
				if depth > 0 do close += 1
			}
			if close >= len(t) do return 0, fmt.tprintf("unclosed 'repeat(' in '%s'", prop)
			args := t[k + 1:close]
			if len(args) < 3 || args[1].kind != .Comma do return 0, fmt.tprintf("repeat() takes a count and tracks in '%s'", prop)
			count := 0
			auto_mode := ""
			#partial switch args[0].kind {
			case .Number:
				// A count past the limit is clamped, as in browsers.
				if args[0].num < 1 || args[0].num != math.floor(args[0].num) do return 0, fmt.tprintf("repeat() count is a positive integer in '%s'", prop)
				count = int(min(args[0].num, GRID_MAX_TRACKS))
			case .Ident:
				if args[0].text != "auto-fill" && args[0].text != "auto-fit" do return 0, fmt.tprintf("repeat() count is an integer, auto-fill or auto-fit in '%s'", prop)
				auto_mode = args[0].text
			case:
				return 0, fmt.tprintf("repeat() count is an integer, auto-fill or auto-fit in '%s'", prop)
			}
			// The repeated tracks and their names.
			r_tracks := make([dynamic]Grid_Track, context.temp_allocator)
			r_names := make([dynamic][]string, context.temp_allocator)
			r_pending := make([dynamic]string, context.temp_allocator)
			body := args[2:]
			j := 0
			room := GRID_MAX_TRACKS - len(tracks) - len(auto_tracks) // tracks past the limit are dropped
			parsed := 0
			for j < len(body) {
				if body[j].kind == .Open_Bracket {
					next, err := read_names(body, j, &r_pending, prop)
					if err != "" do return 0, err
					j = next
					continue
				}
				if body[j].kind == .Function && strings.equal_fold(body[j].text, "repeat") do return 0, fmt.tprintf("repeat() cannot nest in '%s'", prop)
				tr, used, err := parse_track_size(body, j, prop)
				if err != "" do return 0, err
				parsed += 1
				if len(r_tracks) < room {
					flush_names(&r_names, &r_pending)
					append(&r_tracks, tr)
				}
				j += used
			}
			flush_names(&r_names, &r_pending)
			if parsed == 0 do return 0, fmt.tprintf("repeat() needs tracks in '%s'", prop)
			if auto_mode != "" && len(r_tracks) == 0 do return 0, fmt.tprintf("more than %d tracks in '%s'", GRID_MAX_TRACKS, prop)
			if auto_mode != "" {
				if l.auto_at >= 0 do return 0, fmt.tprintf("only one auto-fill/auto-fit repeat() in '%s'", prop)
				for tr in r_tracks {
					fixed := tr.min.kind == .Length || (tr.max.kind == .Length && !tr.fit)
					if !fixed || tr.fit do return 0, fmt.tprintf("repeat(%s) takes fixed sizes (lengths, %%, or minmax with one) in '%s'", auto_mode, prop)
				}
				// Names before it join the line it starts at.
				flush_names(&names, &pending)
				l.auto_at = len(tracks)
				l.auto_fit = auto_mode == "auto-fit"
				for tr in r_tracks do append(&auto_tracks, tr)
				for n in r_names do append(&auto_names, n)
				// The line after it: its last names, then what follows.
				for s in r_names[len(r_names) - 1] do append(&pending, s)
				names[len(names) - 1] = merge_names(names[len(names) - 1], r_names[0])
			} else {
				reps := min(count, room / len(r_tracks)) if len(r_tracks) > 0 else 0
				for _ in 0 ..< reps {
					for tr, m in r_tracks {
						for s in r_names[m] do append(&pending, s)
						flush_names(&names, &pending)
						append(&tracks, tr)
					}
					for s in r_names[len(r_names) - 1] do append(&pending, s)
				}
			}
			k = close + 1
			continue
		}
		tr, used, err := parse_track_size(t, k, prop)
		if err != "" do return 0, err
		if !template && (tok.kind == .Open_Bracket) do return 0, fmt.tprintf("line names are not allowed in '%s'", prop)
		if len(tracks) + len(auto_tracks) < GRID_MAX_TRACKS {
			flush_names(&names, &pending)
			append(&tracks, tr)
		}
		k += used
	}
	flush_names(&names, &pending)
	if len(tracks) == 0 && l.auto_at < 0 do return 0, fmt.tprintf("'%s' needs at least one track", prop)
	l.tracks = tracks[:]
	l.names = names[:]
	l.auto_tracks = auto_tracks[:]
	l.auto_names = auto_names[:]
	return new_grid_list(ui, l), ""
}

@(private)
merge_names :: proc(a, b: []string) -> []string {
	out := make([]string, len(a) + len(b), context.temp_allocator)
	copy(out, a)
	copy(out[len(a):], b)
	return out
}

// grid-template-areas: strings of names (or `.` runs) forming rectangles.
@(private)
parse_areas :: proc(ui: ^UI, t: []css.Token) -> (Grid_Ref, string) {
	if len(t) == 1 && t[0].kind == .Ident && t[0].text == "none" do return 0, ""
	rows := make([dynamic][]string, context.temp_allocator)
	for tok in t {
		if tok.kind != .String do return 0, "'grid-template-areas' takes strings, one per row"
		cells := area_cells(tok.text)
		if len(cells) == 0 do return 0, "an empty row in 'grid-template-areas'"
		append(&rows, cells)
	}
	return areas_from_rows(ui, rows[:])
}

// A row string's cells: names, and `.` runs as "".
@(private)
area_cells :: proc(s: string) -> []string {
	cells := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		if c == ' ' || c == '\t' || c == '\n' {
			i += 1
			continue
		}
		j := i
		if c == '.' {
			for j < len(s) && s[j] == '.' do j += 1
			append(&cells, "")
		} else {
			for j < len(s) && s[j] != ' ' && s[j] != '\t' && s[j] != '\n' && s[j] != '.' do j += 1
			append(&cells, s[i:j])
		}
		i = j
	}
	return cells[:]
}

@(private)
areas_from_rows :: proc(ui: ^UI, rows: [][]string) -> (Grid_Ref, string) {
	cols := len(rows[0])
	for r in rows do if len(r) != cols do return 0, "every row of 'grid-template-areas' needs the same number of cells"
	areas := make([dynamic]Grid_Area, context.temp_allocator)
	for r, ri in rows do for name, ci in r {
		if name == "" do continue
		found := -1
		for a, k in areas do if a.name == name do found = k
		if found < 0 {
			// Its rectangle: right then down from its first cell.
			c1 := ci
			for c1 < cols && r[c1] == name do c1 += 1
			r1 := ri
			for r1 < len(rows) && rows[r1][ci] == name do r1 += 1
			append(&areas, Grid_Area{name = name, r0 = ri, c0 = ci, r1 = r1, c1 = c1})
		}
	}
	// Every cell of a name lies in its rectangle, and the rectangle is full.
	for a in areas {
		for r in 0 ..< len(rows) do for c in 0 ..< cols {
			inside := r >= a.r0 && r < a.r1 && c >= a.c0 && c < a.c1
			if (rows[r][c] == a.name) != inside do return 0, fmt.tprintf("area '%s' in 'grid-template-areas' is not a rectangle", a.name)
		}
	}
	return new_grid_list(ui, Grid_List{auto_at = -1, area_rows = len(rows), area_cols = cols, areas = areas[:]}), ""
}

// grid-template: none | rows / columns | ["names"? "row" size? ["names"]?]+ [/ columns]?
// grid: a template, or `rows / auto-flow [dense] cols?`, `auto-flow [dense] rows? / cols`.
@(private)
parse_grid_template :: proc(ui: ^UI, t: []css.Token, prop: string, out: ^[dynamic]Prop_Value) -> string {
	is_grid := prop == "grid"
	if len(t) == 1 && t[0].kind == .Ident && t[0].text == "none" {
		append(out, Prop_Value{.Grid_Template_Rows, Grid_Ref(0)}, Prop_Value{.Grid_Template_Columns, Grid_Ref(0)}, Prop_Value{.Grid_Template_Areas, Grid_Ref(0)})
		if is_grid do append(out, Prop_Value{.Grid_Auto_Rows, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Columns, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Flow, Keyword(0)})
		return ""
	}
	parts := split_slash(t)
	if len(parts) > 2 do return fmt.tprintf("'%s' takes rows / columns", prop)
	has_auto_flow :: proc(p: []css.Token) -> bool {
		for tok in p do if tok.kind == .Ident && tok.text == "auto-flow" do return true
		return false
	}
	if is_grid && (has_auto_flow(parts[0]) || (len(parts) == 2 && has_auto_flow(parts[1]))) {
		if len(parts) != 2 do return "'grid' with auto-flow takes rows / columns"
		side := 0 if has_auto_flow(parts[0]) else 1
		flow: Grid_Flows
		if side == 1 do flow += {.Column}
		rest := make([dynamic]css.Token, context.temp_allocator)
		for tok in parts[side] {
			if tok.kind == .Ident && tok.text == "auto-flow" do continue
			if tok.kind == .Ident && tok.text == "dense" {
				flow += {.Dense}
				continue
			}
			append(&rest, tok)
		}
		auto_ref: Grid_Ref
		if len(rest) > 0 {
			ref, err := parse_track_list(ui, rest[:], prop, false)
			if err != "" do return err
			auto_ref = ref
		}
		other, err := parse_track_list(ui, parts[1 - side], prop, true)
		if err != "" do return err
		if side == 0 {
			append(out, Prop_Value{.Grid_Auto_Rows, auto_ref}, Prop_Value{.Grid_Template_Columns, other}, Prop_Value{.Grid_Template_Rows, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Columns, Grid_Ref(0)})
		} else {
			append(out, Prop_Value{.Grid_Auto_Columns, auto_ref}, Prop_Value{.Grid_Template_Rows, other}, Prop_Value{.Grid_Template_Columns, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Rows, Grid_Ref(0)})
		}
		append(out, Prop_Value{.Grid_Template_Areas, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Flow, Keyword(transmute(u8)flow)})
		return ""
	}
	has_strings := false
	for tok in parts[0] do if tok.kind == .String do has_strings = true
	rows_ref, cols_ref, areas_ref: Grid_Ref
	if has_strings {
		// Areas with row sizes: ["names"]? "cells" size? ["names"]? ...
		cells := make([dynamic][]string, context.temp_allocator)
		row_toks := make([dynamic]css.Token, context.temp_allocator)
		p := parts[0]
		k := 0
		for k < len(p) {
			if p[k].kind == .String {
				c := area_cells(p[k].text)
				if len(c) == 0 do return fmt.tprintf("an empty row in '%s'", prop)
				append(&cells, c)
				k += 1
				// Its size, or auto.
				if k < len(p) && p[k].kind != .String && p[k].kind != .Open_Bracket {
					_, used, err := parse_track_size(p, k, prop)
					if err != "" do return err
					for m in k ..< k + used do append(&row_toks, p[m])
					k += used
				} else {
					append(&row_toks, css.Token{kind = .Ident, text = "auto"})
				}
				continue
			}
			if p[k].kind == .Open_Bracket {
				j := k
				for j < len(p) && p[j].kind != .Close_Bracket do j += 1
				for m in k ..= min(j, len(p) - 1) do append(&row_toks, p[m])
				k = j + 1
				continue
			}
			return fmt.tprintf("unexpected %s in '%s'", css.token_string(p[k]), prop)
		}
		ref, err := areas_from_rows(ui, cells[:])
		if err != "" do return err
		areas_ref = ref
		rows_ref, err = parse_track_list(ui, row_toks[:], prop, true)
		if err != "" do return err
		if len(parts) == 2 {
			cols_ref, err = parse_track_list(ui, parts[1], prop, true)
			if err != "" do return err
			l := grid_list(ui, cols_ref)
			if l == nil do return fmt.tprintf("'%s' with areas needs an explicit column track list after '/', not none", prop)
			if l.auto_at >= 0 do return fmt.tprintf("'%s' with areas cannot repeat(auto-fill) columns", prop)
		}
	} else {
		if len(parts) != 2 do return fmt.tprintf("'%s' takes rows / columns", prop)
		err: string
		rows_ref, err = parse_track_list(ui, parts[0], prop, true)
		if err != "" do return err
		cols_ref, err = parse_track_list(ui, parts[1], prop, true)
		if err != "" do return err
	}
	append(out, Prop_Value{.Grid_Template_Rows, rows_ref}, Prop_Value{.Grid_Template_Columns, cols_ref}, Prop_Value{.Grid_Template_Areas, areas_ref})
	if is_grid do append(out, Prop_Value{.Grid_Auto_Rows, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Columns, Grid_Ref(0)}, Prop_Value{.Grid_Auto_Flow, Keyword(0)})
	return ""
}

// --- placement --------------------------------------------------------------

@(private)
is_grid :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].style.display == .Grid && is_container(ui.nodes[i].kind) && ui.nodes[i].kind != .List
}

// A grid container's tracks along an axis: the explicit ones (auto-repeat
// expanded), with implicit ones before (`before`) and after.
@(private)
Grid_Axis :: struct {
	list:      ^Grid_List, // template, may be nil
	auto_list: ^Grid_List, // grid-auto-*, may be nil
	repeats:   int,        // auto-fill/auto-fit repetitions
	explicit:  int,        // explicit tracks
	before:    int,        // implicit tracks before line 1
	count:     int,        // all tracks
	areas:     int,        // tracks the areas map spans (they count as explicit)
	template:  int,        // tracks the template defines (auto-repeat expanded)
}

// The explicit track at index k (0-based from line 1).
@(private)
explicit_track :: proc(a: ^Grid_Axis, k: int) -> (Grid_Track, bool) {
	if a.list == nil do return {}, false
	l := a.list
	n_auto := len(l.auto_tracks) * a.repeats
	switch {
	case l.auto_at < 0 || k < l.auto_at:
		if k < len(l.tracks) do return l.tracks[k], true
	case k < l.auto_at + n_auto:
		return l.auto_tracks[(k - l.auto_at) % len(l.auto_tracks)], true
	case:
		if k - n_auto < len(l.tracks) do return l.tracks[k - n_auto], true
	}
	return {}, false
}

// Track k of all (0-based from the first implicit track). Implicit tracks
// take grid-auto-* in turn: forwards from the end of the template (also
// the tracks only the areas map makes explicit), backwards from the last
// one before line 1.
@(private)
axis_track :: proc(a: ^Grid_Axis, k: int) -> Grid_Track {
	e := k - a.before
	if e >= 0 {
		if tr, ok := explicit_track(a, e); ok do return tr
	}
	auto_track := Grid_Track{min = {kind = .Auto}, max = {kind = .Auto}}
	if a.auto_list == nil || len(a.auto_list.tracks) == 0 do return auto_track
	n := len(a.auto_list.tracks)
	if e >= 0 {
		return a.auto_list.tracks[(e - a.template) % n] // e >= template: the template's own tracks returned above
	}
	return a.auto_list.tracks[((e % n) + n) % n]
}

// The names of explicit line L (0-based). With a repeat(auto-…), `names`
// holds one entry per other track plus the lines where the repeat starts
// and ends; inside it each line takes the repeated tracks' names (last and
// first together between repetitions).
@(private)
line_names :: proc(l: ^Grid_List, L, repeats: int) -> []string {
	if l.auto_at < 0 || L <= l.auto_at {
		if L < len(l.names) do return l.names[L]
		return nil
	}
	n := len(l.auto_tracks)
	n_auto := n * repeats
	switch {
	case L < l.auto_at + n_auto:
		m := (L - l.auto_at) % n
		if m == 0 do return merge_names(l.auto_names[n], l.auto_names[0])
		return l.auto_names[m]
	case:
		k := L - n_auto + 1
		if k < len(l.names) do return l.names[k]
	}
	return nil
}

// The explicit lines named `name` (1-based line numbers), in order.
@(private)
named_lines :: proc(ui: ^UI, a: ^Grid_Axis, name: string, area_axis: int, areas: ^Grid_List) -> [dynamic]int {
	out := make([dynamic]int, context.temp_allocator)
	for line in 1 ..= a.explicit + 1 {
		found := false
		if a.list != nil {
			for s in line_names(a.list, line - 1, a.repeats) do if s == name do found = true
		}
		// Areas name their edges: name-start, name-end.
		if !found && areas != nil {
			for ar in areas.areas {
				start := ar.c0 if area_axis == 0 else ar.r0
				end := ar.c1 if area_axis == 0 else ar.r1
				if line == start + 1 && name == strings.concatenate({ar.name, "-start"}, context.temp_allocator) do found = true
				if line == end + 1 && name == strings.concatenate({ar.name, "-end"}, context.temp_allocator) do found = true
			}
		}
		if found do append(&out, line)
	}
	return out
}

// A definite line (1-based, may be < 1 or past the explicit grid) or ok =
// false for auto / span.
@(private)
resolve_line :: proc(ui: ^UI, a: ^Grid_Axis, line: Grid_Line, is_end: bool, area_axis: int, areas: ^Grid_List) -> (int, bool) {
	if line.kind != .Line do return 0, false
	if line.name == 0 {
		if line.n > 0 do return int(line.n), true
		return a.explicit + 2 + int(line.n), true // -1 is the last line
	}
	name := ui.grid_names[line.name - 1]
	if line.n == 0 {
		// A name alone: an area's edge, then a line of that name.
		suffix := "-end" if is_end else "-start"
		if l := named_lines(ui, a, strings.concatenate({name, suffix}, context.temp_allocator), area_axis, areas); len(l) > 0 do return l[0], true
		if l := named_lines(ui, a, name, area_axis, areas); len(l) > 0 do return l[0], true
		return a.explicit + 2, true // an implicit line after the grid
	}
	l := named_lines(ui, a, name, area_axis, areas)
	n := int(line.n)
	if n > 0 {
		if n <= len(l) do return l[n - 1], true
		return a.explicit + 1 + (n - len(l)), true // implicit lines all carry the name
	}
	if -n <= len(l) do return l[len(l) + n], true
	return 1 - (-n - len(l)), true
}

// Where an item goes along an axis: definite start and end lines, or a span.
@(private)
Item_Span :: struct {
	start, end: int, // 1-based lines when definite
	definite:   bool,
	span:       int,
}

// A definite span with its lines clamped to the grid limit.
@(private)
definite_span :: proc(start, end: int) -> Item_Span {
	return {
		start = clamp(start, -GRID_MAX_TRACKS, GRID_MAX_TRACKS),
		end = clamp(end, 1 - GRID_MAX_TRACKS, GRID_MAX_TRACKS + 1),
		definite = true,
	}
}

// The far edge of `span n name` from definite line `from`: the nth line
// named `name` counting forwards (or backwards). Implicit lines carry the
// name when the explicit grid has too few.
@(private)
named_span_edge :: proc(ui: ^UI, a: ^Grid_Axis, sp: Grid_Line, from: int, forwards: bool, area_axis: int, areas: ^Grid_List) -> int {
	l := named_lines(ui, a, ui.grid_names[sp.name - 1], area_axis, areas)
	k := max(int(sp.n), 1)
	if forwards {
		for line in l do if line > from {
			k -= 1
			if k == 0 do return line
		}
		return max(from, a.explicit + 1) + k
	}
	for j := len(l) - 1; j >= 0; j -= 1 do if l[j] < from {
		k -= 1
		if k == 0 do return l[j]
	}
	return min(from, 1) - k
}

@(private)
item_span :: proc(ui: ^UI, a: ^Grid_Axis, s, e: Grid_Line, area_axis: int, areas: ^Grid_List) -> Item_Span {
	start, has_start := resolve_line(ui, a, s, false, area_axis, areas)
	end, has_end := resolve_line(ui, a, e, true, area_axis, areas)
	span_of :: proc(l: Grid_Line) -> int {return int(l.n) if l.kind == .Span else 1}
	switch {
	case has_start && has_end:
		if end == start do end = start + 1
		if end < start do start, end = end, start
		return definite_span(start, end)
	case has_start:
		if e.kind == .Span && e.name != 0 do return definite_span(start, named_span_edge(ui, a, e, start, true, area_axis, areas))
		return definite_span(start, start + span_of(e))
	case has_end:
		if s.kind == .Span && s.name != 0 do return definite_span(named_span_edge(ui, a, s, end, false, area_axis, areas), end)
		return definite_span(end - span_of(s), end)
	}
	return {span = max(span_of(s) if s.kind == .Span else span_of(e), 1)}
}

// Places the children of grid container `i` with `repeats` repetitions of
// each axis' repeat(auto-fill/auto-fit): Node_Data.grid_area gets each
// in-flow child's tracks (0-based, end exclusive), and the container the
// counts it placed them for (grid_tracks, grid_before, grid_repeats).
@(private)
grid_place :: proc(ui: ^UI, i: u32, repeats: [2]int) -> (axes: [2]Grid_Axis) {
	s := &ui.nodes[i].style
	areas := grid_list(ui, s.grid_areas)
	for axis in 0 ..< 2 do axes[axis] = init_axis(ui, s, areas, axis, repeats[axis])

	Item :: struct {
		node:  u32,
		order: i32,
		sp:    [2]Item_Span,
	}
	items := make([dynamic]Item, context.temp_allocator)
	lo, hi := [2]int{1, 1}, [2]int{axes[0].explicit + 1, axes[1].explicit + 1}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		it := Item{node = c, order = cs.order}
		for axis in 0 ..< 2 {
			it.sp[axis] = item_span(ui, &axes[axis], cs.grid_lines[axis][0], cs.grid_lines[axis][1], axis, areas)
			if it.sp[axis].definite {
				lo[axis] = min(lo[axis], it.sp[axis].start)
				hi[axis] = max(hi[axis], it.sp[axis].end)
			}
		}
		append(&items, it)
	}
	// Auto-placement follows order-modified document order.
	sort_by(items[:], proc(x, y: Item) -> bool {return x.order < y.order})
	// Implicit tracks before line 1 shift everything.
	for axis in 0 ..< 2 do axes[axis].before = 1 - lo[axis]

	// Auto-placement fills `cross` (columns in row flow) and moves along
	// `along` (rows); `cross` is as wide as the explicit grid, definite
	// positions and the widest auto span.
	cross := 1 if .Column in s.grid_flow else 0
	along := 1 - cross
	width := hi[cross] - lo[cross]
	for it in items do if !it.sp[cross].definite do width = max(width, it.sp[cross].span)

	// Occupancy: per line of `along`, the runs of occupied cross cells. It
	// grows with the cells' lines and runs, not along x cross, so a few huge
	// spans in a sparse grid stay cheap.
	Grid_Cells :: struct {
		width: int,
		rows:  [dynamic][dynamic][2]i32,
	}
	cells := Grid_Cells{width = width, rows = make([dynamic][dynamic][2]i32, context.temp_allocator)}
	// The cross cells [c0, c1) of lines [a0, a1) are free, or hit: the end of
	// the furthest run they overlap (no start before it fits) and the last
	// line it is on (no start line up to there fits).
	blocked :: proc(g: ^Grid_Cells, a0, a1, c0, c1: int) -> (end, row: int, hit: bool) {
		for a in a0 ..< min(a1, len(g.rows)) {
			for run in g.rows[a] {
				if int(run[0]) < c1 && int(run[1]) > c0 {
					end = max(end, int(run[1]))
					row, hit = a, true
				}
			}
		}
		return
	}
	mark :: proc(g: ^Grid_Cells, a0, a1, c0, c1: int) {
		for len(g.rows) < a1 do append(&g.rows, make([dynamic][2]i32, context.temp_allocator))
		for a in a0 ..< a1 do append(&g.rows[a], [2]i32{i32(c0), i32(c1)})
	}
	// 0-based track index on each axis.
	idx :: proc(axes: ^[2]Grid_Axis, axis, line: int) -> int {return line - 1 + axes[axis].before}

	placed := make([]bool, len(items), context.temp_allocator)
	area := make([][2][2]int, len(items), context.temp_allocator)
	set_area :: proc(area: ^[2][2]int, along, cross: int, a0, a1, c0, c1: int) {
		area[along] = {a0, a1}
		area[cross] = {c0, c1}
	}
	// 1. Definite on both axes.
	for &it, k in items do if it.sp[0].definite && it.sp[1].definite {
		a0, a1 := idx(&axes, along, it.sp[along].start), idx(&axes, along, it.sp[along].end)
		c0, c1 := idx(&axes, cross, it.sp[cross].start), idx(&axes, cross, it.sp[cross].end)
		mark(&cells, a0, a1, c0, c1)
		set_area(&area[k], along, cross, a0, a1, c0, c1)
		placed[k] = true
	}
	dense := .Dense in s.grid_flow
	// 2. Definite along the advancing axis only (locked to a row in row flow).
	row_cursor := make(map[int]int, context.temp_allocator)
	for &it, k in items do if !placed[k] && it.sp[along].definite {
		a0, a1 := idx(&axes, along, it.sp[along].start), idx(&axes, along, it.sp[along].end)
		span := it.sp[cross].span
		c := 0 if dense else row_cursor[a0]
		for c + span <= cells.width {
			end, _, hit := blocked(&cells, a0, a1, c, c + span)
			if !hit do break
			c = end
		}
		cells.width = max(cells.width, c + span) // an implicit track after
		mark(&cells, a0, a1, c, c + span)
		set_area(&area[k], along, cross, a0, a1, c, c + span)
		row_cursor[a0] = c + span
		placed[k] = true
	}
	// 3. The rest, with a cursor (reset to the start for each item when dense).
	cur_a, cur_c := 0, 0
	for &it, k in items do if !placed[k] {
		a_span := it.sp[along].span
		if it.sp[cross].definite {
			c0, c1 := idx(&axes, cross, it.sp[cross].start), idx(&axes, cross, it.sp[cross].end)
			if dense {
				cur_a = 0
			} else if c0 < cur_c {
				cur_a += 1
			}
			for {
				_, row, hit := blocked(&cells, cur_a, cur_a + a_span, c0, c1)
				if !hit do break
				cur_a = row + 1
			}
			mark(&cells, cur_a, cur_a + a_span, c0, c1)
			set_area(&area[k], along, cross, cur_a, cur_a + a_span, c0, c1)
			cur_c = c0 // the cursor stays at the item's start column
		} else {
			c_span := it.sp[cross].span
			if dense do cur_a, cur_c = 0, 0
			for {
				if cur_c + c_span > cells.width {
					cur_a += 1
					cur_c = 0
					continue
				}
				end, _, hit := blocked(&cells, cur_a, cur_a + a_span, cur_c, cur_c + c_span)
				if !hit do break
				cur_c = end
			}
			mark(&cells, cur_a, cur_a + a_span, cur_c, cur_c + c_span)
			set_area(&area[k], along, cross, cur_a, cur_a + a_span, cur_c, cur_c + c_span)
		}
		placed[k] = true
	}
	// Track counts: the explicit grid, implicit tracks before, what items reach.
	for axis in 0 ..< 2 do axes[axis].count = axes[axis].before + axes[axis].explicit
	axes[cross].count = max(axes[cross].count, cells.width)
	for ar, k in area {
		_ = k
		for axis in 0 ..< 2 do axes[axis].count = max(axes[axis].count, ar[axis][1])
	}
	for it, k in items {
		ui.nodes[it.node].grid_area = {{i32(area[k][0][0]), i32(area[k][0][1])}, {i32(area[k][1][0]), i32(area[k][1][1])}}
	}
	ui.nodes[i].grid_tracks = {i32(axes[0].count), i32(axes[1].count)}
	ui.nodes[i].grid_before = {axes[0].before, axes[1].before}
	ui.nodes[i].grid_repeats = {i32(axes[0].repeats), i32(axes[1].repeats)}
	return axes
}

// A grid axis's tracks with `repeats` repetitions of its
// repeat(auto-fill/auto-fit): the template with auto-repeat expanded,
// grown by the areas map.
@(private)
init_axis :: proc(ui: ^UI, s: ^Style, areas: ^Grid_List, axis: int, repeats: int) -> (a: Grid_Axis) {
	a.list = grid_list(ui, s.grid_template[axis])
	a.auto_list = grid_list(ui, s.grid_auto[axis])
	if a.list != nil {
		a.template = len(a.list.tracks)
		if a.list.auto_at >= 0 do a.repeats = repeats
		a.template += len(a.list.auto_tracks) * a.repeats
	}
	a.explicit = a.template
	if areas != nil do a.explicit = max(a.explicit, areas.area_cols if axis == 0 else areas.area_rows)
	a.explicit = min(a.explicit, GRID_MAX_TRACKS)
	return
}

// Whether grid container `s` repeats tracks with auto-fill/auto-fit along
// `axis`.
@(private)
has_auto_repeat :: proc(ui: ^UI, s: ^Style, axis: int) -> bool {
	l := grid_list(ui, s.grid_template[axis])
	return l != nil && l.auto_at >= 0
}

// How many times repeat(auto-fill/auto-fit) repeats along `axis` in a
// container whose content size there is `avail` (-1: indefinite; 0 when it
// has none): as many as fit that size, else its definite size or max size;
// else as few as fill its min size; at least 1.
@(private)
auto_repeats :: proc(ui: ^UI, s: ^Style, axis: int, avail: f32) -> int {
	l := grid_list(ui, s.grid_template[axis])
	if l == nil || l.auto_at < 0 do return 0
	room := avail
	fill := false
	if room < 0 {
		size, has_size := box_size(s, size_prop(s, axis), axis, -1)
		limit, has_limit := box_size(s, max_prop(s, axis), axis, -1)
		least, has_least := box_size(s, min_prop(s, axis), axis, -1)
		switch {
		case has_size:  room = max(0, size - edge_sum(s)[axis])
		case has_limit: room = max(0, limit - edge_sum(s)[axis])
		case has_least: room, fill = max(0, least - edge_sum(s)[axis]), true
		case:           return 1
		}
	}
	gap := s.gap[1] if axis == 0 else s.gap[0]
	fixed_size :: proc(tr: Grid_Track, ref: f32) -> f32 {
		if tr.max.kind == .Length {
			if v, ok := resolve(tr.max.len, ref); ok {
				if tr.min.kind == .Length {
					if m, ok2 := resolve(tr.min.len, ref); ok2 do return max(v, m)
				}
				return v
			}
		}
		if v, ok := resolve(tr.min.len, ref); ok do return v
		return 0
	}
	others: f32
	n_others := 0
	for tr in l.tracks {
		others += fixed_size(tr, room)
		n_others += 1
	}
	rep: f32
	for tr in l.auto_tracks do rep += fixed_size(tr, room)
	rep_gaps := gap * f32(len(l.auto_tracks))
	if rep + rep_gaps <= 0 do return 1
	free := room - others - gap * f32(max(n_others, 0))
	// As many as fit (or as few as fill a min size), at most what the track
	// limit leaves (also guards a huge or non-finite quotient).
	most := max((GRID_MAX_TRACKS - len(l.tracks)) / len(l.auto_tracks), 1)
	n := (free + gap) / (rep + rep_gaps)
	n = math.ceil(n) if fill else math.floor(n)
	if !(n < f32(most)) do return most
	return max(int(n), 1)
}

// --- track sizing -----------------------------------------------------------

@(private)
Track_State :: struct {
	tr:        Grid_Track,
	base:      f32,
	limit:     f32, // growth limit, -1: infinite
	fit:       f32, // fit-content(L)'s L, -1: none
	collapsed: bool,
	growable:  bool, // infinitely growable (CSS Grid 11.5), for one step
	planned:   f32,  // a step's planned increase, -1: no item reached it
	incr:      f32,  // an item's increase within a step
}

// An in-flow item's contributions along a grid axis (margins included):
// its minimum, min-content and max-content contributions (CSS Grid 11.5).
@(private)
Contrib :: struct {
	lo, hi:      int, // its tracks
	min, mc, mx: f32,
	flex:        bool, // it spans a flexible track
}

// The steps of CSS Grid 11.5 that size tracks for a group of items: base
// sizes for minimum, min-content and max-content contributions, then growth
// limits for min-content and max-content contributions.
@(private)
Size_Step :: enum u8 {
	Intrinsic_Min,
	Content_Min,
	Max_Content_Min,
	Intrinsic_Max,
	Max_Content_Max,
}

// A track taking a share of space, up to `room` (INF: no limit).
@(private)
Share :: struct {
	k:         int,
	room, got: f32,
}

@(private)
INF :: max(f32)

// Shares `space` out equally among `takers` (sorted by room, smallest
// first), none past its room: water-filling, as CSS Grid distributes space
// to tracks freezing each at its limit. Returns what is left.
@(private)
share_equally :: proc(takers: []Share, space: f32) -> f32 {
	space := space
	left := 0
	for s in takers do if s.room > 0 do left += 1
	for &s in takers {
		if s.room <= 0 do continue
		d := min(space / f32(left), s.room)
		s.got += d
		space -= d
		left -= 1
	}
	return space
}

@(private)
share_less :: proc(a, b: Share) -> bool {return a.room < b.room}

// The tracks a step grows: intrinsic minimums; min-content and
// max-content minimums; max-content minimums; intrinsic maximums;
// max-content (and auto, fit-content) maximums.
@(private)
step_grows :: proc(t: ^Track_State, step: Size_Step) -> bool {
	switch step {
	case .Intrinsic_Min:   return t.tr.min.kind != .Length
	case .Content_Min:     return t.tr.min.kind == .Min_Content || t.tr.min.kind == .Max_Content
	case .Max_Content_Min: return t.tr.min.kind == .Max_Content
	case .Intrinsic_Max:   return intrinsic_max(t)
	case .Max_Content_Max: return t.tr.fit || t.tr.max.kind == .Auto || t.tr.max.kind == .Max_Content
	}
	return false
}

@(private)
intrinsic_max :: proc(t: ^Track_State) -> bool {
	return t.tr.fit || (t.tr.max.kind != .Length && t.tr.max.kind != .Fr)
}

// The tracks among those a base-size step grows that grow past their
// limits once all are at them (CSS Grid 11.5.1; none: all of them).
@(private)
step_grows_beyond :: proc(t: ^Track_State, step: Size_Step) -> bool {
	#partial switch step {
	case .Intrinsic_Min, .Content_Min: return intrinsic_max(t)
	case .Max_Content_Min:             return t.tr.fit || t.tr.max.kind == .Auto || t.tr.max.kind == .Max_Content
	}
	return false
}

// The growth limit, its base size while infinite.
@(private)
definite_limit :: #force_inline proc(t: ^Track_State) -> f32 {
	return t.limit if t.limit >= 0 else t.base
}

// How much more a step may give track `t` before it reaches its limit: a
// base size its growth limit; a growth limit nothing unless infinite or
// infinitely growable (`enforce` false: in any case), then its
// fit-content() argument if any.
@(private)
growth_potential :: proc(t: ^Track_State, step: Size_Step, enforce: bool) -> f32 {
	if step < .Intrinsic_Max {
		if t.limit < 0 do return INF
		return max(t.limit - t.base - t.incr, 0)
	}
	if enforce && t.limit >= 0 && !t.growable do return 0
	if t.fit >= 0 do return max(t.fit - definite_limit(t) - t.incr, 0)
	return INF
}

// One step of CSS Grid 11.5 for a group of items (`flex`: those spanning
// flexible tracks, which grow only those, by their flex factors): each item
// spreads what its contribution needs beyond the tracks it spans over the
// tracks the step grows (11.5.1), and each track grows by the most any item
// asked of it.
@(private)
accommodate :: proc(tracks: []Track_State, items: []Contrib, step: Size_Step, flex: bool, gap: f32, grow, beyond: ^[dynamic]int, takers: ^[dynamic]Share) {
	for &t in tracks do t.planned = -1
	for ct in items {
		clear(grow)
		clear(beyond)
		spanned := gap * f32(ct.hi - ct.lo - 1)
		fr_sum: f32
		for k in ct.lo ..< ct.hi {
			t := &tracks[k]
			spanned += t.base if step < .Intrinsic_Max else definite_limit(t)
			if (flex && t.tr.max.kind != .Fr) || !step_grows(t, step) do continue
			if t.planned < 0 do t.planned = 0
			if flex do fr_sum += t.tr.max.fr
			append(grow, k)
			if step_grows_beyond(t, step) do append(beyond, k)
		}
		if len(grow) == 0 do continue
		want: f32
		switch step {
		case .Intrinsic_Min:                    want = ct.min
		case .Content_Min, .Intrinsic_Max:      want = ct.mc
		case .Max_Content_Min, .Max_Content_Max: want = ct.mx
		}
		extra := want - spanned
		if extra <= 0 do continue
		if flex && fr_sum > 0 {
			// Flexible tracks have no limit: shares by flex factor.
			for k in grow[:] do tracks[k].incr = extra * tracks[k].tr.max.fr / fr_sum
		} else {
			clear(takers)
			for k in grow[:] {
				tracks[k].incr = 0
				append(takers, Share{k = k, room = growth_potential(&tracks[k], step, true)})
			}
			sort_by(takers[:], share_less)
			extra = share_equally(takers[:], extra)
			for sh in takers do tracks[sh.k].incr = sh.got
			if extra > 0 {
				// Past the limits: base sizes without limit, growth limits up
				// to their fit-content() arguments.
				clear(takers)
				for k in (beyond[:] if len(beyond) > 0 else grow[:]) {
					append(takers, Share{k = k, room = INF if step < .Intrinsic_Max else growth_potential(&tracks[k], step, false)})
				}
				sort_by(takers[:], share_less)
				share_equally(takers[:], extra)
				for sh in takers do tracks[sh.k].incr += sh.got
			}
		}
		for k in grow[:] do tracks[k].planned = max(tracks[k].planned, tracks[k].incr)
	}
	for &t in tracks {
		t.growable = false
		if t.planned < 0 do continue
		switch step {
		case .Intrinsic_Min, .Content_Min, .Max_Content_Min:
			t.base += t.planned
			if t.limit >= 0 && t.limit < t.base do t.limit = t.base
		case .Intrinsic_Max:
			// A limit that was infinite may still grow in the next step.
			t.growable = t.limit < 0
			t.limit = definite_limit(&t) + t.planned
		case .Max_Content_Max:
			t.limit = definite_limit(&t) + t.planned
		}
	}
}

// Sizes the tracks of `axis` for content space `avail` (-1: indefinite);
// `min_content`: size for the container's min-content (no free space to
// grow into). Returns the sizes, and the auto-fit tracks that collapsed (no
// size, no gaps).
@(private)
size_tracks :: proc(ui: ^UI, i: u32, a: ^Grid_Axis, axis: int, avail: f32, min_content: bool) -> (out: []f32, collapsed: []bool) {
	s := &ui.nodes[i].style
	n := a.count
	tracks := make([]Track_State, n, context.temp_allocator)
	gap := s.gap[1] if axis == 0 else s.gap[0]
	ref := avail // % of the content box; indefinite: as auto
	for k in 0 ..< n {
		t := &tracks[k]
		t.tr = axis_track(a, k)
		t.fit = -1
		t.limit = -1
		if t.tr.min.kind == .Length {
			if v, ok := resolve(t.tr.min.len, ref); ok {
				t.base = v
			} else {
				t.tr.min.kind = .Auto
			}
		}
		if t.tr.max.kind == .Length {
			v, ok := resolve(t.tr.max.len, ref)
			switch {
			case ok && t.tr.fit: t.fit = v
			case ok:             t.limit = max(v, t.base)
			case:
				// An indefinite % is auto; fit-content(%) is minmax(auto, max-content).
				t.tr.max.kind = .Max_Content if t.tr.fit else .Auto
				t.tr.fit = false
			}
		}
	}
	// auto-fit: empty repeated tracks collapse.
	if a.list != nil && a.list.auto_fit && a.repeats > 0 {
		first := a.before + a.list.auto_at
		last := first + len(a.list.auto_tracks) * a.repeats
		used := make([]bool, n, context.temp_allocator)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			if cs.display == .None || out_of_flow(cs) do continue
			ga := ui.nodes[c].grid_area[axis]
			for k in int(ga[0]) ..< int(ga[1]) do if k < n do used[k] = true
		}
		for k in first ..< last do if !used[k] {
			tracks[k].collapsed = true
			tracks[k].base, tracks[k].limit = 0, 0
		}
	}

	// Item contributions (CSS Grid 11.5, with Skald's scrolling rule:
	// layout.odin, min_contribution), by span, those spanning flexible
	// tracks last.
	contribs := make([dynamic]Contrib, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		ga := ui.nodes[c].grid_area[axis]
		lo, hi := int(ga[0]), min(int(ga[1]), n)
		if hi <= lo do continue
		b, af := margins(cs, axis)
		mc, content_min := min_contribution(ui, c, axis)
		mn := mc
		flex, auto_min, fixed_max := false, false, true
		span_max := gap * f32(hi - lo - 1)
		for k in lo ..< hi {
			t := &tracks[k]
			flex ||= t.tr.max.kind == .Fr
			auto_min ||= t.tr.min.kind == .Auto
			if t.tr.max.kind == .Length && !t.tr.fit {
				span_max += t.limit
			} else {
				fixed_max = false
			}
		}
		if content_min {
			// The automatic minimum (CSS Grid 6.6): none for an item that
			// spans no auto minimum, or flexible tracks and others; within
			// what tracks of fixed maximums leave it.
			edges := edge_sum(cs)[axis]
			if !auto_min || (flex && hi - lo > 1) {
				mn = edges
			} else if fixed_max {
				mn = min(mn, max(span_max - b - af, edges))
			}
		}
		mx := max(ui.nodes[c].fit[axis], mc)
		append(&contribs, Contrib{lo, hi, mn + b + af, mc + b + af, mx + b + af, flex})
	}
	sort_by(contribs[:], proc(x, y: Contrib) -> bool {
		if x.flex || y.flex do return !x.flex
		return x.hi - x.lo < y.hi - y.lo
	})
	grow := make([dynamic]int, context.temp_allocator)
	beyond := make([dynamic]int, context.temp_allocator)
	takers := make([dynamic]Share, context.temp_allocator)
	// Items not spanning flexible tracks, by span, step by step; then all
	// those spanning flexible tracks together, into those tracks' base sizes.
	g0 := 0
	for g0 < len(contribs) && !contribs[g0].flex {
		g1 := g0 + 1
		span := contribs[g0].hi - contribs[g0].lo
		for g1 < len(contribs) && !contribs[g1].flex && contribs[g1].hi - contribs[g1].lo == span do g1 += 1
		for step in Size_Step do accommodate(tracks, contribs[g0:g1], step, false, gap, &grow, &beyond, &takers)
		g0 = g1
	}
	if g0 < len(contribs) {
		for step in Size_Step.Intrinsic_Min ..= Size_Step.Max_Content_Min do accommodate(tracks, contribs[g0:], step, true, gap, &grow, &beyond, &takers)
	}
	for &t in tracks do if t.limit < 0 do t.limit = t.base

	gaps := gap * f32(max(visible_tracks(tracks) - 1, 0))
	// Maximize: free space grows the tracks toward their limits, equally
	// (indefinite: all the way; for the min-content: none).
	if !min_content {
		if avail < 0 {
			for &t in tracks do t.base = t.limit
		} else {
			free := avail - gaps
			for t in tracks do free -= t.base
			if free > 0 {
				clear(&takers)
				for t, k in tracks do if t.limit > t.base do append(&takers, Share{k = k, room = t.limit - t.base})
				sort_by(takers[:], share_less)
				share_equally(takers[:], free)
				for sh in takers do tracks[sh.k].base += sh.got
			}
		}
	}

	// Flexible tracks.
	flex_sum: f32
	for t in tracks do if t.tr.max.kind == .Fr && !t.collapsed do flex_sum += t.tr.max.fr
	if flex_sum > 0 {
		fr: f32
		if avail >= 0 && !min_content {
			// Find the fr size: tracks whose base exceeds their share drop out.
			inflexible := make([]bool, n, context.temp_allocator)
			for _ in 0 ..< n + 1 {
				leftover := avail - gaps
				sum: f32
				for t, k in tracks {
					if t.tr.max.kind == .Fr && !inflexible[k] && !t.collapsed {
						sum += t.tr.max.fr
					} else {
						leftover -= t.base
					}
				}
				fr = max(leftover, 0) / max(sum, 1)
				changed := false
				for t, k in tracks do if t.tr.max.kind == .Fr && !inflexible[k] && !t.collapsed && t.base > fr * t.tr.max.fr {
					inflexible[k] = true
					changed = true
				}
				if !changed do break
			}
		} else {
			// Indefinite: the largest fr that fits each flexible track's
			// own needs, and each item's that crosses flexible tracks.
			for t in tracks do if t.tr.max.kind == .Fr && !t.collapsed && t.tr.max.fr > 0 {
				fr = max(fr, t.base / max(t.tr.max.fr, 1))
			}
			for ct in contribs do if ct.flex {
				sum: f32
				fixed := gap * f32(ct.hi - ct.lo - 1)
				for k in ct.lo ..< ct.hi {
					if tracks[k].tr.max.kind == .Fr {
						sum += tracks[k].tr.max.fr
					} else {
						fixed += tracks[k].base
					}
				}
				want := ct.mc if min_content else ct.mx
				if sum > 0 do fr = max(fr, (want - fixed) / max(sum, 1))
			}
		}
		for &t in tracks do if t.tr.max.kind == .Fr && !t.collapsed do t.base = max(t.base, fr * t.tr.max.fr)
	}

	out = make([]f32, n, context.temp_allocator)
	collapsed = make([]bool, n, context.temp_allocator)
	for t, k in tracks do out[k], collapsed[k] = t.base, t.collapsed
	// Stretch auto tracks (content-distribution normal/stretch).
	if avail >= 0 && !min_content && stretches_tracks(s, axis) {
		free := avail - gaps
		for v in out do free -= v
		autos := 0
		for t in tracks do if t.tr.max.kind == .Auto && !t.collapsed do autos += 1
		if free > 0 && autos > 0 {
			for t, k in tracks do if t.tr.max.kind == .Auto && !t.collapsed do out[k] += free / f32(autos)
		}
	}
	return
}

@(private)
visible_tracks :: proc(tracks: []Track_State) -> int {
	n := 0
	for t in tracks do if !t.collapsed do n += 1
	return n
}

// justify-content (columns) / align-content (rows) normal or stretch.
@(private)
stretches_tracks :: proc(s: ^Style, axis: int) -> bool {
	if axis == 0 do return s.justify == .Normal || s.justify == .Stretch
	return s.align_content == .Stretch
}

// --- measure and arrange ----------------------------------------------------

// A grid container's intrinsic content size along `axis` (preferred, min):
// with as many repeated tracks as its own size gives (its rows do not
// follow a height its parent gives it here: arrange_grid).
@(private)
measure_grid :: proc(ui: ^UI, i: u32, axis: int) -> (content, min_content: f32) {
	s := &ui.nodes[i].style
	if axis == 0 {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None do measure(ui, c, 0)
		}
		axes := grid_place(ui, i, {auto_repeats(ui, s, 0, -1), auto_repeats(ui, s, 1, -1)})
		return track_total(ui, i, 0, &axes[0], -1, false), track_total(ui, i, 0, &axes[0], -1, true)
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display != .None do measure(ui, c, 1)
	}
	// The last layout may have left the items where a definite height put
	// them: here they go where the width pass puts them.
	if rows := auto_repeats(ui, s, 1, -1); i32(rows) != ui.nodes[i].grid_repeats[1] {
		grid_replace(ui, i, {int(ui.nodes[i].grid_repeats[0]), rows})
	}
	axes := grid_axes(ui, i)
	return track_total(ui, i, 1, &axes[1], -1, false), track_total(ui, i, 1, &axes[1], -1, true)
}

// Places grid `i`'s items again, for `repeats` (its rows' count changed
// once its height was known). Where that moves items to other columns
// (column flow, lines counted from the end), its columns are laid out again
// in its box, then its items' heights.
@(private)
grid_replace :: proc(ui: ^UI, i: u32, repeats: [2]int) -> (axes: [2]Grid_Axis) {
	cols := make([dynamic][2]i32, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do append(&cols, ui.nodes[c].grid_area[0])
	was := [2]int{int(ui.nodes[i].grid_tracks[0]), ui.nodes[i].grid_before[0]}
	axes = grid_place(ui, i, repeats)
	moved := was != {axes[0].count, axes[0].before}
	k := 0
	for c := ui.nodes[i].first_child; c != 0 && !moved; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		moved = cs.display != .None && !out_of_flow(cs) && cols[k] != ui.nodes[c].grid_area[0]
		k += 1
	}
	if moved {
		arrange(ui, i, 0, true)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None do measure(ui, c, 1)
		}
	}
	return
}

// The axes of an already placed grid (the counts grid_place left).
@(private)
grid_axes :: proc(ui: ^UI, i: u32) -> (axes: [2]Grid_Axis) {
	s := &ui.nodes[i].style
	areas := grid_list(ui, s.grid_areas)
	for axis in 0 ..< 2 {
		axes[axis] = init_axis(ui, s, areas, axis, int(ui.nodes[i].grid_repeats[axis]))
		axes[axis].count = int(ui.nodes[i].grid_tracks[axis])
		// Implicit tracks before: whatever placement found (count - explicit - after).
		axes[axis].before = ui.nodes[i].grid_before[axis]
	}
	return
}

// The tracks' total size along `axis` with their gaps, sized for `avail`.
@(private)
track_total :: proc(ui: ^UI, i: u32, axis: int, a: ^Grid_Axis, avail: f32, min_content: bool) -> f32 {
	sizes, collapsed := size_tracks(ui, i, a, axis, avail, min_content)
	return sum_tracks(&ui.nodes[i].style, axis, sizes, collapsed)
}

@(private)
sum_tracks :: proc(s: ^Style, axis: int, sizes: []f32, collapsed: []bool) -> f32 {
	gap := s.gap[1] if axis == 0 else s.gap[0]
	total: f32
	visible := 0
	for v, k in sizes {
		total += v
		if !collapsed[k] do visible += 1
	}
	return total + gap * f32(max(visible - 1, 0))
}

// Places the grid's tracks along `axis` in the content box and each item in
// its area (justify-self / align-self).
@(private)
arrange_grid :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := &ui.nodes[i].style
	axes: [2]Grid_Axis
	repeats := [2]int{int(ui.nodes[i].grid_repeats[0]), int(ui.nodes[i].grid_repeats[1])}
	rows := repeats[1]
	// Rows repeat to fill a height that is definite once laid out too (a
	// flex item's, a stretched one's, a percentage's).
	if axis == 1 && has_auto_repeat(ui, s, 1) do rows = auto_repeats(ui, s, 1, avail if ui.nodes[i].height_definite else -1)
	if axis == 0 && has_auto_repeat(ui, s, 0) {
		// Columns repeat to fill the width: placed again at it.
		axes = grid_place(ui, i, {auto_repeats(ui, s, 0, avail), repeats[1]})
	} else if rows != repeats[1] {
		axes = grid_replace(ui, i, {repeats[0], rows})
	} else {
		// Placement does not read this size: the last placement stands.
		axes = grid_axes(ui, i)
	}
	a := &axes[axis]
	sizes, collapsed := size_tracks(ui, i, a, axis, avail, false)
	gap := s.gap[1] if axis == 0 else s.gap[0]
	n := len(sizes)
	used := sum_tracks(s, axis, sizes, collapsed)
	left := avail - used
	vn := 0 // tracks that take space: auto-fit's collapsed ones do not
	for c in collapsed do if !c do vn += 1
	// Content distribution.
	start, between: f32 = 0, gap
	dist: Align_Content
	if axis == 0 {
		switch s.justify {
		case .Normal, .Stretch, .Start: dist = .Start
		case .Center:                   dist = .Center
		case .End:                      dist = .End
		case .Space_Between:            dist = .Space_Between
		case .Space_Around:             dist = .Space_Around
		case .Space_Evenly:             dist = .Space_Evenly
		}
	} else {
		dist = s.align_content
	}
	switch dist {
	case .Stretch, .Start:
	case .Center: start = left / 2
	case .End:    start = left
	case .Space_Between:
		if vn > 1 && left > 0 do between += left / f32(vn - 1)
	case .Space_Around:
		if left > 0 && vn > 0 {
			start = left / f32(vn) / 2
			between += left / f32(vn)
		}
	case .Space_Evenly:
		if left > 0 do start, between = left / f32(vn + 1), gap + left / f32(vn + 1)
	}
	// Track starts; a collapsed track takes no gap.
	pos := make([]f32, n, context.temp_allocator)
	p := origin + start
	for k in 0 ..< n {
		pos[k] = p
		p += sizes[k]
		if !collapsed[k] && k < n - 1 do p += between
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, axis, origin)
			continue
		}
		if out_of_flow(cs) do continue
		ga := ui.nodes[c].grid_area[axis]
		k0, k1 := clamp(int(ga[0]), 0, n), clamp(int(ga[1]), 0, n)
		area_start, area_end := origin, origin
		if k1 > k0 do area_start, area_end = pos[k0], pos[k1 - 1] + sizes[k1 - 1]
		align: Align
		if axis == 0 {
			align = cs.justify_self if cs.justify_self != .Auto else s.justify_items
		} else {
			align = cs.align_self if cs.align_self != .Auto else s.align_items
		}
		place_aligned(ui, c, axis, area_start, max(0, area_end - area_start), align, max(0, area_end - area_start))
	}
}
