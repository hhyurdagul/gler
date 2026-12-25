package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(test)
cursor_keywords_and_images :: proc(t: ^testing.T) {
	src := raster.make_canvas(4, 4, {255, 0, 0, 255})
	png, ok := raster.encode_png(&src, context.temp_allocator)
	raster.destroy_canvas(&src)
	testing.expect(t, ok)

	ui := new_ui(`
#root { flex-direction: row; align-items: flex-start }
col { width: 20px; height: 20px }
#grab { cursor: grab }
#zoom { cursor: zoom-in }
#corner { cursor: nw-resize }
#img { cursor: url(missing.png), url(hand) 2 3, pointer }
#img > col { width: 10px; height: 10px }
#clamped { cursor: url("hand") 10 10, auto }
#fallback { cursor: url(missing.png) 1 1, not-allowed }
`, {200, 40})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "hand", png), "")
	root := gler.mount(ui, gler.col(id = "root"))
	for id in ([]string{"grab", "zoom", "corner", "img", "clamped", "fallback"}) do gler.add(ui, root, gler.col(id = id))
	gler.add(ui, gler.find(ui, "img"), gler.col(id = "inner"))
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))

	center :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
		r := gler.rect(ui, gler.find(ui, id))
		return {r.x + r.w - 2, r.y + r.h - 2}
	}
	testing.expect_value(t, gler.cursor_at(ui, center(ui, "grab")), gler.Cursor.Grab)
	testing.expect_value(t, gler.cursor_at(ui, center(ui, "zoom")), gler.Cursor.Zoom_In)
	testing.expect_value(t, gler.cursor_at(ui, center(ui, "corner")), gler.Cursor.Nw_Resize)
	_, _, has := gler.cursor_image_at(ui, center(ui, "grab"))
	testing.expect(t, !has)

	// The first image that loads, its hotspot; the keyword is the fallback.
	name, hot, found := gler.cursor_image_at(ui, center(ui, "img"))
	testing.expect(t, found && name == "hand" && hot == [2]i32{2, 3}, fmt.tprintf("%v %v %v", name, hot, found))
	testing.expect_value(t, gler.cursor_at(ui, center(ui, "img")), gler.Cursor.Pointer)
	// Inherited by children.
	r := gler.rect(ui, gler.find(ui, "inner"))
	name, _, found = gler.cursor_image_at(ui, {r.x + 1, r.y + 1})
	testing.expect(t, found && name == "hand")
	// The hotspot stays inside the image.
	_, hot, _ = gler.cursor_image_at(ui, center(ui, "clamped"))
	testing.expect_value(t, hot, [2]i32{3, 3})
	// No image loads: the keyword.
	_, _, found = gler.cursor_image_at(ui, center(ui, "fallback"))
	testing.expect(t, !found)
	testing.expect_value(t, gler.cursor_at(ui, center(ui, "fallback")), gler.Cursor.Not_Allowed)
}

@(test)
cursor_values_are_validated :: proc(t: ^testing.T) {
	bad := []string {
		"cursor: url(a.png)",
		"cursor: pointer, url(a.png)",
		"cursor: url(a.png) 1, auto",
		"cursor: url(a.png) -1 2, auto",
		"cursor: hand",
		"cursor: linear-gradient(red, blue), auto",
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}
