package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
SIZES := []string{"Small", "Medium", "Large"}

@(test)
radio_group_by_mouse_keyboard_and_command :: proc(t: ^testing.T) {
	commands := `
expect #size "Medium"
expect "#size radio:checked" "Medium"
click "#size/radio[2]"
expect #size "Large"
key down
expect #size "Small"
key up
expect #size "Large"
key tab
expect #after:focus
key shift+tab
expect "#size radio:focus" "Large"
choose #size "Medium"
expect "#size radio:focus" "Medium"
choose #size "Huge"
`
	ui := gler.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "size.txt", commands = commands})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("Before", Msg.Inc, id = "before"),
		gler.radio_group(SIZES, selected = 1, id = "size"),
		gler.button("After", Msg.Inc, id = "after"),
		gler.radio_group(SIZES, id = "off", disabled = true),
	}))
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	changes := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Change && ev.node == gler.find(ui, "size") do changes += 1
	testing.expect_value(t, gler.run_failure(ui), `size.txt:16: choose #size "Huge": #size has no option "Huge" (options: ["Small", "Medium", "Large"])`)
	// click, down (wrapping to Small), up (back to Large), choose Medium.
	testing.expect_value(t, changes, 4)
	testing.expect_value(t, gler.selected_index(ui, gler.find(ui, "size")), 1)

	// Disabled: nothing chosen by clicks or the command.
	off := gler.find(ui, "off")
	r := gler.rect(ui, gler.children(ui, off)[0])
	gler.pointer_down(ui, {r.x + 5, r.y + r.h / 2})
	gler.pointer_up(ui, {r.x + 5, r.y + r.h / 2})
	testing.expect_value(t, gler.selected_index(ui, off), 0)
	testing.expect_value(t, len(without_focus(ui)), 0)

	// The app clears it; the tree shows the group's choice and the checked radio.
	size := gler.find(ui, "size")
	gler.set_selected_index(ui, size, -1)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `radio-group #size "" [`) && !strings.contains(tree, `"Medium" checked`), "tree:\n%s", tree)
	gler.set_selected_index(ui, size, 0)
	tree = gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `radio-group #size "Small"`) && strings.contains(tree, `"Small" checked`), "tree:\n%s", tree)
}

@(test)
default_radios_are_a_24px_target :: proc(t: ^testing.T) {
	ui := gler.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.radio_group(SIZES, selected = 1, id = "size")}))
	issues := gler.check_usability(ui, gler.find(ui, "size"), allocator = context.temp_allocator)
	for issue in issues do testing.expect_value(t, issue.kind != .Small_Target, true)
	for r in gler.children(ui, gler.find(ui, "size")) do testing.expect(t, gler.rect(ui, r).h >= 24, "radio is shorter than 24px")
}

@(test)
tabs_show_the_chosen_panel :: proc(t: ^testing.T) {
	commands := `
expect #settings "General"
click "#settings/tab-list[0]/tab[1]"
expect #settings "Advanced"
expect "tab:checked" "Advanced"
key left
expect #settings "General"
key end
expect #settings "About"
key home enter
expect #settings "General"
choose #settings "About"
expect #settings "About"
`
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "tabs.txt", commands = commands})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.tabs({"General", "Advanced", "About"}, {
			gler.text("General settings", id = "general"),
			gler.text("Advanced settings", id = "advanced"),
			gler.text("About Gler", id = "about"),
		}, id = "settings"),
	}))
	changes := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, gler.run_failure(ui), "")
	// click, left, end, home, choose: Enter on the chosen tab changes nothing.
	testing.expect_value(t, changes, 5)

	// One Tab stop for the whole tab list: the chosen tab.
	settings := gler.find(ui, "settings")
	gler.blur(ui)
	gler.key_down(ui, .Tab)
	f, _ := gler.focused(ui)
	testing.expect_value(t, gler.get_text(ui, f), "About")

	gler.set_selected_index(ui, settings, 1)
	testing.expect_value(t, len(without_focus(ui)), 0)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `tab[1] "Advanced" hover checked`) && strings.contains(tree, `text #about "About Gler" hidden`), "tree:\n%s", tree)
}

// Disabling a group after it is built disables its items, as building it
// disabled does: they match :disabled and take no focus; enabling it brings
// them back.
@(test)
set_disabled_on_a_group_reaches_its_items :: proc(t: ^testing.T) {
	ui := new_ui(`radio:disabled, tab:disabled { color: #ff0000 }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.radio_group(SIZES, id = "size"),
		gler.tabs({"A", "B"}, id = "tabs"),
	}))
	size, tabs := gler.find(ui, "size"), gler.find(ui, "tabs")
	radio := gler.children(ui, size)[0]
	tab := gler.children(ui, gler.children(ui, tabs)[0])[1]
	red := [4]u8{255, 0, 0, 255}
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, radio).color != red && gler.computed_style(ui, tab).color != red)

	gler.set_disabled(ui, size, true)
	gler.set_disabled(ui, tabs, true)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, radio).color, red)
	testing.expect_value(t, gler.computed_style(ui, tab).color, red)
	testing.expect(t, gler.is_disabled(ui, radio) && gler.is_disabled(ui, tab))
	testing.expect(t, !gler.focus(ui, radio), "a disabled group's radio takes no focus")

	gler.set_disabled(ui, size, false)
	gler.set_disabled(ui, tabs, false)
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, radio).color != red && gler.computed_style(ui, tab).color != red)
	testing.expect(t, !gler.is_disabled(ui, radio) && !gler.is_disabled(ui, tab))
}

// A group with no options chooses nothing: a radio group says -1 (as when
// the app clears it), and keys and clicks on it change nothing.
@(test)
empty_choice_groups_choose_nothing :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.radio_group({}, id = "radios"), gler.tabs({}, id = "tabs"), gler.button("B", Msg.Inc, id = "b")}))
	radios := gler.find(ui, "radios")
	testing.expect_value(t, gler.selected_index(ui, radios), -1)
	gler.set_selected_index(ui, radios, 0)
	testing.expect_value(t, gler.selected_index(ui, radios), -1)
	gler.set_disabled(ui, radios, true)
	gler.set_disabled(ui, radios, false)
	testing.expect_value(t, gler.get_text(ui, radios), "")
	testing.expect_value(t, len(gler.poll(ui)), 0)
}

// The app choosing another radio of the group the focused one is in: Tab
// and Shift+Tab still leave the group to the controls before and after it,
// also from an item focused directly that is not the chosen one.
@(test)
tab_leaves_a_group_after_a_programmatic_choice :: proc(t: ^testing.T) {
	for backwards in ([]bool{false, true}) {
		ui := new_ui()
		gler.mount(ui, gler.col(children = {
			gler.button("Before", Msg.Inc, id = "before"),
			gler.radio_group(SIZES, id = "size"),
			gler.button("After", Msg.Inc, id = "after"),
		}))
		size := gler.find(ui, "size")
		gler.update(ui)
		radios := gler.children(ui, size)
		testing.expect(t, gler.focus(ui, radios[0]))
		gler.set_selected_index(ui, size, 2)
		gler.key_down(ui, .Tab, {.Shift} if backwards else {})
		f, _ := gler.focused(ui)
		want := "before" if backwards else "after"
		testing.expectf(t, gler.node_id(ui, f) == want, "backwards %v: focus on %q, not #%s", backwards, gler.node_id(ui, f), want)

		// An item focused directly that is not the chosen one.
		radios = gler.children(ui, size)
		testing.expect(t, gler.focus(ui, radios[1]))
		gler.key_down(ui, .Tab, {.Shift} if backwards else {})
		f, _ = gler.focused(ui)
		testing.expectf(t, gler.node_id(ui, f) == want, "backwards %v, direct focus: focus on %q, not #%s", backwards, gler.node_id(ui, f), want)
		gler.destroy(ui)
	}
}

// The arrow keys go the way layout put the items: from the right in
// right-to-left text, up and down in a column of tabs.
@(test)
choice_keys_follow_the_layout :: proc(t: ^testing.T) {
	ui := new_ui(".rtl { direction: rtl } #side tab-list { flex-direction: column }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.tabs({"A", "B", "C"}, id = "tabs", class = "rtl"),
		gler.radio_group({"A", "B", "C"}, id = "radios", class = "rtl"),
		gler.tabs({"A", "B", "C"}, id = "side"),
	}))
	steps := []struct {
		id:   string,
		key:  gler.Key,
		want: string,
	}{
		{"tabs", .Left, "B"}, {"tabs", .Right, "A"}, {"tabs", .Down, "A"},
		{"radios", .Right, "C"}, {"radios", .Down, "A"}, {"radios", .Left, "B"},
		{"side", .Down, "B"}, {"side", .Right, "B"}, {"side", .Up, "A"},
	}
	for s, k in steps {
		if k % 3 == 0 {
			first, _ := gler.find_all(ui, fmt.tprintf("#%s :checked", s.id))
			gler.focus(ui, first[0])
		}
		gler.key_down(ui, s.key)
		got := gler.get_text(ui, gler.find(ui, s.id))
		testing.expectf(t, got == s.want, "#%s %v: %q, want %q", s.id, s.key, got, s.want)
	}
}

// New options start enabled, as built ones do: an item kept for the option at
// its place does not stay disabled as the one before was.
@(test)
new_options_of_a_group_are_enabled :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	group := gler.mount(ui, gler.radio_group({"A", "B", "C"}))
	gler.set_option_disabled(ui, group, 1, true)
	gler.set_options(ui, group, {"X", "Y", "Z"}, 0)
	gler.update(ui)
	testing.expect(t, !gler.is_disabled(ui, gler.children(ui, group)[1]))
	gler.focus(ui, gler.children(ui, group)[0])
	gler.key_down(ui, .Down)
	testing.expect_value(t, gler.get_text(ui, group), "Y")
}

// `:disabled` matches a box the app disables inside a disabled one at once, and
// no longer when it enables it again.
@(test)
a_box_disabled_in_a_disabled_box_restyles :: proc(t: ^testing.T) {
	ui := new_ui(`:disabled { opacity: 0.5 }`)
	defer gler.destroy(ui)
	outer, inner: gler.Node
	gler.mount(ui, gler.col(ref = &outer, children = {gler.col(ref = &inner, children = {gler.button("x", Msg.Inc)})}))
	gler.set_disabled(ui, outer, true)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, inner).opacity, 1)
	gler.set_disabled(ui, inner, true)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, inner).opacity, 0.5)
	gler.set_disabled(ui, inner, false)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, inner).opacity, 1)
}
