package gler_tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// The cascade only tests a node against the rules that can match it, keeps
// the parses of var() values, and restyles after a change only what that
// change can reach (by where selectors test the class or state, by what a
// node's new style passes to its children). Each must give the styles a UI
// built fresh with the same tree and sheets computes.

@(private = "file")
Rng :: struct {
	s: u64,
}

@(private = "file")
next :: proc(r: ^Rng, n: int) -> int {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return int(r.s % u64(n))
}

@(private = "file")
pick :: proc(r: ^Rng, items: []string) -> string {
	return items[next(r, len(items))]
}

@(private = "file")
CLASSES := []string{"a", "b", "c", "d"}

// Classes the relational generator tests in one position only (.e in
// :nth-*(of S), .f nested in a :has() argument) and its changes toggle.
@(private = "file")
RARE_CLASSES := []string{"e", "f"}

// The extra pseudo-classes of the rich generator (the cascade reviewer's,
// from an old review): negations and :is()/:where() of complex selectors,
// :nth-*(of S), states inside them.
@(private = "file")
RICH_PSEUDO := []string {
	":not(.a .b)", ":not(.a > .c)", ":is(.b + .a)", ":not(.c ~ .d)", ":is(:hover > *)", ":not(:empty)",
	":first-of-type", ":nth-child(2 of .b)", ":nth-last-child(odd of :hover)", ":where(:focus-within .c)",
	":not(:checked + *)", ":is(.a:hover ~ .b)", ":not(:root .d .a)", ":not(.a, .b + *)", ":is(.d *, .c)",
	":not(:is(.a .b) .c)", ":is(:not(.a) > .b)", ":not(:nth-child(2 of .c))", ":is(.b ~ :focus)", ":not(:first-child)",
}

@(private = "file")
random_selector :: proc(r: ^Rng, b: ^strings.Builder, rich := false) {
	SIMPLE := []string{".a", ".b", ".c", ".d", "row", "col", "text", "button", "checkbox", "input", "*", "#n3", "#n7", ":root"}
	PSEUDO := []string {
		"", "", "", "", ":hover", ":focus", ":focus-within", ":checked", ":disabled", ":enabled", ":first-child",
		":last-child", ":nth-child(2n+1)", ":nth-child(odd of .a)", ":empty", ":not(.b)", ":is(.c, .d)",
		":placeholder-shown", ":focus-visible", ":nth-last-of-type(2)", ":only-child", ":where(.a .b)", ":is(.a + .c)",
		":not(:hover)", ":read-only", ":read-write", ".a", ".b",
	}
	COMBINATORS := []string{" ", " ", " > ", " + ", " ~ "}
	// Rich: `>` half as likely as each of the others.
	RICH_COMBINATORS := []string{" ", " ", " + ", " + ", " ~ ", " ~ ", " > "}
	RICH_SIMPLE := []string{".a.b", ".c.d"}
	n := 1 + next(r, 3)
	for k in 0 ..< n {
		if k > 0 do strings.write_string(b, pick(r, RICH_COMBINATORS if rich else COMBINATORS))
		if rich && next(r, 8) == 0 {
			strings.write_string(b, pick(r, RICH_SIMPLE))
		} else {
			strings.write_string(b, pick(r, SIMPLE))
		}
		for rep in 0 ..< (2 if rich && next(r, 4) == 0 else 1) {
			_ = rep
			if rich && next(r, 2) == 0 {
				strings.write_string(b, pick(r, RICH_PSEUDO))
			} else {
				strings.write_string(b, pick(r, PSEUDO))
			}
		}
	}
}

@(private = "file")
random_sheet :: proc(r: ^Rng, has: bool, rich := false, cq := false) -> string {
	COLORS := []string{"#ff0000", "#00ff00", "#0000ff", "#123456", "#abcdef"}
	DECLS := []string {
		"color: %s", "background-color: %s", "--v: %s", "color: var(--v)", "background-color: var(--v, %s)",
		"border: 1px solid var(--v)", "box-shadow: 0 1px 2px var(--v)", "background: linear-gradient(var(--v), %s)",
		"padding: 3px", "padding: var(--w, 1px)", "--w: 5px", "font-size: 18px", "font-size: 1.5em", "width: 3rem",
		"display: none", "display: flex", "text-decoration: underline", "letter-spacing: 1px", "font-weight: 700",
		"background-color: inherit", "opacity: 0.5", "visibility: hidden", "text-transform: uppercase",
		"line-height: 2", "position: absolute", "font-size: 20px", "--v: var(--w)",
	}
	RICH_DECLS := []string {
		"border-color: inherit", "padding: inherit", "margin: inherit", "width: inherit", "color: inherit",
		"font-size: 1.2em", "padding: 1em", "margin: 0.5rem", "border: 2px solid currentcolor", "outline: 1px solid currentcolor",
		"writing-mode: vertical-rl", "text-decoration: line-through", "--w: 2em", "font-size: var(--fs, 15px)", "--fs: 22px",
		"display: var(--d, flex)", "--d: none", "background-color: currentcolor", "text-shadow: 1px 1px currentcolor",
		"opacity: inherit", "border-width: inherit", "border-style: solid", "gap: 1em", "height: 2rem", "--v: inherit",
		"min-width: var(--w)", "--fs: 1.5em", "flex-direction: column", "font-family: var(--ff, Inter)", "--ff: Inter",
		"color: var(--missing)", "padding-left: var(--w) !important", "color: %s !important", "--w: 7px !important",
	}
	decls :: proc(r: ^Rng, b: ^strings.Builder, rich: bool, DECLS, RICH_DECLS, COLORS: []string) {
		for _ in 0 ..< 1 + next(r, 3) {
			d := pick(r, RICH_DECLS if rich && next(r, 2) == 0 else DECLS)
			if strings.contains(d, "%s") do d = fmt.tprintf(d, pick(r, COLORS))
			strings.write_string(b, d)
			strings.write_string(b, "; ")
		}
	}
	// Cascade layers and container queries: layer order statements (one
	// under @media), rules in named, nested and anonymous layers and in
	// @container blocks (size and style queries), what makes and sizes
	// containers, container units and the custom properties style queries
	// read.
	CQ_DECLS := []string {
		"container-type: inline-size", "container-type: size", "container: card / inline-size", "container-name: card",
		"container-type: normal", "width: 120px", "width: 60%", "height: 30px", "padding: 7px", "font-size: 30px",
		"color: %s !important", "padding: 2px !important", "height: 70px",
		"width: 40cqw", "height: 10cqh", "padding: 2cqi 1cqb", "font-size: 8cqmin", "margin-left: calc(5cqmax - 4px)",
		"--q: 1", "--q: 2", "container: card / normal", "background: linear-gradient(%s 10cqw, #0000ff 0) 0 0 / 20cqw 30cqh no-repeat",
	}
	LAYERS := []string{"x", "y", "x.z", "", "y.z"}
	QUERIES := []string {
		"(width > 100px)", "(width <= 150px)", "card (width > 80px)", "(height > 20px)", "(inline-size > 3em)",
		"not (width > 200px)", "(width > 50px) and (height < 100px)", "card", "(width < 90px) or (height > 60px)",
		"style(--q: 1)", "style(--q)", "not style(--q: 2)", "card style(--q: 2)", "style(--v: #ff0000) or (width > 90px)",
		"(width > 30cqw)", "style((--q: 1) and (--w: 5px))",
	}
	b := strings.builder_make(context.temp_allocator)
	if rich && next(r, 4) == 0 do strings.write_string(&b, ":root { font-size: 18px }\n")
	if cq && next(r, 3) == 0 do strings.write_string(&b, "@layer y, x;\n")
	if cq && next(r, 4) == 0 do strings.write_string(&b, "@media (prefers-color-scheme: dark) { @layer x; }\n")
	if cq && next(r, 3) == 0 do strings.write_string(&b, "col { container-type: inline-size }\n")
	for _ in 0 ..< 3 + next(r, 6) {
		media := next(r, 6) == 0
		if media do strings.write_string(&b, "@media (prefers-color-scheme: dark) { ")
		layer, container := cq && next(r, 2) == 0, cq && next(r, 3) == 0
		if layer do fmt.sbprintf(&b, "@layer %s {{ ", pick(r, LAYERS))
		if container do fmt.sbprintf(&b, "@container %s {{ ", pick(r, QUERIES))
		random_selector(r, &b, rich)
		if next(r, 3) == 0 {
			strings.write_string(&b, ", ")
			random_selector(r, &b, rich)
		}
		HAS := []string{":has(.a)", ":has(> .a)", ":has(+ .b)", ":has(~ .a:hover)", ":has(> .c .a)"}
		if has && next(r, 4) == 0 do strings.write_string(&b, pick(r, HAS))
		strings.write_string(&b, " { ")
		decls(r, &b, rich, DECLS, RICH_DECLS, COLORS)
		if cq do for _ in 0 ..< 1 + next(r, 2) {
			d := pick(r, CQ_DECLS)
			if strings.contains(d, "%s") do d = fmt.tprintf(d, pick(r, COLORS))
			fmt.sbprintf(&b, "%s; ", d)
		}
		if rich {
			// Up to two nested rules: `& X`, `&X`, `& + X`, `& ~ X`, one in
			// three going on with ` Y &`.
			NEST := []string{"& ", "&", "& + ", "& ~ "}
			for _ in 0 ..< next(r, 3) {
				strings.write_string(&b, pick(r, NEST))
				sb := strings.builder_make(context.temp_allocator)
				random_selector(r, &sb, true)
				compound := strings.to_string(sb)
				// `&X` needs a compound that can follow `&` directly.
				if strings.has_prefix(compound, "*") || (len(compound) > 0 && compound[0] >= 'a' && compound[0] <= 'z') do strings.write_string(&b, " ")
				strings.write_string(&b, compound)
				if next(r, 3) == 0 {
					strings.write_string(&b, " ")
					random_selector(r, &b, true)
					strings.write_string(&b, " &")
				}
				strings.write_string(&b, " { ")
				decls(r, &b, rich, DECLS, RICH_DECLS, COLORS)
				strings.write_string(&b, "} ")
			}
		}
		strings.write_string(&b, "}\n")
		if container do strings.write_string(&b, "}\n")
		if layer do strings.write_string(&b, "}\n")
		if media do strings.write_string(&b, "}\n")
	}
	if next(r, 3) == 0 do strings.write_string(&b, "input::placeholder { color: var(--v, #00ff00) }\nrow::before { content: \"*\"; color: var(--v) }\n")
	if rich && next(r, 4) == 0 do strings.write_string(&b, ".b::after { content: \"x\"; padding: inherit; color: currentcolor }\ncol::before { content: \"y\"; font-size: 1.5em }\n")
	return strings.to_string(b)
}

@(private = "file")
RADIO_OPTIONS := []string{"S", "M", "L"}

@(private = "file")
random_desc :: proc(r: ^Rng, id: ^int, depth: int, rich := false) -> gler.Desc {
	id^ += 1
	name := fmt.tprintf("n%d", id^)
	class := strings.join([]string{pick(r, CLASSES), pick(r, CLASSES)}, " ", context.temp_allocator) if next(r, 2) == 0 else pick(r, CLASSES)
	if depth < 3 && next(r, 3) > 0 {
		children := make([]gler.Desc, 1 + next(r, 4), context.temp_allocator)
		for &c in children do c = random_desc(r, id, depth + 1, rich)
		if rich && next(r, 8) == 0 do return gler.dialog(id = name, class = class, children = children)
		return gler.col(id = name, class = class, children = children) if next(r, 2) == 0 else gler.row(id = name, class = class, children = children)
	}
	if rich && next(r, 5) == 0 do return gler.radio_group(RADIO_OPTIONS, next(r, 4) - 1, id = name, class = class, disabled = next(r, 6) == 0)
	switch next(r, 4) {
	case 0: return gler.button("go", Msg.Inc, id = name, class = class)
	case 1: return gler.checkbox("box", next(r, 2) == 0, id = name, class = class)
	case 2: return gler.input("" if next(r, 2) == 0 else "v", placeholder = "p", id = name, class = class)
	}
	return gler.text("" if next(r, 3) == 0 else "t", id = name, class = class)
}

// The Desc that builds node `n` of `ui` as it is now.
@(private = "file")
desc_of :: proc(ui: ^gler.UI, n: gler.Node) -> gler.Desc {
	classes := make([dynamic]string, context.temp_allocator)
	for c in CLASSES do if gler.has_class(ui, n, c) do append(&classes, c)
	for c in RARE_CLASSES do if gler.has_class(ui, n, c) do append(&classes, c)
	class := strings.join(classes[:], " ", context.temp_allocator)
	id := gler.node_id(ui, n)
	disabled := gler.is_disabled(ui, n)
	#partial switch gler.node_kind(ui, n) {
	case .Button:   return gler.button("go", Msg.Inc, id = id, class = class, disabled = disabled)
	case .Checkbox: return gler.checkbox("box", gler.is_checked(ui, n), id = id, class = class, disabled = disabled)
	case .Input:    return gler.input(gler.get_text(ui, n), placeholder = "p", id = id, class = class, disabled = disabled)
	case .Text:     return gler.text(gler.get_text(ui, n), id = id, class = class)
	case .Radio_Group: return gler.radio_group(RADIO_OPTIONS, gler.selected_index(ui, n), id = id, class = class, disabled = disabled)
	}
	kids := gler.children(ui, n)
	children := make([]gler.Desc, len(kids), context.temp_allocator)
	for c, k in kids do children[k] = desc_of(ui, c)
	if gler.node_kind(ui, n) == .Dialog do return gler.dialog(id = id, class = class, children = children)
	if gler.node_kind(ui, n) == .Row do return gler.row(id = id, class = class, children = children)
	return gler.col(id = id, class = class, children = children)
}

@(private = "file")
Sheet_Copy :: struct {
	name, source: string,
}

@(private = "file")
Scene :: struct {
	ui:      ^gler.UI,
	sheets:  [dynamic]Sheet_Copy,
	dark:    bool,
	pointer: [2]f32,
	hover:   bool,
	size:    [2]f32, // the window's
	opened:  [dynamic]string, // ids of the open dialogs, in the order they opened
}

// The live UI keeps focus on a node that since shrank to nothing (an
// inline-size container without a width is as wide as its edges), which
// the fresh UI cannot focus: the live one lets it go too.
@(private = "file")
lost_focus :: proc(sc: ^Scene) {
	gler.blur(sc.ui)
	gler.update(sc.ui)
}

// A UI built fresh from `sc`'s tree, sheets and states.
@(private = "file")
fresh_twin :: proc(sc: ^Scene) -> ^gler.UI {
	twin := new_ui("", {240, 360})
	gler.set_window_size(twin, sc.size)
	for s in sc.sheets do gler.add_stylesheet(twin, s.name, s.source)
	if sc.dark do _ = gler.emulate_media(twin, "prefers-color-scheme", "dark")
	for c in CLASSES do if gler.has_class(sc.ui, gler.root(sc.ui), c) do gler.set_class(twin, gler.root(twin), c, true)
	for c in RARE_CLASSES do if gler.has_class(sc.ui, gler.root(sc.ui), c) do gler.set_class(twin, gler.root(twin), c, true)
	for c in gler.children(sc.ui, gler.root(sc.ui)) do gler.mount(twin, desc_of(sc.ui, c))
	gler.update(twin)
	for d in sc.opened do gler.open_dialog(twin, gler.find(twin, d))
	if f, ok := gler.focused(sc.ui); ok {
		if gler.node_kind(sc.ui, f) == .Radio {
			// No id: the radio at its place in its group.
			g, _ := gler.parent(sc.ui, f)
			k := 0
			for c, j in gler.children(sc.ui, g) do if c == f do k = j
			if group, found := gler.try_find(twin, gler.node_id(sc.ui, g)); found && !gler.focus(twin, gler.children(twin, group)[k]) do lost_focus(sc)
		} else if node, found := gler.try_find(twin, gler.node_id(sc.ui, f)); found && !gler.focus(twin, node) {
			lost_focus(sc)
		}
	} else {
		gler.blur(twin) // opening a dialog focused its first control; the live UI's focus has gone since
	}
	// Scrolled as far, 0 included: focusing scrolls what it focuses into view
	// in the fresh UI, where the live one may have focused it before its box
	// moved (seed 2056, and a 6 px shift with seed 2332).
	nodes := make([dynamic]gler.Node, context.temp_allocator)
	all_nodes(sc.ui, gler.root(sc.ui), &nodes)
	for n in nodes {
		if gler.node_kind(sc.ui, n) == .Radio do continue // no id (and no scroll)
		m := gler.root(twin)
		if n != gler.root(sc.ui) do m = gler.find(twin, gler.node_id(sc.ui, n))
		if offset := gler.scroll_offset(sc.ui, n); offset != gler.scroll_offset(twin, m) do gler.scroll_to(twin, m, offset)
	}
	gler.update(twin)
	if sc.hover do gler.pointer_move(twin, sc.pointer)
	gler.update(twin)
	return twin
}

// `s` without its references into the UI's list stores (backgrounds,
// fonts...): another UI numbers them in the order it met them. The render
// compares what they hold.
@(private)
without_refs :: proc(s: gler.Style) -> gler.Style {
	s := s
	s.bg_image, s.bg_size, s.bg_position, s.bg_repeat, s.bg_origin, s.bg_clip, s.bg_attachment = 0, 0, 0, 0, 0, 0, 0
	s.mask_image, s.mask_mode, s.mask_repeat, s.mask_position, s.mask_size, s.mask_origin, s.mask_clip, s.mask_composite = 0, 0, 0, 0, 0, 0, 0, 0
	s.border_image, s.clip_path, s.cursor_image, s.font, s.font_features, s.font_variations = 0, 0, 0, 0, 0, 0
	s.content, s.quotes, s.counter_reset, s.counter_increment, s.counter_set, s.container_name = 0, 0, 0, 0, 0, 0
	s.grid_template, s.grid_auto, s.grid_areas, s.grid_lines = {}, {}, 0, {}
	s.transition_property, s.transition_duration, s.transition_timing, s.transition_delay = 0, 0, 0, 0
	s.animation_name, s.animation_duration, s.animation_timing, s.animation_delay = 0, 0, 0, 0
	s.animation_count, s.animation_direction, s.animation_fill, s.animation_state = 0, 0, 0, 0
	s.leave_animation = 0
	return s
}

@(private = "file")
compare_styles :: proc(t: ^testing.T, at: string, ui, twin: ^gler.UI, a, b: gler.Node) -> bool {
	what := gler.node_id(ui, a)
	sa, sb := gler.computed_style(ui, a), gler.computed_style(twin, b)
	same := gler.style_records(ui, sa) == gler.style_records(twin, sb) && without_records(without_refs(sa)) == without_records(without_refs(sb))
	if !testing.expectf(t, same, "%s: #%s (%v) differs from a UI built fresh", at, what, gler.node_kind(ui, a)) do return false
	ka, kb := gler.children(ui, a), gler.children(twin, b)
	if !testing.expectf(t, len(ka) == len(kb), "%s: #%s has %d children, %d in the fresh UI", at, what, len(ka), len(kb)) do return false
	for c, k in ka do if !compare_styles(t, at, ui, twin, c, kb[k]) do return false
	return true
}

// Where the boxes of two UIs built alike first differ (in tree order), for
// a render that differs while the styles do not.
@(private = "file")
first_rect_difference :: proc(ui, twin: ^gler.UI) -> string {
	na := make([dynamic]gler.Node, context.temp_allocator)
	nb := make([dynamic]gler.Node, context.temp_allocator)
	all_nodes(ui, gler.root(ui), &na)
	all_nodes(twin, gler.root(twin), &nb)
	if len(na) != len(nb) do return fmt.tprintf(" (%d nodes, %d in the fresh UI)", len(na), len(nb))
	for n, k in na {
		ra, rb := gler.rect(ui, n), gler.rect(twin, nb[k])
		if ra != rb do return fmt.tprintf(" (first box that differs: #%s %v at %v, %v fresh)", gler.node_id(ui, n), gler.node_kind(ui, n), ra, rb)
	}
	return " (every box is the same)"
}

@(private = "file")
all_nodes :: proc(ui: ^gler.UI, n: gler.Node, out: ^[dynamic]gler.Node) {
	append(out, n)
	for c in gler.children(ui, n) do all_nodes(ui, c, out)
}

@(private = "file")
SHEET_NAMES := []string{"one.css", "two.css", "three.css"}

// One random change through the API.
@(private = "file")
random_change :: proc(r: ^Rng, sc: ^Scene, id: ^int, has: bool, rich := false, cq := false) -> string {
	ui := sc.ui
	nodes := make([dynamic]gler.Node, context.temp_allocator)
	all_nodes(ui, gler.root(ui), &nodes)
	n := nodes[next(r, len(nodes))]
	// A radio is its group's (it has no id of its own to rebuild it by).
	if gler.node_kind(ui, n) == .Radio do n, _ = gler.parent(ui, n)
	if rich do switch next(r, 16) {
	case 0:
		if gler.node_kind(ui, n) == .Radio_Group {
			gler.set_selected_index(ui, n, next(r, 4) - 1)
			return fmt.tprintf("select %d in #%s", gler.selected_index(ui, n), gler.node_id(ui, n))
		}
	case 1:
		if gler.node_kind(ui, n) == .Dialog {
			name := gler.node_id(ui, n)
			if gler.is_dialog_open(ui, n) {
				gler.close_dialog(ui, n)
				for d, k in sc.opened do if d == name {
					ordered_remove(&sc.opened, k)
					break
				}
				return fmt.tprintf("close #%s", name)
			}
			gler.open_dialog(ui, n)
			append(&sc.opened, name)
			return fmt.tprintf("open #%s", name)
		}
	case 2:
		#partial switch gler.node_kind(ui, n) {
		case .Radio_Group, .Button, .Input, .Checkbox:
			gler.set_disabled(ui, n, !gler.is_disabled(ui, n))
			return fmt.tprintf("disabled %v on #%s", gler.is_disabled(ui, n), gler.node_id(ui, n))
		}
	}
	if cq && next(r, 8) == 0 {
		SIZES := [][2]f32{{240, 360}, {400, 300}, {150, 500}, {320, 200}}
		sc.size = SIZES[next(r, len(SIZES))]
		gler.set_window_size(ui, sc.size)
		return fmt.tprintf("window %v", sc.size)
	}
	switch next(r, 12) {
	case 0, 1, 2:
		c := pick(r, CLASSES)
		on := !gler.has_class(ui, n, c)
		gler.set_class(ui, n, c, on)
		return fmt.tprintf("class %s %v on #%s", c, on, gler.node_id(ui, n))
	case 3:
		#partial switch gler.node_kind(ui, n) {
		case .Checkbox:
			gler.set_checked(ui, n, !gler.is_checked(ui, n))
			return "checked"
		case .Button, .Input:
			gler.set_disabled(ui, n, !gler.is_disabled(ui, n))
			return "disabled"
		case .Text:
			gler.set_text(ui, n, "" if gler.get_text(ui, n) != "" else "t")
			return "text"
		}
	case 4:
		if next(r, 4) == 0 {
			gler.blur(ui)
			return "blur"
		}
		gler.focus(ui, n)
		return fmt.tprintf("focus #%s", gler.node_id(ui, n))
	case 5:
		gler.update(ui)
		rc := gler.rect(ui, n)
		sc.pointer, sc.hover = {rc.x + rc.w / 2, rc.y + rc.h / 2}, true
		return fmt.tprintf("hover #%s", gler.node_id(ui, n))
	case 6:
		#partial switch gler.node_kind(ui, n) {
		case .Root, .Col, .Row:
			if len(nodes) < 60 {
				gler.add(ui, n, random_desc(r, id, 2, rich))
				return fmt.tprintf("add under #%s", gler.node_id(ui, n))
			}
		}
	case 7:
		if n != gler.root(ui) {
			what := fmt.tprintf("remove #%s", gler.node_id(ui, n))
			gler.remove(ui, n)
			// Open dialogs that went with it leave the stack.
			for k := len(sc.opened) - 1; k >= 0; k -= 1 {
				if _, there := gler.try_find(ui, sc.opened[k]); !there do ordered_remove(&sc.opened, k)
			}
			return what
		}
	case 8:
		if gler.node_kind(ui, n) == .Input {
			gler.set_text(ui, n, "" if gler.get_text(ui, n) != "" else "v")
			return "value"
		}
	case 9:
		name := pick(r, SHEET_NAMES)
		source := random_sheet(r, has, rich, cq)
		gler.add_stylesheet(ui, name, source)
		replaced := false
		for &s in sc.sheets do if s.name == name {
			s.source = source
			replaced = true
		}
		if !replaced do append(&sc.sheets, Sheet_Copy{name, source})
		return fmt.tprintf("sheet %s", name)
	case 10:
		if len(sc.sheets) > 2 {
			k := 1 + next(r, len(sc.sheets) - 1)
			gler.remove_stylesheet(ui, sc.sheets[k].name)
			ordered_remove(&sc.sheets, k)
			return "remove sheet"
		}
	case 11:
		sc.dark = !sc.dark
		_ = gler.emulate_media(ui, "prefers-color-scheme", "dark" if sc.dark else "light")
		return "media"
	}
	return "nothing"
}

// Past an auto scrollbar's linger and fade (0.95s) and the caret's
// blinking (10s, then it stays on).
@(private = "file")
SETTLE_MS :: 10_001

@(private = "file")
run_random :: proc(t: ^testing.T, seed: u64, steps: int, has: bool, rich := false, cq := false) -> bool {
	r := Rng{seed * 0x9e3779b97f4a7c15 | 1}
	sc := Scene{ui = new_ui("", {240, 360}), sheets = make([dynamic]Sheet_Copy, context.temp_allocator), opened = make([dynamic]string, context.temp_allocator), size = {240, 360}}
	defer gler.destroy(sc.ui)
	for k in 0 ..< 2 {
		s := Sheet_Copy{SHEET_NAMES[k], random_sheet(&r, has, rich, cq)}
		append(&sc.sheets, s)
		gler.add_stylesheet(sc.ui, s.name, s.source)
	}
	id := 0
	for _ in 0 ..< 3 do gler.mount(sc.ui, random_desc(&r, &id, 0, rich))
	gler.update(sc.ui)
	for step in 0 ..< steps {
		what := ""
		for _ in 0 ..< 1 + next(&r, 3) do what = fmt.tprintf("%s; %s", what, random_change(&r, &sc, &id, has, rich, cq))
		gler.update(sc.ui)
		if sc.hover {
			// The pointer rests: hover follows what is under it now.
			gler.pointer_move(sc.ui, {-100, -100})
			gler.update(sc.ui)
			gler.pointer_move(sc.ui, sc.pointer)
			gler.update(sc.ui)
		}
		twin := fresh_twin(&sc)
		at := fmt.tprintf("seed %d step %d (%s)", seed, step, what)
		ok := compare_styles(t, at, sc.ui, twin, gler.root(sc.ui), gler.root(twin))
		// Styles are compared after every step; the two renders (the cost
		// of this test) after every fifth and the last.
		if ok && (step % 5 == 4 || step == steps - 1) {
			// What shows for a while depends on how each UI got here, not
			// on its styles: an auto scrollbar shows for 0.7s after its box
			// scrolled or the pointer left it (a focus scrolled a box in one
			// UI only; a resize moved a hovered dialog off the pointer in the
			// live one, which the fresh one never hovered), and a caret blinks
			// from its last move. Both clocks step past the bars' fade and
			// the caret's blinking first.
			for u in ([]^gler.UI{sc.ui, twin}) {
				gler.step_clock(u, SETTLE_MS)
				gler.update(u)
			}
			a := gler.render(sc.ui)
			b := gler.render(twin)
			ok = testing.expectf(t, slice.equal(a.pixels, b.pixels), "%s: the render differs from a UI built fresh%s", at, first_rect_difference(sc.ui, twin))
			raster.destroy_canvas(&a)
			raster.destroy_canvas(&b)
		}
		gler.destroy(twin)
		if !ok {
			for s in sc.sheets do fmt.eprintfln("%s:\n%s", s.name, s.source)
			return false
		}
	}
	return true
}

// Random sheets (classes, states, structural pseudo-classes, combinators,
// custom properties, inherited and `inherit` values, @media) and random
// changes (classes, states, focus, hover, nodes added and removed, sheets
// added, replaced and removed, media flips): after each update every node's
// style equals that of a UI built fresh.
@(test)
restyles_match_a_fresh_ui :: proc(t: ^testing.T) {
	for seed in u64(1) ..= 40 do if !run_random(t, seed, 25, false) do return
}

// ...with cascade layers and container queries (size and style queries)
// and container units in the sheets, and the window resized now and then
// (containers change size, their queries flip and their subtrees are
// styled and laid out again); then with the richer generator. Seeds
// 7000-7600 and 8000-8200 pass (too slow to run every time); 8063, 8123,
// 8151 and 8176 rendered differently until both clocks stepped past the
// scrollbars' fade and the caret's blinking (SETTLE_MS).
@(test)
layered_container_restyles_match_a_fresh_ui :: proc(t: ^testing.T) {
	for seed in u64(7000) ..= 7040 do if !run_random(t, seed, 25, false, cq = true) do return
	for seed in u64(8000) ..= 8030 do if !run_random(t, seed, 25, false, rich = true, cq = true) do return
	for seed in ([]u64{8063, 8123, 8151, 8176}) do if !run_random(t, seed, 25, false, rich = true, cq = true) do return
}

// The cascade reviewer's richer generator (from an old review): more
// pseudo-classes and combinators, nested rules, inherit, currentcolor,
// !important, writing modes, rem, pseudo-elements, radio groups, dialogs
// opened and closed, controls disabled. Scanning seeds 2000-3600 found a
// pointer that never entered the window hovering on a dialog's close and a
// `display: none` root still hit at its content's old boxes.
@(test)
rich_restyles_match_a_fresh_ui :: proc(t: ^testing.T) {
	for seed in u64(2000) ..= 2040 do if !run_random(t, seed, 30, false, rich = true) do return
}

// ...and with :has() in its sheets.
@(test)
rich_restyles_with_has_match_a_fresh_ui :: proc(t: ^testing.T) {
	for seed in u64(5000) ..= 5015 do if !run_random(t, seed, 20, true, rich = true) do return
}

// Seed 2332 of the radio and dialog generator once shifted a layout 6 px
// after a node was added; seed 2056 here did too: the fresh UI's focus
// scrolled a dialog the live one had not (the harness copies every offset).
@(test)
rich_seed_2332_matches_a_fresh_ui :: proc(t: ^testing.T) {
	run_random(t, 2332, 30, false, rich = true)
	run_random(t, 2056, 30, false, rich = true)
}

// The same with :has() in sheets (a change a :has() argument tests restyles
// the whole tree).
@(test)
restyles_with_has_match_a_fresh_ui :: proc(t: ^testing.T) {
	for seed in u64(100) ..= 110 do if !run_random(t, seed, 15, true) do return
}

// Sheets whose selectors relate a node to others, each testing classes,
// states and kinds the changes below toggle: :has() in each relative form
// (descendant, `>`, `+`, `~`, chains of them, two arguments), in a compound
// left of the subject and under :not(); sibling combinators; :nth-child(of S).
// Last, a rule testing .e in :nth-*(of S) and one testing .f in a selector
// nested in a :has() argument: no other rule tests them, so nothing else
// restyles what their changes reach.
@(private = "file")
relational_sheet :: proc(r: ^Rng) -> string {
	SUBJECTS := []string{".a", ".b", ".c", ".d", "row", "col", "*", "text", "checkbox", "button"}
	TESTS := []string {
		".a", ".b", ".c", ".d", ".a.b", ".c:hover", ":hover", ":focus", ":focus-within", ":checked", ":disabled",
		"checkbox:checked", "text.d", ":not(.b)",
	}
	RELATIVE := []string{"%s", "> %s", "+ %s", "~ %s", ".c %s", "> .b > %s", "+ * %s", "~ .d %s", "+ .a + %s", "> * + %s"}
	COLORS := []string{"#ff0000", "#00ff00", "#0000ff", "#123456"}
	// The first four do not move boxes: a rule that tests :hover only
	// paints, or what is under the resting pointer would depend on how it
	// got there (a fresh UI hit-tests the boxes it had before hovering).
	DECLS := []string {
		"color: %s", "background-color: %s", "--v: %s", "opacity: 0.5", "border: 1px solid %s", "padding: 2px",
		"font-size: 18px", "letter-spacing: 1px",
	}
	decls :: proc(r: ^Rng, b: ^strings.Builder, DECLS, COLORS: []string) {
		strings.write_string(b, " { ")
		for _ in 0 ..< 1 + next(r, 2) {
			d := pick(r, DECLS)
			if strings.contains(d, "%s") do d = fmt.tprintf(d, pick(r, COLORS))
			strings.write_string(b, d)
			strings.write_string(b, "; ")
		}
		strings.write_string(b, "}\n")
	}
	has :: proc(r: ^Rng, b: ^strings.Builder, RELATIVE, TESTS: []string) {
		strings.write_string(b, ":has(")
		for k in 0 ..< 1 + int(next(r, 4) == 0) {
			if k > 0 do strings.write_string(b, ", ")
			strings.write_string(b, fmt.tprintf(pick(r, RELATIVE), pick(r, TESTS)))
		}
		strings.write_string(b, ")")
	}
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 4 + next(r, 5) {
		start := strings.builder_len(b)
		subject := pick(r, SUBJECTS)
		switch next(r, 8) {
		case 0, 1:
			strings.write_string(&b, subject)
			has(r, &b, RELATIVE, TESTS)
		case 2:
			// The subject of :has() is an ancestor or earlier sibling of the
			// node the rule styles.
			strings.write_string(&b, subject)
			has(r, &b, RELATIVE, TESTS)
			strings.write_string(&b, pick(r, []string{" ", " > ", " + ", " ~ "}))
			strings.write_string(&b, pick(r, SUBJECTS))
		case 3:
			strings.write_string(&b, subject)
			strings.write_string(&b, ":not(")
			has(r, &b, RELATIVE, TESTS)
			strings.write_string(&b, ")")
		case 4:
			strings.write_string(&b, pick(r, TESTS))
			strings.write_string(&b, pick(r, []string{" + ", " ~ ", " + * ", " ~ * > "}))
			strings.write_string(&b, subject)
		case 5:
			strings.write_string(&b, pick(r, TESTS))
			strings.write_string(&b, pick(r, []string{" + ", " ~ "}))
			strings.write_string(&b, subject)
			has(r, &b, RELATIVE, TESTS)
		case 6:
			strings.write_string(&b, subject)
			strings.write_string(&b, fmt.tprintf(pick(r, []string{":nth-child(odd of %s)", ":nth-last-child(1 of %s)", ":is(%s + *)", ":is(%s ~ *) > *"}), pick(r, TESTS)))
		case 7:
			strings.write_string(&b, pick(r, TESTS))
			strings.write_string(&b, " ")
			strings.write_string(&b, subject)
		}
		decls(r, &b, DECLS[:4] if strings.contains(string(b.buf[start:]), ":hover") else DECLS, COLORS)
	}
	strings.write_string(&b, pick(r, SUBJECTS))
	strings.write_string(&b, pick(r, []string{":nth-child(odd of .e)", ":nth-child(2 of .e)", ":nth-last-child(odd of .e)", ":nth-last-child(1 of .e)"}))
	decls(r, &b, DECLS, COLORS)
	strings.write_string(&b, pick(r, SUBJECTS))
	strings.write_string(&b, ":has(")
	strings.write_string(&b, fmt.tprintf(pick(r, RELATIVE), pick(r, []string{":is(.f)", ":not(:not(.f))", ":is(.f, .d.c)", ":where(.f)"})))
	strings.write_string(&b, ")")
	decls(r, &b, DECLS, COLORS)
	return strings.to_string(b)
}

// One change a relational selector can see: a class (most often), checked,
// disabled, focus, hover, a node added or removed.
@(private = "file")
relational_change :: proc(r: ^Rng, sc: ^Scene, id: ^int) -> string {
	ui := sc.ui
	nodes := make([dynamic]gler.Node, context.temp_allocator)
	all_nodes(ui, gler.root(ui), &nodes)
	n := nodes[next(r, len(nodes))]
	of_kind :: proc(r: ^Rng, ui: ^gler.UI, nodes: []gler.Node, kinds: bit_set[gler.Kind]) -> (gler.Node, bool) {
		found := make([dynamic]gler.Node, context.temp_allocator)
		for m in nodes do if gler.node_kind(ui, m) in kinds do append(&found, m)
		if len(found) == 0 do return {}, false
		return found[next(r, len(found))], true
	}
	switch next(r, 12) {
	case 0 ..= 5:
		c := pick(r, RARE_CLASSES) if next(r, 3) == 0 else pick(r, CLASSES)
		on := gler.toggle_class(ui, n, c)
		return fmt.tprintf("class %s %v on #%s", c, on, gler.node_id(ui, n))
	case 6:
		if box, ok := of_kind(r, ui, nodes[:], {.Checkbox}); ok {
			gler.set_checked(ui, box, !gler.is_checked(ui, box))
			return fmt.tprintf("checked %v on #%s", gler.is_checked(ui, box), gler.node_id(ui, box))
		}
	case 7:
		if c, ok := of_kind(r, ui, nodes[:], {.Button, .Checkbox, .Input}); ok {
			gler.set_disabled(ui, c, !gler.is_disabled(ui, c))
			return fmt.tprintf("disabled %v on #%s", gler.is_disabled(ui, c), gler.node_id(ui, c))
		}
	case 8:
		if c, ok := of_kind(r, ui, nodes[:], {.Button, .Checkbox, .Input}); ok && next(r, 4) > 0 {
			gler.focus(ui, c)
			return fmt.tprintf("focus #%s", gler.node_id(ui, c))
		}
		gler.blur(ui)
		return "blur"
	case 9:
		rc := gler.rect(ui, n)
		sc.pointer, sc.hover = {rc.x + rc.w / 2, rc.y + rc.h / 2}, true
		gler.pointer_move(ui, sc.pointer)
		return fmt.tprintf("hover #%s", gler.node_id(ui, n))
	case 10:
		#partial switch gler.node_kind(ui, n) {
		case .Root, .Col, .Row:
			if len(nodes) < 50 {
				gler.add(ui, n, random_desc(r, id, 2))
				return fmt.tprintf("add under #%s", gler.node_id(ui, n))
			}
		}
	case 11:
		if n != gler.root(ui) {
			what := fmt.tprintf("remove #%s", gler.node_id(ui, n))
			gler.remove(ui, n)
			return what
		}
	}
	return "nothing"
}

// One change at a time (two in a step could each restyle what the other
// should), the pointer moving straight from node to node: after each update
// every node's style equals that of a UI built fresh.
@(private = "file")
run_relational :: proc(t: ^testing.T, seed: u64, steps: int) -> bool {
	r := Rng{seed * 0x9e3779b97f4a7c15 | 1}
	sc := Scene{ui = new_ui("", {240, 360}), sheets = make([dynamic]Sheet_Copy, context.temp_allocator), opened = make([dynamic]string, context.temp_allocator)}
	defer gler.destroy(sc.ui)
	for k in 0 ..< 2 {
		s := Sheet_Copy{SHEET_NAMES[k], relational_sheet(&r)}
		append(&sc.sheets, s)
		gler.add_stylesheet(sc.ui, s.name, s.source)
	}
	if errors := gler.style_errors(sc.ui); !testing.expectf(t, len(errors) == 0, "seed %d: the generated sheets have errors: %v", seed, errors) do return false
	id := 0
	for _ in 0 ..< 3 do gler.mount(sc.ui, random_desc(&r, &id, 0))
	// :nth-*(of .e) counts siblings of .e: a third of the nodes start with it.
	nodes := make([dynamic]gler.Node, context.temp_allocator)
	all_nodes(sc.ui, gler.root(sc.ui), &nodes)
	for n in nodes[1:] do if next(&r, 3) == 0 do gler.set_class(sc.ui, n, "e", true)
	gler.update(sc.ui)
	for step in 0 ..< steps {
		what := relational_change(&r, &sc, &id)
		gler.update(sc.ui)
		if sc.hover {
			// The pointer rests: hover follows what is under it now.
			gler.pointer_move(sc.ui, sc.pointer)
			gler.update(sc.ui)
		}
		twin := fresh_twin(&sc)
		ok := compare_styles(t, fmt.tprintf("seed %d step %d (%s)", seed, step, what), sc.ui, twin, gler.root(sc.ui), gler.root(twin))
		gler.destroy(twin)
		if !ok {
			for s in sc.sheets do fmt.eprintfln("%s:\n%s", s.name, s.source)
			return false
		}
	}
	return true
}

// :has(), sibling combinators and :nth-child(of S) testing what the changes
// toggle: each change restyles every node whose match it can change (a
// change a :has() argument tests: the whole tree). The generators above
// missed a restyle that ignored :has() arguments (their :has() rules seldom
// match what a change toggles, and each hover step comes and goes, which
// restyles the whole tree); here 30 of the 40 seeds fail on it, and 12 when
// :nth-*(of S) arguments are not noted as read from siblings, 17 when the
// selectors nested in a :has() argument are not noted as in it.
@(test)
relational_restyles_match_a_fresh_ui :: proc(t: ^testing.T) {
	for seed in u64(1) ..= 40 do if !run_relational(t, seed, 40) do return
}

// --- What a change costs ---------------------------------------------------------

@(private = "file")
LIST_CSS :: `
:root { --muted: #888888 }
.track { padding: 4px; color: var(--muted) }
.track:hover { background-color: #333333 }
.track.current { background-color: #444444 }
.card:hover .play { opacity: 1 }
.eq .bar:nth-child(2) { padding: 2px }
.page.hidden { display: none }
.num { font-weight: 700 }
`

@(private = "file")
track_row :: proc(k: int) -> gler.Desc {
	return gler.row(id = fmt.tprintf("track-%d", k), class = "track", children = {
		gler.text(fmt.tprintf("%d", k), class = "num"),
		gler.text("Title", class = "title"),
		gler.text("3:00", class = "len"),
	})
}

@(private = "file")
mount_pages :: proc(ui: ^gler.UI) -> (tracks: gler.Node) {
	rows := make([]gler.Desc, 40, context.temp_allocator)
	for &r, k in rows do r = track_row(k)
	cards := make([]gler.Desc, 20, context.temp_allocator)
	for &c, k in cards do c = gler.col(class = "card", children = {gler.text(fmt.tprintf("Album %d", k)), gler.text("x", class = "play")})
	gler.mount(ui, gler.row(class = "eq", children = {gler.col(class = "bar"), gler.col(class = "bar"), gler.col(class = "bar")}))
	gler.mount(ui, gler.col(id = "home", class = "page", children = cards))
	tracks = gler.mount(ui, gler.col(id = "library", class = "page hidden", children = rows))
	gler.update(ui)
	return
}

// Moving the pointer from one track row to the next cascades the two rows
// and the texts under the pointer, not the list or the rest of the tree.
@(test)
hovering_a_row_cascades_only_its_nodes :: proc(t: ^testing.T) {
	ui := new_ui(LIST_CSS, {400, 3000})
	defer gler.destroy(ui)
	mount_pages(ui)
	gler.set_class(ui, gler.find(ui, "home"), "hidden", true)
	gler.set_class(ui, gler.find(ui, "library"), "hidden", false)
	gler.update(ui)
	hover :: proc(ui: ^gler.UI, id: string) {
		r := gler.rect(ui, gler.find(ui, id))
		gler.pointer_move(ui, {r.x + 2, r.y + r.h / 2})
		gler.update(ui)
	}
	hover(ui, "track-3")
	before := ui.cascades
	hover(ui, "track-4")
	cascades := ui.cascades - before
	// track-3 and its number text lose :hover, track-4 and its number gain
	// it; the root passes its custom property down (no style of its own).
	testing.expectf(t, cascades <= 6, "%d cascades for a hover moving to the next row", cascades)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "track-4")).background, [4]u8{0x33, 0x33, 0x33, 255})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "track-3")).background, [4]u8{})

	// A hover that reaches descendants (`.card:hover .play`) cascades the
	// card and its `.play`, not the other cards.
	gler.set_class(ui, gler.find(ui, "home"), "hidden", false)
	gler.set_class(ui, gler.find(ui, "library"), "hidden", true)
	gler.update(ui)
	cards := gler.children(ui, gler.find(ui, "home"))
	r := gler.rect(ui, cards[2])
	gler.pointer_move(ui, {r.x + 2, r.y + 2})
	gler.update(ui)
	r = gler.rect(ui, cards[3])
	before = ui.cascades
	gler.pointer_move(ui, {r.x + 2, r.y + 2})
	gler.update(ui)
	cascades = ui.cascades - before
	// The two cards, the texts under the pointer, the two `.play` texts and
	// the root's custom property.
	testing.expectf(t, cascades <= 7, "%d cascades for a hover moving to the next card", cascades)
	play := gler.children(ui, cards[3])[1]
	testing.expect_value(t, gler.computed_style(ui, play).opacity, 1)
}

// With :has() in the sheets, a change no :has() argument tests restyles as
// without it; one that an argument tests inside the node it is asked of
// restyles the changed node's ancestors, and one tested elsewhere
// (`:has(+ .x)`) the whole tree.
@(test)
has_restyles_what_it_can_reach :: proc(t: ^testing.T) {
	ui := new_ui(strings.concatenate({LIST_CSS, ".page:has(> .track.current) { padding: 3px }\n.card:has(+ .card:active) { padding: 1px }\n.card:has(+ .next) { padding: 2px }\n"}, context.temp_allocator), {400, 3000})
	defer gler.destroy(ui)
	mount_pages(ui)
	gler.set_class(ui, gler.find(ui, "home"), "hidden", true)
	gler.set_class(ui, gler.find(ui, "library"), "hidden", false)
	gler.update(ui)
	hover :: proc(ui: ^gler.UI, id: string) {
		r := gler.rect(ui, gler.find(ui, id))
		gler.pointer_move(ui, {r.x + 2, r.y + r.h / 2})
		gler.update(ui)
	}
	hover(ui, "track-3")
	before := ui.cascades
	hover(ui, "track-4")
	testing.expectf(t, ui.cascades - before <= 6, "%d cascades for a hover moving to the next row", ui.cascades - before)

	library := gler.find(ui, "library")
	testing.expect_value(t, gler.computed_style(ui, library).padding, [4]f32{})
	before = ui.cascades
	gler.set_class(ui, gler.find(ui, "track-7"), "current", true)
	gler.update(ui)
	// The row, its texts and its ancestors.
	testing.expectf(t, ui.cascades - before <= 8, "%d cascades for a class a :has() argument tests", ui.cascades - before)
	testing.expect_value(t, gler.computed_style(ui, library).padding, [4]f32{3, 3, 3, 3})
	gler.set_class(ui, gler.find(ui, "track-7"), "current", false)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, library).padding, [4]f32{})

	before = ui.cascades
	gler.set_class(ui, gler.find(ui, "track-7"), "next", true)
	gler.update(ui)
	testing.expectf(t, ui.cascades - before > 100, "%d cascades for a class :has(+ ...) tests", ui.cascades - before)
}

// Rows added and removed under a :has() that looks inside the node it is
// asked of: the row's ancestors cascade, not the tree.
@(test)
has_restyles_ancestors_as_rows_come_and_go :: proc(t: ^testing.T) {
	ui := new_ui(strings.concatenate({LIST_CSS, ".page:has(.current) { padding: 3px }\n"}, context.temp_allocator), {400, 3000})
	defer gler.destroy(ui)
	tracks := mount_pages(ui)
	page := gler.find(ui, "library")
	row := track_row(40)
	row.class = "track current"
	before := ui.cascades
	added := gler.add(ui, tracks, row)
	gler.update(ui)
	testing.expectf(t, ui.cascades - before <= 10, "%d cascades for adding a row of 4 nodes", ui.cascades - before)
	testing.expect_value(t, gler.computed_style(ui, page).padding, [4]f32{3, 3, 3, 3})
	before = ui.cascades
	gler.remove(ui, added)
	gler.update(ui)
	testing.expectf(t, ui.cascades - before <= 6, "%d cascades for removing a row", ui.cascades - before)
	testing.expect_value(t, gler.computed_style(ui, page).padding, [4]f32{})
}

// Adding or removing a row restyles the rows a selector read the positions
// of (`.eq .bar:nth-child(2)`: the bars), not the rows of a list no
// positional selector reads.
@(test)
adding_and_removing_rows_cascades_only_what_positions_reach :: proc(t: ^testing.T) {
	ui := new_ui(LIST_CSS, {400, 3000})
	defer gler.destroy(ui)
	tracks := mount_pages(ui)
	before := ui.cascades
	row := gler.add(ui, tracks, track_row(40))
	gler.update(ui)
	cascades := ui.cascades - before
	// The new row and its three texts (and the root's custom property).
	testing.expectf(t, cascades <= 5, "%d cascades for adding a row of 4 nodes", cascades)
	before = ui.cascades
	gler.remove(ui, row)
	gler.update(ui)
	testing.expectf(t, ui.cascades - before <= 1, "%d cascades for removing a row", ui.cascades - before)

	// The bars: a selector reads their positions, so all of them restyle.
	eq := gler.children(ui, gler.root(ui))[0]
	before = ui.cascades
	bar := gler.add(ui, eq, gler.col(class = "bar"))
	gler.update(ui)
	cascades = ui.cascades - before
	testing.expectf(t, cascades >= 4 && cascades <= 5, "%d cascades for adding a fourth bar", cascades)
	before = ui.cascades
	gler.remove(ui, gler.children(ui, eq)[0])
	gler.update(ui)
	testing.expectf(t, ui.cascades - before >= 3 && ui.cascades - before <= 4, "%d cascades for removing the first bar", ui.cascades - before)
	testing.expect_value(t, gler.computed_style(ui, bar).padding, [4]f32{})
	testing.expect_value(t, gler.computed_style(ui, gler.children(ui, eq)[1]).padding, [4]f32{2, 2, 2, 2})
}

// Showing one page and hiding another (`.page.hidden { display: none }`)
// cascades the two pages, not their contents: what their children inherit
// did not change, and nothing in them runs a transition or animation.
@(test)
hiding_a_page_cascades_the_pages :: proc(t: ^testing.T) {
	ui := new_ui(LIST_CSS, {400, 3000})
	defer gler.destroy(ui)
	mount_pages(ui)
	before := ui.cascades
	gler.set_class(ui, gler.find(ui, "home"), "hidden", true)
	gler.set_class(ui, gler.find(ui, "library"), "hidden", false)
	gler.update(ui)
	cascades := ui.cascades - before
	testing.expectf(t, cascades <= 3, "%d cascades for switching pages", cascades)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "home")).display, gler.Display.None)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "library")).display, gler.Display.Flex)
	r := gler.rect(ui, gler.find(ui, "track-0"))
	testing.expect(t, r.h > 0, "the shown page lays out")
}

// --- Parsed var() values -----------------------------------------------------------

// A var() declaration that substitutes to different values on different
// nodes, then to others when a class, a sheet or a font family changes what
// its custom properties hold, gives each node its own value.
@(test)
var_values_follow_their_custom_properties :: proc(t: ^testing.T) {
	SHEET :: `
.p0 { --c: #ff0000 } .p1 { --c: #00ff00 } .p2 { --c: #0000ff }
.cover { background: linear-gradient(var(--c), #000000); color: var(--c); font-family: var(--f, Inter) }
`
	ui := new_ui(SHEET)
	defer gler.destroy(ui)
	covers := make([]gler.Desc, 9, context.temp_allocator)
	for &c, k in covers do c = gler.col(id = fmt.tprintf("c%d", k), class = fmt.tprintf("cover p%d", k % 3))
	gler.mount(ui, gler.row(children = covers))
	gler.update(ui)
	color :: proc(ui: ^gler.UI, k: int) -> [4]u8 {return gler.computed_style(ui, gler.find(ui, fmt.tprintf("c%d", k))).color}
	testing.expect_value(t, color(ui, 0), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, color(ui, 4), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, color(ui, 8), [4]u8{0, 0, 255, 255})

	gler.set_class(ui, gler.find(ui, "c0"), "p0", false)
	gler.set_class(ui, gler.find(ui, "c0"), "p2", true)
	gler.update(ui)
	testing.expect_value(t, color(ui, 0), [4]u8{0, 0, 255, 255})

	// The sheet replaced: the declarations are new, so are their values.
	gler.add_stylesheet(ui, "test.css", strings.concatenate({SHEET, ".p2 { --c: #ffff00 }"}, context.temp_allocator))
	gler.update(ui)
	testing.expect_value(t, color(ui, 0), [4]u8{255, 255, 0, 255})
	testing.expect_value(t, color(ui, 3), [4]u8{255, 0, 0, 255})

	// A family that was missing when the value first parsed is used once added.
	gler.add_stylesheet(ui, "f.css", ".cover { --f: Extra, Inter }")
	gler.update(ui)
	without := gler.computed_style(ui, gler.find(ui, "c1")).font
	testing.expect(t, gler.add_font(ui, "Extra", INTER_FOR_TEST) == "", "add_font")
	gler.update(ui)
	with := gler.computed_style(ui, gler.find(ui, "c1")).font
	testing.expect(t, with != without, "the added family is in the font list")
}

@(private = "file")
INTER_FOR_TEST := #load("../assets/fonts/Inter-Regular.ttf")

// A nested rule whose rightmost compound is `&` (or `&:hover`) is filed under
// what the parent selector requires (each parent selector's, when it has
// several, as an :is() of several selectors), not in the list every node is
// tested against; rules with nothing left to apply are not indexed at all.
@(test)
nested_rules_are_indexed_by_their_parent :: proc(t: ^testing.T) {
	ui := new_ui(`
.card { color: #111111; &:hover { color: #222222 } &:not(.x) { opacity: 0.5 } > text { color: #333333 } }
#hero { &:focus { color: #444444 } }
.a, .b { &:hover { color: #555555 } }
:is(row, col):hover { color: #666666 }
.empty { bogus-thing: 1 }
`)
	defer gler.destroy(ui)
	ri := &ui.style_index.rules[.None]
	testing.expectf(t, len(ri.any) == 0, "%d selectors in the match-anything bucket", len(ri.any))
	testing.expect(t, "card" in ri.classes)
	testing.expect(t, "hero" in ri.ids)
	testing.expect(t, "a" in ri.classes && "b" in ri.classes)
	testing.expect(t, len(ri.kinds[.Row]) > 0 && len(ri.kinds[.Col]) > 0)
	testing.expect(t, "empty" not_in ri.classes)

	// And the cascade agrees with an unindexed match.
	card := gler.mount(ui, gler.col(id = "card", class = "card", children = {gler.text("x", id = "kid")}))
	gler.mount(ui, gler.col(id = "hero"))
	gler.update(ui)
	r := gler.rect(ui, card)
	gler.pointer_move(ui, {r.x + 1, r.y + 1})
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, card).color, gler.Color{0x22, 0x22, 0x22, 255})
	testing.expect_value(t, gler.computed_style(ui, card).opacity, 0.5)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "kid")).color, gler.Color{0x33, 0x33, 0x33, 255})

	// Found in both its buckets, the rule of two parents applies (over the
	// less specific :is(row, col):hover).
	both := gler.mount(ui, gler.row(id = "both", class = "a b", children = {gler.text("both")}))
	gler.update(ui)
	r = gler.rect(ui, both)
	gler.pointer_move(ui, {r.x + 1, r.y + 1})
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, both).color, gler.Color{0x55, 0x55, 0x55, 255})
	gler.set_class(ui, both, "a", false)
	gler.set_class(ui, both, "b", false)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, both).color, gler.Color{0x66, 0x66, 0x66, 255})
}
