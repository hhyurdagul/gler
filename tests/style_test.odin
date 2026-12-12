package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(private)
Msg :: enum {
	Inc,
	Dec,
}

// no_system_fonts: text with characters Inter lacks (CJK, emoji) measures the
// same on every machine instead of taking a width from whatever fonts are
// installed.
@(private)
new_ui :: proc(css: string = "", size := [2]int{400, 300}) -> ^sk.UI {
	ui := sk.create({size = size, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	if css != "" do sk.add_stylesheet(ui, "test.css", css)
	return ui
}

// Whether node `a` of `ui` and node `b` of `twin` have the same computed
// style. The records of large values (shadows, transforms...) compare by what
// they hold: each UI numbers them in the order it met them.
@(private)
same_style_across :: proc(ui, twin: ^sk.UI, a, b: sk.Node) -> bool {
	sa, sb := sk.computed_style(ui, a), sk.computed_style(twin, b)
	if sk.style_records(ui, sa) != sk.style_records(twin, sb) do return false
	return without_records(sa) == without_records(sb)
}

// `s` without its indices into the UI's style records.
@(private)
without_records :: proc(s: sk.Style) -> sk.Style {
	s := s
	s.filter, s.backdrop_filter, s.shadows, s.text_shadows = 0, 0, 0, 0
	s.transform, s.border_image_sizes, s.decorations, s.radius, s.object_position = 0, 0, 0, 0, 0
	return s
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
	testing.expect_value(t, box.border_colors, [4]sk.Color{box.color, box.color, box.color, box.color}) // currentcolor

	inner := sk.computed_style(ui, sk.find(ui, "inner"))
	testing.expect_value(t, inner.color, sk.Color{1, 2, 3, 128})
	testing.expect_value(t, inner.background, sk.Color{0xa0, 0xb0, 0xc0, 0xff}) // nearest --fg wins

	testing.expect_value(t, len(sk.style_errors(ui)), 0)
}

@(test)
style_rem_and_viewport_units :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { font-size: 20px }
#a { width: 2rem; height: 10vh; flex-shrink: 0 }
#b { font-size: 1.5rem; width: 50vmin; flex-shrink: 0 }
#c { width: 25vw; padding: 1vw; flex-shrink: 0 }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.text("b", id = "b"), sk.col(id = "c")}))
	sk.update(ui)
	a := sk.rect(ui, sk.find(ui, "a"))
	testing.expect_value(t, [2]f32{a.w, a.h}, [2]f32{40, 30})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "b")).font_size, 30)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "b")).w, 150)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "c")).w, 100)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).padding[0], 4)
	// A resize re-resolves viewport units.
	sk.set_window_size(ui, {800, 300})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "c")).w, 200)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).padding[0], 8)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
}

@(test)
style_visibility_hidden_keeps_space :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#box { visibility: hidden; background: #ff0000; height: 80px; flex-shrink: 0 }
#shown { visibility: visible }
`, {200, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "box", children = {sk.button("Go", Msg.Inc, id = "go"), sk.button("Shown", Msg.Inc, id = "shown")}),
		sk.text("after", id = "after"),
	}))
	sk.update(ui)
	// It keeps its space: the next node starts below it.
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "after")).y, 80)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect_value(t, raster.pixel(&canvas, 190, 5), [4]u8{255, 255, 255, 255}) // no red
	// Hidden: not clickable or focusable; a visible child is.
	testing.expect_value(t, sk.click(ui, sk.find(ui, "go")), sk.Click_Result.Hidden)
	testing.expect(t, !sk.focus(ui, sk.find(ui, "go")))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "shown")), sk.Click_Result.Clicked)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `button #go "Go" hidden`) && !strings.contains(tree, `"Shown" hidden`), "tree:\n%s", tree)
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
  float: left;
  width: 10ex;
  color: var(--nope);
}`)
	want := []string {
		"1:1: unknown element kind 'div'",
		"3:3: unknown property 'colr' (did you mean 'color'?)",
		"4:3: missing unit in 'padding' (did you mean '4px'?)",
		"5:3: property 'float' is not supported yet",
		"6:3: unsupported unit 'ex'",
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

@(test)
style_value_grammar_edges :: proc(t: ^testing.T) {
	good := []string {
		"font: oblique 12px sans-serif",
		"font: oblique 10deg 12px sans-serif",
		"flex: 10px 1 2",
		"flex: 1 2 10px",
		"box-shadow: 1px 2px red",
		"box-shadow: red 1px 2px 3px",
	}
	bad := []string {
		"font: oblique 200deg 12px sans-serif",
		"flex: 1 10px 2",
		"box-shadow: 1px red 2px",
		"z-index: 1.5",
	}
	for decl in good {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", decl, sk.style_errors(ui))
		if decl == "z-index: 1.5" && len(sk.style_errors(ui)) == 1 {
			testing.expectf(t, strings.contains(sk.style_errors(ui)[0].message, "1.5"), "message: %s", sk.style_errors(ui)[0].message)
		}
		sk.destroy(ui)
	}

	// `font: oblique 12px`: the size is 12px, the angle the default.
	ui := new_ui("#x { font: oblique 12px sans-serif }")
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "x"))
	sk.update(ui)
	s := sk.computed_style(ui, sk.find(ui, "x"))
	testing.expect_value(t, s.font_size, 12)
	testing.expect_value(t, s.font_style, sk.Font_Style.Oblique)
	testing.expect_value(t, s.oblique_angle, 14)
}

// top/right/bottom/left/inset in em are px at the node's font size (they were
// left unresolved, which laid the box out as if auto).
@(test)
style_inset_resolves_em :: proc(t: ^testing.T) {
	ui := new_ui(`
#p { position: relative; width: 200px; height: 100px }
#a { position: absolute; top: 2em; left: 1.5em; font-size: 10px; width: 10px; height: 10px }
#b { position: absolute; inset: 1em; font-size: 20px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "p", children = {sk.col(id = "a"), sk.col(id = "b")})}))
	sk.update(ui)
	s := sk.computed_style(ui, sk.find(ui, "a"))
	testing.expect_value(t, s.inset[0], sk.Length{20, .Px})
	testing.expect_value(t, s.inset[3], sk.Length{15, .Px})
	p := sk.rect(ui, sk.find(ui, "p"))
	a := sk.rect(ui, sk.find(ui, "a"))
	testing.expect_value(t, a.y - p.y, 20)
	testing.expect_value(t, a.x - p.x, 15)
	b := sk.rect(ui, sk.find(ui, "b"))
	testing.expect_value(t, b.w, 160) // 200 - 2 * 20
	testing.expect_value(t, b.h, 60)
}

// thin, medium and thick work in the border-*-width longhands, as in
// border-width and outline-width.
@(test)
style_line_width_keywords_in_longhands :: proc(t: ^testing.T) {
	ui := new_ui(`#a { border: 1px solid; border-top-width: thin; border-right-width: medium; border-bottom-width: thick; outline: solid; outline-width: thick }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	s := sk.computed_style(ui, sk.find(ui, "a"))
	testing.expect_value(t, s.border_width, [4]f32{1, 3, 5, 1})
	testing.expect_value(t, s.outline_width, 5)
}

// The initial value of the color properties is currentcolor, not transparent.
@(test)
style_initial_colors_are_currentcolor :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { color: #336699; border: 2px solid #ff0000; outline: 1px solid #00ff00; caret-color: #0000ff; text-decoration: underline #ffff00 }
#a { border-color: initial; outline-color: initial; caret-color: initial; text-decoration-color: initial }
#b { color: #cc3300; border-top-color: initial }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b")}))
	sk.update(ui)
	a := sk.computed_style(ui, sk.find(ui, "a"))
	cc := sk.Color{0x33, 0x66, 0x99, 255}
	testing.expect_value(t, a.border_colors, [4]sk.Color{cc, cc, cc, cc})
	testing.expect_value(t, a.outline_color, cc)
	testing.expect_value(t, a.caret_color, cc)
	testing.expect_value(t, a.decoration.color, cc)
	b := sk.computed_style(ui, sk.find(ui, "b"))
	testing.expect_value(t, b.border_colors[0], sk.Color{0xcc, 0x33, 0, 255})
}

// A number past the integer range is an error, not a cast of garbage.
@(test)
style_integer_properties_reject_out_of_range :: proc(t: ^testing.T) {
	for decl in ([]string{"order: 1e300", "line-clamp: 1e300", "z-index: 1e300", "z-index: 3000000000", "order: 1e309"}) {
		ui := new_ui(fmt.tprintf("#a {{ %s }}", decl))
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
}

// Every element kind appears in a bad selector's message; font and
// font-variant are suggested for typos.
@(test)
style_error_messages_list_every_kind_and_shorthand :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	_, err := sk.select(ui, "div")
	for kind in ([]string{"slider", "radio-group", "tabs", "dialog", "tooltip", "list"}) {
		testing.expectf(t, strings.contains(err, kind), "%s missing from %s", kind, err)
	}
	errs := sk.add_stylesheet(ui, "typo.css", "#x { font-varient: normal }")
	testing.expect_value(t, len(errs), 1)
	if len(errs) == 1 do testing.expectf(t, strings.contains(errs[0].message, "'font-variant'"), "%s", errs[0].message)
}
