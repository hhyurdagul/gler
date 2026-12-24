package skald_tests

import "core:testing"
import sk "../skald"

@(private = "file")
Tree_Msg :: enum {A, B}

@(private = "file")
RED :: [4]u8{255, 0, 0, 255}

@(private = "file")
ids_of :: proc(ui: ^sk.UI, node: sk.Node) -> []string {
	kids := sk.children(ui, node)
	out := make([]string, len(kids), context.temp_allocator)
	for k, n in kids do out[n] = sk.node_id(ui, k)
	return out
}

@(private = "file")
expect_ids :: proc(t: ^testing.T, ui: ^sk.UI, node: sk.Node, want: []string, loc := #caller_location) {
	got := ids_of(ui, node)
	ok := len(got) == len(want)
	if ok do for g, k in got do ok &&= g == want[k]
	testing.expectf(t, ok, "children %v, want %v", got, want, loc = loc)
}

@(private = "file")
actions_of :: proc(ui: ^sk.UI) -> (msg: Tree_Msg, data: int, ok: bool) {
	for ev in sk.poll(ui) {
		if m, is := sk.action(ev, Tree_Msg); is do return m, ev.action.data, true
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
	defer sk.destroy(ui)
	list := sk.mount(ui, sk.col(id = "list", children = {sk.text("a", id = "a"), sk.text("b", id = "b")}))
	sk.update(ui)
	c := sk.insert_at(ui, list, 0, sk.text("c", id = "c"))
	sk.insert_at(ui, list, 99, sk.text("z", id = "z")) // past the end: last
	sk.insert_before(ui, sk.find(ui, "b"), sk.text("m", id = "m"))
	sk.update(ui)
	expect_ids(t, ui, list, {"c", "a", "m", "b", "z"})
	testing.expect_value(t, sk.rect(ui, c).y - sk.rect(ui, list).y, 20)
	testing.expect_value(t, sk.computed_style(ui, c).color, RED)
	testing.expect(t, sk.computed_style(ui, sk.find(ui, "a")).color != RED, "a is no longer the first child")
	testing.expect_value(t, sk.child_count(ui, list), 5)
}

// Walking children one by one skips generated boxes, as `children` does.
@(test)
tree_sibling_walk_skips_generated_boxes :: proc(t: ^testing.T) {
	ui := new_ui(`#list::before, #list::after { content: "x"; display: block }`)
	defer sk.destroy(ui)
	list := sk.mount(ui, sk.col(id = "list", children = {sk.text("a", id = "a"), sk.text("b", id = "b")}))
	sk.update(ui)
	first, ok := sk.first_child(ui, list)
	testing.expect(t, ok && sk.node_id(ui, first) == "a", "first child")
	last, ok2 := sk.last_child(ui, list)
	testing.expect(t, ok2 && sk.node_id(ui, last) == "b", "last child")
	next, ok3 := sk.next_sibling(ui, first)
	testing.expect(t, ok3 && next == last, "a's next is b")
	_, ok4 := sk.next_sibling(ui, last)
	testing.expect(t, !ok4, "b is last: ::after is not a sibling")
	_, ok5 := sk.prev_sibling(ui, first)
	testing.expect(t, !ok5, "a is first: ::before is not a sibling")
	empty := sk.mount(ui, sk.col(id = "empty"))
	_, ok6 := sk.first_child(ui, empty)
	testing.expect(t, !ok6 && sk.child_count(ui, empty) == 0, "no children")
}

// Moving a node keeps its handle, reorders and relayouts, and the focus it
// holds goes with it: :focus-within leaves the old ancestors for the new.
@(test)
tree_move_node_keeps_focus_and_moves_focus_within :: proc(t: ^testing.T) {
	ui := new_ui(`
.box { padding: 5px }
.box:focus-within { color: #ff0000 }
input { width: 100px; height: 20px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "a", class = "box", children = {sk.text("x", id = "x"), sk.input(id = "field", label = "Field")}),
		sk.col(id = "b", class = "box", children = {sk.text("y", id = "y")}),
	}))
	a, b, field := sk.find(ui, "a"), sk.find(ui, "b"), sk.find(ui, "field")
	sk.focus(ui, field)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, a).color, RED)

	sk.move_node(ui, field, b, 0)
	sk.update(ui)
	f, ok := sk.focused(ui)
	testing.expect(t, ok && f == field, "the field keeps focus")
	expect_ids(t, ui, a, {"x"})
	expect_ids(t, ui, b, {"field", "y"})
	testing.expect(t, sk.computed_style(ui, a).color != RED, "a no longer holds the focus")
	testing.expect_value(t, sk.computed_style(ui, b).color, RED)
	testing.expect(t, sk.rect(ui, field).y < sk.rect(ui, sk.find(ui, "y")).y, "laid out where it went")
	testing.expect_value(t, sk.rect(ui, field).y, sk.rect(ui, b).y + 5)

	// Reordering within the parent; -1 (and past the end) is last.
	sk.move_node(ui, field, b)
	sk.update(ui)
	expect_ids(t, ui, b, {"y", "field"})
	sk.move_node(ui, field, b, 0)
	sk.move_node(ui, field, b, 0) // already there
	sk.update(ui)
	expect_ids(t, ui, b, {"field", "y"})
	sk.move_node(ui, sk.find(ui, "y"), b, 5)
	expect_ids(t, ui, b, {"field", "y"})
}

// The pointer's :hover chain follows a moved node to its new ancestors.
@(test)
tree_move_node_moves_hover_chain :: proc(t: ^testing.T) {
	ui := new_ui(`
.box { height: 50px }
.box:hover { color: #ff0000 }
#x { height: 20px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "a", class = "box", children = {sk.text("x", id = "x")}),
		sk.col(id = "b", class = "box"),
	}))
	a, b, x := sk.find(ui, "a"), sk.find(ui, "b"), sk.find(ui, "x")
	sk.update(ui)
	r := sk.rect(ui, x)
	sk.pointer_move(ui, {r.x + 5, r.y + 5})
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, a).color, RED)
	sk.move_node(ui, x, b)
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, a).color != RED, "a lost :hover")
	testing.expect_value(t, sk.computed_style(ui, b).color, RED)
}

// clear_children removes the subtrees as `remove` does: the focus inside
// goes, events about them go, :empty applies; replace_children builds anew.
@(test)
tree_clear_and_replace_children :: proc(t: ^testing.T) {
	ui := new_ui(`#items:empty { color: #ff0000 }`)
	defer sk.destroy(ui)
	items := sk.mount(ui, sk.col(id = "items", children = {
		sk.button("one", Tree_Msg.A, id = "one"),
		sk.button("two", Tree_Msg.B, id = "two"),
	}))
	one := sk.find(ui, "one")
	sk.focus(ui, one)
	testing.expect_value(t, sk.click(ui, one), sk.Click_Result.Clicked)
	sk.clear_children(ui, items)
	sk.update(ui)
	testing.expect_value(t, sk.child_count(ui, items), 0)
	testing.expect(t, !sk.valid(ui, one), "its handles are stale")
	_, has_focus := sk.focused(ui)
	testing.expect(t, !has_focus, "the focus inside went")
	_, _, has_action := actions_of(ui)
	testing.expect(t, !has_action, "the click's event about a removed node went")
	testing.expect_value(t, sk.computed_style(ui, items).color, RED)
	_, found := sk.try_find(ui, "two")
	testing.expect(t, !found, "ids are free again")

	sk.replace_children(ui, items, {sk.text("p", id = "p"), sk.text("two", id = "two")})
	sk.update(ui)
	expect_ids(t, ui, items, {"p", "two"})
	testing.expect(t, sk.computed_style(ui, items).color != RED, "no longer :empty")
	sk.replace_children(ui, items, {sk.text("q", id = "q")})
	expect_ids(t, ui, items, {"q"})
}

// set_classes and toggle_class restyle what the classes that came and went
// reach.
@(test)
tree_set_classes_and_toggle_class :: proc(t: ^testing.T) {
	ui := new_ui(`.a { color: #ff0000 } .b { color: #0000ff } .c .d { color: #00ff00 }`)
	defer sk.destroy(ui)
	box := sk.mount(ui, sk.col(class = "a", children = {sk.text("d", id = "d", class = "d")}))
	d := sk.find(ui, "d")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, box).color, RED)

	sk.set_classes(ui, box, " b  c ")
	sk.update(ui)
	testing.expect(t, !sk.has_class(ui, box, "a") && sk.has_class(ui, box, "b") && sk.has_class(ui, box, "c"), "replaced")
	testing.expect_value(t, sk.computed_style(ui, box).color, [4]u8{0, 0, 255, 255})
	testing.expect_value(t, sk.computed_style(ui, d).color, [4]u8{0, 255, 0, 255})

	testing.expect(t, !sk.toggle_class(ui, box, "c"), "c went")
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, d).color != [4]u8{0, 255, 0, 255}, "the descendant lost .c .d")
	testing.expect(t, sk.toggle_class(ui, box, "a"), "a came")
	sk.set_classes(ui, box, "")
	sk.update(ui)
	testing.expect(t, !sk.has_class(ui, box, "a") && !sk.has_class(ui, box, "b"), "no classes")
	testing.expect(t, sk.computed_style(ui, box).color != RED, "unstyled")
}

// set_options replaces a dropdown's options (closing its popup), and a
// radio group's or tabs' items, keeping those that stay (and the focus on
// one), with the choice clamped to the new options.
@(test)
tree_set_options :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.dropdown({"Red", "Green", "Blue"}, 2, id = "color", label = "Color"),
		sk.radio_group({"S", "M", "L"}, 0, id = "size", label = "Size"),
		sk.tabs({"One", "Two", "Three"}, selected = 2, id = "tabs", label = "Tabs"),
	}))
	color, size, tabs := sk.find(ui, "color"), sk.find(ui, "size"), sk.find(ui, "tabs")

	testing.expect_value(t, sk.click(ui, color), sk.Click_Result.Clicked)
	testing.expect_value(t, sk.child_count(ui, color), 1) // the popup
	sk.set_options(ui, color, {"Cyan", "Magenta"}, 5)
	sk.update(ui)
	testing.expect_value(t, sk.child_count(ui, color), 0)
	testing.expect_value(t, sk.selected_index(ui, color), 1)
	testing.expect_value(t, sk.get_text(ui, color), "Magenta")
	testing.expect_value(t, sk.click(ui, color), sk.Click_Result.Clicked)
	popup := sk.children(ui, color)[0]
	testing.expect_value(t, sk.child_count(ui, popup), 2)
	sk.key_down(ui, .Escape)

	radios := sk.children(ui, size)
	sk.focus(ui, radios[0])
	sk.set_options(ui, size, {"XS", "XL"}, -1)
	sk.update(ui)
	kept := sk.children(ui, size)
	testing.expect_value(t, len(kept), 2)
	testing.expect(t, kept[0] == radios[0] && !sk.valid(ui, radios[2]), "the first radio stays, the last went")
	testing.expect_value(t, sk.get_text(ui, kept[1]), "XL")
	testing.expect_value(t, sk.selected_index(ui, size), -1)
	testing.expect_value(t, sk.get_text(ui, size), "")
	f, ok := sk.focused(ui)
	testing.expect(t, ok && f == radios[0], "the focused radio keeps the focus")
	sk.key_down(ui, .Down) // arrows choose among the new items
	testing.expect_value(t, sk.selected_index(ui, size), 1)
	testing.expect_value(t, sk.get_text(ui, size), "XL")

	sk.set_options(ui, tabs, {"Uno", "Dos", "Tres", "Cuatro"}, 3)
	sk.update(ui)
	tab_list := sk.children(ui, tabs)[0]
	testing.expect_value(t, sk.child_count(ui, tab_list), 4)
	testing.expect_value(t, sk.get_text(ui, tabs), "Cuatro")
	testing.expect(t, sk.is_checked(ui, sk.children(ui, tab_list)[3]) && !sk.is_checked(ui, sk.children(ui, tab_list)[2]), "the chosen tab is checked")

	sk.set_options(ui, color, nil, 0)
	testing.expect_value(t, sk.get_text(ui, color), "")
	testing.expect_value(t, sk.click(ui, color), sk.Click_Result.Clicked)
	testing.expect_value(t, sk.child_count(ui, color), 0) // nothing to open
}

// set_action changes what a button reports, makes a col clickable, and
// reaches the rows a clickable list built already.
@(test)
tree_set_action :: proc(t: ^testing.T) {
	ui := new_ui(`#box:enabled { color: #ff0000 } #box { height: 20px } #log { height: 100px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("Go", Tree_Msg.A, id = "go"),
		sk.col(id = "box", children = {sk.text("box")}),
		sk.list(10, 20, id = "log"),
	}))
	go, box, log := sk.find(ui, "go"), sk.find(ui, "box"), sk.find(ui, "log")
	sk.set_action(ui, go, Tree_Msg.B, 7)
	sk.click(ui, go)
	msg, data, ok := actions_of(ui)
	testing.expect(t, ok && msg == .B && data == 7, "the new action")
	clear(&ui.events)

	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, box).color != RED, "a plain col is not :enabled")
	sk.set_action(ui, box, Tree_Msg.A, 3)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, box).color, RED)
	sk.click(ui, box)
	msg, data, ok = actions_of(ui)
	testing.expect(t, ok && msg == .A && data == 3, "the col reports it")
	clear(&ui.events)

	sk.update(ui)
	sk.set_action(ui, log, Tree_Msg.B)
	row := sk.children(ui, log)[2]
	sk.click(ui, row)
	msg, data, ok = actions_of(ui)
	testing.expect(t, ok && msg == .B && data == 2, "a row built before reports it with its index")
}

// set_placeholder: :placeholder-shown follows it, and so does the
// accessible name of a field without a label.
@(test)
tree_set_placeholder :: proc(t: ^testing.T) {
	ui := new_ui(`input:placeholder-shown { color: #ff0000 }`)
	defer sk.destroy(ui)
	field := sk.mount(ui, sk.input(id = "q"))
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, field).color != RED, "no placeholder")
	sk.set_placeholder(ui, field, "Search")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, field).color, RED)
	tree := sk.accessibility_tree(ui)
	for a in tree do if a.node == field do testing.expect_value(t, a.name, "Search")
	sk.set_placeholder(ui, field, "")
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, field).color != RED, "placeholder gone")
}

// `ref` hands the app each node's handle as `mount` builds it, panels of
// tabs and nested children included; `add` and `insert_*` fill them too.
@(test)
desc_ref_captures_handles :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	App :: struct {
		root, name, panel_text, save, later: sk.Node,
	}
	app: App
	app.root = sk.mount(ui, sk.col(id = "root", children = {
		sk.input(id = "name", label = "Name", ref = &app.name),
		sk.tabs({"A"}, {sk.col(children = {sk.text("in a panel", id = "pt", ref = &app.panel_text)})}, label = "T"),
		sk.button("Save", Tree_Msg.A, id = "save", ref = &app.save),
	}))
	testing.expect(t, app.name == sk.find(ui, "name"), "input")
	testing.expect(t, app.panel_text == sk.find(ui, "pt"), "inside a tab panel")
	testing.expect(t, app.save == sk.find(ui, "save"), "button")
	sk.insert_at(ui, app.root, 0, sk.row(ref = &app.later))
	first, _ := sk.first_child(ui, app.root)
	testing.expect(t, sk.valid(ui, app.later) && app.later == first, "insert_at fills it")
}

// `labelled_by` names a control by another node's id, built before it, after
// it in the same mount, or already in the UI; `label` on the builders that
// lacked it names them; a clickable takes `disabled` and `tooltip`.
@(test)
desc_labels_and_clickable_parity :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.text("Volume", id = "vol-label"))
	sk.mount(ui, sk.col(children = {
		sk.slider(5, id = "vol", labelled_by = "vol-label"),
		sk.checkbox("", id = "done", labelled_by = "done-label"),
		sk.text("Buy milk", id = "done-label"),
		sk.button("×", Tree_Msg.A, id = "rm", label = "Remove"),
		sk.toggle("", id = "wifi", label = "Wi-Fi"),
		sk.dialog(id = "dlg", label = "Settings"),
		sk.list(3, 20, id = "rows", label = "Rows"),
		sk.clickable(sk.row(id = "card", children = {sk.text("Card")}), Tree_Msg.B, disabled = true, tooltip = "A card"),
	}))
	sk.update(ui)
	name_of :: proc(ui: ^sk.UI, id: string) -> string {
		n := sk.find(ui, id)
		for a in sk.accessibility_tree(ui) do if a.node == n do return a.name
		return "<not in the tree>"
	}
	testing.expect_value(t, name_of(ui, "vol"), "Volume")
	testing.expect_value(t, name_of(ui, "done"), "Buy milk")
	testing.expect_value(t, name_of(ui, "rm"), "Remove")
	testing.expect_value(t, name_of(ui, "wifi"), "Wi-Fi")
	testing.expect_value(t, name_of(ui, "rows"), "Rows")
	testing.expect_value(t, sk.get_label(ui, sk.find(ui, "dlg")), "Settings")
	card := sk.find(ui, "card")
	testing.expect_value(t, sk.get_tooltip(ui, card), "A card")
	testing.expect_value(t, sk.click(ui, card), sk.Click_Result.Disabled)
}
