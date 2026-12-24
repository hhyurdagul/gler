package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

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
	ui := sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "size.txt", commands = commands})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("Before", Msg.Inc, id = "before"),
		sk.radio_group(SIZES, selected = 1, id = "size"),
		sk.button("After", Msg.Inc, id = "after"),
		sk.radio_group(SIZES, id = "off", disabled = true),
	}))
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	changes := 0
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Change && ev.node == sk.find(ui, "size") do changes += 1
	testing.expect_value(t, sk.run_failure(ui), `size.txt:16: choose #size "Huge": #size has no option "Huge" (options: ["Small", "Medium", "Large"])`)
	// click, down (wrapping to Small), up (back to Large), choose Medium.
	testing.expect_value(t, changes, 4)
	testing.expect_value(t, sk.selected_index(ui, sk.find(ui, "size")), 1)

	// Disabled: nothing chosen by clicks or the command.
	off := sk.find(ui, "off")
	r := sk.rect(ui, sk.children(ui, off)[0])
	sk.pointer_down(ui, {r.x + 5, r.y + r.h / 2})
	sk.pointer_up(ui, {r.x + 5, r.y + r.h / 2})
	testing.expect_value(t, sk.selected_index(ui, off), 0)
	testing.expect_value(t, len(without_focus(ui)), 0)

	// The app clears it; the tree shows the group's choice and the checked radio.
	size := sk.find(ui, "size")
	sk.set_selected_index(ui, size, -1)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `radio-group #size "" [`) && !strings.contains(tree, `"Medium" checked`), "tree:\n%s", tree)
	sk.set_selected_index(ui, size, 0)
	tree = sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `radio-group #size "Small"`) && strings.contains(tree, `"Small" checked`), "tree:\n%s", tree)
}

@(test)
default_radios_are_a_24px_target :: proc(t: ^testing.T) {
	ui := sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.radio_group(SIZES, selected = 1, id = "size")}))
	issues := sk.check_usability(ui, sk.find(ui, "size"), allocator = context.temp_allocator)
	for issue in issues do testing.expect_value(t, issue.kind != .Small_Target, true)
	for r in sk.children(ui, sk.find(ui, "size")) do testing.expect(t, sk.rect(ui, r).h >= 24, "radio is shorter than 24px")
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
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "tabs.txt", commands = commands})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.tabs({"General", "Advanced", "About"}, {
			sk.text("General settings", id = "general"),
			sk.text("Advanced settings", id = "advanced"),
			sk.text("About Skald", id = "about"),
		}, id = "settings"),
	}))
	changes := 0
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, sk.run_failure(ui), "")
	// click, left, end, home, choose: Enter on the chosen tab changes nothing.
	testing.expect_value(t, changes, 5)

	// One Tab stop for the whole tab list: the chosen tab.
	settings := sk.find(ui, "settings")
	sk.blur(ui)
	sk.key_down(ui, .Tab)
	f, _ := sk.focused(ui)
	testing.expect_value(t, sk.get_text(ui, f), "About")

	sk.set_selected_index(ui, settings, 1)
	testing.expect_value(t, len(without_focus(ui)), 0)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `tab[1] "Advanced" hover checked`) && strings.contains(tree, `text #about "About Skald" hidden`), "tree:\n%s", tree)
}

// Disabling a group after it is built disables its items, as building it
// disabled does: they match :disabled and take no focus; enabling it brings
// them back.
@(test)
set_disabled_on_a_group_reaches_its_items :: proc(t: ^testing.T) {
	ui := new_ui(`radio:disabled, tab:disabled { color: #ff0000 }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.radio_group(SIZES, id = "size"),
		sk.tabs({"A", "B"}, id = "tabs"),
	}))
	size, tabs := sk.find(ui, "size"), sk.find(ui, "tabs")
	radio := sk.children(ui, size)[0]
	tab := sk.children(ui, sk.children(ui, tabs)[0])[1]
	red := [4]u8{255, 0, 0, 255}
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, radio).color != red && sk.computed_style(ui, tab).color != red)

	sk.set_disabled(ui, size, true)
	sk.set_disabled(ui, tabs, true)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, radio).color, red)
	testing.expect_value(t, sk.computed_style(ui, tab).color, red)
	testing.expect(t, sk.is_disabled(ui, radio) && sk.is_disabled(ui, tab))
	testing.expect(t, !sk.focus(ui, radio), "a disabled group's radio takes no focus")

	sk.set_disabled(ui, size, false)
	sk.set_disabled(ui, tabs, false)
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, radio).color != red && sk.computed_style(ui, tab).color != red)
	testing.expect(t, !sk.is_disabled(ui, radio) && !sk.is_disabled(ui, tab))
}

// A group with no options chooses nothing: a radio group says -1 (as when
// the app clears it), and keys and clicks on it change nothing.
@(test)
empty_choice_groups_choose_nothing :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.radio_group({}, id = "radios"), sk.tabs({}, id = "tabs"), sk.button("B", Msg.Inc, id = "b")}))
	radios := sk.find(ui, "radios")
	testing.expect_value(t, sk.selected_index(ui, radios), -1)
	sk.set_selected_index(ui, radios, 0)
	testing.expect_value(t, sk.selected_index(ui, radios), -1)
	sk.set_disabled(ui, radios, true)
	sk.set_disabled(ui, radios, false)
	testing.expect_value(t, sk.get_text(ui, radios), "")
	testing.expect_value(t, len(sk.poll(ui)), 0)
}

// The app choosing another radio of the group the focused one is in: Tab
// and Shift+Tab still leave the group to the controls before and after it,
// also from an item focused directly that is not the chosen one.
@(test)
tab_leaves_a_group_after_a_programmatic_choice :: proc(t: ^testing.T) {
	for backwards in ([]bool{false, true}) {
		ui := new_ui()
		sk.mount(ui, sk.col(children = {
			sk.button("Before", Msg.Inc, id = "before"),
			sk.radio_group(SIZES, id = "size"),
			sk.button("After", Msg.Inc, id = "after"),
		}))
		size := sk.find(ui, "size")
		sk.update(ui)
		radios := sk.children(ui, size)
		testing.expect(t, sk.focus(ui, radios[0]))
		sk.set_selected_index(ui, size, 2)
		sk.key_down(ui, .Tab, {.Shift} if backwards else {})
		f, _ := sk.focused(ui)
		want := "before" if backwards else "after"
		testing.expectf(t, sk.node_id(ui, f) == want, "backwards %v: focus on %q, not #%s", backwards, sk.node_id(ui, f), want)

		// An item focused directly that is not the chosen one.
		radios = sk.children(ui, size)
		testing.expect(t, sk.focus(ui, radios[1]))
		sk.key_down(ui, .Tab, {.Shift} if backwards else {})
		f, _ = sk.focused(ui)
		testing.expectf(t, sk.node_id(ui, f) == want, "backwards %v, direct focus: focus on %q, not #%s", backwards, sk.node_id(ui, f), want)
		sk.destroy(ui)
	}
}
