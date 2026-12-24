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

// The popup sits right below the dropdown where scrolling has put it, and
// follows later scrolls while it is open.
@(test)
dropdown_popup_follows_a_scrolled_anchor :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 100px; overflow: auto; flex-shrink: 0 }
#pad { height: 100px; flex-shrink: 0 }
#after { height: 400px; flex-shrink: 0 }
`, {300, 500})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "list", children = {sk.col(id = "pad"), sk.dropdown(LANGS, id = "lang"), sk.col(id = "after")}),
	}))
	sk.update(ui)
	list, lang := sk.find(ui, "list"), sk.find(ui, "lang")
	testing.expect(t, sk.scroll_to(ui, list, {0, 80}))
	sk.update(ui)
	testing.expect_value(t, sk.click(ui, lang), sk.Click_Result.Clicked)
	sk.update(ui)
	popup := sk.children(ui, lang)[0]
	below :: proc(ui: ^sk.UI, lang, popup: sk.Node) -> [2]f32 {
		r := sk.rect(ui, lang)
		return {sk.rect(ui, popup).y, r.y + r.h + 4}
	}
	got := below(ui, lang, popup)
	testing.expect_value(t, got[0], got[1])
	testing.expect_value(t, sk.rect(ui, lang).y, 20)

	// Scrolling only (the fast path) moves the open popup along.
	testing.expect(t, sk.scroll_to(ui, list, {0, 20}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, lang).y, 80)
	got = below(ui, lang, popup)
	testing.expect_value(t, got[0], got[1])

	// A relayout that shrinks the content clamps the scroll: the popup is
	// placed from where the dropdown ends up.
	sk.scroll_to(ui, list, {0, 90})
	sk.update(ui)
	sk.remove(ui, sk.find(ui, "after"))
	sk.update(ui)
	testing.expect(t, sk.scroll_offset(ui, list).y < 90, "clamped")
	got = below(ui, lang, popup)
	testing.expect_value(t, got[0], got[1])
}

// Under a vertical root the layout runs in logical axes: the open popup and
// a tooltip still fit the window (a tall, narrow one, so swapped axes show).
@(test)
overlays_fit_the_window_under_a_vertical_root :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { writing-mode: vertical-rl }
.options { max-height: 1000px }
`, {200, 500})
	defer sk.destroy(ui)
	many := []string{"One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve"}
	sk.mount(ui, sk.col(children = {sk.dropdown(many, id = "lang"), sk.button("Tip", Msg.Inc, id = "tip", tooltip = "A tooltip with a fairly long text in it")}))
	sk.update(ui)
	lang := sk.find(ui, "lang")
	testing.expect_value(t, sk.click(ui, lang), sk.Click_Result.Clicked)
	sk.update(ui)
	inside :: proc(t: ^testing.T, r: sk.Rect, what: string) {
		testing.expectf(t, r.x >= 0 && r.y >= 0 && r.x + r.w <= 200.5 && r.y + r.h <= 500.5, "%s outside the 200x500 window: %v", what, r)
	}
	inside(t, sk.rect(ui, sk.children(ui, lang)[0]), "popup")
	sk.key_down(ui, .Escape)
	tip := sk.find(ui, "tip")
	r := sk.rect(ui, tip)
	sk.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
	sk.step_clock(ui, 600)
	sk.update(ui)
	tip_node, shown := tooltip_node(ui)
	testing.expect(t, shown)
	if shown do inside(t, sk.rect(ui, tip_node), "tooltip")
}

@(private = "file")
highlighted :: proc(ui: ^sk.UI) -> string {
	nodes, _ := sk.find_all(ui, "option.highlight")
	return sk.get_text(ui, nodes[0]) if len(nodes) == 1 else ""
}

// Generated content in the popup (`.options::before`) is not an option: the
// keyboard's highlight lands on the option it chooses.
@(test)
dropdown_highlight_skips_generated_content_in_the_popup :: proc(t: ^testing.T) {
	ui := new_ui(`.options::before { content: "Pick one" }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.dropdown(LANGS, id = "lang")}))
	lang := sk.find(ui, "lang")
	testing.expect(t, sk.focus(ui, lang))
	sk.key_down(ui, .Space)
	testing.expect_value(t, highlighted(ui), "English")
	sk.key_down(ui, .Down)
	testing.expect_value(t, highlighted(ui), "Deutsch")
	sk.key_down(ui, .End)
	testing.expect_value(t, highlighted(ui), "Türkçe")
	sk.key_down(ui, .Enter)
	testing.expect_value(t, sk.get_text(ui, lang), "Türkçe")
	testing.expect_value(t, len(sk.children(ui, lang)), 0) // the popup went with the choice
}

// An open dropdown acts on plain keys only (Ctrl+Down is the app's), Shift+Tab
// closes it like Tab, and one without options has nothing to open.
@(test)
dropdown_keys_while_open_and_with_no_options :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.dropdown(LANGS, id = "lang"),
		sk.dropdown({}, id = "none"),
		sk.button("Other", Msg.Inc, id = "other"),
	}))
	lang := sk.find(ui, "lang")
	testing.expect(t, sk.focus(ui, lang))
	sk.key_down(ui, .Space)
	sk.key_down(ui, .Down, {.Ctrl})
	sk.key_down(ui, .Enter, {.Alt})
	testing.expect_value(t, highlighted(ui), "English")
	testing.expect_value(t, len(sk.children(ui, lang)), 1)
	sk.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, len(sk.children(ui, lang)), 0)

	none := sk.find(ui, "none")
	testing.expect(t, sk.focus(ui, none))
	sk.key_down(ui, .Space)
	sk.key_down(ui, .Down, {.Alt})
	testing.expect_value(t, len(sk.children(ui, none)), 0)
	testing.expect_value(t, sk.click(ui, none), sk.Click_Result.Clicked)
	testing.expect_value(t, len(sk.children(ui, none)), 0)
	testing.expect_value(t, sk.selected_index(ui, none), 0)
}

// Generated content around radios and tabs does not shift which one a click
// or an arrow chooses.
@(test)
choice_items_ignore_generated_content :: proc(t: ^testing.T) {
	ui := new_ui(`radio::before, tab::before, tab-panel::before, col::before { content: "·" }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.radio_group(LANGS, id = "radios"),
		sk.tabs(LANGS, {sk.text("a"), sk.text("b"), sk.text("c"), sk.text("d")}, id = "tabs"),
	}))
	radios, tabs := sk.find(ui, "radios"), sk.find(ui, "tabs")
	last := sk.children(ui, radios)[3]
	testing.expect_value(t, sk.click(ui, last), sk.Click_Result.Clicked)
	testing.expect_value(t, sk.selected_index(ui, radios), 3)
	tab := sk.children(ui, sk.children(ui, tabs)[0])[3]
	testing.expect_value(t, sk.click(ui, tab), sk.Click_Result.Clicked)
	testing.expect_value(t, sk.selected_index(ui, tabs), 3)
	sk.key_down(ui, .Home)
	testing.expect_value(t, sk.selected_index(ui, tabs), 0)
}

// set_selected_index on a closed dropdown between an empty option and another:
// :empty follows, as in a dropdown built with that choice.
@(test)
closed_dropdown_empty_follows_set_selected :: proc(t: ^testing.T) {
	CSS :: `dropdown:empty { color: #ff0000 } dropdown { color: #0000ff }`
	OPTIONS :: []string{"", "B"}
	ui := new_ui(CSS)
	defer sk.destroy(ui)
	d := sk.mount(ui, sk.dropdown(OPTIONS, id = "d"))
	sk.update(ui)
	for index in ([]int{1, 0}) {
		sk.set_selected_index(ui, d, index)
		sk.update(ui)
		twin := new_ui(CSS)
		td := sk.mount(twin, sk.dropdown(OPTIONS, selected = index, id = "d"))
		sk.update(twin)
		testing.expectf(t, sk.computed_style(ui, d).color == sk.computed_style(twin, td).color, "selected %d: %v, %v in a fresh dropdown", index, sk.computed_style(ui, d).color, sk.computed_style(twin, td).color)
		sk.destroy(twin)
	}
}
