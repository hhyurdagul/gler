package skald_tests

import "core:testing"
import sk "../skald"

// What an independent review of layout and styles found.

// Two styles whose hashes are equal are still two styles: each box keeps its
// own.
@(test)
styles_with_one_hash_stay_apart :: proc(t: ^testing.T) {
	ui := new_ui(".tab { justify-content: center; cursor: pointer } .cell { justify-content: center; padding-left: 8px }")
	defer sk.destroy(ui)
	tab := sk.mount(ui, sk.col(class = "tab"))
	cell := sk.mount(ui, sk.col(class = "cell"))
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, tab).padding, [4]f32{})
	testing.expect_value(t, sk.computed_style(ui, cell).padding, [4]f32{0, 0, 0, 8})
	testing.expect_value(t, sk.computed_style(ui, cell).cursor, sk.computed_style(ui, sk.root(ui)).cursor)
}

// A new sibling leaves the baseline of a grid whose rows repeat to fill its
// height (debug builds stopped at the difference to a whole layout).
@(test)
baseline_of_a_grid_with_repeated_rows :: proc(t: ^testing.T) {
	css := `#r { flex-direction: row; align-items: baseline; height: 160px }
#g { display: grid; grid-auto-flow: column; grid-template-rows: repeat(auto-fill, 30px); height: 50% }
#big { font-size: 40px; align-self: baseline } #tall { align-self: baseline }`
	tree :: proc(more: bool) -> sk.Desc {
		grid := sk.col(id = "g", children = {sk.text("one", id = "tall"), sk.text("two", id = "big")})
		return sk.row(id = "r", children = {sk.text("x", id = "x"), grid, sk.text("new", id = "new")} if more else {sk.text("x", id = "x"), grid})
	}
	ui := new_ui(css)
	defer sk.destroy(ui)
	sk.mount(ui, tree(false))
	sk.update(ui)
	sk.add(ui, sk.find(ui, "r"), sk.text("new", id = "new"))
	sk.update(ui)
	fresh := new_ui(css)
	defer sk.destroy(fresh)
	sk.mount(fresh, tree(true))
	sk.update(fresh)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "x")).y, sk.rect(fresh, sk.find(fresh, "x")).y)
}

@(private = "file")
nest :: proc(ui: ^sk.UI, p: sk.Node, n: int) -> sk.Node {
	p := p
	for _ in 0 ..< n do p = sk.add(ui, p, sk.col())
	return p
}

// A dropdown at the limit keeps its options in its popup.
@(test)
deep_dropdown :: proc(t: ^testing.T) {
	for depth in ([]int{190, 197, 198, 199}) {
		ui := new_ui("", {300, 300})
		defer sk.destroy(ui)
		p := nest(ui, sk.root(ui), depth)
		d := sk.add(ui, p, sk.dropdown({"one", "two", "three"}))
		before := len(ui.nodes) - len(ui.free_list)
		sk.update(ui)
		for _ in 0 ..< 3 {
			sk.click(ui, d)
			sk.update(ui)
			popup := ui.nodes[d.index].first_child
			n := 0
			if popup != 0 do for c := ui.nodes[popup].first_child; c != 0; c = ui.nodes[c].next_sibling do n += 1
			testing.expectf(t, n == 3, "depth %d: popup %d holds %d options", depth, popup, n)
			sk.key_down(ui, .Escape)
			sk.update(ui)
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
		defer sk.destroy(ui)
		red := sk.add(ui, sk.root(ui), sk.col(class = "red"))
		box := sk.add(ui, red, sk.col(children = {sk.text("hello", id = "leaf")}))
		blue := sk.add(ui, sk.root(ui), sk.col(class = "blue"))
		p := nest(ui, blue, depth - 2)
		sk.update(ui)
		sk.move_node(ui, box, p)
		sk.update(ui)
		leaf := sk.find(ui, "leaf")
		par, _ := sk.parent(ui, leaf)
		s := sk.computed_style(ui, leaf)
		ps := sk.computed_style(ui, par)
		testing.expectf(t, s.font_size == ps.font_size && s.color == ps.color, "depth %d: %v and %v, its parent %v and %v", depth, s.font_size, s.color, ps.font_size, ps.color)
	}
}

// What the app puts in the rows of a list at the limit goes with them.
@(test)
deep_list :: proc(t: ^testing.T) {
	for depth in ([]int{190, 197, 198, 199}) {
		ui := new_ui(".l{height:100px;flex-shrink:0}", {300, 300})
		defer sk.destroy(ui)
		p := nest(ui, sk.root(ui), depth)
		l := sk.add(ui, p, sk.list(1000, 20, class = "l"))
		fill :: proc(ui: ^sk.UI) {
			for _ in 0 ..< 4 {
				sk.update(ui)
				evs := make([dynamic]sk.Node, context.temp_allocator)
				for ev in ui.events do if ev.kind == .Fill do append(&evs, ev.node)
				clear(&ui.events)
				for n in evs do if sk.is_valid(ui, n) do sk.add(ui, n, sk.text("row"))
			}
		}
		fill(ui)
		first := len(ui.nodes) - len(ui.free_list)
		for k in 1 ..= 20 {
			sk.scroll_to(ui, l, {0, f32(k * 400)})
			fill(ui)
		}
		last := len(ui.nodes) - len(ui.free_list)
		testing.expectf(t, last < first + 20, "depth %d: %d nodes, after scrolling %d", depth, first, last)
	}
}
