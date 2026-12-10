package skald_tests

import "core:testing"
import sk "../skald"

@(private = "file")
Act :: enum {Save}

@(private = "file")
acc :: proc(tree: []sk.Accessible, node: sk.Node) -> ^sk.Accessible {
	for &a in tree do if a.node == node do return &a
	return nil
}

@(private = "file")
has_event :: proc(ui: ^sk.UI, kind: sk.Event_Kind, node: sk.Node) -> bool {
	for ev in sk.poll(ui) do if ev.kind == kind && ev.node == node do return true
	return false
}

@(private = "file")
mount_form :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.col(id = "form", children = {
		sk.text("Hello", id = "hello"),
		sk.text("gone", id = "gone", class = "gone"),
		sk.button("Save", Act.Save, id = "save", tooltip = "Saves it"),
		sk.input(placeholder = "Search", id = "query", label = "Query"),
		sk.input(placeholder = "Hint only", id = "hint"),
		sk.checkbox("Agree", checked = true, id = "agree"),
		sk.slider(5, 0, 10, 1, id = "volume", label = "Volume"),
		sk.dropdown({"Red", "Blue"}, 1, id = "color", label = "Color"),
		sk.text("Total", id = "total", class = "total"),
	}))
	sk.update(ui)
}

// Roles, names, values and states come from the nodes; boxes that do not
// show are left out; generated text is part of the name.
@(test)
a11y_tree_describes_the_ui :: proc(t: ^testing.T) {
	ui := new_ui(`.gone { display: none } .total::after { content: ": 3" }`)
	defer sk.destroy(ui)
	mount_form(ui)
	tree := sk.accessibility_tree(ui)
	testing.expect_value(t, tree[0].role, sk.Role.Window)
	testing.expect(t, acc(tree, sk.find(ui, "gone")) == nil, "display: none is left out")
	form := acc(tree, sk.find(ui, "form"))
	testing.expect_value(t, form.role, sk.Role.Group)
	testing.expect_value(t, len(form.children), 8)
	for c in form.children do testing.expect(t, tree[c].parent >= 0 && tree[tree[c].parent].node == form.node, "children point back")

	hello := acc(tree, sk.find(ui, "hello"))
	testing.expect(t, hello.role == .Label && hello.name == "Hello", "text is a label named by its text")
	save := acc(tree, sk.find(ui, "save"))
	testing.expect(t, save.role == .Button && save.name == "Save" && save.description == "Saves it" && .Focusable in save.states, "a button")
	query := acc(tree, sk.find(ui, "query"))
	testing.expect(t, query.role == .Text_Field && query.name == "Query" && .Editable in query.states, "a labeled input")
	testing.expect_value(t, acc(tree, sk.find(ui, "hint")).name, "Hint only")
	agree := acc(tree, sk.find(ui, "agree"))
	testing.expect(t, agree.role == .Check_Box && agree.name == "Agree" && .Checked in agree.states, "a checked check box")
	volume := acc(tree, sk.find(ui, "volume"))
	testing.expect(t, volume.role == .Slider && volume.name == "Volume" && volume.range == {5, 0, 10} && volume.value == "5" && volume.step == 1, "a slider")
	color := acc(tree, sk.find(ui, "color"))
	testing.expect(t, color.role == .Combo_Box && color.value == "Blue" && .Expandable in color.states && .Expanded not_in color.states, "a closed combo box")
	testing.expect_value(t, acc(tree, sk.find(ui, "total")).name, "Total: 3")
	testing.expect(t, hello.bounds.w > 0 && hello.bounds.h > 0, "bounds are the visible part")
}

// Actions act as user input: the app gets its events.
@(test)
a11y_actions_act_as_input :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	mount_form(ui)
	save, agree, volume, query, color := sk.find(ui, "save"), sk.find(ui, "agree"), sk.find(ui, "volume"), sk.find(ui, "query"), sk.find(ui, "color")

	testing.expect(t, sk.a11y_do(ui, save, .Activate), "buttons activate")
	testing.expect(t, has_event(ui, .Action, save), "the app gets the button's action")
	testing.expect(t, sk.a11y_do(ui, agree, .Activate), "check boxes activate")
	testing.expect(t, !sk.checked(ui, agree) && has_event(ui, .Change, agree), "activating toggles it, with a Change event")
	testing.expect(t, sk.a11y_do(ui, volume, .Increment), "sliders step")
	testing.expect_value(t, sk.slider_value(ui, volume), 6)
	testing.expect(t, sk.a11y_set_value(ui, volume, 2), "sliders take a value")
	testing.expect_value(t, sk.slider_value(ui, volume), 2)
	testing.expect(t, sk.a11y_set_text(ui, query, "odin"), "fields take text")
	testing.expect(t, sk.get_text(ui, query) == "odin" && has_event(ui, .Change, query), "with a Change event")
	testing.expect(t, !sk.a11y_do(ui, sk.find(ui, "hello"), .Activate), "text does not activate")

	testing.expect(t, sk.a11y_do(ui, color, .Expand), "combo boxes open")
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	c := acc(tree, color)
	testing.expect(t, .Expanded in c.states, "open")
	// Its options are in the tree (in its popup); choose the first.
	first: sk.Node
	for a in tree do if a.role == .Option && a.name == "Red" do first = a.node
	testing.expect(t, sk.valid(ui, first), "the open combo box shows its options")
	testing.expect(t, sk.a11y_do(ui, first, .Activate), "options activate")
	sk.update(ui)
	testing.expect_value(t, sk.selected_index(ui, color), 0)
	testing.expect(t, .Expanded not_in acc(sk.accessibility_tree(ui), color).states, "choosing closes it")
}

// The diff names what changed between two trees.
@(test)
a11y_diff_reports_changes :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	mount_form(ui)
	before := sk.accessibility_tree(ui)
	hello, form := sk.find(ui, "hello"), sk.find(ui, "form")
	sk.set_text(ui, hello, "Bye")
	added := sk.add(ui, form, sk.text("New"))
	sk.focus(ui, sk.find(ui, "save"))
	sk.update(ui)
	after := sk.accessibility_tree(ui)
	changes := sk.a11y_diff(before, after)
	kinds :: proc(changes: []sk.A11y_Change, node: sk.Node) -> bit_set[sk.A11y_Change_Kind] {
		for c in changes do if c.node == node do return c.kinds
		return {}
	}
	testing.expect(t, .Name in kinds(changes, hello), "renamed")
	testing.expect(t, .Added in kinds(changes, added), "added")
	testing.expect(t, .Children in kinds(changes, form), "its parent's children changed")
	testing.expect(t, .States in kinds(changes, sk.find(ui, "save")), "focused")
	testing.expect_value(t, kinds(changes, sk.find(ui, "volume")), bit_set[sk.A11y_Change_Kind]{})
}
