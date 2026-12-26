package gler_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "../gler"

// Presses, drags, removals, classes, moves and scrolls at random over texts of
// every kind: the selection and what each text keeps of it always agree.

@(private = "file")
walk :: proc(ui: ^gler.UI, i: u32, out: ^[dynamic]u32) {
	append(out, i)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do walk(ui, c, out)
}

@(private = "file")
is_live :: proc(ui: ^gler.UI, n: gler.Node) -> bool {return n.index != 0 && gler.is_valid(ui, n)}

// What must hold of the selection after an update.
@(private = "file")
check :: proc(t: ^testing.T, ui: ^gler.UI, what: string) -> bool {
	gler.update(ui)
	all := make([dynamic]u32, context.temp_allocator)
	walk(ui, ui.root, &all)
	want := strings.builder_make(context.temp_allocator)
	parts := 0
	for i in all {
		n := &ui.nodes[i]
		if n.kind != .Text do continue
		in_parts := false
		for p in ui.spread.parts do if p.index == i && gler.is_valid(ui, p) do in_parts = true
		if in_parts do parts += 1
		first := is_live(ui, ui.selected) && ui.selected.index == i
		text := gler.rich_text(ui, {i, n.gen})
		if (in_parts || first || n.caret != n.anchor) && !(int(n.caret) <= len(text) && int(n.anchor) <= len(text) && n.caret >= 0 && n.anchor >= 0) {
			testing.expectf(t, false, "%s: offsets %d %d of %q", what, n.anchor, n.caret, text)
			return false
		}
		rich := ui.fields[i].rich
		if n.caret != n.anchor && !in_parts && !first && !rich {
			testing.expectf(t, false, "%s: %q keeps a selection of its own %d-%d", what, text, n.anchor, n.caret)
			return false
		}
		if in_parts || first {
			if n.style.user_select == .None && !first && ui.spread.to.index != i {
				testing.expectf(t, false, "%s: %q cannot be selected", what, text)
				return false
			}
			a, b := min(n.anchor, n.caret), max(n.anchor, n.caret)
			strings.write_string(&want, text[a:b])
		}
	}
	if ui.spread.to != {} && !is_live(ui, ui.selected) {
		testing.expectf(t, false, "%s: a selection with no beginning", what)
		return false
	}
	if ui.spread.to != {} && parts != len(ui.spread.parts) {
		testing.expectf(t, false, "%s: %d parts, %d in the tree", what, len(ui.spread.parts), parts)
		return false
	}
	// In the document's order, apart from what is put between.
	if _, focus := gler.focused(ui); !focus {
		strip :: proc(s: string) -> string {
			r, _ := strings.replace_all(s, "\n", "", context.temp_allocator)
			r, _ = strings.replace_all(r, "\t", "", context.temp_allocator)
			r, _ = strings.replace_all(r, " ", "", context.temp_allocator)
			return r
		}
		got := gler.selected_text(ui)
		if strip(got) != strip(strings.to_string(want)) {
			testing.expectf(t, false, "%s: %q, not %q", what, got, strings.to_string(want))
			return false
		}
	}
	return true
}

@(private = "file")
T :: enum {A}

@(private = "file")
random_desc :: proc(depth: int) -> gler.Desc {
	WORDS := []string{"alpha", "βήτα", "g", "delta delta delta delta delta delta delta", "שלום", "😀", "", "line\nline"}
	CLASSES := []string{"", "", "", "h", "v", "none", "all", "tr", "abs", "ord", "vert", "sc", "stick"}
	c := rand.choice(CLASSES)
	switch r := rand.int_max(12); {
	case depth > 0 && r < 4:
		kids := make([]gler.Desc, 1 + rand.int_max(4), context.temp_allocator)
		for &k in kids do k = random_desc(depth - 1)
		return gler.col(children = kids, class = c) if r < 2 else gler.row(children = kids, class = c)
	case r == 5: return gler.button(rand.choice(WORDS), T.A)
	case r == 6: return gler.input("input")
	case r == 7: return gler.para(editable = true, children = {gler.span("rich")}, class = c)
	case r == 8: return gler.clickable(gler.col(children = {gler.text("inside")}), T.A)
	case r <= 10: return gler.para(children = {gler.span(rand.choice(WORDS)), gler.span("mid", class = c), gler.span(rand.choice(WORDS))}, class = rand.choice(CLASSES))
	}
	return gler.text(rand.choice(WORDS), class = c)
}

@(test)
text_selection_survives_random_use :: proc(t: ^testing.T) {
	CSS :: `.h { display: none; } .v { visibility: hidden; } .none { user-select: none; } .all { user-select: all; } .tr { transform: rotate(20deg) scale(0.8); }
.abs { position: absolute; left: 50px; top: 60px; } .ord { order: -1; } .vert { writing-mode: vertical-rl; } .sc { overflow: auto; height: 60px; } .stick { position: sticky; top: 0; }
#root { height: 500px; overflow: auto; } #list { height: 90px; }`
	for seed in 0 ..< 40 {
		rand.reset(u64(seed + 1000))
		ui := new_ui(CSS, {400, 500})
		defer gler.destroy(ui)
		root := gler.mount(ui, gler.col(id = "root", children = {random_desc(3), random_desc(3), gler.text("fixed point"), gler.list(200, 18, id = "list", options = {.Recycle} if seed % 2 == 0 else {}), random_desc(3)}))
		dlg := gler.mount(ui, gler.dialog(id = "d", children = {gler.text("in dialog"), gler.text("more in it")}))
		for step in 0 ..< 120 {
			gler.update(ui)
			for ev in gler.poll(ui) do if ev.kind == .Fill && gler.is_valid(ui, ev.node) {
				if c, ok := gler.first_child(ui, ev.node); ok && gler.node_kind(ui, c) == .Text do gler.set_text(ui, c, fmt.tprintf("row %d", ev.index))
				else do gler.add(ui, ev.node, gler.text(fmt.tprintf("row %d", ev.index)))
			}
			gler.update(ui)
			all := make([dynamic]u32, context.temp_allocator)
			walk(ui, root.index, &all)
			i := rand.choice(all[:])
			n := gler.Node{i, ui.nodes[i].gen}
			pos := [2]f32{f32(rand.int_max(400)), f32(rand.int_max(500))}
			op := rand.int_max(19)
			switch op {
			case 0, 1, 2: gler.pointer_down(ui, pos, .Left, {.Shift} if rand.int_max(3) == 0 else {}, clicks = 1 + rand.int_max(3))
			case 3 ..= 9: gler.pointer_move(ui, pos)
			case 10: gler.pointer_up(ui, pos)
			case 11: if ui.nodes[i].kind == .Text do gler.set_text(ui, n, rand.choice([]string{"changed", "é", "", "alpha"}))
			case 12: if ui.nodes[i].kind == .Col || ui.nodes[i].kind == .Row || ui.nodes[i].kind == .Text do gler.set_class(ui, n, rand.choice([]string{"h", "v", "none", "all", "tr", "vert", "sc"}), rand.int_max(2) == 0)
			case 13: if n != root && .List_Row not_in ui.nodes[i].flags && ui.nodes[i].kind != .List do gler.remove(ui, n)
			case 14: if (ui.nodes[i].kind == .Col || ui.nodes[i].kind == .Row) do gler.add(ui, n, random_desc(1))
			case 15:
				p := rand.choice(all[:])
				pk, k := ui.nodes[p].kind, ui.nodes[i].kind
				inside := false
				for a := p; a != 0; a = ui.nodes[a].parent do inside ||= a == i
				if !inside && (pk == .Col || pk == .Row) && k != .Span && k != .Link && .List_Row not_in ui.nodes[i].flags do gler.move_node(ui, n, {p, ui.nodes[p].gen}, rand.int_max(3) - 1)
			case 16: gler.pointer_wheel(ui, pos, {0, f32(rand.int_max(400) - 200)})
			case 17:
				if gler.is_dialog_open(ui, dlg) do gler.close_dialog(ui, dlg)
				else if rand.int_max(2) == 0 do gler.open_dialog(ui, dlg)
			case 18: gler.key_down(ui, .C, {gler.PRIMARY_MOD})
			}
			if !check(t, ui, fmt.tprintf("seed %d step %d op %d", seed, step, op)) do break
			if step % 10 == 0 do _ = gler.render(ui, context.temp_allocator)
			free_all(context.temp_allocator)
		}
	}
}
