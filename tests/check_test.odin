package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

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
