package skald

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

// Splits a command line into words; double quotes group words and accept
// the escapes \" \\ \n \t.
@(private)
split_words :: proc(line: string) -> ([]string, string) {
	out := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(line) {
		for i < len(line) && (line[i] == ' ' || line[i] == '\t') do i += 1
		if i >= len(line) do break
		if line[i] != '"' {
			start := i
			for i < len(line) && line[i] != ' ' && line[i] != '\t' do i += 1
			append(&out, line[start:i])
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		i += 1
		closed := false
		for i < len(line) {
			ch := line[i]
			i += 1
			if ch == '"' {
				closed = true
				break
			}
			if ch == '\\' && i < len(line) {
				esc := line[i]
				i += 1
				switch esc {
				case 'n': strings.write_byte(&b, '\n')
				case 't': strings.write_byte(&b, '\t')
				case:     strings.write_byte(&b, esc)
				}
				continue
			}
			strings.write_byte(&b, ch)
		}
		if !closed do return nil, "unclosed quote"
		append(&out, strings.to_string(b))
	}
	return out[:], ""
}

// `s` as a number: strconv.parse_f64 also takes "NaN" and "Inf", which no
// argument can be (and a reply with one is not valid JSON).
@(private)
parse_finite :: proc(s: string) -> (v: f64, ok: bool) {
	v, ok = strconv.parse_f64(s)
	return v, ok && !math.is_nan(v) && !math.is_inf(v)
}

// `parse_finite`, and within what an f32 holds.
@(private)
parse_finite_f32 :: proc(s: string) -> (v: f32, ok: bool) {
	d, parsed := parse_finite(s)
	v = f32(d)
	return v, parsed && !math.is_inf(v)
}

@(private)
parse_point :: proc(args: []string) -> ([2]f32, bool) {
	if len(args) < 2 do return {}, false
	x, ok1 := parse_finite_f32(args[0])
	y, ok2 := parse_finite_f32(args[1])
	return {x, y}, ok1 && ok2
}

// Where the first word of `line` (no leading space) ends: a word in double
// quotes (`"tree" #a`) ends after its closing quote, as `split_words` reads it.
@(private)
first_word_end :: proc(line: string) -> int {
	i := 0
	if len(line) > 0 && line[0] == '"' {
		for i = 1; i < len(line); i += 1 {
			switch line[i] {
			case '\\': i += 1
			case '"':  return i + 1
			}
		}
		return len(line)
	}
	for i < len(line) && line[i] != ' ' && line[i] != '\t' do i += 1
	return i
}

// The first node SEL matches, if any: `found` is false when nothing does
// (not an error); `err` is a bad selector or key.
@(private)
find_match :: proc(ui: ^UI, selector: string) -> (node: Node, found: bool, err: string) {
	if selector == "" do return {}, false, "missing selector"
	if is_key_path(selector) {
		i, kerr := resolve_key(ui, selector)
		if kerr != "" do return {}, false, kerr
		return handle(ui, i), true, ""
	}
	nodes, serr := select(ui, selector, 1, context.temp_allocator)
	if serr != "" do return {}, false, serr
	if len(nodes) == 0 do return {}, false, ""
	return nodes[0], true, ""
}

// The first node SEL matches. SEL is a CSS selector or a node key as `tree`,
// diffs and labeled screenshots show it (`#list/row[2]`, `window`).
@(private)
first_match :: proc(ui: ^UI, selector: string) -> (Node, string) {
	node, found, err := find_match(ui, selector)
	if err != "" do return {}, err
	if !found do return {}, fmt.tprintf("no node matches '%s'", selector)
	return node, ""
}

// How many nodes SEL matches (a key names one, or none when it resolves to
// nothing).
@(private)
count_matches :: proc(ui: ^UI, selector: string) -> (int, string) {
	if selector == "" do return 0, "missing selector"
	if is_key_path(selector) {
		_, err := resolve_key(ui, selector)
		return 0 if err != "" else 1, ""
	}
	nodes, err := select(ui, selector, 0, context.temp_allocator)
	return len(nodes), err
}

// SEL's matches, or nil (meaning every node) for an empty selector.
@(private)
matches_or_all :: proc(ui: ^UI, selector: string) -> ([]Node, string) {
	if selector == "" do return nil, ""
	if is_key_path(selector) {
		n, err := first_match(ui, selector)
		if err != "" do return nil, err
		out := make([]Node, 1, context.temp_allocator)
		out[0] = n
		return out, ""
	}
	nodes, err := select(ui, selector, 0, context.temp_allocator)
	if err != "" do return nil, err
	if len(nodes) == 0 do return nil, fmt.tprintf("no node matches '%s'", selector)
	return nodes, ""
}

@(private)
out_dir :: proc(ui: ^UI) -> string {
	return ui.config.out_dir if ui.config.out_dir != "" else "screenshots"
}

// Whether `path` names a place without reference to the working directory.
// (A drive and colon mean a drive only on Windows: "a:b" is a file name on
// the others, and `C:foo` there is relative to the drive's own directory.)
@(private)
is_absolute :: proc(path: string) -> bool {
	if strings.has_prefix(path, "/") do return true
	when ODIN_OS == .Windows {
		if strings.has_prefix(path, `\`) do return true // \rooted, \\server\share
		if len(path) >= 3 && path[1] == ':' && (path[2] == '\\' || path[2] == '/') {
			c := path[0] | 0x20
			return c >= 'a' && c <= 'z'
		}
	}
	return false
}

@(private)
absolute :: proc(path: string) -> string {
	if is_absolute(path) do return path
	cwd := sys_cwd()
	if cwd == "" do return path
	return strings.concatenate({cwd, "/", path}, context.temp_allocator)
}

// The byte offset of character (rune) `k` of `text`; `k` counts from 0 up to
// the number of characters (the end).
@(private)
byte_of_rune :: proc(text: string, k: int) -> int {
	n := 0
	for _, at in text {
		if n == k do return at
		n += 1
	}
	return len(text)
}

// A state's name as `expect --state` takes it: SNAP_STATE_NAMES' (`focus`,
// `read-only`), also `focused` and `hovered`.
@(private)
parse_state :: proc(name: string) -> (Snap_State, bool) {
	for n, s in SNAP_STATE_NAMES do if n == name do return s, true
	switch name {
	case "focused": return .Focus, true
	case "hovered": return .Hover, true
	case "readonly": return .Read_Only, true
	}
	return {}, false
}

@(private)
states_text :: proc(states: Snap_States) -> string {
	if states == {} do return "none"
	b := strings.builder_make(context.temp_allocator)
	for s in states {
		if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, SNAP_STATE_NAMES[s])
	}
	return strings.to_string(b)
}

// The selection a read reports: the focused input's (a caret is an empty
// selection), else the selected text node's; `from` is where it started
// (the anchor) and `to` where it ends (the caret), in characters as `tree`
// counts them. A password field's text is its mask.
@(private)
Selection_Read :: struct {
	node:     u32, // 0: nothing is selected
	from, to: int,
	text:     string,
}

@(private)
read_selection :: proc(ui: ^UI) -> (sel: Selection_Read) {
	i := focused_input(ui)
	value: string
	switch {
	case i != 0:
		value = masked(ui, ui.nodes[i].text) if field_opts(ui, i).password else edit_value(ui, i) // an editable paragraph's: its spans'
	case live(ui, ui.selected) != 0 && ui.nodes[live(ui, ui.selected)].caret != ui.nodes[live(ui, ui.selected)].anchor:
		i = live(ui, ui.selected)
		value = content_text(ui, i)
	case:
		return
	}
	at :: proc(ui: ^UI, i: u32, value: string, offset: i32) -> int {
		o := shown_offset(ui, i, int(offset)) if is_field(ui.nodes[i].kind) else int(offset)
		return min(o, len(value))
	}
	a, c := at(ui, i, value, ui.nodes[i].anchor), at(ui, i, value, ui.nodes[i].caret)
	return Selection_Read{node = i, from = strings.rune_count(value[:a]), to = strings.rune_count(value[:c]), text = value[min(a, c):max(a, c)]}
}
