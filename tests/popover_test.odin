package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
Act :: enum {Open, Other, Copy, Cut, Paste, Copy_Link, Small, Large, Done}

@(private = "file")
middle :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}

@(private = "file")
focused_id :: proc(ui: ^gler.UI) -> string {
	f, ok := gler.focused(ui)
	return gler.node_id(ui, f) if ok else ""
}

// The events raised since the last call, as "Close:id", "Action:Msg" or
// "Kind", then cleared.
@(private = "file")
take_events :: proc(ui: ^gler.UI) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ev in gler.poll(ui) {
		if ev.kind == .Focus || ev.kind == .Blur do continue // focus moves: not what these tests count
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		if msg, ok := gler.action(ev, Act); ok {
			fmt.sbprintf(&b, "Action:%v", msg)
		} else if ev.kind == .Close {
			fmt.sbprintf(&b, "Close:%s", gler.node_id(ui, ev.node))
		} else {
			fmt.sbprintf(&b, "%v", ev.kind)
		}
	}
	clear(&ui.events)
	return strings.to_string(b)
}

// A popover is placed after everything else is laid out, so one before
// its anchor in the tree still goes right under it; on the side asked
// for, else on the other side when only that one has the room, kept in
// the window; at a point, from the point (back from it in right-to-left
// text).
@(test)
popover_placed_against_its_anchor :: proc(t: ^testing.T) {
	ui := new_ui("#root { flex: 1; padding: 20px; align-items: flex-start } #pop { width: 120px; height: 60px }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.popover(id = "pop", children = {gler.text("Hi")}))
	gler.mount(ui, gler.col(id = "root", children = {gler.button("Open", Act.Open, id = "open")}))
	pop, open := gler.find(ui, "pop"), gler.find(ui, "open")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop), gler.Rect{}) // hidden until opened

	gler.open_popover(ui, pop, open)
	gler.update(ui)
	a := gler.rect(ui, open)
	testing.expect_value(t, gler.rect(ui, pop), gler.Rect{a.x, a.y + a.h + 4, 120, 60})
	// Above and before it there is no room (20px): it goes below, after.
	gler.open_popover(ui, pop, open, .Above)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop).y, a.y + a.h + 4)
	gler.open_popover(ui, pop, open, .Start)
	gler.update(ui)
	p := gler.rect(ui, pop)
	testing.expect_value(t, p.x, a.x + a.w + 4)
	// Beside it, its content is level with the anchor (12px padding and a
	// 1px border before it).
	testing.expect_value(t, p.y, a.y - 13)

	// At a point near the right edge: moved back into the window, 4px off its edge.
	gler.open_popover_at(ui, pop, {390, 10})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop), gler.Rect{276, 10, 120, 60})
	// Low in the window: above the point.
	gler.open_popover_at(ui, pop, {100, 280})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop), gler.Rect{100, 220, 120, 60})
	// Right to left: it opens back from the point.
	gler.add_stylesheet(ui, "rtl.css", "#pop { direction: rtl }")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop).x, 4) // 100 - 120, moved back in
	gler.open_popover_at(ui, pop, {300, 100})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop).x, 180)
}

// Where neither side has the room, it takes the larger one and scrolls.
// A popover follows its anchor's scrolling, also when the popover comes
// first in the tree.
@(test)
popover_shrinks_and_follows_a_scrolled_anchor :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 120px; overflow: auto; flex-shrink: 0; margin-top: 100px }
.pad { height: 200px; flex-shrink: 0 }
#pop { height: 400px }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.popover(id = "pop", children = {gler.text("Tall")}))
	gler.mount(ui, gler.col(children = {
		gler.col(id = "list", children = {gler.col(class = "pad"), gler.button("Open", Act.Open, id = "open"), gler.col(class = "pad")}),
	}))
	pop, open := gler.find(ui, "pop"), gler.find(ui, "open")
	testing.expect(t, gler.focus(ui, open)) // scrolls it into #list's view
	gler.open_popover(ui, pop, open)
	gler.update(ui)
	a, p := gler.rect(ui, open), gler.rect(ui, pop)
	room_below := 300 - (a.y + a.h + 4)
	room_above := a.y - 4
	if room_below >= room_above {
		testing.expect_value(t, p, gler.Rect{a.x, a.y + a.h + 4, p.w, room_below})
	} else {
		testing.expect_value(t, p, gler.Rect{a.x, 0, p.w, room_above})
	}

	gler.close_popover(ui, pop)
	gler.add_stylesheet(ui, "short.css", "#pop { height: 40px }")
	gler.open_popover(ui, pop, open)
	gler.update(ui)
	before := gler.rect(ui, open)
	testing.expect(t, gler.pointer_wheel(ui, {a.x + 2, before.y + 2}, {0, -30}), "the list scrolls")
	gler.update(ui)
	a = gler.rect(ui, open)
	testing.expect_value(t, a.y, before.y + 30)
	testing.expect_value(t, gler.rect(ui, pop).y, a.y + a.h + 4)
}

@(private = "file")
mount_popover :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.row(id = "root", children = {
		gler.button("Open", Act.Open, id = "open"),
		gler.input(id = "name"),
		gler.button("Other", Act.Other, id = "other"),
	}))
	gler.mount(ui, gler.popover(id = "pop", children = {gler.text("Find"), gler.input(id = "field"), gler.button("Done", Act.Done, id = "done")}))
	gler.mount(ui, gler.popover(id = "info", children = {gler.text("Just text")}))
}

// Opening moves focus into the popover; Escape closes it and gives focus
// back, a press outside or focus leaving closes it and leaves focus to
// the user (each a Close event), a press on its anchor leaves it open (its
// button closes it), and the app's own close_popover reports nothing.
@(test)
popover_focus_and_dismissal :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	mount_popover(ui)
	pop, open := gler.find(ui, "pop"), gler.find(ui, "open")
	gler.focus(ui, open)
	gler.open_popover(ui, pop, open)
	testing.expect(t, gler.is_popover_open(ui, pop))
	testing.expect_value(t, focused_id(ui), "field")
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "popover #pop focus-within open") || strings.contains(tree, "popover #pop open"), "%s", tree)

	gler.key_down(ui, .Escape)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop")
	testing.expect_value(t, focused_id(ui), "open")

	// Not modal: a press elsewhere goes where it lands.
	gler.open_popover(ui, pop, open)
	testing.expect_value(t, gler.click(ui, gler.find(ui, "other")), gler.Click_Result.Clicked)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop Action:Other")
	testing.expect_value(t, focused_id(ui), "other")

	// A press on its anchor leaves it to the anchor's button.
	gler.open_popover(ui, pop, open)
	gler.click(ui, open)
	testing.expect(t, gler.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Action:Open")

	// Tab moves through it; focus leaving it closes it.
	gler.close_popover(ui, pop)
	gler.open_popover(ui, pop, open)
	gler.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "done")
	testing.expect(t, gler.is_popover_open(ui, pop))
	gler.key_down(ui, .Tab) // on from its anchor, wherever the popover is in the tree
	testing.expect_value(t, focused_id(ui), "name")
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop")
	gler.open_popover(ui, pop, open)
	gler.key_down(ui, .Tab, {.Shift}) // back to its anchor (where a press would not close it either)
	testing.expect_value(t, focused_id(ui), "open")
	testing.expect(t, gler.is_popover_open(ui, pop))
	gler.key_down(ui, .Tab)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop")

	// The app's close: no event, and focus that was inside goes back.
	gler.focus(ui, gler.find(ui, "name"))
	gler.open_popover(ui, pop, open)
	gler.close_popover(ui, pop)
	testing.expect_value(t, take_events(ui), "")
	testing.expect_value(t, focused_id(ui), "name")

	// One with nothing to focus leaves focus where it is; opening another
	// closes it (no event: the app did).
	info := gler.find(ui, "info")
	gler.open_popover(ui, info, open)
	testing.expect_value(t, focused_id(ui), "name")
	gler.open_popover(ui, pop, gler.find(ui, "name"))
	testing.expect(t, !gler.is_popover_open(ui, info) && gler.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "")

	// Removing its anchor leaves it where it was; removing it forgets it.
	gler.update(ui)
	at := gler.rect(ui, pop)
	gler.remove(ui, gler.find(ui, "name"))
	gler.update(ui)
	testing.expect(t, gler.is_popover_open(ui, pop))
	testing.expect_value(t, gler.rect(ui, pop), at)
	gler.remove(ui, pop)
	gler.open_popover(ui, info, open)
	gler.key_down(ui, .Escape)
	testing.expect(t, !gler.is_popover_open(ui, info))
}

@(private = "file")
mount_menu :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.col(id = "root", children = {gler.input(id = "name"), gler.button("After", Act.Other, id = "after")}))
	gler.mount(ui, menu_desc())
}

@(private = "file")
menu_desc :: proc() -> gler.Desc {
	return gler.menu(id = "ctx", items = {
		gler.menu_item("Copy", Act.Copy, id = "copy"),
		gler.menu_item("Cut", Act.Cut, id = "cut", disabled = true),
		gler.separator(),
		gler.menu_item("Paste", Act.Paste, id = "paste"),
		gler.menu_item("Copy link", Act.Copy_Link, id = "copy-link"),
		gler.submenu("More", id = "more", items = {gler.menu_item("Small", Act.Small, id = "small"), gler.menu_item("Large", Act.Large, id = "large")}),
	})
}

// A context menu from the keyboard: the menu holds focus, arrows move
// through the items that can take it (wrapping, past separators and
// disabled items), letters find items, Enter or Space chooses one (its
// Action, focus back where it was), Tab closes it and moves on, Escape
// closes it (a Close event).
@(test)
menu_by_keyboard :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	mount_menu(ui)
	ctx := gler.find(ui, "ctx")
	gler.focus(ui, gler.find(ui, "name"))
	gler.open_popover_at(ui, ctx, {50, 50})
	testing.expect_value(t, focused_id(ui), "ctx")
	steps := []struct {
		key:  gler.Key,
		want: string,
	}{{.Down, "copy"}, {.Down, "paste"}, {.Up, "copy"}, {.Up, "more"}, {.Home, "copy"}, {.End, "more"}, {.Down, "copy"}}
	for s in steps {
		gler.key_down(ui, s.key)
		testing.expectf(t, focused_id(ui) == s.want, "%v: %q, want %q", s.key, focused_id(ui), s.want)
	}
	// Type-ahead: the next item starting with the letter, the same letter
	// again the one after; a longer prefix stays while it matches; a pause
	// of a second starts over.
	gler.key_down(ui, .C, char = 'c')
	testing.expect_value(t, focused_id(ui), "copy-link")
	gler.key_down(ui, .C, char = 'c')
	testing.expect_value(t, focused_id(ui), "copy")
	gler.key_down(ui, .O, char = 'o')
	testing.expect_value(t, focused_id(ui), "copy")
	gler.key_down(ui, .P, char = 'p')
	gler.key_down(ui, .Y, {.Shift}, char = 'Y')
	gler.key_down(ui, .Space, char = ' ')
	testing.expect(t, !gler.is_popover_open(ui, ctx), "Space chose Copy")
	testing.expect_value(t, take_events(ui), "Action:Copy")
	testing.expect_value(t, focused_id(ui), "name")

	gler.open_popover_at(ui, ctx, {50, 50})
	gler.step_clock(ui, 1001) // "ccopy" was typed a moment ago: a pause starts over
	gler.key_down(ui, .M, char = 'm')
	testing.expect_value(t, focused_id(ui), "more")
	gler.step_clock(ui, 1001)
	gler.key_down(ui, .P, char = 'p')
	testing.expect_value(t, focused_id(ui), "paste")
	gler.key_down(ui, .X, char = 'x') // nothing starts with "px": focus stays
	testing.expect_value(t, focused_id(ui), "paste")
	gler.key_down(ui, .Enter)
	testing.expect_value(t, take_events(ui), "Action:Paste")
	testing.expect_value(t, focused_id(ui), "name")

	gler.open_popover_at(ui, ctx, {50, 50})
	gler.key_down(ui, .Down)
	gler.key_down(ui, .Tab)
	testing.expect(t, !gler.is_popover_open(ui, ctx))
	testing.expect_value(t, take_events(ui), "Close:ctx")
	testing.expect_value(t, focused_id(ui), "after")

	gler.open_popover_at(ui, ctx, {50, 50})
	gler.key_down(ui, .Escape)
	testing.expect_value(t, take_events(ui), "Close:ctx")
	testing.expect_value(t, focused_id(ui), "after")
}

// A submenu opens beside its item when the pointer comes to it (flipping
// to the other side at the window's edge), or by Right, Enter or Space;
// Left or Escape close it alone, back on its item; choosing in it closes
// every menu with one Action event.
@(test)
submenu_by_pointer_and_keyboard :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	mount_menu(ui)
	ctx, more := gler.find(ui, "ctx"), gler.find(ui, "more")
	sub := gler.children(ui, more)[0]
	gler.focus(ui, gler.find(ui, "name"))
	gler.open_popover_at(ui, ctx, {20, 20})
	gler.update(ui)
	gler.pointer_move(ui, middle(ui, "paste"))
	testing.expect_value(t, focused_id(ui), "paste")
	visible, _ := gler.find_all(ui, "#paste:focus-visible")
	testing.expect(t, len(visible) == 0, "the pointer's focus shows no ring")
	gler.pointer_move(ui, middle(ui, "more"))
	testing.expect_value(t, focused_id(ui), "more")
	testing.expect(t, gler.is_popover_open(ui, sub))
	gler.update(ui)
	m, s := gler.rect(ui, more), gler.rect(ui, sub)
	testing.expect_value(t, s.x, m.x + m.w + 4)
	testing.expect_value(t, s.y, m.y - 5) // its first item level with More (4px padding, 1px border)
	gler.pointer_move(ui, middle(ui, "large"))
	testing.expect_value(t, focused_id(ui), "large")
	// Back over another item of the menu: the submenu closes.
	gler.pointer_move(ui, middle(ui, "copy"))
	testing.expect(t, !gler.is_popover_open(ui, sub))
	gler.pointer_move(ui, middle(ui, "more"))
	gler.update(ui)
	testing.expect_value(t, gler.click(ui, gler.find(ui, "large")), gler.Click_Result.Clicked)
	testing.expect(t, !gler.is_popover_open(ui, ctx) && !gler.is_popover_open(ui, sub))
	testing.expect_value(t, take_events(ui), "Action:Large")
	testing.expect_value(t, focused_id(ui), "name")

	// Near the right edge it opens to the left.
	gler.open_popover_at(ui, ctx, {300, 20})
	gler.key_down(ui, .End)
	gler.key_down(ui, .Right)
	testing.expect_value(t, focused_id(ui), "small")
	gler.update(ui)
	m, s = gler.rect(ui, more), gler.rect(ui, sub)
	testing.expect_value(t, s.x + s.w, m.x - 4)
	// Its item stays highlighted (:open) while focus is in the submenu and
	// the pointer is elsewhere; another item is not.
	gler.pointer_move(ui, {5, 295})
	testing.expect_value(t, gler.computed_style(ui, more).background, gler.Color{0xe9, 0xeb, 0xef, 0xff})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "copy")).background, gler.Color{})
	gler.key_down(ui, .Left)
	testing.expect_value(t, focused_id(ui), "more")
	testing.expect(t, !gler.is_popover_open(ui, sub) && gler.is_popover_open(ui, ctx))
	gler.key_down(ui, .Enter)
	testing.expect_value(t, focused_id(ui), "small")
	gler.key_down(ui, .Escape)
	testing.expect_value(t, focused_id(ui), "more")
	testing.expect(t, gler.is_popover_open(ui, ctx))
	testing.expect_value(t, take_events(ui), "") // a submenu is its menu's
	// A press outside closes them all: one Close, for the menu the app opened.
	gler.key_down(ui, .Space)
	testing.expect(t, gler.is_popover_open(ui, sub))
	gler.pointer_down(ui, {399, 299})
	gler.pointer_up(ui, {399, 299})
	testing.expect(t, !gler.is_popover_open(ui, ctx) && !gler.is_popover_open(ui, sub))
	testing.expect_value(t, take_events(ui), "Close:ctx")

	// Assistive technology: a menu of menu items, More expandable.
	gler.open_popover_at(ui, ctx, {20, 20})
	gler.key_down(ui, .End)
	gler.key_down(ui, .Right)
	gler.update(ui)
	roles := make(map[string]gler.Accessible, context.temp_allocator)
	for a in gler.a11y_tree(ui) do if id := gler.node_id(ui, a.node); id != "" do roles[id] = a
	testing.expect_value(t, roles["ctx"].role, gler.Role.Menu)
	testing.expect_value(t, roles["copy"].role, gler.Role.Menu_Item)
	testing.expect(t, .Disabled in roles["cut"].states)
	testing.expect(t, roles["more"].states & {.Expandable, .Expanded} == {.Expandable, .Expanded})
	testing.expect(t, gler.a11y_do(ui, gler.find(ui, "large"), .Activate))
	testing.expect_value(t, take_events(ui), "Action:Large")
}

// The straight way from an item to its open submenu crosses the items
// below it: they do not take the menu over, unless the pointer rests on one
// or turns away.
@(test)
submenu_stays_open_on_the_way_to_it :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 30px }", {500, 400})
	defer gler.destroy(ui)
	gler.pause_clock(ui)
	gler.mount(ui, gler.col(children = {
		gler.menu(id = "ctx", items = {
			gler.submenu("More", id = "more", items = {gler.menu_item("Small", Act.Small, class = "item"), gler.menu_item("Medium", Act.Small, class = "item"), gler.menu_item("Large", Act.Large, id = "large", class = "item")}),
			gler.menu_item("Below", Act.Copy, id = "below"),
			gler.menu_item("Last", Act.Copy, id = "last"),
		}),
	}))
	more, below := gler.find(ui, "more"), gler.find(ui, "below")
	sub := gler.children(ui, more)[0]
	open :: proc(ui: ^gler.UI, more: gler.Node) {
		gler.open_popover_at(ui, gler.find(ui, "ctx"), {20, 20})
		gler.pointer_move(ui, middle(ui, "more"))
		gler.update(ui)
		m := gler.rect(ui, more)
		gler.pointer_move(ui, {m.x + m.w - 12, m.y + m.h - 2})
	}
	open(ui, more)
	b, l := gler.rect(ui, below), gler.rect(ui, gler.find(ui, "large"))
	at := [2]f32{b.x + b.w - 4, b.y + 3} // right and down, toward Large
	gler.pointer_move(ui, at)
	testing.expect(t, gler.is_popover_open(ui, sub), "crossing an item on the way closed it")
	gler.pointer_move(ui, {l.x + 5, l.y + l.h / 2})
	testing.expect(t, gler.is_popover_open(ui, sub))
	testing.expect_value(t, focused_id(ui), "large")
	// Resting on the item on the way takes it.
	gler.close_popover(ui, gler.find(ui, "ctx"))
	open(ui, more)
	gler.pointer_move(ui, at)
	gler.step_clock(ui, 200)
	gler.update(ui)
	testing.expect(t, gler.is_popover_open(ui, sub))
	gler.step_clock(ui, 60)
	gler.update(ui)
	testing.expect(t, !gler.is_popover_open(ui, sub), "resting on another item keeps the submenu")
	testing.expect_value(t, focused_id(ui), "below")
	// So does turning away from it, at once.
	gler.close_popover(ui, gler.find(ui, "ctx"))
	open(ui, more)
	gler.pointer_move(ui, at)
	gler.pointer_move(ui, {b.x + 10, b.y + b.h / 2})
	testing.expect(t, !gler.is_popover_open(ui, sub))
	testing.expect_value(t, focused_id(ui), "below")
}

// A popover that does not fit from its anchor's start lines up with its end;
// one that fits neither way is moved into the window, a few px off its edge.
@(test)
popover_keeps_off_the_windows_edge :: proc(t: ^testing.T) {
	ui := new_ui("#end { align-self: flex-end; margin-right: 20px } #pp { width: 150px }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("At the end", Act.Copy, id = "end"),
		gler.button("At the edge", Act.Copy, id = "edge"),
		gler.popover(id = "pp", children = {gler.text("Hello")}),
	}))
	pp := gler.find(ui, "pp")
	gler.open_popover(ui, pp, gler.find(ui, "end"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pp).x + gler.rect(ui, pp).w, 380)
	gler.close_popover(ui, pp)
	gler.open_popover(ui, pp, gler.find(ui, "edge")) // it fits from its start, at the very edge
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pp).x, gler.rect(ui, gler.find(ui, "edge")).x)
	gler.add_stylesheet(ui, "wide.css", "#pp { width: 385px }")
	gler.close_popover(ui, pp)
	gler.open_popover(ui, pp, gler.find(ui, "end"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pp).x + gler.rect(ui, pp).w, 396)
}

// A menu an app sheet shows in the flow while closed: its item's submenu,
// once closed, has no box and no lines left from when it showed, in an
// incremental layout as in a whole one (a leaf's undisplayed child
// collapses as a container's does; found by fuzzing, `#root > * {
// display: grid }` over the fuzz UI's menu).
@(test)
closed_submenu_of_a_shown_menu_collapses :: proc(t: ^testing.T) {
	ui := new_ui("#ctx { display: flex }", {400, 300})
	defer gler.destroy(ui)
	mount_menu(ui)
	ctx, more, small := gler.find(ui, "ctx"), gler.find(ui, "more"), gler.find(ui, "small")
	sub := gler.children(ui, more)[0]
	gler.open_popover_at(ui, ctx, {20, 20})
	gler.update(ui)
	gler.pointer_move(ui, middle(ui, "more"))
	gler.update(ui)
	testing.expect(t, gler.is_popover_open(ui, sub) && gler.rect(ui, small).w > 0)
	gler.close_popover(ui, ctx)
	gler.update(ui)
	r := gler.rect(ui, small)
	testing.expectf(t, r.w == 0 && r.h == 0, "the closed submenu's item keeps a box: %v", r)
	// Incremental layouts after it (compared with whole ones under CHECKED).
	gler.set_text(ui, gler.find(ui, "copy"), "Copy all")
	gler.update(ui)
	gler.set_text(ui, gler.find(ui, "paste"), "Paste here")
	gler.update(ui)
	r = gler.rect(ui, small)
	testing.expect(t, r.w == 0 && r.h == 0)
}

// A submenu an app sheet shows (and offsets) while it is closed: nothing
// places it, so it sits where a leaf puts a child it does not place, the
// same after any number of layouts, whole or incremental.
@(test)
shown_closed_submenu_is_placed_by_its_item :: proc(t: ^testing.T) {
	ui := new_ui("#ctx, #more > menu { display: flex; position: relative; left: 3.5px }", {400, 300})
	defer gler.destroy(ui)
	mount_menu(ui)
	gler.update(ui)
	sub := gler.children(ui, gler.find(ui, "more"))[0]
	first := gler.rect(ui, sub)
	gler.set_text(ui, gler.find(ui, "copy"), "Copy all")
	gler.update(ui)
	gler.set_text(ui, gler.find(ui, "paste"), "Paste here")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, sub).x, first.x)
	testing.expect_value(t, gler.rect(ui, sub).y, first.y)
	item := gler.rect(ui, gler.find(ui, "more"))
	testing.expectf(t, first.x >= item.x + 3.5 && first.x < item.x + item.w + 3.5 && first.y >= item.y && first.y < item.y + item.h, "the submenu %v is not at its item %v", first, item)
}

// Driving them from a commands file: `popover` opens one at a point or
// against a node, `choose` picks a menu's item (its Action, or its
// submenu), `click` works on items as on buttons; mistakes are reported.
@(test)
menu_by_commands :: proc(t: ^testing.T) {
	run :: proc(commands: string) -> (failure: string, events: [dynamic]string) {
		ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "menu.txt", commands = commands})
		defer gler.destroy(ui)
		mount_popover(ui)
		gler.mount(ui, menu_desc())
		events = make([dynamic]string, context.temp_allocator)
		for gler.wait(ui) do for ev in gler.poll(ui) {
			if msg, ok := gler.action(ev, Act); ok do append(&events, fmt.tprintf("%v", msg))
			if ev.kind == .Close do append(&events, "Close")
		}
		return strings.clone(gler.run_failure(ui), context.temp_allocator), events
	}
	failure, events := run(`
popover #ctx 40 30
expect #ctx:open
expect #ctx:focus
choose #ctx Paste
expect #ctx:not(:open)
popover #ctx #name end
choose #ctx More
expect "#more menu-item:focus" Small
choose "#more menu" Large
expect #ctx:not(:open)
popover #ctx 40 30
click #copy-link
focus #open
popover #pop #open above
expect #field:focus
key escape
expect #open:focus
popover #pop #open
click #other
`)
	testing.expect_value(t, failure, "")
	testing.expect_value(t, fmt.tprint(events[:]), `["Paste", "Large", "Copy_Link", "Close", "Close", "Other"]`)

	cases := []struct {
		commands, failure: string,
	}{
		{"popover #name 1 2\n", "menu.txt:1: popover #name 1 2: #name is a input, not a popover or menu"},
		{"popover #ctx\n", "menu.txt:1: popover #ctx: usage: popover SEL X Y | popover SEL ANCHOR [below|above|start|end]"},
		{"popover #ctx #name left\n", `menu.txt:1: popover #ctx #name left: popover: unknown side "left" (below, above, start, end); usage: popover SEL X Y | popover SEL ANCHOR [below|above|start|end]`},
		{"popover #ctx #copy\n", "menu.txt:1: popover #ctx #copy: #copy is inside #ctx: a popover is placed against a node outside it"},
		{"choose #ctx Paste\n", "menu.txt:1: choose #ctx Paste: #ctx is not open (open it as the app does, or with 'popover #ctx X Y')"},
		{"popover #ctx 1 1\nchoose #ctx Nope\n", `menu.txt:2: choose #ctx Nope: #ctx has no item "Nope" (items: ["Copy", "Cut", "Paste", "Copy link", "More"])`},
		{"popover #ctx 1 1\nchoose #ctx Cut\n", "menu.txt:2: choose #ctx Cut: #cut cannot be used (disabled or hidden)"},
		{"choose #name x\n", "menu.txt:1: choose #name x: #name is a input, not a dropdown, radio group, tabs or menu"},
	}
	for c in cases {
		got, _ := run(c.commands)
		testing.expect_value(t, got, c.failure)
	}
}

// Type-ahead on a dropdown: closed, letters change its value (a Change
// event each); open, they move the highlight; PageUp/PageDown move it by
// what the popup shows.
@(test)
dropdown_type_ahead_and_pages :: proc(t: ^testing.T) {
	ui := new_ui("#lang .options { max-height: 66px }", {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.dropdown({"English", "Deutsch", "Français", "Türkçe", "Dansk", "Eesti"}, id = "lang")}))
	lang := gler.find(ui, "lang")
	gler.focus(ui, lang)
	steps := []struct {
		key:  gler.Key,
		char: rune,
		want: string,
	}{{.D, 'd', "Deutsch"}, {.D, 'd', "Dansk"}, {.D, 'd', "Deutsch"}, {.A, 'a', "Deutsch"}}
	for s in steps {
		gler.key_down(ui, s.key, char = s.char)
		testing.expectf(t, gler.get_text(ui, lang) == s.want, "%v: %q, want %q", s.key, gler.get_text(ui, lang), s.want)
	}
	testing.expect_value(t, take_events(ui), "Change Change Change")
	gler.step_clock(ui, 1001)
	gler.key_down(ui, .T, char = 't')
	testing.expect_value(t, gler.get_text(ui, lang), "Türkçe")
	gler.step_clock(ui, 1001)
	gler.key_down(ui, .E, char = 'e')
	gler.key_down(ui, .E, char = 'e')
	testing.expect_value(t, gler.get_text(ui, lang), "English")
	clear(&ui.events)

	highlight :: proc(ui: ^gler.UI) -> string {
		found, _ := gler.find_all(ui, "#lang option.highlight")
		return gler.get_text(ui, found[0]) if len(found) > 0 else ""
	}
	gler.key_down(ui, .Space)
	gler.update(ui)
	gler.step_clock(ui, 1001)
	gler.key_down(ui, .F, char = 'f')
	testing.expect_value(t, highlight(ui), "Français")
	testing.expect_value(t, gler.get_text(ui, lang), "English") // open: only the highlight moves
	// The popup shows two options (66px less its edges): a page is two.
	gler.key_down(ui, .Page_Down)
	testing.expect_value(t, highlight(ui), "Dansk")
	gler.key_down(ui, .Page_Down)
	gler.key_down(ui, .Page_Down)
	testing.expect_value(t, highlight(ui), "Eesti")
	gler.key_down(ui, .Page_Up)
	testing.expect_value(t, highlight(ui), "Türkçe")
	gler.key_down(ui, .Enter)
	testing.expect_value(t, gler.get_text(ui, lang), "Türkçe")
	testing.expect_value(t, take_events(ui), "Change")
}

// A control that takes focus from the keyboard shows its tooltip after the
// delay, until focus leaves it; Escape hides it and does nothing else; a
// click's focus shows none.
@(test)
tooltip_on_keyboard_focus :: proc(t: ^testing.T) {
	ui := new_ui("#root { padding: 40px; align-items: flex-start }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("Save", Act.Done, id = "save", tooltip = "Save the file"),
		gler.button("Plain", Act.Other, id = "plain"),
	}))
	shown :: proc(ui: ^gler.UI) -> string {
		gler.update(ui)
		for c in gler.children(ui, gler.root(ui)) do if gler.node_kind(ui, c) == .Tooltip do return gler.get_text(ui, c)
		return ""
	}
	gler.key_down(ui, .Tab)
	testing.expect_value(t, shown(ui), "")
	gler.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "Save the file")
	r := gler.rect(ui, gler.find(ui, "save"))
	for c in gler.children(ui, gler.root(ui)) do if gler.node_kind(ui, c) == .Tooltip do testing.expect_value(t, gler.rect(ui, c).y, r.y + r.h + 6)
	// The pointer coming to a node without a tooltip leaves it.
	gler.pointer_move(ui, {390, 290})
	testing.expect_value(t, shown(ui), "Save the file")
	clear(&ui.events)
	gler.key_down(ui, .Escape)
	testing.expect_value(t, shown(ui), "")
	testing.expect_value(t, take_events(ui), "") // no Key event: Escape only hid it
	gler.key_down(ui, .Escape)
	testing.expect_value(t, take_events(ui), "Key")
	gler.key_down(ui, .Tab)
	gler.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "")
	gler.key_down(ui, .Tab, {.Shift})
	gler.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "Save the file")
	gler.blur(ui)
	testing.expect_value(t, shown(ui), "")
	// Focus from a click shows none (the press hides the pointer's).
	gler.click(ui, gler.find(ui, "save"))
	gler.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "")
}

// Type-ahead goes by the characters typed: across spaces while a label goes on
// so, in any script, whatever the case; a space no label has is the key.
@(test)
type_ahead_takes_any_script_and_spaces :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 300})
	defer gler.destroy(ui)
	pick := gler.mount(ui, gler.dropdown({"Apple", "New Mexico", "New York", "New Zealand", "Österreich", "Россия"}))
	gler.focus(ui, pick)
	type :: proc(ui: ^gler.UI, text: string) {
		gler.step_clock(ui, 1001)
		for c in text do gler.key_down(ui, .Space if c == ' ' else .None, char = c)
	}
	for want in ([]string{"New Zealand", "New York", "Österreich", "Россия"}) {
		type(ui, strings.to_lower(want, context.temp_allocator)[:len(want) - 1 if want[0] == 'N' else len(want)])
		testing.expect_value(t, gler.get_text(ui, pick), want)
	}
	type(ui, "a ") // opens it
	testing.expect_value(t, gler.get_text(ui, pick), "Apple")
	testing.expect(t, strings.contains(gler.snapshot_text(ui, context.temp_allocator), "open"))
}

// A menu longer than the window scrolls with the keys, and the pointer that
// rests over it takes nothing; the same for a long dropdown, which opens at
// its choice.
@(test)
long_menus_and_popups_scroll_with_the_keys :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 200})
	defer gler.destroy(ui)
	items := make([]gler.Desc, 30, context.temp_allocator)
	names := make([]string, 30, context.temp_allocator)
	for k in 0 ..< 30 {
		items[k] = gler.menu_item(fmt.tprintf("Item %d", k), Act.Copy, id = fmt.tprintf("i%d", k))
		names[k] = fmt.tprintf("Name %d", k)
	}
	pick := gler.mount(ui, gler.dropdown(names, 25))
	menu := gler.mount(ui, gler.menu(items, id = "menu"))
	shown :: proc(ui: ^gler.UI, sel, within: string) -> bool {
		a, _ := gler.find_all(ui, sel)
		b, _ := gler.find_all(ui, within)
		if len(a) != 1 || len(b) != 1 do return false
		r, box := gler.rect(ui, a[0]), gler.rect(ui, b[0])
		return r.y >= box.y && r.y + r.h <= box.y + box.h
	}
	gler.open_popover_at(ui, menu, {10, 10})
	gler.pointer_move(ui, {40, 100})
	for _ in 0 ..< 12 do gler.key_down(ui, .Down)
	f := focused_id(ui)
	testing.expectf(t, f != "" && shown(ui, fmt.tprintf("#%s", f), "#menu"), "%q shows", f)
	gler.key_down(ui, .End)
	testing.expect_value(t, focused_id(ui), "i29")
	testing.expect(t, shown(ui, "#i29", "#menu"), "the last item shows")
	gler.close_popover(ui, menu)

	gler.click(ui, pick)
	testing.expect(t, shown(ui, "option.selected", ".options"), "it opens at its choice")
	gler.key_down(ui, .Escape)
}

// The one highlight of a menu or an open dropdown is where the pointer went
// last or the keys, whichever was later; Enter takes it.
@(test)
one_highlight_for_pointer_and_keys :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 300})
	defer gler.destroy(ui)
	pick := gler.mount(ui, gler.dropdown({"A", "B", "C", "D"}))
	gler.click(ui, pick)
	options, _ := gler.find_all(ui, "option")
	r := gler.rect(ui, options[2])
	gler.pointer_move(ui, {r.x + 5, r.y + 5})
	gler.update(ui)
	lit, _ := gler.find_all(ui, ".highlight")
	testing.expect(t, len(lit) == 1 && lit[0] == options[2], "the pointer's option")
	testing.expect_value(t, gler.computed_style(ui, options[0]).background[3], 0)
	gler.key_down(ui, .Down)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, options[2]).background[3], 0) // the pointer is still there
	gler.key_down(ui, .Enter)
	testing.expect_value(t, gler.get_text(ui, pick), "D")
}

// Held, Space presses a button, flips a checkbox and opens a dropdown once;
// Enter presses again and again, and says so.
@(test)
held_space_presses_once :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 300})
	defer gler.destroy(ui)
	button, check, pick: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.button("Go", Act.Other, ref = &button),
		gler.checkbox("On", ref = &check),
		gler.dropdown({"A", "B"}, ref = &pick),
	}))
	hold :: proc(ui: ^gler.UI, n: gler.Node, key: gler.Key) -> string {
		gler.focus(ui, n)
		clear(&ui.events)
		gler.key_down(ui, key)
		for _ in 0 ..< 2 do gler.key_down(ui, key, repeat = true)
		return take_events(ui)
	}
	testing.expect_value(t, hold(ui, button, .Space), "Action:Other")
	testing.expect_value(t, hold(ui, check, .Space), "Change")
	testing.expect(t, gler.is_checked(ui, check))
	hold(ui, pick, .Space)
	testing.expect(t, strings.contains(gler.snapshot_text(ui, context.temp_allocator), "open"), "open")
	gler.key_down(ui, .Escape)
	hold(ui, pick, .Enter)
	testing.expect(t, strings.contains(gler.snapshot_text(ui, context.temp_allocator), "open"), "open")
	gler.key_down(ui, .Escape)
	gler.focus(ui, button)
	clear(&ui.events)
	gler.key_down(ui, .Enter)
	gler.key_down(ui, .Enter, repeat = true)
	evs := gler.poll(ui)
	testing.expect(t, len(evs) == 2 && !evs[0].repeat && evs[1].repeat, "Enter repeats")
}

// The window losing the focus closes menus (with a Close event) and
// dropdowns, not popovers.
@(test)
menus_close_with_the_windows_focus :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "blur.txt", commands = `
focus #name
popover #ctx 40 30
window blur
expect #ctx:not(:open)
expect #name:focus
popover #pop #open
click #pick
expect #pick:open
window blur
expect #pick:not(:open)
expect #pop:open
`})
	defer gler.destroy(ui)
	mount_popover(ui)
	gler.mount(ui, menu_desc())
	gler.add(ui, gler.find(ui, "pop"), gler.dropdown({"A", "B"}, id = "pick"))
	closed := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Close do closed += 1
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, closed, 1)
}

// An item that goes, or is disabled, while it has the focus leaves it to its
// menu: the arrow keys go on.
@(test)
menu_keeps_the_focus_of_an_item_that_goes :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	mount_menu(ui)
	gler.open_popover_at(ui, gler.find(ui, "ctx"), {50, 50})
	gler.key_down(ui, .Down)
	gler.set_disabled(ui, gler.find(ui, "copy"), true)
	testing.expect_value(t, focused_id(ui), "ctx")
	gler.key_down(ui, .Down)
	testing.expect_value(t, focused_id(ui), "paste")
	gler.remove(ui, gler.find(ui, "paste"))
	testing.expect_value(t, focused_id(ui), "ctx")
}

// A popover opened inside a box that is a layer of its own and is cut by a
// scroll box (a sticky cell, one with a z-index, a faint one, one with a clip-path that
// holds the popover, a moved one)
// is hit wherever it shows, past the scroll box too.
@(test)
popover_in_a_cut_layer_is_hit_where_it_shows :: proc(t: ^testing.T) {
	for cell, k in ([]string{"position: sticky; top: 0", "position: relative; z-index: 1", "opacity: 0.9", "position: static", "clip-path: inset(0 -200px -200px 0)", "translate: 2px 0"}) {
		ui := new_ui(fmt.tprintf(`
:root {{ background: #ffffff }}
#box {{ width: 100px; height: 100px; overflow: auto; flex: none }}
#cell {{ height: 30px; flex: none; background: #00ff00; %s }}
#tall {{ height: 400px; flex: none }}
popover:open {{ padding: 0; border: none; box-shadow: none; background: #0000ff; width: 80px; height: 60px }}
`, cell))
		defer gler.destroy(ui)
		pop, box: gler.Node
		gler.mount(ui, gler.col(children = {gler.col(id = "box", ref = &box, children = {gler.col(id = "cell", children = {gler.popover(id = "pop", ref = &pop)}), gler.col(id = "tall")})}))
		gler.update(ui)
		gler.open_popover_at(ui, pop, {70, 20})
		for scroll in ([]f32{0, 10}) {
			gler.scroll_to(ui, box, {0, scroll})
			c := gler.render(ui, context.temp_allocator)
			shows := 0
			for y := 5; y < c.h; y += 10 do for x := 5; x < c.w; x += 10 {
				px := c.pixels[y * c.w + x]
				blue := px.b > 200 && px.g < 100
				shows += int(blue && x > 100)
				hit, _ := gler.node_at(ui, {f32(x), f32(y)})
				if !testing.expectf(t, blue == (hit == pop), "%s, scrolled %v: (%d,%d) shows %v and hits %q", cell, scroll, x, y, px, gler.node_id(ui, hit)) do return
			}
			// (A transform holds what is fixed in it: the box cuts that popover.)
			testing.expectf(t, (shows > 0) == (k < 5), "%s: %d points of the popover show past the box", cell, shows)
		}
	}
}
