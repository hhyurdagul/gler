package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Pixels in node `id`'s box within `tol` of `want`.
@(private = "file")
count_color :: proc(c: ^raster.Canvas, ui: ^gler.UI, id: string, want: [3]u8, tol := 40) -> int {
	r := gler.rect(ui, gler.find(ui, id))
	n := 0
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
		p := raster.pixel(c, x, y)
		if abs(int(p[0]) - int(want[0])) <= tol && abs(int(p[1]) - int(want[1])) <= tol && abs(int(p[2]) - int(want[2])) <= tol do n += 1
	}
	return n
}

@(test)
pseudo_element_selectors_are_validated :: proc(t: ^testing.T) {
	good := []string {
		"input::placeholder { color: red }",
		"textarea::PLACEHOLDER { font-style: italic }",
		"::selection { background-color: yellow }",
		".note text::selection { color: white }",
		"dialog::backdrop { background: linear-gradient(red, blue) }",
		"#a, input::placeholder { opacity: .5 }",
		"input::before { color: red }", // valid; a field generates nothing
		"col:after { content: 'x' }",
	}
	bad := []string {
		"input::marker { color: red }",
		"input::placeholder:hover { color: red }",
		"input::placeholder .x { color: red }",
		"input:: { color: red }",
	}
	for src in good {
		ui := new_ui(src)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", src, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for src in bad {
		ui := new_ui(src)
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", src, gler.style_errors(ui))
		gler.destroy(ui)
	}
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.input(placeholder = "x"))
	nodes, err := gler.find_all(ui, "input::placeholder", allocator = context.temp_allocator)
	testing.expect(t, len(nodes) == 0 && err != "", "select() refuses pseudo-elements")
}

@(test)
placeholder_pseudo_element_styles_only_the_placeholder :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 10px; gap: 10px; align-items: flex-start }
input { color: #0000ff; font-size: 24px; height: 40px; width: 300px }
#red::placeholder { color: #ff0000 }
`, {400, 200})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.input(id = "red", placeholder = "MMMM"))
	gler.add(ui, root, gler.input(id = "ua", placeholder = "MMMM"))
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	// Its own rule; else the UA sheet's gray, not the field's blue.
	testing.expect(t, count_color(&canvas, ui, "red", {255, 0, 0}) > 20)
	testing.expect(t, count_color(&canvas, ui, "ua", {0x6b, 0x70, 0x79}, 20) > 20)
	testing.expect_value(t, count_color(&canvas, ui, "ua", {0, 0, 255}), 0)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "red")).color, gler.Color{0, 0, 255, 255})
}

@(test)
selection_pseudo_element_colors_selected_text :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 10px; align-items: flex-start }
input { color: #000000; font-size: 24px; height: 40px; width: 300px; border: none; outline: none; background: #ffffff }
input::selection { background-color: #00ff00; color: #ff00ff }
`, {400, 100})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	field := gler.add(ui, root, gler.input(id = "f", value = "MMMM"))
	gler.focus(ui, field)
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect(t, count_color(&canvas, ui, "f", {0, 255, 0}) > 100, "selection background")
	testing.expect(t, count_color(&canvas, ui, "f", {255, 0, 255}) > 20, "selected text in ::selection color")
	testing.expect_value(t, count_color(&canvas, ui, "f", {0, 0, 0}), 0)
}

@(test)
backdrop_pseudo_element_paints_under_open_dialog :: proc(t: ^testing.T) {
	for custom in ([]bool{false, true}) {
		css := ":root { background: #ffffff } dialog { width: 50px; height: 50px }"
		if custom do css = fmt.tprintf("%s dialog::backdrop {{ background: rgb(255 0 0 / 50%%) }}", css)
		ui := new_ui(css, {200, 200})
		root := gler.mount(ui, gler.col(id = "root"))
		dlg := gler.add(ui, root, gler.dialog(id = "d"))
		gler.open_dialog(ui, dlg)
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
		canvas := gler.render(ui)
		got := raster.pixel(&canvas, 5, 5)
		want := [4]u8{255, 128, 128, 255} if custom else [4]u8{153, 153, 153, 255}
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(want[k])) > 2 do ok = false
		testing.expectf(t, ok, "custom=%v: corner %v, want %v", custom, got, want)
		raster.destroy_canvas(&canvas)
		gler.destroy(ui)
	}
}
