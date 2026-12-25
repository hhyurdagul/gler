package gler_tests

import "core:testing"
import "../gler"

// What an independent review of layout and styles found.

// Two styles whose hashes are equal are still two styles: each box keeps its
// own.
@(test)
styles_with_one_hash_stay_apart :: proc(t: ^testing.T) {
	ui := new_ui(".tab { justify-content: center; cursor: pointer } .cell { justify-content: center; padding-left: 8px }")
	defer gler.destroy(ui)
	tab := gler.mount(ui, gler.col(class = "tab"))
	cell := gler.mount(ui, gler.col(class = "cell"))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, tab).padding, [4]f32{})
	testing.expect_value(t, gler.computed_style(ui, cell).padding, [4]f32{0, 0, 0, 8})
	testing.expect_value(t, gler.computed_style(ui, cell).cursor, gler.computed_style(ui, gler.root(ui)).cursor)
}

// A new sibling leaves the baseline of a grid whose rows repeat to fill its
// height (debug builds stopped at the difference to a whole layout).
@(test)
baseline_of_a_grid_with_repeated_rows :: proc(t: ^testing.T) {
	css := `#r { flex-direction: row; align-items: baseline; height: 160px }
#g { display: grid; grid-auto-flow: column; grid-template-rows: repeat(auto-fill, 30px); height: 50% }
#big { font-size: 40px; align-self: baseline } #tall { align-self: baseline }`
	tree :: proc(more: bool) -> gler.Desc {
		grid := gler.col(id = "g", children = {gler.text("one", id = "tall"), gler.text("two", id = "big")})
		return gler.row(id = "r", children = {gler.text("x", id = "x"), grid, gler.text("new", id = "new")} if more else {gler.text("x", id = "x"), grid})
	}
	ui := new_ui(css)
	defer gler.destroy(ui)
	gler.mount(ui, tree(false))
	gler.update(ui)
	gler.add(ui, gler.find(ui, "r"), gler.text("new", id = "new"))
	gler.update(ui)
	fresh := new_ui(css)
	defer gler.destroy(fresh)
	gler.mount(fresh, tree(true))
	gler.update(fresh)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "x")).y, gler.rect(fresh, gler.find(fresh, "x")).y)
}

@(private = "file")
nest :: proc(ui: ^gler.UI, p: gler.Node, n: int) -> gler.Node {
	p := p
	for _ in 0 ..< n do p = gler.add(ui, p, gler.col())
	return p
}

// A dropdown at the limit keeps its options in its popup.
@(test)
deep_dropdown :: proc(t: ^testing.T) {
	for depth in ([]int{190, 197, 198, 199}) {
		ui := new_ui("", {300, 300})
		defer gler.destroy(ui)
		p := nest(ui, gler.root(ui), depth)
		d := gler.add(ui, p, gler.dropdown({"one", "two", "three"}))
		before := len(ui.nodes) - len(ui.free_list)
		gler.update(ui)
		for _ in 0 ..< 3 {
			gler.click(ui, d)
			gler.update(ui)
			popup := ui.nodes[d.index].first_child
			n := 0
			if popup != 0 do for c := ui.nodes[popup].first_child; c != 0; c = ui.nodes[c].next_sibling do n += 1
			testing.expectf(t, n == 3, "depth %d: popup %d holds %d options", depth, popup, n)
			gler.key_down(ui, .Escape)
			gler.update(ui)
		}
		after := len(ui.nodes) - len(ui.free_list)
		testing.expectf(t, after == before, "depth %d: %d nodes before, %d after opening and closing", depth, before, after)
	}
}

// Moving a box to the limit styles and lays out what goes beside it.
@(test)
deep_move_restyles :: proc(t: ^testing.T) {
	for depth in ([]int{198, 199, 200}) {
		ui := new_ui(".red { color: #f00; font-size: 30px } .blue { color: #00f; font-size: 10px }", {300, 300})
		defer gler.destroy(ui)
		red := gler.add(ui, gler.root(ui), gler.col(class = "red"))
		box := gler.add(ui, red, gler.col(children = {gler.text("hello", id = "leaf")}))
		blue := gler.add(ui, gler.root(ui), gler.col(class = "blue"))
		p := nest(ui, blue, depth - 2)
		gler.update(ui)
		gler.move_node(ui, box, p)
		gler.update(ui)
		leaf := gler.find(ui, "leaf")
		par, _ := gler.parent(ui, leaf)
		s := gler.computed_style(ui, leaf)
		ps := gler.computed_style(ui, par)
		testing.expectf(t, s.font_size == ps.font_size && s.color == ps.color, "depth %d: %v and %v, its parent %v and %v", depth, s.font_size, s.color, ps.font_size, ps.color)
	}
}

// What the app puts in the rows of a list at the limit goes with them.
@(test)
deep_list :: proc(t: ^testing.T) {
	for depth in ([]int{190, 197, 198, 199}) {
		ui := new_ui(".l{height:100px;flex-shrink:0}", {300, 300})
		defer gler.destroy(ui)
		p := nest(ui, gler.root(ui), depth)
		l := gler.add(ui, p, gler.list(1000, 20, class = "l"))
		fill :: proc(ui: ^gler.UI) {
			for _ in 0 ..< 4 {
				gler.update(ui)
				evs := make([dynamic]gler.Node, context.temp_allocator)
				for ev in ui.events do if ev.kind == .Fill do append(&evs, ev.node)
				clear(&ui.events)
				for n in evs do if gler.is_valid(ui, n) do gler.add(ui, n, gler.text("row"))
			}
		}
		fill(ui)
		first := len(ui.nodes) - len(ui.free_list)
		for k in 1 ..= 20 {
			gler.scroll_to(ui, l, {0, f32(k * 400)})
			fill(ui)
		}
		last := len(ui.nodes) - len(ui.free_list)
		testing.expectf(t, last < first + 20, "depth %d: %d nodes, after scrolling %d", depth, first, last)
	}
}
