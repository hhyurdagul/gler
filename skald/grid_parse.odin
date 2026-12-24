package skald

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

@(private)
Breadth_Kind :: enum u8 {
	Length, // px or % (Length)
	Fr,
	Auto,
	Min_Content,
	Max_Content,
}

// One end of a track sizing function.
@(private)
Breadth :: struct {
	kind: Breadth_Kind,
	len:  Length,
	fr:   f32,
}

// minmax(min, max); fit-content(limit) when `fit` (max.len is the limit).
@(private)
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
	return Grid_Ref(list_put(&ui.pools.lists.grid, h, &ui.grid_lists, c, ui.allocator) + 1)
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
grid_list_free :: proc(ui: ^UI, l: ^Grid_List) {
	free_names :: proc(ui: ^UI, n: [][]string) {
		for names in n {
			for s in names do delete(s, ui.allocator)
			delete(names, ui.allocator)
		}
		delete(n, ui.allocator)
	}
	delete(l.tracks, ui.allocator)
	free_names(ui, l.names)
	delete(l.auto_tracks, ui.allocator)
	free_names(ui, l.auto_names)
	for a in l.areas do delete(a.name, ui.allocator)
	delete(l.areas, ui.allocator)
}

@(private)
grid_destroy :: proc(ui: ^UI) {
	for &l in ui.grid_lists do grid_list_free(ui, &l)
	delete(ui.grid_lists)
	for s in ui.grid_names do delete(s, ui.allocator)
	delete(ui.grid_names)
	delete(ui.grid_name_index)
	delete(ui.grid_name_free)
}

// A line or area name's index + 1 (0 when 65535 names are in use).
@(private)
grid_name :: proc(ui: ^UI, s: string) -> u16 {
	if k, ok := ui.grid_name_index[s]; ok do return k
	if ui.grid_name_index == nil do ui.grid_name_index = make(map[string]u16, ui.allocator)
	if ui.grid_names == nil do ui.grid_names = make([dynamic]string, ui.allocator)
	c := clone(s, ui.allocator)
	k: u16
	if len(ui.grid_name_free) > 0 {
		k = pop(&ui.grid_name_free)
		ui.grid_names[k - 1] = c
	} else {
		if len(ui.grid_names) >= int(max(u16)) do return 0
		append(&ui.grid_names, c)
		k = u16(len(ui.grid_names))
	}
	ui.grid_name_index[c] = k
	return k
}

// Frees the names `marks` (by index) leaves unmarked, and drops the unused
// ones at the end of the table.
@(private)
grid_names_sweep :: proc(ui: ^UI, marks: []bool) {
	for k in 0 ..< len(ui.grid_names) do if !marks[k] && ui.grid_names[k] != "" {
		delete_key(&ui.grid_name_index, ui.grid_names[k])
		delete(ui.grid_names[k], ui.allocator)
		ui.grid_names[k] = ""
	}
	n := len(ui.grid_names)
	for n > 0 && ui.grid_names[n - 1] == "" do n -= 1
	resize(&ui.grid_names, n)
	clear(&ui.grid_name_free)
	for k in 0 ..< n do if ui.grid_names[k] == "" do append(&ui.grid_name_free, u16(k + 1))
}

// Names in use (swept garbage not counted).
@(private)
grid_names_live :: proc(ui: ^UI) -> int {
	return len(ui.grid_names) - len(ui.grid_name_free)
}

// --- parsing ----------------------------------------------------------------

// Grid properties (PROP_INFO's and SHORTHAND_INFO's .Grid) read raw tokens
// (line names use brackets).
@(private)
parse_grid :: proc(ui: ^UI, name: string, raw: []css.Token, out: ^[dynamic]Prop_Value) -> string {
	folded, ferr := fold_calc_tokens(raw)
	if ferr != "" do return ferr
	toks := make([dynamic]css.Token, context.temp_allocator)
	for t in folded do if t.kind != .Whitespace do append(&toks, t)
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
		if len(cells) == 0 do return fmt.tprintf("line names in '%s' are identifiers, not strings", prop)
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
