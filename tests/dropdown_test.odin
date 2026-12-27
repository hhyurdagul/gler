package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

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
	ui := gler.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "lang.txt", commands = commands})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.dropdown(LANGS, id = "lang"), gler.button("Other", Msg.Inc, id = "other")}))
	changes := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, gler.run_failure(ui), `lang.txt:19: choose #lang "Klingon": #lang has no option "Klingon" (options: ["English", "Deutsch", "Français", "Türkçe"])`)
	// click option, key down, key enter, choose: Escape and the outside click change nothing.
	testing.expect_value(t, changes, 4)
	testing.expect_value(t, gler.selected_index(ui, gler.find(ui, "lang")), 0)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, ".options"), "closed after the outside click:\n%s", tree)
}

@(test)
dropdown_popup_escapes_and_flips :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 60px; overflow: auto; margin-top: 150px; flex-shrink: 0 }
#spacer { height: 400px }
button { padding: 40px }
`, {300, 500})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "list", children = {gler.dropdown(LANGS, id = "lang")}),
		gler.col(id = "spacer"),
	}))
	lang := gler.find(ui, "lang")
	testing.expect_value(t, gler.click(ui, lang), gler.Click_Result.Clicked)
	gler.update(ui)
	r := gler.rect(ui, lang)
	popup, ok := gler.node_at(ui, {r.x + 10, r.y + r.h + 20})
	// Below the dropdown, outside #list's 60px box, and still hit: not clipped.
	testing.expect(t, ok && gler.node_kind(ui, popup) == .Option)
	// Options are not buttons: the app's `button` rule leaves them alone.
	testing.expect(t, gler.rect(ui, popup).h < 40)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, `"Türkçe" clipped`), "%s", tree)

	// Near the bottom of the window it opens above.
	gler.key_down(ui, .Escape)
	gler.set_window_size(ui, {300, r.y + r.h + 30})
	gler.click(ui, lang)
	gler.update(ui)
	r = gler.rect(ui, lang)
	above, found := gler.node_at(ui, {r.x + 10, r.y - 10})
	testing.expect(t, found && gler.node_kind(ui, above) == .Option)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "list", children = {gler.col(id = "pad"), gler.dropdown(LANGS, id = "lang"), gler.col(id = "after")}),
	}))
	gler.update(ui)
	list, lang := gler.find(ui, "list"), gler.find(ui, "lang")
	testing.expect(t, gler.scroll_to(ui, list, {0, 80}))
	gler.update(ui)
	testing.expect_value(t, gler.click(ui, lang), gler.Click_Result.Clicked)
	gler.update(ui)
	popup := gler.children(ui, lang)[0]
	below :: proc(ui: ^gler.UI, lang, popup: gler.Node) -> [2]f32 {
		r := gler.rect(ui, lang)
		return {gler.rect(ui, popup).y, r.y + r.h + 4}
	}
	got := below(ui, lang, popup)
	testing.expect_value(t, got[0], got[1])
	testing.expect_value(t, gler.rect(ui, lang).y, 20)

	// Scrolling only (the fast path) moves the open popup along.
	testing.expect(t, gler.scroll_to(ui, list, {0, 20}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, lang).y, 80)
	got = below(ui, lang, popup)
	testing.expect_value(t, got[0], got[1])

	// A relayout that shrinks the content clamps the scroll: the popup is
	// placed from where the dropdown ends up.
	gler.scroll_to(ui, list, {0, 90})
	gler.update(ui)
	gler.remove(ui, gler.find(ui, "after"))
	gler.update(ui)
	testing.expect(t, gler.scroll_offset(ui, list).y < 90, "clamped")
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
	defer gler.destroy(ui)
	many := []string{"One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve"}
	gler.mount(ui, gler.col(children = {gler.dropdown(many, id = "lang"), gler.button("Tip", Msg.Inc, id = "tip", tooltip = "A tooltip with a fairly long text in it")}))
	gler.update(ui)
	lang := gler.find(ui, "lang")
	testing.expect_value(t, gler.click(ui, lang), gler.Click_Result.Clicked)
	gler.update(ui)
	inside :: proc(t: ^testing.T, r: gler.Rect, what: string) {
		testing.expectf(t, r.x >= 0 && r.y >= 0 && r.x + r.w <= 200.5 && r.y + r.h <= 500.5, "%s outside the 200x500 window: %v", what, r)
	}
	inside(t, gler.rect(ui, gler.children(ui, lang)[0]), "popup")
	gler.key_down(ui, .Escape)
	tip := gler.find(ui, "tip")
	r := gler.rect(ui, tip)
	gler.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
	gler.step_clock(ui, 600)
	gler.update(ui)
	tip_node, shown := tooltip_node(ui)
	testing.expect(t, shown)
	if shown do inside(t, gler.rect(ui, tip_node), "tooltip")
}

@(private = "file")
highlighted :: proc(ui: ^gler.UI) -> string {
	nodes, _ := gler.find_all(ui, "option.highlight")
	return gler.get_text(ui, nodes[0]) if len(nodes) == 1 else ""
}

// Generated content in the popup (`.options::before`) is not an option: the
// keyboard's highlight lands on the option it chooses.
@(test)
dropdown_highlight_skips_generated_content_in_the_popup :: proc(t: ^testing.T) {
	ui := new_ui(`.options::before { content: "Pick one" }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.dropdown(LANGS, id = "lang")}))
	lang := gler.find(ui, "lang")
	testing.expect(t, gler.focus(ui, lang))
	gler.key_down(ui, .Space)
	testing.expect_value(t, highlighted(ui), "English")
	gler.key_down(ui, .Down)
	testing.expect_value(t, highlighted(ui), "Deutsch")
	gler.key_down(ui, .End)
	testing.expect_value(t, highlighted(ui), "Türkçe")
	gler.key_down(ui, .Enter)
	testing.expect_value(t, gler.get_text(ui, lang), "Türkçe")
	testing.expect_value(t, len(gler.children(ui, lang)), 0) // the popup went with the choice
}

// An open dropdown acts on plain keys only (Ctrl+Down is the app's), Shift+Tab
// closes it like Tab, and one without options has nothing to open.
@(test)
dropdown_keys_while_open_and_with_no_options :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.dropdown(LANGS, id = "lang"),
		gler.dropdown({}, id = "none"),
		gler.button("Other", Msg.Inc, id = "other"),
	}))
	lang := gler.find(ui, "lang")
	testing.expect(t, gler.focus(ui, lang))
	gler.key_down(ui, .Space)
	gler.key_down(ui, .Down, {.Ctrl})
	gler.key_down(ui, .Enter, {.Alt})
	testing.expect_value(t, highlighted(ui), "English")
	testing.expect_value(t, len(gler.children(ui, lang)), 1)
	gler.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, len(gler.children(ui, lang)), 0)

	none := gler.find(ui, "none")
	testing.expect(t, gler.focus(ui, none))
	gler.key_down(ui, .Space)
	gler.key_down(ui, .Down, {.Alt})
	testing.expect_value(t, len(gler.children(ui, none)), 0)
	testing.expect_value(t, gler.click(ui, none), gler.Click_Result.Clicked)
	testing.expect_value(t, len(gler.children(ui, none)), 0)
	testing.expect_value(t, gler.selected_index(ui, none), -1)
}

// Generated content around radios and tabs does not shift which one a click
// or an arrow chooses.
@(test)
choice_items_ignore_generated_content :: proc(t: ^testing.T) {
	ui := new_ui(`radio::before, tab::before, tab-panel::before, col::before { content: "·" }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.radio_group(LANGS, id = "radios"),
		gler.tabs(LANGS, {gler.text("a"), gler.text("b"), gler.text("c"), gler.text("d")}, id = "tabs"),
	}))
	radios, tabs := gler.find(ui, "radios"), gler.find(ui, "tabs")
	last := gler.children(ui, radios)[3]
	testing.expect_value(t, gler.click(ui, last), gler.Click_Result.Clicked)
	testing.expect_value(t, gler.selected_index(ui, radios), 3)
	tab := gler.children(ui, gler.children(ui, tabs)[0])[3]
	testing.expect_value(t, gler.click(ui, tab), gler.Click_Result.Clicked)
	testing.expect_value(t, gler.selected_index(ui, tabs), 3)
	gler.key_down(ui, .Home)
	testing.expect_value(t, gler.selected_index(ui, tabs), 0)
}

// set_selected_index on a closed dropdown between an empty option and another:
// :empty follows, as in a dropdown built with that choice.
@(test)
closed_dropdown_empty_follows_set_selected :: proc(t: ^testing.T) {
	CSS :: `dropdown:empty { color: #ff0000 } dropdown { color: #0000ff }`
	OPTIONS :: []string{"", "B"}
	ui := new_ui(CSS)
	defer gler.destroy(ui)
	d := gler.mount(ui, gler.dropdown(OPTIONS, id = "d"))
	gler.update(ui)
	for index in ([]int{1, 0}) {
		gler.set_selected_index(ui, d, index)
		gler.update(ui)
		twin := new_ui(CSS)
		td := gler.mount(twin, gler.dropdown(OPTIONS, selected = index, id = "d"))
		gler.update(twin)
		testing.expectf(t, gler.computed_style(ui, d).color == gler.computed_style(twin, td).color, "selected %d: %v, %v in a fresh dropdown", index, gler.computed_style(ui, d).color, gler.computed_style(twin, td).color)
		gler.destroy(twin)
	}
}

// With none chosen a dropdown shows its placeholder; disabled options are
// passed by, by the keys, type-ahead and the pointer.
@(test)
dropdown_placeholder_and_disabled_options :: proc(t: ^testing.T) {
	ui := new_ui("dropdown:placeholder-shown { opacity: 0.5 }", {300, 300})
	defer gler.destroy(ui)
	pick := gler.mount(ui, gler.dropdown({"Ada", "Bob", "Bea", "Cyd"}, -1, placeholder = "Choose someone nice"))
	gler.update(ui)
	testing.expect_value(t, gler.selected_index(ui, pick), -1)
	testing.expect_value(t, gler.get_text(ui, pick), "")
	testing.expect_value(t, gler.computed_style(ui, pick).opacity, 0.5)
	testing.expect_value(t, gler.a11y_tree(ui)[1].name, "Choose someone nice")
	wide := gler.rect(ui, pick).w
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	ink := 0
	for p in canvas.pixels[:300 * int(gler.rect(ui, pick).h)] do if p[0] < 200 do ink += 1
	testing.expectf(t, ink > 100, "it is drawn: %d dark px", ink)

	gler.set_option_disabled(ui, pick, 0, true)
	gler.set_option_disabled(ui, pick, 2, true)
	gler.focus(ui, pick)
	gler.key_down(ui, .Down)
	testing.expect_value(t, gler.get_text(ui, pick), "Bob")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, pick).opacity, 1)
	testing.expect_value(t, gler.rect(ui, pick).w, wide)
	gler.key_down(ui, .Down)
	testing.expect_value(t, gler.get_text(ui, pick), "Cyd")
	gler.key_down(ui, .Home)
	testing.expect_value(t, gler.get_text(ui, pick), "Bob")
	gler.key_down(ui, .B, char = 'b')
	testing.expect_value(t, gler.get_text(ui, pick), "Bob")
	gler.key_down(ui, .Space)
	options, _ := gler.find_all(ui, "option")
	testing.expect_value(t, gler.click(ui, options[2]), gler.Click_Result.Disabled)
	testing.expect_value(t, gler.get_text(ui, pick), "Bob")
	gler.key_down(ui, .Escape)
	gler.set_selected_index(ui, pick, -1)
	testing.expect_value(t, gler.get_text(ui, pick), "")
	gler.set_options(ui, pick, {"X", "Y"}, 0)
	gler.key_down(ui, .End)
	testing.expect_value(t, gler.get_text(ui, pick), "Y")

	group := gler.mount(ui, gler.radio_group({"A", "B", "C"}))
	gler.set_option_disabled(ui, group, 1, true)
	gler.update(ui)
	gler.focus(ui, gler.children(ui, group)[0])
	gler.key_down(ui, .Down)
	testing.expect_value(t, gler.get_text(ui, group), "C")
}

// A dropdown that loses its options while none is chosen is as wide as its placeholder.
@(test)
dropdown_without_options_measures_again :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: flex-start }`)
	defer gler.destroy(ui)
	d: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.dropdown({"A long option of several words", "B"}, -1, placeholder = "–", ref = &d)}))
	gler.update(ui)
	wide := gler.rect(ui, d).w
	gler.set_options(ui, d, {}, -1)
	gler.update(ui)
	testing.expect(t, gler.rect(ui, d).w < wide - 50, "it kept the width of the options that went")
}

// A dropdown whose options all go shows its placeholder, and `:placeholder-shown`
// matches it at once.
@(test)
dropdown_placeholder_after_its_options_go :: proc(t: ^testing.T) {
	ui := new_ui("dropdown:placeholder-shown { opacity: 0.5 }")
	defer gler.destroy(ui)
	pick := gler.mount(ui, gler.dropdown({"Ada", "Bob"}, 0, placeholder = "Choose"))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, pick).opacity, 1)
	gler.set_options(ui, pick, {}, -1)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, pick).opacity, 0.5)
	gler.set_options(ui, pick, {"Cyd"}, 0)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, pick).opacity, 1)
}
