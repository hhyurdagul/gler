package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
	defer sk.destroy(ui)
	sk.mount(ui, sk.dialog(id = "dlg", children = {sk.button("In", Msg.Inc, id = "in")}))
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("Ghost", Msg.Inc, id = "ghost"),
		sk.button("Moved", Msg.Inc, id = "moved"),
		sk.button("Back", Msg.Inc, id = "back"),
	}))
	tags :: proc(ui: ^sk.UI, id: string, shift: f32) -> int {
		c := sk.render(ui, labels = true)
		defer raster.destroy_canvas(&c)
		r := sk.rect(ui, sk.find(ui, id))
		n := 0
		magenta := [4]u8{214, 36, 127, 255}
		for y in int(r.y - 16) ..< int(r.y) do for x in int(r.x + shift) ..< int(r.x + shift + 30) do if raster.pixel(&c, x, y) == magenta do n += 1
		return n
	}
	testing.expect(t, tags(ui, "back", 0) > 100)
	testing.expect_value(t, tags(ui, "ghost", 0), 0)
	testing.expect(t, tags(ui, "moved", 150) > 100)
	testing.expect_value(t, tags(ui, "moved", 0), 0)
	sk.open_dialog(ui, sk.find(ui, "dlg"))
	testing.expect_value(t, tags(ui, "back", 0), 0)
}
