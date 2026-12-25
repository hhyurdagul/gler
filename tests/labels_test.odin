package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

// Labeled screenshots tag the controls one can reach: not `visibility:
// hidden` ones nor those behind an open dialog; a transformed one is tagged
// where it shows.
@(test)
labels_tag_only_reachable_visible_controls_where_they_show :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 40px; gap: 40px; align-items: flex-start }
#ghost { visibility: hidden }
#moved { transform: translateX(150px) }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.dialog(id = "dlg", children = {gler.button("In", Msg.Inc, id = "in")}))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("Ghost", Msg.Inc, id = "ghost"),
		gler.button("Moved", Msg.Inc, id = "moved"),
		gler.button("Back", Msg.Inc, id = "back"),
	}))
	tags :: proc(ui: ^gler.UI, id: string, shift: f32) -> int {
		c := gler.render(ui, labels = true)
		defer raster.destroy_canvas(&c)
		r := gler.rect(ui, gler.find(ui, id))
		n := 0
		magenta := [4]u8{214, 36, 127, 255}
		for y in int(r.y - 16) ..< int(r.y) do for x in int(r.x + shift) ..< int(r.x + shift + 30) do if raster.pixel(&c, x, y) == magenta do n += 1
		return n
	}
	testing.expect(t, tags(ui, "back", 0) > 100)
	testing.expect_value(t, tags(ui, "ghost", 0), 0)
	testing.expect(t, tags(ui, "moved", 150) > 100)
	testing.expect_value(t, tags(ui, "moved", 0), 0)
	gler.open_dialog(ui, gler.find(ui, "dlg"))
	testing.expect_value(t, tags(ui, "back", 0), 0)
}
