package gler_tests

import "core:testing"
import "../gler"

// A progress bar: a 200px track holding a fill whose width is its
// `--value`, set by the app.
@(private = "file")
PROGRESS_CSS :: `
.track { width: 200px; height: 10px; flex-shrink: 0 }
.fill { width: var(--value, 0%); background: var(--swatch, #0000ff) }
`

@(private = "file")
progress_ui :: proc(css := PROGRESS_CSS) -> ^gler.UI {
	ui := new_ui(css)
	gler.mount(ui, gler.col(children = {
		gler.row(id = "track", class = "track", children = {gler.col(id = "fill", class = "fill")}),
		gler.text("Other", id = "other"),
	}))
	gler.update(ui)
	return ui
}

// A value a width reads lays the node out again, and only it is styled.
@(test)
node_var_drives_layout :: proc(t: ^testing.T) {
	ui := progress_ui()
	defer gler.destroy(ui)
	fill := gler.find(ui, "fill")
	testing.expect_value(t, gler.rect(ui, fill).w, 0)

	styled := ui.nodes_styled
	layouts := ui.perf.stages[.Layout].calls
	testing.expect_value(t, gler.set_var(ui, fill, "--value", "40%"), "")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 80)
	testing.expect_value(t, ui.nodes_styled - styled, 1)
	testing.expect(t, ui.perf.stages[.Layout].calls > layouts)

	// The same value again changes nothing.
	styled = ui.nodes_styled
	testing.expect_value(t, gler.set_var(ui, fill, "--value", " 40% "), "")
	gler.update(ui)
	testing.expect_value(t, ui.nodes_styled, styled)

	gler.set_var(ui, fill, "--value", "calc(25% + 10px)")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 60)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
}

// A value only paint reads repaints without laying anything out.
@(test)
node_var_paint_only :: proc(t: ^testing.T) {
	ui := progress_ui()
	defer gler.destroy(ui)
	fill := gler.find(ui, "fill")
	gler.set_var(ui, fill, "--value", "50%")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, fill).background, [4]u8{0, 0, 255, 255})

	layouts := ui.perf.stages[.Layout].calls
	gler.set_var(ui, fill, "--swatch", "rgb(255, 0, 0)")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, fill).background, [4]u8{255, 0, 0, 255})
	testing.expect_value(t, ui.perf.stages[.Layout].calls, layouts)
	testing.expect_value(t, gler.rect(ui, fill).w, 100)
}

// Descendants inherit a node's custom property; its whole subtree, and
// nothing else, is styled again.
@(test)
node_var_inherits :: proc(t: ^testing.T) {
	ui := new_ui(`
#box { --c: #000000 }
.ink { color: var(--c) }
`)
	defer gler.destroy(ui)
	box := gler.mount(ui, gler.col(id = "box", children = {
		gler.text("A", id = "a", class = "ink"),
		gler.col(children = {gler.text("B", id = "b", class = "ink")}),
	}))
	gler.mount(ui, gler.text("Other", class = "ink"))
	gler.update(ui)
	styled := ui.nodes_styled
	gler.set_var(ui, box, "--c", "#00ff00")
	gler.update(ui)
	testing.expect_value(t, ui.nodes_styled - styled, 4) // box, a, the col, b
	for id in ([]string{"a", "b"}) do testing.expect_value(t, gler.computed_style(ui, gler.find(ui, id)).color, [4]u8{0, 255, 0, 255})

	// A descendant's own declaration still wins below it.
	gler.set_var(ui, gler.find(ui, "a"), "--c", "#ff0000")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).color, [4]u8{255, 0, 0, 255})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "b")).color, [4]u8{0, 255, 0, 255})
}

// A node's value wins over the sheets' normal declarations, not their
// important ones; removing it brings the sheets' back, and replacing the
// sheet keeps it.
@(test)
node_var_precedence_and_removal :: proc(t: ^testing.T) {
	ui := progress_ui(PROGRESS_CSS + `.fill { --value: 10% }`)
	defer gler.destroy(ui)
	fill := gler.find(ui, "fill")
	testing.expect_value(t, gler.rect(ui, fill).w, 20)
	gler.set_var(ui, fill, "--value", "40%")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 80)

	gler.add_stylesheet(ui, "test.css", PROGRESS_CSS + `.fill { --value: 30% }`)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 80)

	gler.add_stylesheet(ui, "test.css", PROGRESS_CSS + `.fill { --value: 30% !important }`)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 60)

	gler.add_stylesheet(ui, "test.css", PROGRESS_CSS + `.fill { --value: 10% }`)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 80)
	testing.expect_value(t, gler.set_var(ui, fill, "--value", ""), "")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 20)

	// `initial` unsets it on the node: the fallback.
	gler.set_var(ui, fill, "--value", "initial")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 0)
}

// Values that cannot be a custom property's are refused; the node keeps
// what it had.
@(test)
node_var_bad_values :: proc(t: ^testing.T) {
	ui := progress_ui()
	defer gler.destroy(ui)
	fill := gler.find(ui, "fill")
	gler.set_var(ui, fill, "--value", "40%")
	for bad in ([]string{"10%; color: red", "calc(10% + 1px", "10%)", "10% !important", "var(--other)", "{ 10% }", "'open"}) {
		testing.expectf(t, gler.set_var(ui, fill, "--value", bad) != "", "%q was taken", bad)
	}
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, fill).w, 80)
	// A value that is one but not a width is a style error, as a sheet's.
	testing.expect_value(t, gler.set_var(ui, fill, "--value", "red"), "")
	gler.update(ui)
	testing.expect(t, len(gler.style_errors(ui)) > 0)
}

// A node's values go with it: a node built in its slot has none.
@(test)
node_var_dropped_node :: proc(t: ^testing.T) {
	ui := progress_ui()
	defer gler.destroy(ui)
	track := gler.find(ui, "track")
	fill := gler.find(ui, "fill")
	gler.set_var(ui, fill, "--value", "40%")
	gler.set_var(ui, fill, "--swatch", "#ff0000")
	gler.update(ui)
	gler.remove(ui, fill)
	gler.update(ui)
	testing.expect(t, !gler.is_valid(ui, fill))
	again := gler.add(ui, track, gler.col(class = "fill"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, again).w, 0)
	testing.expect_value(t, gler.computed_style(ui, again).background, [4]u8{0, 0, 255, 255})
}

// An ancestor that declares a custom property from a node's value passes
// it down from what restyles keep of it (`node_vars_store`), which must
// outlive the value it was resolved from.
@(test)
node_var_kept_by_restyles :: proc(t: ^testing.T) {
	ui := new_ui(`
.c { --w: var(--value) }
.h { width: var(--w); height: 10px }
.h.x { background: #ff0000 }
`)
	defer gler.destroy(ui)
	p := gler.mount(ui, gler.col(children = {gler.col(class = "c", children = {gler.row(children = {gler.col(id = "h", class = "h")})})}))
	h := gler.find(ui, "h")
	// 30px is kept by the first walk past; 50px replaces the value (and
	// frees the 30px set first); the next 30px resolves alike, so the next
	// walk takes what the first kept.
	values := []string{"30px", "50px", "30px"}
	for v, k in values {
		gler.set_var(ui, p, "--value", v)
		gler.update(ui)
		testing.expectf(t, gler.rect(ui, h).w == (30 if v == "30px" else 50), "%s: width %v", v, gler.rect(ui, h).w)
		if k % 2 == 1 do continue
		// A restyle of .h alone walks past p and .c.
		gler.set_class(ui, h, "x", k == 0)
		gler.update(ui)
		testing.expectf(t, gler.rect(ui, h).w == 30, "%s after a walk past: width %v", v, gler.rect(ui, h).w)
	}
}
