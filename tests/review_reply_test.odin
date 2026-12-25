#+build linux, darwin
package gler_tests

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

// What replies tell an agent, and in how much space.

@(private = "file")
Act :: enum {Page_A, Page_B, Add, Replace, Clear, Theme, Fold, Go}

@(private = "file")
SHEET :: `
#a, #b { flex-direction: column }
#b.off, #a.off { display: none }
#list { height: 100px }
.row { height: 20px }
#shift { height: 0 }
#shift.down { height: 30px }
`

@(private = "file")
Client :: struct {
	path:     string,
	requests: []string,
	replies:  [dynamic]string,
}

@(private = "file")
run_replies :: proc(c: ^Client) {
	s := connect_socket(c.path)
	defer gler.socket_close(s)
	in_buf := make([dynamic]u8, context.temp_allocator)
	for r in c.requests {
		if !send_all(s, fmt.tprintf("%s\n", r)) do return
		end := -1
		for end < 0 {
			buf: [16384]u8
			n, res := receive(s, buf[:])
			if res != .Data do return
			append(&in_buf, ..buf[:n])
			end = strings.index_byte(string(in_buf[:]), '\n')
		}
		append(&c.replies, strings.clone(string(in_buf[:end]), runtime.heap_allocator()))
		remove_range(&in_buf, 0, end + 1)
	}
	_ = send_all(s, "quit\n")
}

@(private = "file")
row :: proc(ui: ^gler.UI, k: int) -> gler.Desc {
	return gler.row(children = {gler.checkbox("", id = fmt.tprintf("done-%d", k)), gler.text(fmt.tprintf("Song %d", k)), gler.text("3:20"), gler.button("×", Act.Go)}, id = fmt.tprintf("song-%d", k), class = "row")
}

// Runs `requests` in turn and returns their replies (temp-allocated).
@(private = "file")
replies :: proc(name: string, requests: []string) -> []string {
	path := tmp_path("gler-reply-%s-%d.sock", name, os.get_pid())
	ui := gler.create({size = {700, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = path})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "test.css", SHEET)
	songs := make([dynamic]gler.Desc, context.temp_allocator)
	for k in 0 ..< 200 do append(&songs, row(ui, k))
	gler.mount(ui, gler.col(children = {
		gler.row(children = {
			gler.button("A", Act.Page_A, id = "to-a"), gler.button("B", Act.Page_B, id = "to-b"), gler.button("Add", Act.Add, id = "add"),
			gler.button("Replace", Act.Replace, id = "replace"), gler.button("Clear", Act.Clear, id = "clear"),
			gler.button("Theme", Act.Theme, id = "theme"), gler.button("Fold", Act.Fold, id = "fold"),
		}),
		gler.col(id = "shift"),
		gler.col(children = {gler.text("Home", id = "home"), gler.input("", id = "field"), gler.col(id = "few")}, id = "a"),
		gler.col(children = {gler.text("Songs"), gler.col(children = songs[:], id = "songs")}, id = "b", class = "off"),
	}))
	c := Client{path = path, requests = requests, replies = make([dynamic]string, runtime.heap_allocator())}
	th := thread.create_and_start_with_poly_data(&c, run_replies)
	songs_node, few, shift := gler.find(ui, "songs"), gler.find(ui, "few"), gler.find(ui, "shift")
	for gler.wait(ui) do for ev in gler.poll(ui) {
		act := gler.action(ev, Act) or_continue
		switch act {
		case .Page_A, .Page_B:
			gler.set_class(ui, gler.find(ui, "a"), "off", act == .Page_B)
			gler.set_class(ui, gler.find(ui, "b"), "off", act == .Page_A)
		case .Add:
			for k in 0 ..< 3 do gler.add(ui, few, row(ui, 1000 + k))
		case .Replace:
			gler.clear_children(ui, few)
			for k in 0 ..< 3 do gler.add(ui, few, row(ui, 1000 + k))
		case .Clear: gler.clear_children(ui, songs_node)
		case .Theme:
			for k in 0 ..< 200 do gler.set_class(ui, gler.find(ui, fmt.tprintf("song-%d", k)), "dark", true)
		case .Fold:  gler.set_class(ui, shift, "down", true)
		case .Go:
		}
	}
	thread.join(th)
	thread.destroy(th)
	out := make([]string, len(c.replies), context.temp_allocator)
	for r, k in c.replies {
		out[k] = strings.clone(r, context.temp_allocator)
		delete(r, runtime.heap_allocator())
	}
	delete(c.replies)
	return out
}

// The lines of a reply's `diff`.
@(private = "file")
diff_of :: proc(t: ^testing.T, reply: string, loc := #caller_location) -> []string {
	value, err := json.parse_string(reply, allocator = context.temp_allocator)
	obj, ok := value.(json.Object)
	if !testing.expectf(t, err == nil && ok, "no JSON object: %s", reply, loc = loc) do return nil
	out := make([dynamic]string, context.temp_allocator)
	for d in obj["diff"].(json.Array) or_else nil do append(&out, d.(json.String))
	return out[:]
}

@(private = "file")
has_line :: proc(t: ^testing.T, diff: []string, line: string, loc := #caller_location) {
	for d in diff do if d == line do return
	testing.expectf(t, false, "no line %q in:\n%s", line, strings.join(diff, "\n", context.temp_allocator), loc = loc)
}

// A page that hides is one line; one that shows tells what a person would
// read on it, within a budget; `diff` has all of it.
@(test)
review_reply_page_switch :: proc(t: ^testing.T) {
	r := replies("page", {"click #to-b", "diff", "click #to-a"})
	if !testing.expect_value(t, len(r), 3) do return
	d := diff_of(t, r[0])
	has_line(t, d, "#a +hidden (4 nodes)")
	has_line(t, d, `#b -hidden (1003 nodes) "Songs"`)
	has_line(t, d, "  col #songs")
	has_line(t, d, "    row #song-0")
	has_line(t, d, "      checkbox #done-0")
	has_line(t, d, `      text "Song 0" "3:20"`)
	has_line(t, d, `      #song-0/button[0] "×" action=Go`)
	last: string
	for l in d do if strings.contains(l, "more nodes (tree #b)") do last = l
	testing.expectf(t, last != "", "the rest is not counted: %s", r[0])
	testing.expectf(t, len(r[0]) < 2000, "%d bytes: %s", len(r[0]), r[0])
	every := diff_of(t, r[1])
	testing.expectf(t, len(every) > 1000, "`diff` has %d lines", len(every))
	has_line(t, every, "#song-199 -hidden")
	d = diff_of(t, r[2])
	has_line(t, d, "#b +hidden (1003 nodes)")
	has_line(t, d, "#a -hidden (4 nodes)")
	testing.expectf(t, len(d) < 12, "%s", r[2])
}

@(test)
review_reply_added_and_removed :: proc(t: ^testing.T) {
	r := replies("add", {"click #add", "click #replace", "click #to-b", "click #clear", "click #clear"})
	if !testing.expect_value(t, len(r), 5) do return
	d := diff_of(t, r[0])
	testing.expect(t, strings.contains(r[0], `added row #song-1000 .row [`) && strings.contains(r[0], `(5 nodes)`), r[0])
	has_line(t, d, "  checkbox #done-1002")
	// The same rows built anew are no change.
	testing.expectf(t, !strings.contains(r[1], "added") && !strings.contains(r[1], "removed"), "%s", r[1])
	d = diff_of(t, r[3])
	has_line(t, d, "removed 200 × row from #songs (1000 nodes)")
	testing.expectf(t, len(d) < 8, "%s", r[3])
	testing.expectf(t, !strings.contains(r[4], "removed"), "%s", r[4])
}

// What only moved is counted, many changes are cut, a long text is.
@(test)
review_reply_sums_up :: proc(t: ^testing.T) {
	long := strings.repeat("word ", 200, context.temp_allocator)
	r := replies("sum", {
		"click #fold",
		fmt.tprintf(`fill #field "%s"`, long),
		"focus #field",
		"key home X",
		"click #to-b",
		"click #theme",
		"diff",
		"diff extra",
	})
	if !testing.expect_value(t, len(r), 8) do return
	d := diff_of(t, r[0])
	has_line(t, d, "#shift +.down")
	moved := false
	for l in d do if strings.has_prefix(l, "nodes moved or resized: ") do moved = true
	testing.expectf(t, moved && len(d) < 8, "%s", r[0])
	testing.expectf(t, len(r[1]) < 400 && strings.contains(r[1], "(0 → 1000 chars)"), "%s", r[1])
	testing.expectf(t, strings.contains(r[3], `text \"word word wo…\" → \"xword word wo…\" (1000 → 1001 chars)`), "%s", r[3])
	d = diff_of(t, r[5])
	more := false
	for l in d do if strings.has_suffix(l, " more nodes changed") do more = true
	testing.expectf(t, more && len(d) < 60, "%s", r[5])
	testing.expect(t, len(diff_of(t, r[6])) >= 200, r[6])
	testing.expect(t, strings.contains(r[7], "usage: diff"), r[7])
}

// Looking at a paragraph of many spans (highlighted code) finds its boxes
// once, not once a span: this was minutes and gigabytes.
@(test)
review_reply_many_spans :: proc(t: ^testing.T) {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	spans := make([]gler.Desc, 3000, context.temp_allocator)
	for &s, k in spans do s = gler.span(fmt.tprintf("w%d ", k))
	gler.mount(ui, gler.para(children = spans, id = "code"))
	start := time.tick_now()
	nodes := gler.take_snapshot(ui, context.temp_allocator)
	text := gler.snapshot_text(ui, context.temp_allocator)
	took := time.tick_since(start)
	testing.expectf(t, took < 2 * time.Second, "took %v", took)
	first, last := nodes[2], nodes[len(nodes) - 1]
	testing.expectf(t, first.text == "w0 " && .Clipped not_in first.states, "%v", first)
	testing.expectf(t, last.text == "w2999 " && .Clipped in last.states, "%v", last)
	testing.expect(t, strings.contains(text, `span #code/span[0] "w0 " [0,`), text[:min(len(text), 300)])
}

// A window's title bar does not count among the rows its nodes' keys number,
// in the tree as in what takes a key.
@(test)
review_reply_keys_skip_the_title_bar :: proc(t: ^testing.T) {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	ui.titlebar = gler.mount(ui, gler.row(id = "bar"))
	mine := gler.mount(ui, gler.row(children = {gler.text("Mine")}))
	nodes := gler.take_snapshot(ui, context.temp_allocator)
	for n in nodes do if n.node == mine {
		testing.expect_value(t, n.key, "window/row[0]")
		return
	}
	testing.expect(t, false, "no such row")
}

// Commands back to back while something animates: the clock moves on between
// two looks at the tree, which is no change without a frame (a debug build
// asserts there is none).
@(test)
review_reply_commands_during_an_animation :: proc(t: ^testing.T) {
	lines := strings.builder_make(context.temp_allocator)
	strings.write_string(&lines, "clock run\n")
	for k in 0 ..< 3000 do fmt.sbprintf(&lines, "move %d 5\n", 1 + k % 2)
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = strings.to_string(lines)})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#grow { height: 20px; animation: grow 1s linear infinite } @keyframes grow { from { width: 0 } to { width: 100000px } }")
	gler.mount(ui, gler.row(id = "grow"))
	for gler.wait(ui) {}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, ui.run.commands, 3001)
}
