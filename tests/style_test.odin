package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private)
Msg :: enum {
	Inc,
	Dec,
}

@(private)
new_ui :: proc(css: string = "", size := [2]int{400, 300}) -> ^sk.UI {
	ui := sk.create({size = size, quiet = true, ignore_args = true, no_window = true})
	if css != "" do sk.add_stylesheet(ui, "test.css", css)
	return ui
}

@(test)
style_cascade_order :: proc(t: ^testing.T) {
	ui := new_ui(`
button { background: #111111; color: #222222 }
.primary { background: #333333 }
#go { color: #444444 }
button { color: #555555 !important }
row button { padding: 1px }
row > button { padding: 2px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(children = {sk.button("Go", Msg.Inc, id = "go", class = "primary")}))
	sk.update(ui)
	s := sk.computed_style(ui, sk.find(ui, "go"))
	testing.expect_value(t, s.background, sk.Color{0x33, 0x33, 0x33, 0xff}) // class beats type
	testing.expect_value(t, s.color, sk.Color{0x55, 0x55, 0x55, 0xff})      // !important beats id
	testing.expect_value(t, s.padding, [4]f32{2, 2, 2, 2})                  // equal specificity: later wins
}

@(test)
style_variables_inheritance_and_currentcolor :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --fg: #102030; --pad: 3px; color: var(--fg); }
#box { --fg: #a0b0c0; padding: var(--pad); border: 2px solid; }
#inner { color: var(--missing, rgb(1 2 3 / 50%)); background: var(--fg); }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "box", children = {sk.text("x", id = "inner"), sk.text("y", id = "plain")}))
	sk.update(ui)

	box := sk.computed_style(ui, sk.find(ui, "box"))
	testing.expect_value(t, box.color, sk.Color{0x10, 0x20, 0x30, 0xff}) // inherited from :root
	testing.expect_value(t, box.padding, [4]f32{3, 3, 3, 3})
	testing.expect_value(t, box.border_width, [4]f32{2, 2, 2, 2})
	testing.expect_value(t, box.border_color, box.color) // currentcolor

	inner := sk.computed_style(ui, sk.find(ui, "inner"))
	testing.expect_value(t, inner.color, sk.Color{1, 2, 3, 128})
	testing.expect_value(t, inner.background, sk.Color{0xa0, 0xb0, 0xc0, 0xff}) // nearest --fg wins

	testing.expect_value(t, len(sk.style_errors(ui)), 0)
}

@(test)
style_border_needs_a_style :: proc(t: ^testing.T) {
	ui := new_ui(`#a { border-width: 4px } #b { border: 4px red } #c { border: 4px solid red }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b"), sk.col(id = "c")}))
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "a")).border_width, [4]f32{})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "b")).border_width, [4]f32{})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).border_width, [4]f32{4, 4, 4, 4})
}

@(test)
style_errors_are_reported_with_locations :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	errs := sk.add_stylesheet(ui, "bad.css", `div { color: red }
button {
  colr: red;
  padding: 4;
  transition: opacity 1s;
  width: 10rem;
  color: var(--nope);
}`)
	want := []string {
		"1:1: unknown element kind 'div'",
		"3:3: unknown property 'colr' (did you mean 'color'?)",
		"4:3: missing unit in 'padding' (did you mean '4px'?)",
		"5:3: property 'transition' is not supported yet",
		"6:3: unsupported unit 'rem'",
	}
	testing.expect_value(t, len(errs), len(want))
	for w, i in want {
		if i >= len(errs) do break
		full := fmt.tprintf("%d:%d: %s", errs[i].line, errs[i].col, errs[i].message)
		testing.expectf(t, strings.has_prefix(full, w), "error %d: got %q, want prefix %q", i, full, w)
	}

	// var() errors surface after a style pass that uses the declaration.
	sk.mount(ui, sk.button("b", Msg.Inc))
	sk.update(ui)
	all := sk.style_errors(ui)
	testing.expect_value(t, len(all), len(want) + 1)
	if len(all) == len(want) + 1 {
		last := all[len(all) - 1]
		testing.expect_value(t, last.line, 7)
		testing.expect_value(t, last.message, "color: undefined variable '--nope'")
	}
}

@(test)
style_pseudo_classes_follow_state :: proc(t: ^testing.T) {
	ui := new_ui(`button:disabled { opacity: 0.25 } col > :first-child { font-size: 20px } col > :last-child { font-size: 30px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("a", Msg.Inc, id = "a"), sk.button("b", Msg.Dec, id = "b")}))
	a, b := sk.find(ui, "a"), sk.find(ui, "b")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, a).font_size, 20)
	testing.expect_value(t, sk.computed_style(ui, b).font_size, 30)
	testing.expect_value(t, sk.computed_style(ui, a).opacity, 1)
	sk.set_disabled(ui, a, true)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, a).opacity, 0.25)
}

@(test)
style_outline_caret_and_input_states :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { color: #112233; accent-color: #00ff0080 }
#box { outline: 3px solid; outline-offset: -1px }
#f { caret-color: red; outline: none }
#f:placeholder-shown { color: #999999 }
#form:focus-within { opacity: 0.5 }
#g { caret-color: auto }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "box"),
		sk.col(id = "form", children = {sk.input(id = "f", placeholder = "Name")}),
		sk.input(id = "g"),
	}))
	box, form, f, g := sk.find(ui, "box"), sk.find(ui, "form"), sk.find(ui, "f"), sk.find(ui, "g")
	sk.update(ui)
	bs := sk.computed_style(ui, box)
	testing.expect_value(t, bs.outline_width, 3)
	testing.expect_value(t, bs.outline_offset, -1)
	testing.expect_value(t, bs.outline_color, sk.Color{0x11, 0x22, 0x33, 255}) // currentcolor
	fs := sk.computed_style(ui, f)
	testing.expect_value(t, fs.outline_width, 0) // style none
	testing.expect_value(t, fs.caret_color, sk.Color{255, 0, 0, 255})
	testing.expect_value(t, fs.accent_color, sk.Color{0, 255, 0, 128}) // inherited
	testing.expect_value(t, fs.color, sk.Color{0x99, 0x99, 0x99, 255}) // placeholder shown
	testing.expect_value(t, sk.computed_style(ui, g).caret_color, sk.Color{0x11, 0x22, 0x33, 255})
	testing.expect_value(t, sk.computed_style(ui, form).opacity, 1)

	sk.focus(ui, f)
	sk.text_input(ui, "Ada")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, form).opacity, 0.5)                   // :focus-within
	testing.expect_value(t, sk.computed_style(ui, f).color, sk.Color{0x11, 0x22, 0x33, 255}) // value shown
}
