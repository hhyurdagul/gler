package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "hand", png), "")
	root := sk.mount(ui, sk.col(id = "root"))
	for id in ([]string{"grab", "zoom", "corner", "img", "clamped", "fallback"}) do sk.add(ui, root, sk.col(id = id))
	sk.add(ui, sk.find(ui, "img"), sk.col(id = "inner"))
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))

	center :: proc(ui: ^sk.UI, id: string) -> [2]f32 {
		r := sk.rect(ui, sk.find(ui, id))
		return {r.x + r.w - 2, r.y + r.h - 2}
	}
	testing.expect_value(t, sk.cursor_at(ui, center(ui, "grab")), sk.Cursor.Grab)
	testing.expect_value(t, sk.cursor_at(ui, center(ui, "zoom")), sk.Cursor.Zoom_In)
	testing.expect_value(t, sk.cursor_at(ui, center(ui, "corner")), sk.Cursor.Nw_Resize)
	_, _, has := sk.cursor_image_at(ui, center(ui, "grab"))
	testing.expect(t, !has)

	// The first image that loads, its hotspot; the keyword is the fallback.
	name, hot, found := sk.cursor_image_at(ui, center(ui, "img"))
	testing.expect(t, found && name == "hand" && hot == [2]i32{2, 3}, fmt.tprintf("%v %v %v", name, hot, found))
	testing.expect_value(t, sk.cursor_at(ui, center(ui, "img")), sk.Cursor.Pointer)
	// Inherited by children.
	r := sk.rect(ui, sk.find(ui, "inner"))
	name, _, found = sk.cursor_image_at(ui, {r.x + 1, r.y + 1})
	testing.expect(t, found && name == "hand")
	// The hotspot stays inside the image.
	_, hot, _ = sk.cursor_image_at(ui, center(ui, "clamped"))
	testing.expect_value(t, hot, [2]i32{3, 3})
	// No image loads: the keyword.
	_, _, found = sk.cursor_image_at(ui, center(ui, "fallback"))
	testing.expect(t, !found)
	testing.expect_value(t, sk.cursor_at(ui, center(ui, "fallback")), sk.Cursor.Not_Allowed)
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
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
}
