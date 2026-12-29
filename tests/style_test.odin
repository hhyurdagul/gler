package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(private)
Msg :: enum {
	Inc,
	Dec,
}

// no_system_fonts: text with characters Inter lacks (CJK, emoji) measures the
// same on every machine instead of taking a width from whatever fonts are
// installed.
@(private)
new_ui :: proc(css: string = "", size := [2]f32{400, 300}) -> ^gler.UI {
	ui := gler.create({size = size, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	when ODIN_OS == .Windows do ui.edit_system = .Linux // (Windows' own word moves: editing_keys_of_each_system)
	if css != "" do gler.add_stylesheet(ui, "test.css", css)
	return ui
}

// Whether node `a` of `ui` and node `b` of `twin` have the same computed
// style. The records of large values (shadows, transforms...) compare by what
// they hold: each UI numbers them in the order it met them.
@(private)
same_style_across :: proc(ui, twin: ^gler.UI, a, b: gler.Node) -> bool {
	sa, sb := gler.computed_style(ui, a), gler.computed_style(twin, b)
	if gler.style_records(ui, sa) != gler.style_records(twin, sb) do return false
	return without_records(sa) == without_records(sb)
}

// `s` without its indices into the UI's style records.
@(private)
without_records :: proc(s: gler.Style) -> gler.Style {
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(children = {gler.button("Go", Msg.Inc, id = "go", class = "primary")}))
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "go"))
	testing.expect_value(t, s.background, gler.Color{0x33, 0x33, 0x33, 0xff}) // class beats type
	testing.expect_value(t, s.color, gler.Color{0x55, 0x55, 0x55, 0xff})      // !important beats id
	testing.expect_value(t, s.padding, [4]f32{2, 2, 2, 2})                  // equal specificity: later wins
}

@(test)
style_variables_inheritance_and_currentcolor :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --fg: #102030; --pad: 3px; color: var(--fg); }
#box { --fg: #a0b0c0; padding: var(--pad); border: 2px solid; }
#inner { color: var(--missing, rgb(1 2 3 / 50%)); background: var(--fg); }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "box", children = {gler.text("x", id = "inner"), gler.text("y", id = "plain")}))
	gler.update(ui)

	box := gler.computed_style(ui, gler.find(ui, "box"))
	testing.expect_value(t, box.color, gler.Color{0x10, 0x20, 0x30, 0xff}) // inherited from :root
	testing.expect_value(t, box.padding, [4]f32{3, 3, 3, 3})
	testing.expect_value(t, box.border_width, [4]f32{2, 2, 2, 2})
	testing.expect_value(t, box.border_colors, [4]gler.Color{box.color, box.color, box.color, box.color}) // currentcolor

	inner := gler.computed_style(ui, gler.find(ui, "inner"))
	testing.expect_value(t, inner.color, gler.Color{1, 2, 3, 128})
	testing.expect_value(t, inner.background, gler.Color{0xa0, 0xb0, 0xc0, 0xff}) // nearest --fg wins

	testing.expect_value(t, len(gler.style_errors(ui)), 0)
}

@(test)
style_rem_and_viewport_units :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { font-size: 20px }
#a { width: 2rem; height: 10vh; flex-shrink: 0 }
#b { font-size: 1.5rem; width: 50vmin; flex-shrink: 0 }
#c { width: 25vw; padding: 1vw; flex-shrink: 0 }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.text("b", id = "b"), gler.col(id = "c")}))
	gler.update(ui)
	a := gler.rect(ui, gler.find(ui, "a"))
	testing.expect_value(t, [2]f32{a.w, a.h}, [2]f32{40, 30})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "b")).font_size, 30)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "b")).w, 150)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "c")).w, 100)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "c")).padding[0], 4)
	// A resize re-resolves viewport units.
	gler.set_window_size(ui, {800, 300})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "c")).w, 200)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "c")).padding[0], 8)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
}

@(test)
style_visibility_hidden_keeps_space :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#box { visibility: hidden; background: #ff0000; height: 80px; flex-shrink: 0 }
#shown { visibility: visible }
`, {200, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "box", children = {gler.button("Go", Msg.Inc, id = "go"), gler.button("Shown", Msg.Inc, id = "shown")}),
		gler.text("after", id = "after"),
	}))
	gler.update(ui)
	// It keeps its space: the next node starts below it.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "after")).y, 80)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect_value(t, raster.pixel(&canvas, 190, 5), [4]u8{255, 255, 255, 255}) // no red
	// Hidden: not clickable or focusable; a visible child is.
	testing.expect_value(t, gler.click(ui, gler.find(ui, "go")), gler.Click_Result.Hidden)
	testing.expect(t, !gler.focus(ui, gler.find(ui, "go")))
	testing.expect_value(t, gler.click(ui, gler.find(ui, "shown")), gler.Click_Result.Clicked)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `button #go "Go" hidden`) && !strings.contains(tree, `"Shown" hidden`), "tree:\n%s", tree)
}

@(test)
style_border_needs_a_style :: proc(t: ^testing.T) {
	ui := new_ui(`#a { border-width: 4px } #b { border: 4px red } #c { border: 4px solid red }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).border_width, [4]f32{})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "b")).border_width, [4]f32{})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "c")).border_width, [4]f32{4, 4, 4, 4})
}

@(test)
style_errors_are_reported_with_locations :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "bad.css", `div { color: red }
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
	gler.mount(ui, gler.button("b", Msg.Inc))
	gler.update(ui)
	all := gler.style_errors(ui)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("a", Msg.Inc, id = "a"), gler.button("b", Msg.Dec, id = "b")}))
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, a).font_size, 20)
	testing.expect_value(t, gler.computed_style(ui, b).font_size, 30)
	testing.expect_value(t, gler.computed_style(ui, a).opacity, 1)
	gler.set_disabled(ui, a, true)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, a).opacity, 0.25)
}

@(test)
style_outline_caret_and_input_states :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { color: #112233; accent-color: #00ff0080 }
input { color: inherit }
#box { outline: 3px solid; outline-offset: -1px }
#f { caret-color: red; outline: none }
#f:placeholder-shown { color: #999999 }
#form:focus-within { opacity: 0.5 }
#g { caret-color: auto }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "box"),
		gler.col(id = "form", children = {gler.input(id = "f", placeholder = "Name")}),
		gler.input(id = "g"),
	}))
	box, form, f, g := gler.find(ui, "box"), gler.find(ui, "form"), gler.find(ui, "f"), gler.find(ui, "g")
	gler.update(ui)
	bs := gler.computed_style(ui, box)
	testing.expect_value(t, bs.outline_width, 3)
	testing.expect_value(t, bs.outline_offset, -1)
	testing.expect_value(t, bs.outline_color, gler.Color{0x11, 0x22, 0x33, 255}) // currentcolor
	fs := gler.computed_style(ui, f)
	testing.expect_value(t, fs.outline_width, 0) // style none
	testing.expect_value(t, fs.caret_color, gler.Color{255, 0, 0, 255})
	testing.expect_value(t, fs.accent_color, gler.Color{0, 255, 0, 128}) // inherited
	testing.expect_value(t, fs.color, gler.Color{0x99, 0x99, 0x99, 255}) // placeholder shown
	testing.expect_value(t, gler.computed_style(ui, g).caret_color, gler.Color{0x11, 0x22, 0x33, 255})
	testing.expect_value(t, gler.computed_style(ui, form).opacity, 1)

	gler.focus(ui, f)
	gler.text_input(ui, "Ada")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, form).opacity, 0.5)                   // :focus-within
	testing.expect_value(t, gler.computed_style(ui, f).color, gler.Color{0x11, 0x22, 0x33, 255}) // value shown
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
		"width: fit-content",
		"flex: 1 1 content",
		"flex-basis: min-content",
	}
	bad := []string {
		"font: oblique 200deg 12px sans-serif",
		"flex: 1 10px 2",
		"box-shadow: 1px red 2px",
		"z-index: 1.5",
		"width: content",
	}
	for decl in good {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		if decl == "z-index: 1.5" && len(gler.style_errors(ui)) == 1 {
			testing.expectf(t, strings.contains(gler.style_errors(ui)[0].message, "1.5"), "message: %s", gler.style_errors(ui)[0].message)
		}
		gler.destroy(ui)
	}

	// `font: oblique 12px`: the size is 12px, the angle the default.
	ui := new_ui("#x { font: oblique 12px sans-serif }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "x"))
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "x"))
	testing.expect_value(t, s.font_size, 12)
	testing.expect_value(t, s.font_style, gler.Font_Style.Oblique)
	testing.expect_value(t, s.oblique_angle, 14)
}

// Percentage gaps parse (not negative ones), interpolate with percentages and
// lengths (the px and the % apart, as calc() mixes them).
@(test)
style_percent_gap :: proc(t: ^testing.T) {
	bad := new_ui("#x { row-gap: -10% }")
	testing.expect_value(t, len(gler.style_errors(bad)), 1)
	gler.destroy(bad)

	ui := new_ui(`
#b { flex-direction: row; width: 200px; column-gap: 10%; transition: column-gap 100ms linear }
#b.wide { column-gap: 30% }
#b.px { column-gap: 50px }
#b > * { width: 10px; height: 10px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "b", children = {gler.col(id = "a1"), gler.col(id = "a2")})}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	b := gler.find(ui, "b")
	gap :: proc(ui: ^gler.UI) -> f32 {
		return gler.rect(ui, gler.find(ui, "a2")).x - gler.rect(ui, gler.find(ui, "a1")).x - 10
	}
	testing.expect_value(t, gap(ui), 20)
	gler.set_classes(ui, b, "wide")
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, gap(ui), 40) // half way from 10% to 30% of 200px
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, gap(ui), 60)
	gler.set_classes(ui, b, "px")
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, gap(ui), 55) // half way from 30% to 50px: calc(15% + 25px)
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, gap(ui), 50)
}

// A logical property named in transition-property transitions the physical
// one it sets on that element: the left margin left to right, the right one
// right to left.
@(test)
style_logical_transitions :: proc(t: ^testing.T) {
	ui := new_ui(`
.m { margin-inline-start: 0px; transition: margin-inline-start 100ms linear; width: 10px; height: 10px }
.m.on { margin-inline-start: 40px }
#r { direction: rtl }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "l", class = "m"), gler.col(id = "r", class = "m")}))
	gler.update(ui)
	for id in ([]string{"l", "r"}) do gler.set_classes(ui, gler.find(ui, id), "m on")
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	l, r := gler.computed_style(ui, gler.find(ui, "l")), gler.computed_style(ui, gler.find(ui, "r"))
	testing.expect_value(t, l.margin[3], 20)
	testing.expect_value(t, l.margin[1], 0)
	testing.expect_value(t, r.margin[1], 20)
	testing.expect_value(t, r.margin[3], 0)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "p", children = {gler.col(id = "a"), gler.col(id = "b")})}))
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, s.inset[0], gler.Length{20, .Px})
	testing.expect_value(t, s.inset[3], gler.Length{15, .Px})
	p := gler.rect(ui, gler.find(ui, "p"))
	a := gler.rect(ui, gler.find(ui, "a"))
	testing.expect_value(t, a.y - p.y, 20)
	testing.expect_value(t, a.x - p.x, 15)
	b := gler.rect(ui, gler.find(ui, "b"))
	testing.expect_value(t, b.w, 160) // 200 - 2 * 20
	testing.expect_value(t, b.h, 60)
}

// thin, medium and thick work in the border-*-width longhands, as in
// border-width and outline-width.
@(test)
style_line_width_keywords_in_longhands :: proc(t: ^testing.T) {
	ui := new_ui(`#a { border: 1px solid; border-top-width: thin; border-right-width: medium; border-bottom-width: thick; outline: solid; outline-width: thick }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	s := gler.computed_style(ui, gler.find(ui, "a"))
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(ui)
	a := gler.computed_style(ui, gler.find(ui, "a"))
	cc := gler.Color{0x33, 0x66, 0x99, 255}
	testing.expect_value(t, a.border_colors, [4]gler.Color{cc, cc, cc, cc})
	testing.expect_value(t, a.outline_color, cc)
	testing.expect_value(t, a.caret_color, cc)
	testing.expect_value(t, a.decoration.color, cc)
	b := gler.computed_style(ui, gler.find(ui, "b"))
	testing.expect_value(t, b.border_colors[0], gler.Color{0xcc, 0x33, 0, 255})
}

// A number past the integer range is an error, not a cast of garbage.
@(test)
style_integer_properties_reject_out_of_range :: proc(t: ^testing.T) {
	for decl in ([]string{"order: 1e300", "line-clamp: 1e300", "z-index: 1e300", "z-index: 3000000000", "order: 1e309"}) {
		ui := new_ui(fmt.tprintf("#a {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// Every element kind appears in a bad selector's message; font and
// font-variant are suggested for typos.
@(test)
style_error_messages_list_every_kind_and_shorthand :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	_, err := gler.find_all(ui, "div")
	for kind in ([]string{"slider", "radio-group", "tabs", "dialog", "tooltip", "list"}) {
		testing.expectf(t, strings.contains(err, kind), "%s missing from %s", kind, err)
	}
	errs := gler.add_stylesheet(ui, "typo.css", "#x { font-varient: normal }")
	testing.expect_value(t, len(errs), 1)
	if len(errs) == 1 do testing.expectf(t, strings.contains(errs[0].message, "'font-variant'"), "%s", errs[0].message)
}

// Two values of each longhand as CSS, both valid and computing to different
// styles (scrollbar-color sets its two parts together). A property without
// them fails to compile here: add them with its PROP_INFO entry.
@(private)
PROP_SAMPLES := [gler.Prop][2]string {
	.Display                    = {"flex", "grid"},
	.Flex_Direction             = {"row", "column"},
	.Width                      = {"10px", "20px"},
	.Height                     = {"10px", "20px"},
	.Min_Width                  = {"10px", "20px"},
	.Min_Height                 = {"10px", "20px"},
	.Max_Width                  = {"100px", "200px"},
	.Max_Height                 = {"100px", "200px"},
	.Flex_Grow                  = {"1", "2"},
	.Flex_Shrink                = {"1", "2"},
	.Flex_Basis                 = {"10px", "20px"},
	.Padding_Top                = {"1px", "2px"},
	.Padding_Right              = {"1px", "2px"},
	.Padding_Bottom             = {"1px", "2px"},
	.Padding_Left               = {"1px", "2px"},
	.Margin_Top                 = {"1px", "2px"},
	.Margin_Right               = {"1px", "2px"},
	.Margin_Bottom              = {"1px", "2px"},
	.Margin_Left                = {"1px", "2px"},
	.Row_Gap                    = {"1px", "2px"},
	.Column_Gap                 = {"1px", "2px"},
	.Align_Items                = {"start", "center"},
	.Align_Self                 = {"start", "center"},
	.Justify_Content            = {"start", "center"},
	.Background_Color           = {"red", "blue"},
	.Color                      = {"red", "blue"},
	.Border_Top_Color           = {"red", "blue"},
	.Border_Right_Color         = {"red", "blue"},
	.Border_Bottom_Color        = {"red", "blue"},
	.Border_Left_Color          = {"red", "blue"},
	.Border_Top_Style           = {"solid", "dashed"},
	.Border_Right_Style         = {"solid", "dashed"},
	.Border_Bottom_Style        = {"solid", "dashed"},
	.Border_Left_Style          = {"solid", "dashed"},
	.Border_Top_Width           = {"1px", "2px"},
	.Border_Right_Width         = {"1px", "2px"},
	.Border_Bottom_Width        = {"1px", "2px"},
	.Border_Left_Width          = {"1px", "2px"},
	.Border_Top_Left_Radius     = {"1px", "2px"},
	.Border_Top_Right_Radius    = {"1px", "2px"},
	.Border_Bottom_Right_Radius = {"1px", "2px"},
	.Border_Bottom_Left_Radius  = {"1px", "2px"},
	.Opacity                    = {"0.5", "0.75"},
	.Font_Family                = {"Inter", "Other, Inter"},
	.Font_Size                  = {"10px", "20px"},
	.Font_Weight                = {"400", "700"},
	.Line_Height                = {"10px", "20px"},
	.Text_Align                 = {"left", "center"},
	.Caret_Color                = {"red", "blue"},
	.Accent_Color               = {"red", "blue"},
	.Outline_Width              = {"1px", "2px"},
	.Outline_Style              = {"solid", "dashed"},
	.Outline_Color              = {"red", "blue"},
	.Outline_Offset             = {"1px", "2px"},
	.User_Select                = {"auto", "none"},
	.Color_Scheme               = {"light", "dark"},
	.Overflow_X                 = {"hidden", "scroll"},
	.Overflow_Y                 = {"hidden", "scroll"},
	.White_Space                = {"pre-wrap", "pre"},
	.Overflow_Wrap              = {"normal", "anywhere"},
	.Cursor                     = {"pointer", "text"},
	.Scrollbar_Width            = {"auto", "thin"},
	.Scrollbar_Thumb            = {"red blue", "green yellow"},
	.Scrollbar_Track            = {"red blue", "green yellow"},
	.Position                   = {"static", "relative"},
	.Top                        = {"1px", "2px"},
	.Right                      = {"1px", "2px"},
	.Bottom                     = {"1px", "2px"},
	.Left                       = {"1px", "2px"},
	.Z_Index                    = {"1", "2"},
	.Object_Fit                 = {"fill", "cover"},
	.Transition_Property        = {"all", "opacity"},
	.Transition_Duration        = {"1s", "2s"},
	.Transition_Timing_Function = {"ease", "linear"},
	.Transition_Delay           = {"1s", "2s"},
	.Visibility                 = {"visible", "hidden"},
	.Box_Shadow                 = {"1px 1px red", "2px 2px red"},
	.Text_Overflow              = {"clip", "ellipsis"},
	.Flex_Wrap                  = {"nowrap", "wrap"},
	.Align_Content              = {"start", "center"},
	.Font_Style                 = {"oblique 10deg", "oblique 20deg"}, // the angle alone relayouts ('slnt' instances)
	.Font_Variant_Numeric       = {"normal", "tabular-nums"},
	.Letter_Spacing             = {"1px", "2px"},
	.Text_Decoration_Line       = {"none", "underline"},
	.Text_Decoration_Style      = {"solid", "dashed"},
	.Text_Decoration_Color      = {"red", "blue"},
	.Text_Decoration_Thickness  = {"1px", "2px"},
	.Transform                  = {"rotate(5deg)", "rotate(10deg)"},
	.Transform_Origin           = {"1px 1px", "2px 2px"},
	.Translate                  = {"1px", "2px"},
	.Rotate                     = {"5deg", "10deg"},
	.Scale                      = {"1.5", "2"},
	.Animation_Name             = {"none", "nothing"},
	.Animation_Duration         = {"1s", "2s"},
	.Animation_Timing_Function  = {"ease", "linear"},
	.Animation_Delay            = {"1s", "2s"},
	.Animation_Iteration_Count  = {"1", "2"},
	.Animation_Direction        = {"normal", "reverse"},
	.Animation_Fill_Mode        = {"none", "forwards"},
	.Animation_Play_State       = {"running", "paused"},
	.Leave_Animation            = {"none", "goes 100ms"},
	.Background_Image           = {"linear-gradient(red, blue)", "linear-gradient(blue, red)"},
	.Background_Size            = {"10px", "20px"},
	.Background_Position        = {"left", "right"},
	.Background_Repeat          = {"repeat", "no-repeat"},
	.Background_Origin          = {"padding-box", "content-box"},
	.Background_Clip            = {"border-box", "padding-box"},
	.Background_Attachment      = {"scroll", "fixed"},
	.Grid_Template_Columns      = {"10px", "20px"},
	.Grid_Template_Rows         = {"10px", "20px"},
	.Grid_Template_Areas        = {`"a"`, `"b"`},
	.Grid_Auto_Columns          = {"10px", "20px"},
	.Grid_Auto_Rows             = {"10px", "20px"},
	.Grid_Auto_Flow             = {"row", "column"},
	.Grid_Row_Start             = {"1", "2"},
	.Grid_Row_End               = {"1", "2"},
	.Grid_Column_Start          = {"1", "2"},
	.Grid_Column_End            = {"1", "2"},
	.Justify_Items              = {"start", "end"},
	.Justify_Self               = {"start", "end"},
	.Box_Sizing                 = {"border-box", "content-box"},
	.Order                      = {"1", "2"},
	.Aspect_Ratio               = {"1", "2"},
	.Object_Position            = {"left top", "right bottom"},
	.Pointer_Events             = {"auto", "none"},
	.Resize                     = {"none", "both"},
	.Field_Sizing               = {"fixed", "content"},
	.Scroll_Behavior            = {"auto", "smooth"},
	.Border_Image_Source        = {"linear-gradient(red, blue)", "linear-gradient(blue, red)"},
	.Border_Image_Slice         = {"10", "20"},
	.Border_Image_Width         = {"1", "2"},
	.Border_Image_Outset        = {"1px", "2px"},
	.Border_Image_Repeat        = {"stretch", "repeat"},
	.Text_Shadow                = {"1px 1px red", "2px 2px red"},
	.Isolation                  = {"auto", "isolate"},
	.Mix_Blend_Mode             = {"normal", "multiply"},
	.Will_Change                = {"auto", "opacity"},
	.Filter                     = {"blur(1px)", "blur(2px)"},
	.Backdrop_Filter            = {"blur(1px)", "blur(2px)"},
	.Clip_Path                  = {"inset(1px)", "inset(2px)"},
	.Mask_Image                 = {"linear-gradient(red, blue)", "linear-gradient(blue, red)"},
	.Mask_Mode                  = {"alpha", "luminance"},
	.Mask_Repeat                = {"repeat", "no-repeat"},
	.Mask_Position              = {"left", "right"},
	.Mask_Size                  = {"10px", "20px"},
	.Mask_Origin                = {"border-box", "content-box"},
	.Mask_Clip                  = {"border-box", "content-box"},
	.Mask_Composite             = {"add", "subtract"},
	.Direction                  = {"ltr", "rtl"},
	.Word_Spacing               = {"1px", "2px"},
	.Tab_Size                   = {"4", "8"},
	.Text_Transform             = {"none", "uppercase"},
	.Text_Indent                = {"1px", "2px"},
	.Word_Break                 = {"normal", "break-all"},
	.Line_Clamp                 = {"none", "2"},
	.Text_Align_Last            = {"auto", "center"},
	.Font_Stretch               = {"100%", "75%"},
	.Font_Variant_Ligatures     = {"normal", "none"},
	.Font_Variant_Caps          = {"normal", "small-caps"},
	.Font_Variant_East_Asian    = {"normal", "ruby"},
	.Font_Variant_Position      = {"normal", "super"},
	.Font_Feature_Settings      = {"normal", `"liga" 0`},
	.Hyphens                    = {"manual", "auto"},
	.Writing_Mode               = {"horizontal-tb", "vertical-rl"},
	.Text_Orientation           = {"mixed", "upright"},
	.Content                    = {"none", `"x"`},
	.Quotes                     = {"none", `"a" "b"`},
	.Counter_Reset              = {"none", "c"},
	.Counter_Increment          = {"none", "c"},
	.Counter_Set                = {"none", "c 2"},
	.Inline_Size                = {"10px", "20px"},
	.Block_Size                 = {"10px", "20px"},
	.Min_Inline_Size            = {"10px", "20px"},
	.Min_Block_Size             = {"10px", "20px"},
	.Max_Inline_Size            = {"10px", "20px"},
	.Max_Block_Size             = {"10px", "20px"},
	.Margin_Block_Start         = {"1px", "2px"},
	.Margin_Block_End           = {"1px", "2px"},
	.Margin_Inline_Start        = {"1px", "2px"},
	.Margin_Inline_End          = {"1px", "2px"},
	.Padding_Block_Start        = {"1px", "2px"},
	.Padding_Block_End          = {"1px", "2px"},
	.Padding_Inline_Start       = {"1px", "2px"},
	.Padding_Inline_End         = {"1px", "2px"},
	.Inset_Block_Start          = {"1px", "2px"},
	.Inset_Block_End            = {"1px", "2px"},
	.Inset_Inline_Start         = {"1px", "2px"},
	.Inset_Inline_End           = {"1px", "2px"},
	.Border_Block_Start_Width   = {"1px", "2px"},
	.Border_Block_End_Width     = {"1px", "2px"},
	.Border_Inline_Start_Width  = {"1px", "2px"},
	.Border_Inline_End_Width    = {"1px", "2px"},
	.Border_Block_Start_Style   = {"solid", "dashed"},
	.Border_Block_End_Style     = {"solid", "dashed"},
	.Border_Inline_Start_Style  = {"solid", "dashed"},
	.Border_Inline_End_Style    = {"solid", "dashed"},
	.Border_Block_Start_Color   = {"red", "blue"},
	.Border_Block_End_Color     = {"red", "blue"},
	.Border_Inline_Start_Color  = {"red", "blue"},
	.Border_Inline_End_Color    = {"red", "blue"},
	// imp/fontfeat
	.Font_Variation_Settings    = {`"wght" 400`, `"wght" 700`},
	.Font_Optical_Sizing        = {"auto", "none"},
	// imp/csslayers
	.Container_Type             = {"normal", "inline-size"},
	.Container_Name             = {"none", "card side"},
}

// The physical property logical property `name` sets in horizontal-tb,
// left to right (CSS Logical Properties 1).
@(private = "file")
physical_of :: proc(name: string) -> gler.Prop_Info {
	n := name
	for r in ([][2]string{{"inset-", ""}, {"inline-size", "width"}, {"block-size", "height"}, {"inline-start", "left"}, {"inline-end", "right"}, {"block-start", "top"}, {"block-end", "bottom"}}) {
		n, _ = strings.replace(n, r[0], r[1], 1, context.temp_allocator)
	}
	for info in gler.PROP_INFO do if info.name == n do return info
	panic(n)
}

// The property table (PROP_INFO) against what Gler does, property by
// property: a box with a child switches from one value to another
// (PROP_SAMPLES). Layout runs exactly for the .Layout ones (`same_layout`
// sees them; a missed .Ink one fails the checked ink comparison), the child
// takes an .Inherited value (and nothing else, but what .Reaching ones
// propagate), and an .Animated one transitions while the others change at
// once. Every value parses (its parser is the one the table names).
@(test)
style_prop_table :: proc(t: ^testing.T) {
	for info, p in gler.PROP_INFO {
		testing.expectf(t, info.name != "", "%v has no name", p)
		testing.expectf(t, (info.parse == .Keyword) == (len(info.options) > 0), "%v: keywords are for .Keyword properties", p)
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "@font-face { font-family: Other; src: url(assets/fonts/Inter-Bold.ttf) }\n")
	strings.write_string(&b, ".box { border-style: solid; outline-style: solid }\n.moving { transition: all 10s linear }\n")
	for info, p in gler.PROP_INFO {
		v := PROP_SAMPLES[p]
		fmt.sbprintf(&b, "#p%d.a {{ %s: %s }}\n#p%d.b {{ %s: %s }}\n", int(p), info.name, v[0], int(p), info.name, v[1])
	}
	for moving in ([]bool{false, true}) {
		ui := new_ui(strings.to_string(b))
		defer gler.destroy(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "samples: %v", gler.style_errors(ui))
		boxes := make([dynamic]gler.Desc, context.temp_allocator)
		for p in gler.Prop {
			class := "box a moving" if moving else "box a"
			append(&boxes, gler.col(id = fmt.tprintf("p%d", int(p)), class = class, children = {gler.col(id = fmt.tprintf("k%d", int(p)))}))
		}
		gler.mount(ui, gler.col(children = boxes[:]))
		gler.update(ui)
		for info, p in gler.PROP_INFO {
			box, kid := gler.find(ui, fmt.tprintf("p%d", int(p))), gler.find(ui, fmt.tprintf("k%d", int(p)))
			box_before, kid_before := gler.computed_style(ui, box), gler.computed_style(ui, kid)
			box_records, kid_records := gler.style_records(ui, box_before), gler.style_records(ui, kid_before)
			layouts := ui.perf.stages[.Layout].calls
			gler.set_class(ui, box, "a", false)
			gler.set_class(ui, box, "b", true)
			gler.update(ui)
			if moving {
				running := gler.transitions_running(ui, box) > 0
				// A logical property transitions as the physical one it sets.
				animated := .Animated in info.flags || (.Logical in info.flags && .Animated in physical_of(info.name).flags)
				testing.expectf(t, running == animated, "%s: transitions %v, PROP_INFO says animated %v", info.name, running, animated)
				continue
			}
			box_after, kid_after := gler.computed_style(ui, box), gler.computed_style(ui, kid)
			box_changed := without_records(box_before) != without_records(box_after) || box_records != gler.style_records(ui, box_after)
			kid_changed := without_records(kid_before) != without_records(kid_after) || kid_records != gler.style_records(ui, kid_after)
			testing.expectf(t, box_changed, "%s: %s and %s compute the same", info.name, PROP_SAMPLES[p][0], PROP_SAMPLES[p][1])
			laid_out := ui.perf.stages[.Layout].calls > layouts
			testing.expectf(t, laid_out == (info.effect == .Layout), "%s: layout ran %v, PROP_INFO's effect is %v", info.name, laid_out, info.effect)
			if .Inherited in info.flags {
				testing.expectf(t, kid_changed, "%s is inherited, but the child's style stayed", info.name)
			} else if .Reaching not_in info.flags {
				testing.expectf(t, !kid_changed, "%s is not inherited, but the child's style changed", info.name)
			}
		}
	}
}

// What a stylesheet written for the web says that needs no other look here: the
// absolute units, `unset`, `word-wrap`, @charset.
@(test)
style_common_web_css :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "web.css", `@charset "UTF-8";
#root { color: #ff0000; align-items: start; word-wrap: break-word }
#in { width: 1in; height: 72pt } #cm { width: 2.54cm; height: 25.4mm } #pc { width: 6pc; height: calc(101.6Q + 1in) }
text { color: #00ff00; width: 50px }
#a { color: unset; width: unset }
#g { grid-template-columns: unset; margin: unset }`)
	testing.expectf(t, len(errs) == 0, "%v", errs)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "in"), gler.col(id = "cm"), gler.col(id = "pc"), gler.text("a", id = "a"), gler.col(id = "g")}))
	gler.update(ui)
	for id, k in ([]string{"in", "cm", "pc"}) {
		r := gler.rect(ui, gler.find(ui, id))
		h: f32 = 192 if k == 2 else 96
		testing.expectf(t, abs(r.w - 96) < 0.01 && abs(r.h - h) < 0.01, "%s: %v", id, r)
	}
	a := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, a.color, gler.Color{255, 0, 0, 255})
	testing.expect_value(t, a.width, gler.Length{})
	testing.expect_value(t, a.overflow_wrap, gler.Overflow_Wrap.Break_Word)

	bad := gler.add_stylesheet(ui, "bad.css", `@charset "latin1";
text { color: revert; text-wrap: nowrap; z-index: 1.5; width: 3ex }`)
	want := []string {
		`@charset "latin1": a stylesheet is UTF-8`,
		"'revert' is not supported (use inherit, initial or unset)",
		"property 'text-wrap' is not supported ('white-space: pre' does not wrap)",
		"'z-index' takes auto or an integer, got '1.5'",
		"unsupported unit 'ex'",
	}
	testing.expect_value(t, len(bad), len(want))
	for w, k in want do if k < len(bad) do testing.expectf(t, strings.has_prefix(bad[k].message, w), "%q, want %q", bad[k].message, w)
}
