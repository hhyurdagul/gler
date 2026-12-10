package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

WRAP_BASE :: `
#root { align-items: flex-start }
#box { flex-direction: row; flex-wrap: wrap; width: 220px; gap: 10px; align-items: flex-start }
.item { width: 60px; height: 20px; flex-shrink: 0 }
`

@(private = "file")
mount_items :: proc(ui: ^sk.UI) {
	IDS :: [?]string{"i0", "i1", "i2", "i3", "i4"}
	root := sk.mount(ui, sk.col(id = "root"))
	box := sk.add(ui, root, sk.row(id = "box"))
	for id in IDS do sk.add(ui, box, sk.col(id = id, class = "item"))
	sk.update(ui)
}

@(private = "file")
at :: proc(ui: ^sk.UI, id: string) -> [2]f32 {
	r := sk.rect(ui, sk.find(ui, id))
	box := sk.rect(ui, sk.find(ui, "box"))
	return {r.x - box.x, r.y - box.y}
}

@(test)
flex_wrap_breaks_rows_into_lines :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE, {400, 300})
	defer sk.destroy(ui)
	mount_items(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	// 3 × 60 + 2 × 10 = 200 fits 220; the fourth item starts a line.
	testing.expect_value(t, at(ui, "i2"), [2]f32{140, 0})
	testing.expect_value(t, at(ui, "i3"), [2]f32{0, 30})
	testing.expect_value(t, at(ui, "i4"), [2]f32{70, 30})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "box")).h, 50)
}

@(test)
flex_wrap_grows_each_line_on_its_own :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + ".item { flex-grow: 1 }", {400, 300})
	defer sk.destroy(ui)
	mount_items(ui)
	testing.expect(t, abs(sk.rect(ui, sk.find(ui, "i0")).w - 200.0 / 3) < 0.01)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "i3")).w, 105)
	testing.expect_value(t, at(ui, "i4"), [2]f32{115, 30})
}

@(test)
align_content_spreads_lines :: proc(t: ^testing.T) {
	Case :: struct {
		css:    string,
		first:  f32, // y of the first line's items
		second: f32, // and the second's
	}
	cases := []Case {
		{"#box { height: 200px }", 0, 105}, // normal = stretch: each line grows by 75
		{"#box { height: 200px; align-content: flex-start }", 0, 30},
		{"#box { height: 200px; align-content: center }", 75, 105},
		{"#box { height: 200px; align-content: end }", 150, 180},
		{"#box { height: 200px; align-content: space-between }", 0, 180},
		{"#box { height: 200px; align-content: space-around }", 37.5, 142.5},
		{"#box { height: 200px; align-content: space-evenly }", 50, 130},
		{"#box { height: 200px; align-content: start; flex-wrap: wrap-reverse }", 180, 150},
	}
	for c in cases {
		ui := new_ui(strings.concatenate({WRAP_BASE, c.css}, context.temp_allocator), {400, 300})
		mount_items(ui)
		testing.expectf(t, at(ui, "i0").y == c.first && at(ui, "i3").y == c.second, "%s: lines at %v, %v", c.css, at(ui, "i0").y, at(ui, "i3").y)
		sk.destroy(ui)
	}
}

@(test)
flex_wrap_columns_against_a_definite_height :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + "#box { flex-flow: column wrap; width: auto; height: 70px }", {400, 300})
	defer sk.destroy(ui)
	mount_items(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	// Two items per 70px column; columns stack across, 10px apart.
	testing.expect_value(t, at(ui, "i1"), [2]f32{0, 30})
	testing.expect_value(t, at(ui, "i2"), [2]f32{70, 0})
	testing.expect_value(t, at(ui, "i4"), [2]f32{140, 0})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "box")).w, 200)
}

@(test)
flex_wrap_restyle_relays_out :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + "#box.one { flex-wrap: nowrap }", {400, 300})
	defer sk.destroy(ui)
	mount_items(ui)
	sk.set_class(ui, sk.find(ui, "box"), "one", true)
	sk.update(ui)
	testing.expect_value(t, at(ui, "i3"), [2]f32{210, 0})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "box")).h, 20)
}
