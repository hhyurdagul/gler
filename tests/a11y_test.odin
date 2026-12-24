package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
Act :: enum {Save, Other}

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
	testing.expect(t, !sk.is_checked(ui, agree) && has_event(ui, .Change, agree), "activating toggles it, with a Change event")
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

// Setting a field's text replaces only what differs, so the caret stays
// where the edit was (at the editor's caret when given), and the text is
// cleaned as typed text is.
@(test)
a11y_set_text_edits_in_place :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input("hello world", id = "query"),
		sk.textarea(id = "notes"),
	}))
	sk.update(ui)
	query, notes := sk.find(ui, "query"), sk.find(ui, "notes")

	sk.set_selection(ui, query, 3, 3)
	testing.expect(t, sk.a11y_set_text(ui, query, "helo world"), "fields take text")
	anchor, caret := sk.selection(ui, query)
	testing.expect(t, sk.get_text(ui, query) == "helo world" && caret == 3 && anchor == 3, "the caret stays at the edit")
	// A soft keyboard's Backspace after "he": its caret says which l went.
	testing.expect(t, sk.a11y_set_text(ui, query, "hlo world", caret = 1), "fields take text and a caret")
	anchor, caret = sk.selection(ui, query)
	testing.expect(t, sk.get_text(ui, query) == "hlo world" && caret == 1 && anchor == 1, "the caret goes where the editor has it")
	testing.expect(t, has_event(ui, .Change, query), "with a Change event")
	testing.expect(t, sk.a11y_set_text(ui, query, "hlo, world", caret = 4), "an insertion")
	_, caret = sk.selection(ui, query)
	testing.expect_value(t, caret, 4)

	testing.expect(t, sk.a11y_set_text(ui, query, "a\nb\tc"), "line breaks and tabs")
	testing.expect_value(t, sk.get_text(ui, query), "abc")
	testing.expect(t, sk.a11y_set_text(ui, notes, "a\r\nb\tc"), "a textarea keeps line breaks")
	testing.expect_value(t, sk.get_text(ui, notes), "a\nbc")
}

// Bounds are where the node paints and hits: through CSS transforms and
// within its clip chain.
@(test)
a11y_bounds_follow_transforms :: proc(t: ^testing.T) {
	ui := new_ui(`
		#moved { width: 100px; transform: translateX(200px) }
		#box { width: 100px; height: 40px; overflow: hidden; transform: translateY(100px) }
	`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("Moved", Act.Save, id = "moved"),
		sk.col(id = "box", children = {sk.button("Inside", Act.Save, id = "inside"), sk.button("Below", Act.Save, id = "below")}),
	}))
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	moved := acc(tree, sk.find(ui, "moved"))
	testing.expect_value(t, moved.bounds.x, 200)
	testing.expect_value(t, moved.bounds.w, 100)
	center := [2]f32{moved.bounds.x + moved.bounds.w / 2, moved.bounds.y + moved.bounds.h / 2}
	hit, _ := sk.node_at(ui, center)
	testing.expect_value(t, hit, sk.find(ui, "moved"))
	box := acc(tree, sk.find(ui, "box"))
	testing.expect(t, box.bounds.y >= 100, "the container moved down")
	inside := acc(tree, sk.find(ui, "inside"))
	testing.expect(t, inside.bounds.y >= box.bounds.y && inside.bounds.y + inside.bounds.h <= box.bounds.y + box.bounds.h + 0.01, "inside its transformed clip")
	below := acc(tree, sk.find(ui, "below"))
	testing.expect(t, below.bounds.y + below.bounds.h <= box.bounds.y + box.bounds.h + 0.01, "cut by its transformed clip")
}

// The items of a disabled radio group or tabs are disabled: they cannot be
// chosen.
@(test)
a11y_disabled_group_disables_its_items :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.radio_group({"x", "y"}, id = "radios"),
		sk.tabs({"A", "B"}, id = "tabs"),
	}))
	radios, tabs := sk.find(ui, "radios"), sk.find(ui, "tabs")
	sk.set_disabled(ui, radios, true)
	sk.set_disabled(ui, tabs, true)
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	for a in tree {
		if a.role != .Radio_Button && a.role != .Tab do continue
		testing.expect(t, .Disabled in a.states, "items of a disabled group are disabled")
		testing.expect(t, .Activate not_in sk.a11y_actions_of(ui, a.node), "and cannot be chosen")
		testing.expect(t, !sk.a11y_do(ui, a.node, .Activate), "activating fails")
	}
	testing.expect_value(t, sk.selected_index(ui, radios), 0)
	testing.expect_value(t, sk.selected_index(ui, tabs), 0)
}

// A control can be named by another node's text.
@(test)
a11y_labelled_by_names_a_control :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.row(children = {sk.checkbox("", id = "done"), sk.text("Buy milk", id = "item")}),
		sk.row(children = {sk.col(id = "caption", children = {sk.text("Volume"), sk.text("(dB)")}), sk.slider(id = "volume")}),
	}))
	done, item, volume := sk.find(ui, "done"), sk.find(ui, "item"), sk.find(ui, "volume")
	sk.set_labelled_by(ui, done, item)
	sk.set_labelled_by(ui, volume, sk.find(ui, "caption"))
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	testing.expect_value(t, acc(tree, done).name, "Buy milk")
	testing.expect_value(t, acc(tree, done).labelled_by, item)
	testing.expect_value(t, acc(tree, volume).name, "Volume (dB)")

	sk.set_text(ui, item, "Buy bread")
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), done).name, "Buy bread")
	sk.set_label(ui, done, "Done")
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), done).name, "Done")
	testing.expect_value(t, sk.get_label(ui, done), "Done")
	sk.set_label(ui, done, "")
	testing.expect_value(t, sk.get_label(ui, done), "")
	sk.remove(ui, item)
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), done).name, "")
}

// While a modal dialog is open, everything outside it is inert.
@(test)
a11y_modal_makes_the_rest_inert :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "page", children = {sk.slider(id = "volume", label = "Volume"), sk.text("Hello", id = "hello")}))
	sk.mount(ui, sk.dialog(id = "dialog", children = {sk.button("OK", Act.Save, id = "ok")}))
	sk.update(ui)
	for a in sk.accessibility_tree(ui) do testing.expect(t, .Inert not_in a.states, "nothing is inert without a dialog")

	sk.open_dialog(ui, sk.find(ui, "dialog"))
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	testing.expect(t, .Inert not_in tree[0].states, "not the window")
	for id in ([]string{"page", "volume", "hello"}) do testing.expect(t, .Inert in acc(tree, sk.find(ui, id)).states, "outside the dialog")
	for id in ([]string{"dialog", "ok"}) do testing.expect(t, .Inert not_in acc(tree, sk.find(ui, id)).states, "the dialog")

	sk.close_dialog(ui, sk.find(ui, "dialog"))
	sk.update(ui)
	testing.expect(t, .Inert not_in acc(sk.accessibility_tree(ui), sk.find(ui, "volume")).states, "closed")
}

// Activating a clickable box through assistive technology presses the box
// itself, even when a control inside it covers the box's centre.
@(test)
a11y_activate_presses_the_named_box :: proc(t: ^testing.T) {
	ui := new_ui("#card { width: 200px; height: 40px } #inner { flex: 1 }")
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.clickable(sk.row(id = "card", children = {sk.button("Like", Act.Other, id = "inner")}), Act.Save),
	}))
	sk.update(ui)
	card, inner := sk.find(ui, "card"), sk.find(ui, "inner")
	r := sk.rect(ui, card)
	hit, _ := sk.node_at(ui, {r.x + r.w / 2, r.y + r.h / 2})
	testing.expect(t, hit == inner, "the button covers the card's centre")
	testing.expect(t, sk.a11y_do(ui, card, .Activate))
	events := without_focus(ui)
	testing.expect_value(t, len(events), 1)
	msg, ok := sk.action(events[0], Act)
	testing.expect(t, ok && msg == .Save && events[0].node == card, "the card reports its own action")

	// A card behind an open dialog is out of reach, as for a click.
	clear(&ui.events)
	sk.mount(ui, sk.dialog(id = "dialog", children = {sk.button("OK", Act.Other, id = "ok")}))
	sk.open_dialog(ui, sk.find(ui, "dialog"))
	testing.expect(t, !sk.a11y_do(ui, card, .Activate))
	testing.expect_value(t, len(without_focus(ui)), 0)
}

// Radio groups and tabs take the label, tooltip and disabled parameters of
// the other constructors.
@(test)
a11y_radio_group_and_tabs_take_label_tooltip_disabled :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.radio_group({"S", "M"}, id = "size", label = "Size", tooltip = "Pick one"),
		sk.tabs({"A", "B"}, {sk.text("a"), sk.text("b")}, id = "tabs", label = "Sections", tooltip = "Switch", disabled = true),
	}))
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	size, tabs := sk.find(ui, "size"), sk.find(ui, "tabs")
	testing.expect_value(t, acc(tree, size).name, "Size")
	testing.expect_value(t, acc(tree, size).description, "Pick one")
	testing.expect_value(t, sk.get_tooltip(ui, tabs), "Switch")
	testing.expect_value(t, acc(tree, tabs).name, "Sections")
	// ...and the tab list, the role assistive technology moves through.
	list := sk.children(ui, tabs)[0]
	testing.expect_value(t, acc(tree, list).role, sk.Role.Tab_List)
	testing.expect_value(t, acc(tree, list).name, "Sections")
	testing.expect(t, sk.is_disabled(ui, tabs))
	sk.set_selected(ui, tabs, 0)
	testing.expect_value(t, sk.click(ui, sk.children(ui, sk.children(ui, tabs)[0])[1]), sk.Click_Result.Disabled)
	testing.expect_value(t, sk.selected_index(ui, tabs), 0)
}

// A label can be set from a part of the node's own label (get_label's result
// borrows from the node): it is copied before the old one is freed.
@(test)
a11y_set_label_takes_part_of_its_own_label :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.slider(id = "volume")}))
	volume := sk.find(ui, "volume")
	sk.set_label(ui, volume, "Volume of the music player")
	sk.set_label(ui, volume, sk.get_label(ui, volume)[:6])
	testing.expect_value(t, sk.get_label(ui, volume), "Volume")
	sk.set_label(ui, volume, sk.get_label(ui, volume)[1:4])
	testing.expect_value(t, sk.get_label(ui, volume), "olu")
}

// While an open dropdown's keys move its highlight, the highlighted option
// is the selected one (what assistive technology follows); the combo box
// keeps its choice until Enter makes the highlight one.
@(test)
a11y_dropdown_highlight_is_the_selected_option :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.dropdown({"Red", "Green", "Blue"}, 0, id = "color", label = "Color")}))
	color := sk.find(ui, "color")
	testing.expect(t, sk.focus(ui, color))
	testing.expect(t, sk.a11y_do(ui, color, .Expand))
	selected :: proc(ui: ^sk.UI) -> (names: [dynamic]string) {
		names = make([dynamic]string, context.temp_allocator)
		for a in sk.accessibility_tree(ui) do if a.role == .Option && .Selected in a.states do append(&names, a.name)
		return
	}
	sk.update(ui)
	chosen := selected(ui)
	testing.expect_value(t, len(chosen), 1)
	testing.expect_value(t, chosen[0], "Red")

	sk.key_down(ui, .Down)
	sk.key_down(ui, .Down)
	sk.update(ui)
	chosen = selected(ui)
	if testing.expect_value(t, len(chosen), 1) do testing.expect_value(t, chosen[0], "Blue")
	testing.expect_value(t, acc(sk.accessibility_tree(ui), color).value, "Red")

	sk.key_down(ui, .Enter)
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), color).value, "Blue")
}

// Behind an open modal dialog, and hidden, a node takes no action from
// assistive technology: it does not list them, and `a11y_do`,
// `a11y_set_value` and `a11y_set_text` refuse.
@(test)
a11y_actions_refuse_inert_and_hidden_nodes :: proc(t: ^testing.T) {
	ui := new_ui(".off { visibility: hidden }")
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "page", children = {
		sk.slider(5, 0, 10, 1, id = "volume", label = "Volume"),
		sk.input("text", id = "query", label = "Query"),
		sk.dropdown({"Red", "Blue"}, 0, id = "color", label = "Color"),
		sk.button("Save", Act.Save, id = "save"),
		sk.input("shy", id = "shy", label = "Shy", class = "off"),
	}))
	sk.mount(ui, sk.dialog(id = "dialog", children = {sk.input("inside", id = "inside", label = "Inside")}))
	sk.update(ui)
	volume, query, color, save, shy, inside := sk.find(ui, "volume"), sk.find(ui, "query"), sk.find(ui, "color"), sk.find(ui, "save"), sk.find(ui, "shy"), sk.find(ui, "inside")

	// Hidden: out of the tree, and out of reach for a handle that still has it.
	testing.expect(t, !sk.a11y_set_text(ui, shy, "changed"), "a hidden field takes no text")
	testing.expect_value(t, sk.get_text(ui, shy), "shy")
	testing.expect_value(t, sk.a11y_actions_of(ui, shy), bit_set[sk.A11y_Action]{})

	sk.open_dialog(ui, sk.find(ui, "dialog"))
	sk.update(ui)
	for n in ([]sk.Node{volume, query, color, save}) {
		testing.expect_value(t, sk.a11y_actions_of(ui, n), bit_set[sk.A11y_Action]{})
		testing.expect(t, !sk.a11y_do(ui, n, .Focus), "no focus behind the dialog")
	}
	testing.expect(t, !sk.a11y_do(ui, volume, .Increment), "a slider behind the dialog does not step")
	testing.expect(t, !sk.a11y_set_value(ui, volume, 9), "nor take a value")
	testing.expect_value(t, sk.slider_value(ui, volume), 5)
	testing.expect(t, !sk.a11y_set_text(ui, query, "changed"), "a field behind it takes no text")
	testing.expect_value(t, sk.get_text(ui, query), "text")
	testing.expect(t, !sk.a11y_do(ui, color, .Expand), "a combo box behind it does not open")
	testing.expect(t, !sk.a11y_do(ui, save, .Activate), "a button behind it is not pressed")
	testing.expect_value(t, len(without_focus(ui)), 0)

	// The dialog's own take them.
	testing.expect(t, sk.a11y_set_text(ui, inside, "changed"), "the dialog's field takes text")
	testing.expect_value(t, sk.get_text(ui, inside), "changed")
}

// A descendant with a label of its own names the node that is labelled by
// its container with that label, not with its content; a control typed or
// slid in gives its value.
@(test)
a11y_labelled_by_uses_descendant_labels :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.row(id = "caption", children = {
			sk.text("Volume"),
			sk.button("x", Act.Other, id = "mute"),
			sk.input("level", id = "typed", label = "Typed"),
		}),
		sk.slider(id = "slider"),
	}))
	sk.set_label(ui, sk.find(ui, "mute"), "Mute")
	sk.set_labelled_by(ui, sk.find(ui, "slider"), sk.find(ui, "caption"))
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), sk.find(ui, "slider")).name, "Volume Mute level")
}

// A tooltip set or cleared on a node nobody hovers is its accessible
// description: the change makes a frame, which is when the platform
// backends publish the tree again (they skip frames already published).
@(test)
a_tooltip_change_alone_is_published :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	b := sk.mount(ui, sk.button("Save", Msg.Inc, id = "save"))
	sk.update(ui)
	for text in ([]string{"Save the file", ""}) {
		frame := ui.frame
		sk.set_tooltip(ui, b, text)
		sk.update(ui)
		testing.expectf(t, ui.frame > frame, "setting the tooltip to %q made no frame to publish", text)
		desc := ""
		for a in sk.accessibility_tree(ui) do if a.node == b do desc = a.description
		testing.expect_value(t, desc, text)
	}
}

// Switching tabs: the chosen tab is Selected; its panel, which shows, is
// neither Checked nor Selected.
@(test)
a11y_tab_panel_is_not_checked :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	tabs := sk.mount(ui, sk.tabs({"A", "B"}, {sk.text("a"), sk.text("b")}, id = "tabs"))
	sk.update(ui)
	for chosen in ([]int{0, 1}) {
		sk.set_selected(ui, tabs, chosen)
		sk.update(ui)
		tree := sk.accessibility_tree(ui)
		kids := sk.children(ui, tabs)
		tab_nodes := sk.children(ui, kids[0])
		for tab, k in tab_nodes {
			testing.expectf(t, (.Selected in acc(tree, tab).states) == (k == chosen), "chosen %d: tab %d states %v", chosen, k, acc(tree, tab).states)
		}
		panel := kids[1 + chosen]
		testing.expectf(t, acc(tree, panel).states & {.Checked, .Selected} == {}, "chosen %d: its panel is %v", chosen, acc(tree, panel).states)
	}
}

// An open dropdown's popup is a list box of options; the option the
// keyboard is on is Selected, and moves with Down before Enter chooses.
@(test)
a11y_open_dropdown_is_a_list_box :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	d := sk.mount(ui, sk.dropdown({"One", "Two", "Three"}, id = "d"))
	testing.expect(t, sk.focus(ui, d))
	sk.key_down(ui, .Space)
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	popup := sk.children(ui, d)[0]
	testing.expect_value(t, acc(tree, popup).role, sk.Role.List_Box)
	selected :: proc(ui: ^sk.UI, tree: []sk.Accessible, popup: sk.Node) -> int {
		for o, k in sk.children(ui, popup) do if .Selected in acc(tree, o).states do return k
		return -1
	}
	testing.expect_value(t, selected(ui, tree, popup), 0)
	sk.key_down(ui, .Down)
	sk.update(ui)
	testing.expect_value(t, selected(ui, sk.accessibility_tree(ui), popup), 1)
}

// Headings, landmarks and status messages are roles an app gives a col, row
// or text; a node of any other kind keeps its own.
@(test)
a11y_structure_roles :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "page", children = {
		sk.col(id = "nav", role = .Navigation, label = "Main menu", children = {sk.button("Home", Act.Save, id = "home")}),
		sk.heading("Title", id = "h1"),
		sk.heading("Odd", 0, id = "h0"),
		sk.text("Sub", id = "sub"),
		sk.row(id = "hrow", role = .Heading, children = {sk.text("Part "), sk.text("two")}),
		sk.col(id = "main", role = .Main, children = {sk.text("body", id = "body")}),
		sk.text("Saved", id = "saved", role = .Status),
		sk.text("Failed", id = "failed", role = .Alert),
		sk.col(id = "box", live = .Polite, children = {sk.text("count: 3", id = "count")}),
		sk.button("Go", Act.Save, id = "go"),
	}))
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	at :: proc(ui: ^sk.UI, tree: []sk.Accessible, id: string) -> ^sk.Accessible {return acc(tree, sk.find(ui, id))}

	nav := at(ui, tree, "nav")
	testing.expect(t, nav.role == .Navigation && nav.name == "Main menu", "a landmark is named by its label")
	testing.expect_value(t, at(ui, tree, "home").role, sk.Role.Button)
	h1 := at(ui, tree, "h1")
	testing.expect(t, h1.role == .Heading && h1.level == 1 && h1.name == "Title" && h1.text_name, "a heading's text names it")
	testing.expect_value(t, at(ui, tree, "h0").level, 2) // ARIA's default
	testing.expect_value(t, at(ui, tree, "sub").role, sk.Role.Label)
	hrow := at(ui, tree, "hrow")
	testing.expect(t, hrow.role == .Heading && hrow.name == "Part two" && !hrow.text_name, "a heading that holds texts is named by what they show")
	testing.expect_value(t, at(ui, tree, "main").role, sk.Role.Main)
	saved, failed := at(ui, tree, "saved"), at(ui, tree, "failed")
	testing.expect(t, saved.role == .Status && saved.live == .Polite && saved.name == "Saved", "a status is polite")
	testing.expect(t, failed.role == .Alert && failed.live == .Assertive, "an alert is assertive")
	testing.expect_value(t, at(ui, tree, "box").live, sk.Live.Polite)
	testing.expect_value(t, at(ui, tree, "count").live, sk.Live.Off)

	// After the fact.
	sub, go := sk.find(ui, "sub"), sk.find(ui, "go")
	sk.set_role(ui, sub, .Heading, 3)
	sk.set_role(ui, go, .Heading) // a button stays one
	sk.set_live(ui, sub, .Assertive)
	sk.update(ui)
	tree = sk.accessibility_tree(ui)
	testing.expect(t, acc(tree, sub).role == .Heading && acc(tree, sub).level == 3 && acc(tree, sub).live == .Assertive, "set_role and set_live")
	testing.expect_value(t, acc(tree, go).role, sk.Role.Button)
	sk.set_role(ui, sub, .None)
	sk.set_live(ui, sub, .Off)
	sk.update(ui)
	tree = sk.accessibility_tree(ui)
	testing.expect(t, acc(tree, sub).role == .Label && acc(tree, sub).level == 0 && acc(tree, sub).live == .Off, ".Window takes the kind's role back")

	// A clickable box is a button, not a heading.
	sk.mount(ui, sk.clickable(sk.row(id = "card", role = .Heading, children = {sk.text("Card")}), Act.Save))
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), sk.find(ui, "card")).role, sk.Role.Button)
}

// Invalid, required and busy are states an app sets on any node, with the
// constructor or after.
@(test)
a11y_validation_states :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input("", id = "email", label = "Email", required = true, invalid = true),
		sk.textarea(id = "notes", label = "Notes", required = true),
		sk.dropdown({"a", "b"}, id = "kind", label = "Kind", invalid = true),
		sk.col(id = "results", children = {sk.text("x")}),
	}))
	sk.update(ui)
	email, notes, kind, results := sk.find(ui, "email"), sk.find(ui, "notes"), sk.find(ui, "kind"), sk.find(ui, "results")
	states :: proc(ui: ^sk.UI, n: sk.Node) -> sk.A11y_States {return acc(sk.accessibility_tree(ui), n).states & {.Invalid, .Required, .Busy}}
	testing.expect_value(t, states(ui, email), sk.A11y_States{.Invalid, .Required})
	testing.expect_value(t, states(ui, notes), sk.A11y_States{.Required})
	testing.expect_value(t, states(ui, kind), sk.A11y_States{.Invalid})
	testing.expect_value(t, states(ui, results), sk.A11y_States{})

	sk.set_invalid(ui, email, false)
	sk.set_required(ui, notes, false)
	sk.set_invalid(ui, notes, true)
	sk.set_busy(ui, results, true)
	sk.update(ui)
	testing.expect_value(t, states(ui, email), sk.A11y_States{.Required})
	testing.expect_value(t, states(ui, notes), sk.A11y_States{.Invalid})
	testing.expect_value(t, states(ui, results), sk.A11y_States{.Busy})
	sk.set_busy(ui, results, false)
	sk.update(ui)
	testing.expect_value(t, states(ui, results), sk.A11y_States{})
}

// An announcement is a frame for the backends to publish, and keeps its
// order; with nobody taking them the queue keeps the newest.
@(test)
a11y_announcements_queue :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.text("x"))
	sk.update(ui)
	frame := ui.frame
	sk.announce(ui, "Saved")
	sk.announce(ui, "Disk full", .Assertive)
	sk.announce(ui, "")
	sk.update(ui)
	testing.expect(t, ui.frame > frame, "an announcement makes a frame")
	if testing.expect_value(t, len(ui.a11y_announcements), 2) {
		testing.expect(t, ui.a11y_announcements[0].text == "Saved" && ui.a11y_announcements[0].live == .Polite, "polite by default")
		testing.expect(t, ui.a11y_announcements[1].text == "Disk full" && ui.a11y_announcements[1].live == .Assertive, "assertive on request")
	}
	for k in 0 ..< 30 do sk.announce(ui, fmt.tprintf("n%d", k))
	if testing.expect_value(t, len(ui.a11y_announcements), 16) {
		testing.expect_value(t, ui.a11y_announcements[0].text, "n14")
		testing.expect_value(t, ui.a11y_announcements[15].text, "n29")
	}
}

// A group with nothing in it, no name and nothing to say (a spacer, a bar of
// an animated chart) is not in the tree; one that holds only such groups is
// not either; one with a name or a live region is.
@(test)
a11y_leaves_out_empty_groups :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "page", children = {
		sk.col(id = "spacer"),
		sk.col(id = "holder", children = {sk.row(id = "inner")}),
		sk.col(id = "named", label = "Divider"),
		sk.col(id = "region", live = .Polite),
		sk.col(id = "full", children = {sk.text("a", id = "a")}),
		sk.col(id = "busy"),
	}))
	sk.set_busy(ui, sk.find(ui, "busy"), true)
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	for id in ([]string{"spacer", "holder", "inner"}) do testing.expectf(t, acc(tree, sk.find(ui, id)) == nil, "%s is left out", id)
	for id in ([]string{"named", "region", "full", "a", "busy"}) do testing.expectf(t, acc(tree, sk.find(ui, id)) != nil, "%s stays", id)
	testing.expect_value(t, len(acc(tree, sk.find(ui, "page")).children), 4)
}

// A recycling list's rows keep their nodes and take other content: the tree
// names each row's content as it is now, one list item per row in view.
@(test)
a11y_recycled_rows_are_named_by_their_content :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(100_000, 30, id = "log", options = {.Recycle}))
	fill :: proc(ui: ^sk.UI) {
		for ev in sk.poll(ui) {
			if ev.kind != .Fill do continue
			kids := sk.children(ui, ev.node)
			if len(kids) > 0 {
				sk.set_text(ui, kids[0], fmt.tprintf("Item %d", ev.index))
			} else {
				sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
			}
		}
		clear(&ui.events)
	}
	sk.update(ui)
	fill(ui)
	sk.update(ui)
	for turn in 0 ..< 40 {
		tree := sk.accessibility_tree(ui)
		rows := 0
		for row in sk.children(ui, log) {
			idx, _ := sk.list_row(ui, row)
			a := acc(tree, row)
			if !testing.expectf(t, a != nil && a.role == .List_Item, "turn %d: row %d is a list item", turn, idx) do continue
			rows += 1
			if testing.expect_value(t, len(a.children), 1) do testing.expect_value(t, tree[a.children[0]].name, fmt.tprintf("Item %d", idx))
		}
		testing.expect(t, rows >= 9, "the rows in view")
		sk.pointer_wheel(ui, {150, 150}, {0, 70})
		fill(ui)
		sk.update(ui)
	}
}

// A field's help text describes it (instead of its tooltip) and follows its
// text; a number field is a spin button that is still edited as text.
@(test)
a11y_described_by_and_spin_button :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input("3", id = "count", label = "Copies", tooltip = "Tip", described_by = "help", role = .Spin_Button),
		sk.text("1 to 9", id = "help"),
		sk.row(id = "box", role = .Spin_Button, label = "Zoom", children = {sk.button("-", Act.Save)}),
	}))
	count, help, box := sk.find(ui, "count"), sk.find(ui, "help"), sk.find(ui, "box")
	sk.set_range_value(ui, count, 3, 1, 9)
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	a := acc(tree, count)
	testing.expect_value(t, a.role, sk.Role.Spin_Button)
	testing.expect_value(t, a.description, "1 to 9")
	testing.expect_value(t, a.range, [3]f64{3, 1, 9})
	testing.expect(t, a.value == "3" && .Editable in a.states && a.name == "Copies")
	testing.expect_value(t, acc(tree, box).role, sk.Role.Spin_Button)
	testing.expect(t, strings.contains(sk.snapshot_text(ui, context.temp_allocator), "role=spin-button value=3 min=1 max=9"))

	sk.set_text(ui, help, "Too many")
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), count).description, "Too many")
	sk.remove(ui, help)
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), count).description, "Tip")
	sk.set_described_by(ui, count, box)
	sk.set_described_by(ui, count, {})
	testing.expect(t, sk.focus(ui, count) && sk.text_input(ui, "4"))
	testing.expect_value(t, sk.get_text(ui, count), "34")
}

// The roles a UI kit gives its boxes, a progress bar's value (none:
// indeterminate) and the expanded and selected states it sets: in the tree,
// after changes, and in `tree`'s lines.
@(test)
a11y_kit_widgets :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "files", role = .Tree, label = "Files", children = {
			sk.clickable(sk.row(id = "src", role = .Tree_Item, children = {sk.text("src")}), Act.Save),
			sk.col(id = "docs", role = .Tree_Item, children = {sk.text("docs")}),
		}),
		sk.col(id = "upload", role = .Progress_Bar, label = "Upload"),
		sk.col(id = "wait", role = .Progress_Bar, label = "Waiting"),
		sk.col(id = "grid", role = .Table, label = "People", children = {
			sk.row(id = "head", role = .Table_Row, children = {sk.col(id = "name", role = .Column_Header, children = {sk.text("Name")})}),
			sk.row(id = "r1", role = .Table_Row, children = {sk.text("Ada", id = "c1", role = .Cell)}),
		}),
		sk.row(id = "tools", role = .Toolbar, label = "Tools", children = {sk.button("Bold", Act.Save, id = "bold")}),
		sk.col(id = "quote", role = .Block_Quote, children = {sk.col(id = "points", role = .List, children = {sk.row(id = "point", role = .List_Item, children = {sk.text("One")})})}),
		sk.clickable(sk.row(id = "card", role = .Toolbar, children = {sk.text("Card")}), Act.Save),
	}))
	src, docs, upload, r1 := sk.find(ui, "src"), sk.find(ui, "docs"), sk.find(ui, "upload"), sk.find(ui, "r1")
	sk.set_role(ui, src, .Tree_Item, 1)
	sk.set_expanded(ui, src, true)
	sk.set_item_selected(ui, src, true)
	sk.set_expanded(ui, docs, false)
	sk.set_range_value(ui, upload, 40)
	sk.update(ui)
	tree := sk.accessibility_tree(ui)
	at :: proc(ui: ^sk.UI, tree: []sk.Accessible, id: string) -> ^sk.Accessible {return acc(tree, sk.find(ui, id))}

	Want :: struct {
		id:   string,
		role: sk.Role,
	}
	roles := [?]Want{{"files", .Tree}, {"src", .Tree_Item}, {"docs", .Tree_Item}, {"upload", .Progress_Bar}, {"grid", .Table}, {"head", .Table_Row}, {"name", .Column_Header}, {"c1", .Cell}, {"tools", .Toolbar}, {"quote", .Block_Quote}, {"points", .List}, {"point", .List_Item}, {"card", .Button}}
	for w in roles do testing.expectf(t, at(ui, tree, w.id) != nil && at(ui, tree, w.id).role == w.role, "%s is a %v", w.id, w.role)
	s := at(ui, tree, "src")
	testing.expect(t, s.name == "src" && s.level == 1, "a clickable tree item is named by what it shows, with its level")
	testing.expect_value(t, s.states & {.Expandable, .Expanded, .Selected}, sk.A11y_States{.Expandable, .Expanded, .Selected})
	testing.expect(t, .Activate in sk.a11y_actions_of(ui, src), "and still activates")
	d := at(ui, tree, "docs")
	testing.expect(t, d.name == "docs" && d.level == 0, "a col tree item is named by what it shows")
	testing.expect_value(t, d.states & {.Expandable, .Expanded, .Selected}, sk.A11y_States{.Expandable})
	testing.expect_value(t, at(ui, tree, "name").name, "Name")
	testing.expect_value(t, at(ui, tree, "c1").name, "Ada")
	u := at(ui, tree, "upload")
	testing.expect(t, u.range == {40, 0, 100} && .Indeterminate not_in u.states, "a progress bar's value")
	w := at(ui, tree, "wait")
	testing.expect(t, w != nil && .Indeterminate in w.states, "a progress bar without a value is indeterminate")

	text := sk.snapshot_text(ui, context.temp_allocator)
	for line in ([]string{"role=tree-item level=1 expanded selected", "role=tree-item collapsed", "role=progress-bar value=40 min=0 max=100", "role=progress-bar indeterminate", "role=column-header", "role=toolbar"}) {
		testing.expectf(t, strings.contains(text, line), "tree shows %q", line)
	}
	testing.expect(t, !strings.contains(text, "#card role="), "a clickable box given a toolbar's role stays a button and shows none")

	// Changes: collapsed, unselected, not expandable, a new value, then
	// indeterminate again; a row selected.
	sk.set_expanded(ui, src, false)
	sk.set_item_selected(ui, src, false)
	sk.set_expanded(ui, docs, nil)
	sk.set_range_value(ui, upload, 250, 0, 200) // clamped
	sk.set_item_selected(ui, r1, true)
	sk.update(ui)
	tree = sk.accessibility_tree(ui)
	testing.expect_value(t, at(ui, tree, "src").states & {.Expandable, .Expanded, .Selected}, sk.A11y_States{.Expandable})
	testing.expect_value(t, at(ui, tree, "docs").states & {.Expandable, .Expanded}, sk.A11y_States{})
	testing.expect_value(t, at(ui, tree, "upload").range, [3]f64{200, 0, 200})
	testing.expect(t, .Selected in at(ui, tree, "r1").states, "a selected row")
	text = sk.snapshot_text(ui, context.temp_allocator)
	testing.expect(t, strings.contains(text, "role=tree-item level=1 collapsed") && !strings.contains(text, "collapsed selected") && strings.contains(text, "value=200 min=0 max=200"), "tree follows")
	sk.set_range_value(ui, upload, nil)
	sk.update(ui)
	testing.expect(t, .Indeterminate in at(ui, sk.accessibility_tree(ui), "upload").states, "nil: indeterminate again")
}

// A palette's or combo box's current row, while the focus stays in the
// field: the field names it, and `tree` shows it.
@(test)
a11y_active_row_of_a_focused_field :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input(id = "find", label = "Find"),
		sk.col(id = "rows", role = .List, children = {sk.text("One", id = "one", role = .List_Item), sk.text("Two", id = "two", role = .List_Item)}),
	}))
	find, one, two := sk.find(ui, "find"), sk.find(ui, "one"), sk.find(ui, "two")
	sk.focus(ui, find)
	sk.set_active_row(ui, find, one)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), find).active, one)
	testing.expect(t, strings.contains(sk.snapshot_text(ui, context.temp_allocator), "active=#one"), "tree shows the active row")
	sk.set_active_row(ui, find, two)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), find).active, two)
	// A row that hides or goes is nobody's place.
	sk.set_class(ui, two, "gone", true)
	sk.add_stylesheet(ui, "t.css", ".gone { display: none }")
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), find).active, sk.Node{})
	sk.set_active_row(ui, find, one)
	sk.remove(ui, one)
	sk.update(ui)
	testing.expect_value(t, acc(sk.accessibility_tree(ui), find).active, sk.Node{})
	testing.expect(t, !strings.contains(sk.snapshot_text(ui, context.temp_allocator), "active="))
}

// A splitter: a thin clickable box with a value. `check` measures it along
// its length, and still finds one too short to grab.
@(test)
a11y_splitter_is_a_thin_target :: proc(t: ^testing.T) {
	ui := new_ui(".split { width: 6px; height: 200px } #short { height: 10px }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(children = {
		sk.clickable(sk.col(id = "divide", class = "split", role = .Splitter, label = "Sidebar"), Act.Save),
		sk.clickable(sk.col(id = "short", class = "split", role = .Splitter, label = "Short"), Act.Save),
		sk.clickable(sk.col(id = "thin", class = "split", label = "Thin"), Act.Save),
	}))
	divide := sk.find(ui, "divide")
	sk.set_range_value(ui, divide, 240, 200, 480)
	a := acc(sk.accessibility_tree(ui), divide)
	testing.expect_value(t, a.role, sk.Role.Splitter)
	testing.expect_value(t, a.range, [3]f64{240, 200, 480})
	testing.expect(t, strings.contains(sk.snapshot_text(ui, context.temp_allocator), "role=splitter value=240 min=200 max=480"))
	small := make(map[string]bool, context.temp_allocator)
	for issue in sk.check_usability(ui, {}, {}, context.temp_allocator) do if issue.kind == .Small_Target do small[sk.node_id(ui, issue.node)] = true
	testing.expect(t, "divide" not_in small && "short" in small && "thin" in small, fmt.tprint(small))
}
