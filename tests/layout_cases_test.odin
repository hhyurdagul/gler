package gler_tests

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:testing"
import "../gler"

// The cases of tests/data/layout/cases.txt, each laid out as Chromium does:
// flex, grid, positioned boxes, ratios and images, text, selectors and the
// cascade, containers, and what class changes, scrolling and animations make of
// them. Most came out of random trees; each kind that Gler once got wrong has
// its smallest case. tools/layout_refs.py writes Chromium's boxes and says
// what the lines mean.

@(private = "file")
CASES :: #load("data/layout/cases.txt", string)

// Adds the nodes of `src` from `pos` on under `parent` (0: mounts them), up to
// a `)` or the end.
@(private = "file")
add_nodes :: proc(ui: ^gler.UI, parent: Maybe(gler.Node), src: string, pos: ^int) {
	until :: proc(src: string, pos: ^int, stops: string) -> string {
		start := pos^
		for pos^ < len(src) && strings.index_byte(stops, src[pos^]) < 0 do pos^ += 1
		return src[start:pos^]
	}
	STOPS :: " .@\"()"
	for pos^ < len(src) {
		switch src[pos^] {
		case ' ':
			pos^ += 1
			continue
		case ')':
			return
		}
		id := until(src, pos, STOPS)
		classes := make([dynamic]string, context.temp_allocator)
		kind, text := "col", ""
		for pos^ < len(src) && src[pos^] == '.' {
			pos^ += 1
			append(&classes, until(src, pos, STOPS))
		}
		if pos^ < len(src) && src[pos^] == '@' {
			pos^ += 1
			kind = until(src, pos, STOPS)
		}
		if pos^ < len(src) && src[pos^] == '"' {
			pos^ += 1
			text, _ = strings.replace_all(until(src, pos, "\""), "¶", "\n", context.temp_allocator)
			pos^ += 1
			if kind == "col" do kind = "text"
		}
		class := strings.join(classes[:], " ", context.temp_allocator)
		d: gler.Desc
		switch kind {
		case "col":   d = gler.col(id = id, class = class)
		case "row":   d = gler.row(id = id, class = class)
		case "text":  d = gler.text(text, id = id, class = class)
		case "para":  d = gler.para(id = id, class = class)
		case "span":  d = gler.span(text, id = id, class = class)
		case "image": d = gler.image(text, id = id, class = class)
		case:         panic(kind)
		}
		node := gler.add(ui, parent.?, d) if parent != nil else gler.mount(ui, d)
		if pos^ < len(src) && src[pos^] == '(' {
			pos^ += 1
			add_nodes(ui, node, src, pos)
			pos^ += 1
		}
	}
}

@(test)
layout_cases_match_chromium :: proc(t: ^testing.T) {
	number :: proc(s: string) -> f32 {
		v, ok := strconv.parse_f32(s)
		assert(ok, s)
		return v
	}
	count := 0
	blocks := CASES
	for block in strings.split_iterator(&blocks, "\n\n") {
		lines := make([dynamic]string, context.temp_allocator)
		rest := block
		for line in strings.split_lines_iterator(&rest) do if line != "" && !strings.has_prefix(line, "//") do append(&lines, line)
		if len(lines) == 0 do continue
		count += 1
		ui := new_ui(lines[0], {780, 600})
		defer gler.destroy(ui)
		for size in ([][2]int{{60, 40}, {30, 90}, {300, 100}}) {
			testing.expect_value(t, gler.add_image(ui, fmt.tprintf("%dx%d", size.x, size.y), halves_png(size.x, size.y)), "")
		}
		pos := 0
		add_nodes(ui, nil, strings.trim_left(lines[1], "| "), &pos)
		gler.update(ui)
		for line in lines[2:] {
			if line[0] == '!' {
				f := strings.fields(line[1:], context.temp_allocator)
				switch f[0] {
				case "clock":  gler.step_clock(ui, i64(number(f[1])))
				case "class":  gler.set_classes(ui, gler.find(ui, f[1]), strings.join(f[2:], " ", context.temp_allocator))
				case "scroll": gler.scroll_to(ui, gler.find(ui, f[1]), {number(f[2]), number(f[3])})
				}
				gler.update(ui)
				continue
			}
			boxes := line[1:]
			for box in strings.split_iterator(&boxes, ",") {
				f := strings.fields(box, context.temp_allocator)
				r := gler.rect(ui, gler.find(ui, f[0]))
				got := [4]f32{r.x, r.y, r.w, r.h}
				want := [4]f32{number(f[1]), number(f[2]), number(f[3]), number(f[4])}
				ok := want == {} && got.zw == {} // (not displayed: Gler keeps its place)
				off := got - want
				ok ||= max(math.abs(off.x), math.abs(off.y), math.abs(off.z), math.abs(off.w)) <= 0.6
				testing.expectf(t, ok, "%s\n%s\n%s: got %v, Chromium has %v", lines[0], lines[1], f[0], got, want)
			}
		}
	}
	testing.expect(t, count > 100)
}
