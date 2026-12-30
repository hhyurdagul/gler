package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"

@(private = "file")
Tree_Msg :: enum {A, B}

@(private = "file")
RED :: [4]u8{255, 0, 0, 255}

@(private = "file")
ids_of :: proc(ui: ^gler.UI, node: gler.Node) -> []string {
	kids := gler.children(ui, node)
	out := make([]string, len(kids), context.temp_allocator)
	for k, n in kids do out[n] = gler.node_id(ui, k)
	return out
}

@(private = "file")
expect_ids :: proc(t: ^testing.T, ui: ^gler.UI, node: gler.Node, want: []string, loc := #caller_location) {
	got := ids_of(ui, node)
	ok := len(got) == len(want)
	if ok do for g, k in got do ok &&= g == want[k]
	testing.expectf(t, ok, "children %v, want %v", got, want, loc = loc)
}

@(private = "file")
actions_of :: proc(ui: ^gler.UI) -> (msg: Tree_Msg, data: int, ok: bool) {
	for ev in gler.poll(ui) {
		if m, is := gler.action(ev, Tree_Msg); is do return m, ev.action.data, true
	}
	return
}

// insert_at counts the app's children only: a ::before box stays first,
// and a node inserted first lands after it; :first-child moves to it.
@(test)
tree_insert_at_goes_after_generated_before :: proc(t: ^testing.T) {
	ui := new_ui(`
#list::before { content: ""; display: block; height: 20px }
#list > text { height: 10px }
#list > :first-child { color: #ff0000 }`)
	defer gler.destroy(ui)
	list := gler.mount(ui, gler.col(id = "list", children = {gler.text("a", id = "a"), gler.text("b", id = "b")}))
	gler.update(ui)
	c := gler.insert_at(ui, list, 0, gler.text("c", id = "c"))
	gler.insert_at(ui, list, 99, gler.text("z", id = "z")) // past the end: last
	gler.insert_before(ui, gler.find(ui, "b"), gler.text("m", id = "m"))
	gler.update(ui)
	expect_ids(t, ui, list, {"c", "a", "m", "b", "z"})
	testing.expect_value(t, gler.rect(ui, c).y - gler.rect(ui, list).y, 20)
	testing.expect_value(t, gler.computed_style(ui, c).color, RED)
	testing.expect(t, gler.computed_style(ui, gler.find(ui, "a")).color != RED, "a is no longer the first child")
	testing.expect_value(t, gler.child_count(ui, list), 5)
}

// Walking children one by one skips generated boxes, as `children` does.
@(test)
tree_sibling_walk_skips_generated_boxes :: proc(t: ^testing.T) {
	ui := new_ui(`#list::before, #list::after { content: "x"; display: block }`)
	defer gler.destroy(ui)
	list := gler.mount(ui, gler.col(id = "list", children = {gler.text("a", id = "a"), gler.text("b", id = "b")}))
	gler.update(ui)
	first, ok := gler.first_child(ui, list)
	testing.expect(t, ok && gler.node_id(ui, first) == "a", "first child")
	last, ok2 := gler.last_child(ui, list)
	testing.expect(t, ok2 && gler.node_id(ui, last) == "b", "last child")
	next, ok3 := gler.next_sibling(ui, first)
	testing.expect(t, ok3 && next == last, "a's next is b")
	_, ok4 := gler.next_sibling(ui, last)
	testing.expect(t, !ok4, "b is last: ::after is not a sibling")
	_, ok5 := gler.prev_sibling(ui, first)
	testing.expect(t, !ok5, "a is first: ::before is not a sibling")
	empty := gler.mount(ui, gler.col(id = "empty"))
	_, ok6 := gler.first_child(ui, empty)
	testing.expect(t, !ok6 && gler.child_count(ui, empty) == 0, "no children")
}

// Moving a node keeps its handle, reorders and relayouts, and the focus it
// holds goes with it: :focus-within leaves the old ancestors for the new.
@(test)
tree_move_node_keeps_focus_and_moves_focus_within :: proc(t: ^testing.T) {
	ui := new_ui(`
.box { padding: 5px }
.box:focus-within { color: #ff0000 }
input { width: 100px; height: 20px }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "a", class = "box", children = {gler.text("x", id = "x"), gler.input(id = "field", label = "Field")}),
		gler.col(id = "b", class = "box", children = {gler.text("y", id = "y")}),
	}))
	a, b, field := gler.find(ui, "a"), gler.find(ui, "b"), gler.find(ui, "field")
	gler.focus(ui, field)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, a).color, RED)

	gler.move_node(ui, field, b, 0)
	gler.update(ui)
	f, ok := gler.focused(ui)
	testing.expect(t, ok && f == field, "the field keeps focus")
	expect_ids(t, ui, a, {"x"})
	expect_ids(t, ui, b, {"field", "y"})
	testing.expect(t, gler.computed_style(ui, a).color != RED, "a no longer holds the focus")
	testing.expect_value(t, gler.computed_style(ui, b).color, RED)
	testing.expect(t, gler.rect(ui, field).y < gler.rect(ui, gler.find(ui, "y")).y, "laid out where it went")
	testing.expect_value(t, gler.rect(ui, field).y, gler.rect(ui, b).y + 5)

	// Reordering within the parent; -1 (and past the end) is last.
	gler.move_node(ui, field, b)
	gler.update(ui)
	expect_ids(t, ui, b, {"y", "field"})
	gler.move_node(ui, field, b, 0)
	gler.move_node(ui, field, b, 0) // already there
	gler.update(ui)
	expect_ids(t, ui, b, {"field", "y"})
	gler.move_node(ui, gler.find(ui, "y"), b, 5)
	expect_ids(t, ui, b, {"field", "y"})
}

// The pointer's :hover chain follows a moved node to its new ancestors; once
// laid out, the hover is on what is under the pointer then.
@(test)
tree_move_node_moves_hover_chain :: proc(t: ^testing.T) {
	ui := new_ui(`
.box { height: 50px }
.box:hover, #in:hover { background: #ff0000 }
#x { height: 20px }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "a", class = "box", children = {gler.col(id = "in"), gler.text("x", id = "x")}),
		gler.col(id = "b", class = "box"),
	}))
	a, b, x, in_a := gler.find(ui, "a"), gler.find(ui, "b"), gler.find(ui, "x"), gler.find(ui, "in")
	gler.update(ui)
	r := gler.rect(ui, x)
	gler.pointer_move(ui, {r.x + 5, r.y + 5})
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, a).background, RED)
	testing.expect(t, gler.computed_style(ui, in_a).background != RED)
	gler.move_node(ui, x, in_a) // (where it stays under the pointer)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, in_a).background, RED)
	testing.expect_value(t, gler.computed_style(ui, a).background, RED)
	gler.move_node(ui, x, b) // (away from under it: `a` is there)
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, in_a).background != RED, "what x was in lost :hover")
	testing.expect_value(t, gler.computed_style(ui, a).background, RED)
	testing.expect(t, gler.computed_style(ui, b).background != RED, "the hover is under the pointer, not where x went")
}

// A box that its `:hover` moves out from under a still pointer goes there and
// stays: no hover that comes and goes, no frames without end.
@(test)
tree_hover_that_moves_the_box_ends :: proc(t: ^testing.T) {
	for moves in ([]string{"margin-top 100ms linear", "none"}) {
		ui := new_ui(fmt.tprintf("#a {{ height: 40px; transition: %s }} #a:hover {{ margin-top: 30px }}", moves))
		defer gler.destroy(ui)
		gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
		gler.update(ui)
		gler.step_clock(ui, 0)
		gler.pointer_move(ui, {20, 5})
		frames := 0
		for _ in 0 ..< 60 {
			gler.step_clock(ui, 16)
			frames += int(gler.update(ui))
		}
		testing.expectf(t, frames < 12, "transition %s: %d of 60 frames drawn with nothing going on", moves, frames)
	}
}

// clear_children removes the subtrees as `remove` does: the focus inside
// goes, events about them go, :empty applies; replace_children builds anew.
@(test)
tree_clear_and_replace_children :: proc(t: ^testing.T) {
	ui := new_ui(`#items:empty { color: #ff0000 }`)
	defer gler.destroy(ui)
	items := gler.mount(ui, gler.col(id = "items", children = {
		gler.button("one", Tree_Msg.A, id = "one"),
		gler.button("two", Tree_Msg.B, id = "two"),
	}))
	one := gler.find(ui, "one")
	gler.focus(ui, one)
	testing.expect_value(t, gler.click(ui, one), gler.Click_Result.Clicked)
	gler.clear_children(ui, items)
	gler.update(ui)
	testing.expect_value(t, gler.child_count(ui, items), 0)
	testing.expect(t, !gler.is_valid(ui, one), "its handles are stale")
	_, has_focus := gler.focused(ui)
	testing.expect(t, !has_focus, "the focus inside went")
	_, _, has_action := actions_of(ui)
	testing.expect(t, !has_action, "the click's event about a removed node went")
	testing.expect_value(t, gler.computed_style(ui, items).color, RED)
	_, found := gler.try_find(ui, "two")
	testing.expect(t, !found, "ids are free again")

	gler.replace_children(ui, items, {gler.text("p", id = "p"), gler.text("two", id = "two")})
	gler.update(ui)
	expect_ids(t, ui, items, {"p", "two"})
	testing.expect(t, gler.computed_style(ui, items).color != RED, "no longer :empty")
	gler.replace_children(ui, items, {gler.text("q", id = "q")})
	expect_ids(t, ui, items, {"q"})
}

// set_classes and toggle_class restyle what the classes that came and went
// reach.
@(test)
tree_set_classes_and_toggle_class :: proc(t: ^testing.T) {
	ui := new_ui(`.a { color: #ff0000 } .b { color: #0000ff } .c .d { color: #00ff00 }`)
	defer gler.destroy(ui)
	box := gler.mount(ui, gler.col(class = "a", children = {gler.text("d", id = "d", class = "d")}))
	d := gler.find(ui, "d")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, box).color, RED)

	gler.set_classes(ui, box, " b  c ")
	gler.update(ui)
	testing.expect(t, !gler.has_class(ui, box, "a") && gler.has_class(ui, box, "b") && gler.has_class(ui, box, "c"), "replaced")
	testing.expect_value(t, gler.computed_style(ui, box).color, [4]u8{0, 0, 255, 255})
	testing.expect_value(t, gler.computed_style(ui, d).color, [4]u8{0, 255, 0, 255})

	testing.expect(t, !gler.toggle_class(ui, box, "c"), "c went")
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, d).color != [4]u8{0, 255, 0, 255}, "the descendant lost .c .d")
	testing.expect(t, gler.toggle_class(ui, box, "a"), "a came")
	gler.set_classes(ui, box, "")
	gler.update(ui)
	testing.expect(t, !gler.has_class(ui, box, "a") && !gler.has_class(ui, box, "b"), "no classes")
	testing.expect(t, gler.computed_style(ui, box).color != RED, "unstyled")
}

// set_options replaces a dropdown's options (closing its popup), and a
// radio group's or tabs' items, keeping those that stay (and the focus on
// one), with the choice clamped to the new options.
@(test)
tree_set_options :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.dropdown({"Red", "Green", "Blue"}, 2, id = "color", label = "Color"),
		gler.radio_group({"S", "M", "L"}, 0, id = "size", label = "Size"),
		gler.tabs({"One", "Two", "Three"}, selected = 2, id = "tabs", label = "Tabs"),
	}))
	color, size, tabs := gler.find(ui, "color"), gler.find(ui, "size"), gler.find(ui, "tabs")

	testing.expect_value(t, gler.click(ui, color), gler.Click_Result.Clicked)
	testing.expect_value(t, gler.child_count(ui, color), 1) // the popup
	gler.set_options(ui, color, {"Cyan", "Magenta"}, 5)
	gler.update(ui)
	testing.expect_value(t, gler.child_count(ui, color), 0)
	testing.expect_value(t, gler.selected_index(ui, color), 1)
	testing.expect_value(t, gler.get_text(ui, color), "Magenta")
	testing.expect_value(t, gler.click(ui, color), gler.Click_Result.Clicked)
	popup := gler.children(ui, color)[0]
	testing.expect_value(t, gler.child_count(ui, popup), 2)
	gler.key_down(ui, .Escape)

	radios := gler.children(ui, size)
	gler.focus(ui, radios[0])
	gler.set_options(ui, size, {"XS", "XL"}, -1)
	gler.update(ui)
	kept := gler.children(ui, size)
	testing.expect_value(t, len(kept), 2)
	testing.expect(t, kept[0] == radios[0] && !gler.is_valid(ui, radios[2]), "the first radio stays, the last went")
	testing.expect_value(t, gler.get_text(ui, kept[1]), "XL")
	testing.expect_value(t, gler.selected_index(ui, size), -1)
	testing.expect_value(t, gler.get_text(ui, size), "")
	f, ok := gler.focused(ui)
	testing.expect(t, ok && f == radios[0], "the focused radio keeps the focus")
	gler.key_down(ui, .Down) // arrows choose among the new items
	testing.expect_value(t, gler.selected_index(ui, size), 1)
	testing.expect_value(t, gler.get_text(ui, size), "XL")

	gler.set_options(ui, tabs, {"Uno", "Dos", "Tres", "Cuatro"}, 3)
	gler.update(ui)
	tab_list := gler.children(ui, tabs)[0]
	testing.expect_value(t, gler.child_count(ui, tab_list), 4)
	testing.expect_value(t, gler.get_text(ui, tabs), "Cuatro")
	testing.expect(t, gler.is_checked(ui, gler.children(ui, tab_list)[3]) && !gler.is_checked(ui, gler.children(ui, tab_list)[2]), "the chosen tab is checked")

	gler.set_options(ui, color, nil, 0)
	testing.expect_value(t, gler.get_text(ui, color), "")
	testing.expect_value(t, gler.click(ui, color), gler.Click_Result.Clicked)
	testing.expect_value(t, gler.child_count(ui, color), 0) // nothing to open
}

// set_action changes what a button reports, makes a col clickable, and
// reaches the rows a clickable list built already.
@(test)
tree_set_action :: proc(t: ^testing.T) {
	ui := new_ui(`#box:enabled { color: #ff0000 } #box { height: 20px } #log { height: 100px }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("Go", Tree_Msg.A, id = "go"),
		gler.col(id = "box", children = {gler.text("box")}),
		gler.list(10, 20, id = "log"),
	}))
	go, box, log := gler.find(ui, "go"), gler.find(ui, "box"), gler.find(ui, "log")
	gler.set_action(ui, go, Tree_Msg.B, 7)
	gler.click(ui, go)
	msg, data, ok := actions_of(ui)
	testing.expect(t, ok && msg == .B && data == 7, "the new action")
	clear(&ui.events)

	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, box).color != RED, "a plain col is not :enabled")
	gler.set_action(ui, box, Tree_Msg.A, 3)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, box).color, RED)
	gler.click(ui, box)
	msg, data, ok = actions_of(ui)
	testing.expect(t, ok && msg == .A && data == 3, "the col reports it")
	clear(&ui.events)

	gler.update(ui)
	gler.set_action(ui, log, Tree_Msg.B)
	row := gler.children(ui, log)[2]
	gler.click(ui, row)
	msg, data, ok = actions_of(ui)
	testing.expect(t, ok && msg == .B && data == 2, "a row built before reports it with its index")
}

// set_placeholder: :placeholder-shown follows it, and so does the
// accessible name of a field without a label.
@(test)
tree_set_placeholder :: proc(t: ^testing.T) {
	ui := new_ui(`input:placeholder-shown { color: #ff0000 }`)
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input(id = "q"))
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, field).color != RED, "no placeholder")
	gler.set_placeholder(ui, field, "Search")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, field).color, RED)
	tree := gler.a11y_tree(ui)
	for a in tree do if a.node == field do testing.expect_value(t, a.name, "Search")
	gler.set_placeholder(ui, field, "")
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, field).color != RED, "placeholder gone")
}

// `ref` hands the app each node's handle as `mount` builds it, panels of
// tabs and nested children included; `add` and `insert_*` fill them too.
@(test)
desc_ref_captures_handles :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	App :: struct {
		root, name, panel_text, save, later: gler.Node,
	}
	app: App
	app.root = gler.mount(ui, gler.col(id = "root", children = {
		gler.input(id = "name", label = "Name", ref = &app.name),
		gler.tabs({"A"}, {gler.col(children = {gler.text("in a panel", id = "pt", ref = &app.panel_text)})}, label = "T"),
		gler.button("Save", Tree_Msg.A, id = "save", ref = &app.save),
	}))
	testing.expect(t, app.name == gler.find(ui, "name"), "input")
	testing.expect(t, app.panel_text == gler.find(ui, "pt"), "inside a tab panel")
	testing.expect(t, app.save == gler.find(ui, "save"), "button")
	gler.insert_at(ui, app.root, 0, gler.row(ref = &app.later))
	first, _ := gler.first_child(ui, app.root)
	testing.expect(t, gler.is_valid(ui, app.later) && app.later == first, "insert_at fills it")
}

// `labelled_by` names a control by another node's id, built before it, after
// it in the same mount, or already in the UI; `label` on the builders that
// lacked it names them; a clickable takes `disabled` and `tooltip`.
@(test)
desc_labels_and_clickable_parity :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.text("Volume", id = "vol-label"))
	gler.mount(ui, gler.col(children = {
		gler.slider(5, id = "vol", labelled_by = "vol-label"),
		gler.checkbox("", id = "done", labelled_by = "done-label"),
		gler.text("Buy milk", id = "done-label"),
		gler.button("×", Tree_Msg.A, id = "rm", label = "Remove"),
		gler.toggle("", id = "wifi", label = "Wi-Fi"),
		gler.dialog(id = "dlg", label = "Settings"),
		gler.list(3, 20, id = "rows", label = "Rows"),
		gler.clickable(gler.row(id = "card", children = {gler.text("Card")}), Tree_Msg.B, disabled = true, tooltip = "A card"),
	}))
	gler.update(ui)
	name_of :: proc(ui: ^gler.UI, id: string) -> string {
		n := gler.find(ui, id)
		for a in gler.a11y_tree(ui) do if a.node == n do return a.name
		return "<not in the tree>"
	}
	testing.expect_value(t, name_of(ui, "vol"), "Volume")
	testing.expect_value(t, name_of(ui, "done"), "Buy milk")
	testing.expect_value(t, name_of(ui, "rm"), "Remove")
	testing.expect_value(t, name_of(ui, "wifi"), "Wi-Fi")
	testing.expect_value(t, name_of(ui, "rows"), "Rows")
	testing.expect_value(t, gler.get_label(ui, gler.find(ui, "dlg")), "Settings")
	card := gler.find(ui, "card")
	testing.expect_value(t, gler.get_tooltip(ui, card), "A card")
	testing.expect_value(t, gler.click(ui, card), gler.Click_Result.Disabled)
}
