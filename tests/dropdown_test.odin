package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
LANGS := []string{"English", "Deutsch", "Français", "Türkçe"}

@(test)
dropdown_by_mouse_keyboard_and_command :: proc(t: ^testing.T) {
	commands := `
expect #lang "English"
click #lang
expect "#lang .options"
click "#lang/col[0]/option[2]"
expect #lang "Français"
key down
expect #lang "Türkçe"
key space
expect "#lang option.highlight" "Türkçe"
key up up enter
expect #lang "Deutsch"
key space
key escape
click #lang
click #other
choose #lang "English"
expect #lang "English"
choose #lang "Klingon"
`
	ui := sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "lang.txt", commands = commands})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.dropdown(LANGS, id = "lang"), sk.button("Other", Msg.Inc, id = "other")}))
	changes := 0
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, sk.run_failure(ui), `lang.txt:19: choose #lang "Klingon": #lang has no option "Klingon" (options: ["English", "Deutsch", "Français", "Türkçe"])`)
	// click option, key down, key enter, choose: Escape and the outside click change nothing.
	testing.expect_value(t, changes, 4)
	testing.expect_value(t, sk.selected_index(ui, sk.find(ui, "lang")), 0)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, ".options"), "closed after the outside click:\n%s", tree)
}

@(test)
dropdown_popup_escapes_and_flips :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 60px; overflow: auto; margin-top: 150px; flex-shrink: 0 }
#spacer { height: 400px }
button { padding: 40px }
`, {300, 500})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "list", children = {sk.dropdown(LANGS, id = "lang")}),
		sk.col(id = "spacer"),
	}))
	lang := sk.find(ui, "lang")
	testing.expect_value(t, sk.click(ui, lang), sk.Click_Result.Clicked)
	sk.update(ui)
	r := sk.rect(ui, lang)
	popup, ok := sk.node_at(ui, {r.x + 10, r.y + r.h + 20})
	// Below the dropdown, outside #list's 60px box, and still hit: not clipped.
	testing.expect(t, ok && sk.node_kind(ui, popup) == .Option)
	// Options are not buttons: the app's `button` rule leaves them alone.
	testing.expect(t, sk.rect(ui, popup).h < 40)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, `"Türkçe" clipped`), "%s", tree)

	// Near the bottom of the window it opens above.
	sk.key_down(ui, .Escape)
	sk.set_window_size(ui, {300, r.y + r.h + 30})
	sk.click(ui, lang)
	sk.update(ui)
	r = sk.rect(ui, lang)
	above, found := sk.node_at(ui, {r.x + 10, r.y - 10})
	testing.expect(t, found && sk.node_kind(ui, above) == .Option)
}
