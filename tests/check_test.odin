package gler_tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(test)
usability_checks_find_each_problem :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #111111 }
#tiny { width: 16px; height: 16px; padding: 0; border: none; font-size: 10px; line-height: 12px }
#tiny-off { width: 16px; height: 16px; padding: 0; border: none; font-size: 10px; line-height: 12px }
#narrow { width: 30px; white-space: pre }
#faint { color: #9a9a9a }
#big-faint { color: #8a8a8a; font-size: 24px }
#under { width: 80px; height: 32px }
#over { width: 80px; height: 32px; margin-top: -32px; background: #eeeeee }
#wide { width: 1000px; height: 10px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("x", Msg.Inc, id = "tiny"),
		gler.button("x", Msg.Inc, id = "tiny-off", disabled = true), // disabled: exempt
		gler.text("a long line of text", id = "narrow"),
		gler.text("faint", id = "faint"),
		gler.text("large faint", id = "big-faint"), // 3:1 is enough for large text
		gler.button("under", Msg.Inc, id = "under"),
		gler.col(id = "over"),
		gler.col(id = "wide"),
	}))
	issues := gler.check_usability(ui, allocator = context.temp_allocator)
	Found :: struct {
		id:   string,
		kind: gler.Issue_Kind,
	}
	got := make(map[Found]bool, context.temp_allocator)
	for it in issues do got[{gler.node_id(ui, it.node), it.kind}] = true
	want := []Found{{"tiny", .Small_Target}, {"narrow", .Cut_Off}, {"faint", .Low_Contrast}, {"under", .Covered}, {"wide", .Off_Window}}
	for w in want do testing.expectf(t, got[w], "missing %v in %v", w, issues)
	testing.expectf(t, len(issues) == len(want), "unexpected issues: %v", issues)

	// Contrast math (WCAG): black on white is 21:1; #777 on white just misses 4.5.
	testing.expect(t, abs(gler.contrast_ratio({0, 0, 0, 255}, {255, 255, 255, 255}) - 21) < 0.001)
	r := gler.contrast_ratio({0x77, 0x77, 0x77, 255}, {255, 255, 255, 255})
	testing.expect(t, r > 4.4 && r < 4.5)

	// Options: a smaller target size accepts the 16px button.
	small := gler.check_usability(ui, gler.find(ui, "tiny"), {min_target = 16}, context.temp_allocator)
	testing.expect_value(t, len(small), 0)
}

@(test)
check_skips_what_an_open_dialog_made_inert :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #111111 }
#behind { width: 16px; height: 16px; padding: 0; border: none }
#inside { width: 16px; height: 16px; padding: 0; border: none }
#ok { width: 80px; height: 32px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("x", Msg.Inc, id = "behind"),
		gler.button("fine", Msg.Inc, id = "ok"),
	}))
	gler.mount(ui, gler.dialog(id = "confirm", children = {gler.button("x", Msg.Dec, id = "inside")}))

	ids :: proc(ui: ^gler.UI, issues: []gler.Issue) -> (out: [dynamic]string) {
		out = make([dynamic]string, context.temp_allocator)
		for it in issues do append(&out, fmt.tprintf("%s:%v", gler.node_id(ui, it.node), it.kind))
		return
	}
	closed := ids(ui, gler.check_usability(ui, allocator = context.temp_allocator))
	testing.expect_value(t, len(closed), 2) // the 16px button: small target, text cut off
	for c in closed do testing.expectf(t, strings.has_prefix(c, "behind:"), "got %v", closed[:])

	// With the dialog open, what is behind it is neither covered by the
	// backdrop nor a target: only the dialog itself is audited.
	gler.open_dialog(ui, gler.find(ui, "confirm"))
	open := ids(ui, gler.check_usability(ui, allocator = context.temp_allocator))
	testing.expect_value(t, len(open), 2)
	for c in open do testing.expectf(t, strings.has_prefix(c, "inside:"), "got %v", open[:]) // none behind, none covered
}

@(private = "file")
issue_names :: proc(ui: ^gler.UI, issues: []gler.Issue) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	for it in issues do append(&out, fmt.tprintf("%s:%v", gler.node_id(ui, it.node), it.kind))
	return out
}

// `visibility: hidden` is not seen or hit: none of the checks is about the
// node itself; a visible child of it is still checked.
@(test)
check_skips_nodes_that_are_not_visible :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #111111 }
.ghost { visibility: hidden }
.shown { visibility: visible }
.tiny { width: 16px; height: 16px; padding: 0; border: none; font-size: 10px; line-height: 12px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("x", Msg.Inc, id = "hidden-tiny", class = "tiny ghost"),
		gler.col(class = "ghost", children = {gler.button("x", Msg.Inc, id = "shown-tiny", class = "tiny shown")}),
	}))
	got := issue_names(ui, gler.check_usability(ui, allocator = context.temp_allocator))
	for g in got do testing.expectf(t, strings.has_prefix(g, "shown-tiny:"), "unexpected %s in %v", g, got[:])
	testing.expect_value(t, len(got), 1) // small target (the text fits)
}

// Boxes are where they are drawn: a transform can take a node out of the
// window (and what is at its untransformed place is not covering it), or
// shrink its target.
@(test)
check_follows_transforms :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #111111 }
#moved { width: 80px; height: 32px; transform: translateX(1000px) }
#shrunk { width: 80px; height: 32px; transform: scale(0.25); transform-origin: 0 0 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("a", Msg.Inc, id = "moved"),
		gler.button("b", Msg.Inc, id = "shrunk"),
	}))
	got := issue_names(ui, gler.check_usability(ui, allocator = context.temp_allocator))
	testing.expect_value(t, len(got), 2)
	testing.expect(t, slice.contains(got[:], "moved:Off_Window"), fmt.tprintf("%v", got[:]))
	testing.expect(t, slice.contains(got[:], "shrunk:Small_Target"), fmt.tprintf("%v", got[:]))
}

// The text a field shows is checked in its own style: the value in the
// field's, the placeholder (only while the value is empty) in ::placeholder's.
@(test)
check_reads_the_placeholder_in_its_own_color :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #111111 }
input { width: 160px; height: 30px }
input::placeholder { color: #cccccc }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input(id = "empty", placeholder = "Name"),
		gler.input(id = "filled", placeholder = "Name"),
	}))
	gler.set_text(ui, gler.find(ui, "filled"), "Ada")
	got := issue_names(ui, gler.check_usability(ui, allocator = context.temp_allocator))
	testing.expect_value(t, len(got), 1)
	testing.expect(t, slice.contains(got[:], "empty:Low_Contrast"), fmt.tprintf("%v", got[:]))
}

// A fixed box is drawn in the window, not in the scroll container it is
// written in: it cannot hide behind that container's clip.
@(test)
check_fixed_box_is_not_inside_its_parents_scroller :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #111111 }
#sc { overflow: auto; width: 100px; height: 50px }
#out { position: fixed; left: -40px; top: 100px; width: 80px; height: 32px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "sc", children = {gler.button("a", Msg.Inc, id = "out")}),
	}))
	got := issue_names(ui, gler.check_usability(ui, allocator = context.temp_allocator))
	testing.expect(t, slice.contains(got[:], "out:Off_Window"), fmt.tprintf("%v", got[:]))
}

// A group's opacity applies once to what it holds, text and background
// together, as the renderers composite it: white text on opaque black at
// opacity 0.6 over white shows as white on #666 (5.74:1, enough), not as
// the text faded a second time over the faded background.
@(test)
contrast_applies_a_groups_opacity_once :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#card { background: #000000; opacity: 0.6 }
#card .t { color: #ffffff; font-size: 14px }
#outer { opacity: 0.8 }
#inner { background: #000000; opacity: 0.75 }
#inner .t { color: #ffffff; font-size: 14px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "card", children = {gler.text("on a faded card", id = "t1", class = "t")}),
		gler.col(id = "outer", children = {gler.col(id = "inner", children = {gler.text("nested", id = "t2", class = "t")})}),
	}))
	gler.update(ui)
	issues := gler.check_usability(ui, gler.root(ui), {}, context.temp_allocator)
	for is in issues do testing.expectf(t, is.kind != .Low_Contrast, "%s", is.message)
	// What the renderer shows at the text: compare with a render.
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	card := gler.rect(ui, gler.find(ui, "card"))
	bg := canvas.pixels[int(card.y + 1) * canvas.w + int(card.x + card.w - 2)]
	testing.expectf(t, abs(int(bg.r) - 0x66) <= 1, "the card shows as %v, not #666", bg)
}

// A scoped check inside a `display: none` container finds what the whole
// check finds there: nothing.
@(test)
scoped_check_under_a_hidden_ancestor_finds_nothing :: proc(t: ^testing.T) {
	ui := new_ui(`#box { display: none } #tiny { width: 10px; height: 10px; padding: 0; border: none }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "box", children = {gler.button("x", Msg.Inc, id = "tiny")})}))
	gler.update(ui)
	testing.expect_value(t, len(gler.check_usability(ui, {}, {}, context.temp_allocator)), 0)
	scoped := gler.check_usability(ui, gler.find(ui, "tiny"), {}, context.temp_allocator)
	testing.expectf(t, len(scoped) == 0, "%v", scoped)
}

// A checkbox, toggle, radio or dropdown whose label does not fit is cut off
// too (its indicator's room left out); text that scrolls is not.
@(test)
cut_off_covers_labelled_controls_and_spares_scrolling_text :: proc(t: ^testing.T) {
	ui := new_ui(`
#cb, #tg { width: 60px }
#dd { width: 70px }
#rg { width: 60px; white-space: pre }
#scroll { width: 60px; height: 20px; overflow: auto; white-space: nowrap }
#fits { width: 300px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.checkbox("a label much too long for its box", id = "cb"),
		gler.toggle("another label far too long", id = "tg"),
		gler.dropdown({"an option much too long to fit"}, id = "dd"),
		gler.radio_group({"a radio label that is too long"}, id = "rg"),
		gler.text("text that scrolls sideways and is long", id = "scroll"),
		gler.checkbox("fits", id = "fits"),
	}))
	gler.update(ui)
	cut := make(map[string]bool, context.temp_allocator)
	for is in gler.check_usability(ui, {}, {}, context.temp_allocator) do if is.kind == .Cut_Off {
		id := gler.node_id(ui, is.node)
		if id == "" do if p, ok := gler.parent(ui, is.node); ok do id = gler.node_id(ui, p) // a radio: its group's
		cut[id] = true
	}
	for id in ([]string{"cb", "tg", "dd", "rg"}) do testing.expectf(t, cut[id], "#%s is not reported cut off", id)
	testing.expect(t, !cut["scroll"], "scrolling text reported cut off")
	testing.expect(t, !cut["fits"], "a label that fits reported cut off")
}
