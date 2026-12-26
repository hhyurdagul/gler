package gler

import "core:fmt"
import "core:math"

// Dropdown (a select): shows its current option; opening it builds a popup
// as its child, `col.options` holding an `option` node per option (the
// current one with class `selected`, the keyboard's one `highlight`), placed
// like a fixed layer right below it (above when there is no room), so it
// escapes scroll containers. The popup's nodes are real: CSS styles them and
// agents see and click them. Choosing an option reports a Change event.
// Options are their own kind, like HTML's <option>: an app's `button` rules
// do not restyle them.
//
// Keys: Space, Enter or Alt+Down opens; while open Up/Down move the
// highlight (PageUp/PageDown by a popup's height of options), Enter or
// Space chooses, Escape or Tab closes; while closed Up/Down/Home/End change
// the value directly. Typing goes to the next option that starts with what
// was typed (type-ahead, typeahead_find): the highlight while open, the value
// while closed, as native selects do. The pointer on an option moves the
// highlight there. The popup closes when the window loses the focus.

@(private)
Dropdown_Choice :: distinct i64 // action type of the popup's options

@(private)
POPUP_GAP :: 4 // px between a dropdown and its popup

// Index of the current option of a dropdown, radio group or tabs (-1: a
// dropdown or radio group with none chosen).
selected_index :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	return int(node_ext(ui, index_of(ui, node, loc)).selected)
}

// Makes option `index` of a dropdown, radio group or tabs current (-1 clears
// a dropdown, which then shows its placeholder, or a radio group; past the options: the nearest one). No Change event: the app
// did it.
set_selected_index :: proc(ui: ^UI, node: Node, index: int, loc := #caller_location) {
	i, index := index_of(ui, node, loc), index
	kind := ui.nodes[i].kind
	assert(kind == .Dropdown || is_choice_group(kind), "gler: set_selected_index takes a dropdown, a radio group or tabs", loc)
	lowest := lowest_choice(kind)
	index = clamp(index, lowest, max(len(node_ext(ui, i).options) - 1, lowest))
	if len(node_ext(ui, i).options) == 0 || int(node_ext(ui, i).selected) == index do return
	if is_choice_group(kind) {
		set_choice(ui, i, index)
	} else {
		set_option(ui, i, index)
	}
}

// What `selected` can be at least: tabs always show one.
@(private)
lowest_choice :: proc(kind: Kind) -> int {
	return 0 if kind == .Tabs else -1
}

// Disables or enables option `index` of a dropdown, radio group or tabs: the
// user cannot choose it (the app can).
set_option_disabled :: proc(ui: ^UI, node: Node, index: int, disabled: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	kind := ui.nodes[i].kind
	assert(kind == .Dropdown || is_choice_group(kind), "gler: set_option_disabled takes a dropdown, a radio group or tabs", loc)
	n := len(node_ext(ui, i).options)
	fmt.assertf(index >= 0 && index < n, "gler: set_option_disabled: no option %d of %d", index, n, loc = loc)
	if is_choice_group(kind) {
		set_disabled(ui, handle(ui, choice_item(ui, i, index)), disabled)
		return
	}
	x := make_ext(ui, i)
	if x.options_off == nil do x.options_off = make([]bool, n, ui.allocator)
	x.options_off[index] = disabled
	if live(ui, ui.open_dropdown) == i do close_dropdown(ui) // its popup shows them as they were
}

// The first option of dropdown `i` the user can choose from `from` on, `step`
// (1 or -1) at a time; -1 for none.
@(private = "file")
option_from :: proc(ui: ^UI, i: u32, from, step: int) -> int {
	x := node_ext(ui, i)
	for k := from; k >= 0 && k < len(x.options); k += step do if !option_off(x, k) do return k
	return -1
}

@(private)
option_off :: proc(x: ^Node_Ext, k: int) -> bool {
	return x.options_off != nil && x.options_off[k]
}

// Dropdown `i`'s placeholder while it shows (no option is chosen), else "".
@(private)
dropdown_hint :: proc(ui: ^UI, i: u32) -> string {
	if ui.nodes[i].kind != .Dropdown do return ""
	x := node_ext(ui, i)
	return x.placeholder if x.selected < 0 else ""
}

@(private)
set_option :: proc(ui: ^UI, i: u32, index: int) {
	hinted := dropdown_hint(ui, i) != ""
	make_ext(ui, i).selected = i32(index)
	if hinted != (dropdown_hint(ui, i) != "") do restyle_state(ui, i, {.Placeholder_Shown})
	was_empty := ui.nodes[i].text == ""
	delete(ui.nodes[i].text, ui.allocator)
	ui.nodes[i].text = clone(node_ext(ui, i).options[index], ui.allocator) if index >= 0 else ""
	mark_layout(ui, i)
	ui.dirty += {.Paint}
	// Its text is what it shows: :empty follows it, as with set_text.
	if was_empty != (ui.nodes[i].text == "") && .Children in ui.selector_reach do restyle_state(ui, i, {.Empty})
}

// The user chose option `index` of dropdown `i`: closes it, and reports a
// Change event when the value changed.
@(private)
choose_option :: proc(ui: ^UI, i: u32, index: int) {
	close_dropdown(ui)
	if index < 0 || index >= len(node_ext(ui, i).options) || int(node_ext(ui, i).selected) == index || option_off(node_ext(ui, i), index) do return
	set_option(ui, i, index)
	field_event(ui, .Change, i)
}

@(private)
open_dropdown :: proc(ui: ^UI, i: u32) {
	if live(ui, ui.open_dropdown) == i || .Disabled in ui.nodes[i].flags || len(node_ext(ui, i).options) == 0 do return
	close_dropdown(ui)
	if .Alive not_in ui.nodes[i].flags do return // it was in the popup that went
	options := node_ext(ui, i).options
	items := make([]Desc, len(options), context.temp_allocator)
	sel := int(node_ext(ui, i).selected)
	for o, k in options {
		class := "selected" if k == sel else ""
		items[k] = Desc{kind = .Option, class = class, text = o, disabled = option_off(node_ext(ui, i), k), action = Action{type = Dropdown_Choice, value = i64(k), name = "choose"}}
	}
	popup := build(ui, i, Desc{kind = .Col, class = "options", children = items})
	ui.nodes[popup].flags += {.Popup}
	ui.open_dropdown = handle(ui, i)
	ui.dropdown_highlight = -1
	restyle_state(ui, i, {.Open})
	update(ui) // laid out: the current option scrolls into view
	if live(ui, ui.open_dropdown) == i {
		at := option_from(ui, i, max(sel, 0), 1)
		highlight_option(ui, at if at >= 0 else option_from(ui, i, sel, -1))
	}
}

@(private)
close_dropdown :: proc(ui: ^UI) {
	i := live(ui, ui.open_dropdown)
	if i == 0 do return
	ui.open_dropdown = {}
	restyle_state(ui, i, {.Open})
	if popup := ui.nodes[i].first_child; popup != 0 {
		drop_subtree(ui, popup)
		restyle_children(ui, i) // :empty again, whatever the sheets test :open with
	}
	ui.dirty += {.Layout, .Paint}
}

// Moves the open popup's highlight to option `k`, scrolled into view
// (`reveal`; not one the pointer is on).
@(private)
highlight_option :: proc(ui: ^UI, to: int, reveal := true) {
	if to < 0 do return
	i := live(ui, ui.open_dropdown)
	k := to
	popup := ui.nodes[i].first_child
	idx := 0
	for c := ui.nodes[popup].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue // `.options::before` is no option
		set_class(ui, handle(ui, c), "highlight", idx == k)
		if idx == k && reveal do bring_into_view(ui, c)
		idx += 1
	}
	ui.dropdown_highlight = k
}

// Node `n` is in a dropdown's popup.
@(private)
in_popup :: proc(ui: ^UI, n: u32) -> bool {
	for a := n; a != 0; a = ui.nodes[a].parent do if .Popup in ui.nodes[a].flags do return true
	return false
}

// Keys on a focused dropdown. Returns true when used.
@(private)
dropdown_key :: proc(ui: ^UI, i: u32, key: Key, mods: Mods, repeat: bool, char: rune) -> bool {
	if .Disabled in ui.nodes[i].flags do return false
	if repeat && key == .Enter && mods == {} do return true // held, it does not open and choose in turns
	n := len(node_ext(ui, i).options)
	if live(ui, ui.open_dropdown) == i {
		// Tab (with or without Shift) closes it and moves focus as usual; the
		// other keys act without modifiers only (type-ahead letters also
		// with Shift).
		if key == .Tab && mods - {.Shift} == {} do close_dropdown(ui)
		if typeahead_takes(ui, i, mods, char) {
			if k, used := typeahead_find(ui, option_labels(ui, i), ui.dropdown_highlight, char); used {
				if k >= 0 do highlight_option(ui, k)
				return true
			}
		}
		if mods != {} do return false
		#partial switch key {
		case .Up, .Down:
			step := -1 if key == .Up else 1
			highlight_option(ui, option_from(ui, i, ui.dropdown_highlight + step, step))
			return true
		case .Home, .End:
			highlight_option(ui, option_from(ui, i, 0, 1) if key == .Home else option_from(ui, i, n - 1, -1))
			return true
		case .Page_Up, .Page_Down:
			step := -1 if key == .Page_Up else 1
			to := clamp(ui.dropdown_highlight + step * popup_page(ui, i), 0, n - 1)
			at := option_from(ui, i, to, step)
			highlight_option(ui, at if at >= 0 else option_from(ui, i, to, -step))
			return true
		case .Enter, .Space:
			choose_option(ui, i, ui.dropdown_highlight)
			return true
		case .Escape:
			close_dropdown(ui)
			return true
		}
		return false
	}
	if typeahead_takes(ui, i, mods, char) {
		if k, used := typeahead_find(ui, option_labels(ui, i), int(node_ext(ui, i).selected), char); used {
			if k >= 0 do choose_option(ui, i, k)
			return true
		}
	}
	if mods != {} && !(mods == {.Alt} && key == .Down) do return false
	#partial switch key {
	case .Space, .Enter:
		open_dropdown(ui, i)
		return true
	case .Down:
		if mods == {.Alt} {
			open_dropdown(ui, i)
		} else {
			choose_option(ui, i, option_from(ui, i, int(node_ext(ui, i).selected) + 1, 1))
		}
		return true
	case .Up:
		choose_option(ui, i, option_from(ui, i, int(node_ext(ui, i).selected) - 1, -1))
		return true
	case .Home, .End:
		choose_option(ui, i, option_from(ui, i, 0, 1) if key == .Home else option_from(ui, i, n - 1, -1))
		return true
	}
	return false
}

// The options of dropdown `i` as type-ahead reads them: "" for a disabled one.
@(private = "file")
option_labels :: proc(ui: ^UI, i: u32) -> []string {
	x := node_ext(ui, i)
	if x.options_off == nil do return x.options
	labels := make([]string, len(x.options), context.temp_allocator)
	for o, k in x.options do if !x.options_off[k] do labels[k] = o
	return labels
}

// Places the open popup below its dropdown (above when only there it fits),
// at least as wide as the dropdown, kept in the window. The dropdown's rect
// is still unscrolled here: the popup follows where scrolling puts it.
@(private)
place_popup :: proc(ui: ^UI, p: u32, axis: int) {
	d := ui.nodes[p].parent
	dr := ui.nodes[d].box
	sh := scroll_shift(ui, d)
	dr.x -= sh.x
	dr.y -= sh.y
	pos, size := popup_span(ui, p, axis, dr)
	set_span(&ui.nodes[p].box, axis, pos + scroll_shift(ui, p)[axis], size)
}

// The popup `p`'s extent along `axis` for a dropdown at `dr` (window px):
// below it, or above when it fits only there or has more room there (then
// as tall as that room), aligned with its left edge, at least as wide and
// moved back into the window.
@(private)
popup_span :: proc(ui: ^UI, p: u32, axis: int, dr: Rect) -> (pos, size: f32) {
	fit := ui.nodes[p].fit
	win := layout_window(ui)
	if axis == 0 {
		w := min(max(fit.x, dr.w), win.x)
		return anchor_align(dr.x, w, win.x, 0), w
	}
	h := fit.y
	if v, ok := resolve(ui, max_prop(lay_box(ui, p), 1), win.y); ok do h = min(h, v)
	return anchor_side(dr.y, dr.y + dr.h, h, POPUP_GAP, win.y, true, true)
}

// How many options PageUp and PageDown move the open popup's highlight:
// as many as its box shows (at least one).
@(private)
popup_page :: proc(ui: ^UI, i: u32) -> int {
	popup := ui.nodes[i].first_child
	for popup != 0 && (.Popup not_in ui.nodes[popup].flags) do popup = ui.nodes[popup].next_sibling // generated boxes may come first
	if popup == 0 do return 1
	for c := ui.nodes[popup].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue
		if h := ui.nodes[c].rect.h; h > 0 do return max(1, int(padding_box(ui, popup).h / h))
		break
	}
	return 1
}

// The chevron at the dropdown's right, in its right padding (`mark`, at
// the left in its left padding when `left`: a menu item's submenu arrow in
// right-to-left text).
@(private)
paint_chevron :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, mark := "\u25bc", left := false) {
	r := ui.nodes[i].rect
	face_index := face_for(ui, s.font, 400)
	face := ui.fonts.faces[face_index]
	size := s.font_size * 0.6
	w := line_width(ui, face, face.em_scale * size, mark)
	pad := ui.nodes[i].edges[PADDING]
	room := pad[3] if left else pad[1]
	x := r.x + s.border_width[3] + room / 2 - w / 2 if left else r.x + r.w - s.border_width[1] - room / 2 - w / 2
	glyph_h := (face.ascent - face.descent) * face.em_scale * size
	baseline := math.round((r.y + (r.h - glyph_h) / 2) * scale + face.ascent * face.em_scale * size * scale)
	color := s.color
	color[3] = u8(f32(color[3]) * 0.6)
	paint_line(ui, face_index, size * scale, mark, x * scale, baseline, color, opacity, out)
}

// `choose SEL TEXT`: the option whose text is TEXT.
@(private)
option_index :: proc(ui: ^UI, i: u32, text: string) -> (int, string) {
	for o, k in node_ext(ui, i).options do if o == text do return k, ""
	return -1, fmt.tprintf("%s has no option %q (options: %q)", node_key(ui, i), text, node_ext(ui, i).options)
}
