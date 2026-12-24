package skald_tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("x", Msg.Inc, id = "tiny"),
		sk.button("x", Msg.Inc, id = "tiny-off", disabled = true), // disabled: exempt
		sk.text("a long line of text", id = "narrow"),
		sk.text("faint", id = "faint"),
		sk.text("large faint", id = "big-faint"), // 3:1 is enough for large text
		sk.button("under", Msg.Inc, id = "under"),
		sk.col(id = "over"),
		sk.col(id = "wide"),
	}))
	issues := sk.check_usability(ui, allocator = context.temp_allocator)
	Found :: struct {
		id:   string,
		kind: sk.Issue_Kind,
	}
	got := make(map[Found]bool, context.temp_allocator)
	for it in issues do got[{sk.node_id(ui, it.node), it.kind}] = true
	want := []Found{{"tiny", .Small_Target}, {"narrow", .Cut_Off}, {"faint", .Low_Contrast}, {"under", .Covered}, {"wide", .Off_Window}}
	for w in want do testing.expectf(t, got[w], "missing %v in %v", w, issues)
	testing.expectf(t, len(issues) == len(want), "unexpected issues: %v", issues)

	// Contrast math (WCAG): black on white is 21:1; #777 on white just misses 4.5.
	testing.expect(t, abs(sk.contrast_ratio({0, 0, 0, 255}, {255, 255, 255, 255}) - 21) < 0.001)
	r := sk.contrast_ratio({0x77, 0x77, 0x77, 255}, {255, 255, 255, 255})
	testing.expect(t, r > 4.4 && r < 4.5)

	// Options: a smaller target size accepts the 16px button.
	small := sk.check_usability(ui, sk.find(ui, "tiny"), {min_target = 16}, context.temp_allocator)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("x", Msg.Inc, id = "behind"),
		sk.button("fine", Msg.Inc, id = "ok"),
	}))
	sk.mount(ui, sk.dialog(id = "confirm", children = {sk.button("x", Msg.Dec, id = "inside")}))

	ids :: proc(ui: ^sk.UI, issues: []sk.Issue) -> (out: [dynamic]string) {
		out = make([dynamic]string, context.temp_allocator)
		for it in issues do append(&out, fmt.tprintf("%s:%v", sk.node_id(ui, it.node), it.kind))
		return
	}
	closed := ids(ui, sk.check_usability(ui, allocator = context.temp_allocator))
	testing.expect_value(t, len(closed), 2) // the 16px button: small target, text cut off
	for c in closed do testing.expectf(t, strings.has_prefix(c, "behind:"), "got %v", closed[:])

	// With the dialog open, what is behind it is neither covered by the
	// backdrop nor a target: only the dialog itself is audited.
	sk.open_dialog(ui, sk.find(ui, "confirm"))
	open := ids(ui, sk.check_usability(ui, allocator = context.temp_allocator))
	testing.expect_value(t, len(open), 2)
	for c in open do testing.expectf(t, strings.has_prefix(c, "inside:"), "got %v", open[:]) // none behind, none covered
}

@(private = "file")
issue_names :: proc(ui: ^sk.UI, issues: []sk.Issue) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	for it in issues do append(&out, fmt.tprintf("%s:%v", sk.node_id(ui, it.node), it.kind))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("x", Msg.Inc, id = "hidden-tiny", class = "tiny ghost"),
		sk.col(class = "ghost", children = {sk.button("x", Msg.Inc, id = "shown-tiny", class = "tiny shown")}),
	}))
	got := issue_names(ui, sk.check_usability(ui, allocator = context.temp_allocator))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("a", Msg.Inc, id = "moved"),
		sk.button("b", Msg.Inc, id = "shrunk"),
	}))
	got := issue_names(ui, sk.check_usability(ui, allocator = context.temp_allocator))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.input(id = "empty", placeholder = "Name"),
		sk.input(id = "filled", placeholder = "Name"),
	}))
	sk.set_text(ui, sk.find(ui, "filled"), "Ada")
	got := issue_names(ui, sk.check_usability(ui, allocator = context.temp_allocator))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "sc", children = {sk.button("a", Msg.Inc, id = "out")}),
	}))
	got := issue_names(ui, sk.check_usability(ui, allocator = context.temp_allocator))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "card", children = {sk.text("on a faded card", id = "t1", class = "t")}),
		sk.col(id = "outer", children = {sk.col(id = "inner", children = {sk.text("nested", id = "t2", class = "t")})}),
	}))
	sk.update(ui)
	issues := sk.check_usability(ui, sk.root(ui), {}, context.temp_allocator)
	for is in issues do testing.expectf(t, is.kind != .Low_Contrast, "%s", is.message)
	// What the renderer shows at the text: compare with a render.
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	card := sk.rect(ui, sk.find(ui, "card"))
	bg := canvas.pixels[int(card.y + 1) * canvas.w + int(card.x + card.w - 2)]
	testing.expectf(t, abs(int(bg.r) - 0x66) <= 1, "the card shows as %v, not #666", bg)
}

// A scoped check inside a `display: none` container finds what the whole
// check finds there: nothing.
@(test)
scoped_check_under_a_hidden_ancestor_finds_nothing :: proc(t: ^testing.T) {
	ui := new_ui(`#box { display: none } #tiny { width: 10px; height: 10px; padding: 0; border: none }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "box", children = {sk.button("x", Msg.Inc, id = "tiny")})}))
	sk.update(ui)
	testing.expect_value(t, len(sk.check_usability(ui, {}, {}, context.temp_allocator)), 0)
	scoped := sk.check_usability(ui, sk.find(ui, "tiny"), {}, context.temp_allocator)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.checkbox("a label much too long for its box", id = "cb"),
		sk.toggle("another label far too long", id = "tg"),
		sk.dropdown({"an option much too long to fit"}, id = "dd"),
		sk.radio_group({"a radio label that is too long"}, id = "rg"),
		sk.text("text that scrolls sideways and is long", id = "scroll"),
		sk.checkbox("fits", id = "fits"),
	}))
	sk.update(ui)
	cut := make(map[string]bool, context.temp_allocator)
	for is in sk.check_usability(ui, {}, {}, context.temp_allocator) do if is.kind == .Cut_Off {
		id := sk.node_id(ui, is.node)
		if id == "" do if p, ok := sk.parent(ui, is.node); ok do id = sk.node_id(ui, p) // a radio: its group's
		cut[id] = true
	}
	for id in ([]string{"cb", "tg", "dd", "rg"}) do testing.expectf(t, cut[id], "#%s is not reported cut off", id)
	testing.expect(t, !cut["scroll"], "scrolling text reported cut off")
	testing.expect(t, !cut["fits"], "a label that fits reported cut off")
}
