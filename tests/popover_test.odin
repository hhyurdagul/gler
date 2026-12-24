package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
Act :: enum {Open, Other, Copy, Cut, Paste, Copy_Link, Small, Large, Done}

@(private = "file")
middle :: proc(ui: ^sk.UI, id: string) -> [2]f32 {
	r := sk.rect(ui, sk.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}

@(private = "file")
focused_id :: proc(ui: ^sk.UI) -> string {
	f, ok := sk.focused(ui)
	return sk.node_id(ui, f) if ok else ""
}

// The events raised since the last call, as "Close:id", "Action:Msg" or
// "Kind", then cleared.
@(private = "file")
take_events :: proc(ui: ^sk.UI) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ev in sk.poll(ui) {
		if ev.kind == .Focus || ev.kind == .Blur do continue // focus moves: not what these tests count
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		if msg, ok := sk.action(ev, Act); ok {
			fmt.sbprintf(&b, "Action:%v", msg)
		} else if ev.kind == .Close {
			fmt.sbprintf(&b, "Close:%s", sk.node_id(ui, ev.node))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.popover(id = "pop", children = {sk.text("Hi")}))
	sk.mount(ui, sk.col(id = "root", children = {sk.button("Open", Act.Open, id = "open")}))
	pop, open := sk.find(ui, "pop"), sk.find(ui, "open")
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pop), sk.Rect{}) // hidden until opened

	sk.open_popover(ui, pop, open)
	sk.update(ui)
	a := sk.rect(ui, open)
	testing.expect_value(t, sk.rect(ui, pop), sk.Rect{a.x, a.y + a.h + 4, 120, 60})
	// Above and before it there is no room (20px): it goes below, after.
	sk.open_popover(ui, pop, open, .Above)
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pop).y, a.y + a.h + 4)
	sk.open_popover(ui, pop, open, .Start)
	sk.update(ui)
	p := sk.rect(ui, pop)
	testing.expect_value(t, p.x, a.x + a.w + 4)
	// Beside it, its content is level with the anchor (12px padding and a
	// 1px border before it).
	testing.expect_value(t, p.y, a.y - 13)

	// At a point near the right edge: moved back into the window, 4px off its edge.
	sk.open_popover_at(ui, pop, {390, 10})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pop), sk.Rect{276, 10, 120, 60})
	// Low in the window: above the point.
	sk.open_popover_at(ui, pop, {100, 280})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pop), sk.Rect{100, 220, 120, 60})
	// Right to left: it opens back from the point.
	sk.add_stylesheet(ui, "rtl.css", "#pop { direction: rtl }")
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pop).x, 4) // 100 - 120, moved back in
	sk.open_popover_at(ui, pop, {300, 100})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pop).x, 180)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.popover(id = "pop", children = {sk.text("Tall")}))
	sk.mount(ui, sk.col(children = {
		sk.col(id = "list", children = {sk.col(class = "pad"), sk.button("Open", Act.Open, id = "open"), sk.col(class = "pad")}),
	}))
	pop, open := sk.find(ui, "pop"), sk.find(ui, "open")
	testing.expect(t, sk.focus(ui, open)) // scrolls it into #list's view
	sk.open_popover(ui, pop, open)
	sk.update(ui)
	a, p := sk.rect(ui, open), sk.rect(ui, pop)
	room_below := 300 - (a.y + a.h + 4)
	room_above := a.y - 4
	if room_below >= room_above {
		testing.expect_value(t, p, sk.Rect{a.x, a.y + a.h + 4, p.w, room_below})
	} else {
		testing.expect_value(t, p, sk.Rect{a.x, 0, p.w, room_above})
	}

	sk.close_popover(ui, pop)
	sk.add_stylesheet(ui, "short.css", "#pop { height: 40px }")
	sk.open_popover(ui, pop, open)
	sk.update(ui)
	before := sk.rect(ui, open)
	testing.expect(t, sk.pointer_wheel(ui, {a.x + 2, before.y + 2}, {0, -30}), "the list scrolls")
	sk.update(ui)
	a = sk.rect(ui, open)
	testing.expect_value(t, a.y, before.y + 30)
	testing.expect_value(t, sk.rect(ui, pop).y, a.y + a.h + 4)
}

@(private = "file")
mount_popover :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.row(id = "root", children = {
		sk.button("Open", Act.Open, id = "open"),
		sk.input(id = "name"),
		sk.button("Other", Act.Other, id = "other"),
	}))
	sk.mount(ui, sk.popover(id = "pop", children = {sk.text("Find"), sk.input(id = "field"), sk.button("Done", Act.Done, id = "done")}))
	sk.mount(ui, sk.popover(id = "info", children = {sk.text("Just text")}))
}

// Opening moves focus into the popover; Escape closes it and gives focus
// back, a press outside or focus leaving closes it and leaves focus to
// the user (each a Close event), a press on its anchor leaves it open (its
// button closes it), and the app's own close_popover reports nothing.
@(test)
popover_focus_and_dismissal :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	mount_popover(ui)
	pop, open := sk.find(ui, "pop"), sk.find(ui, "open")
	sk.focus(ui, open)
	sk.open_popover(ui, pop, open)
	testing.expect(t, sk.is_popover_open(ui, pop))
	testing.expect_value(t, focused_id(ui), "field")
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "popover #pop focus-within open") || strings.contains(tree, "popover #pop open"), "%s", tree)

	sk.key_down(ui, .Escape)
	testing.expect(t, !sk.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop")
	testing.expect_value(t, focused_id(ui), "open")

	// Not modal: a press elsewhere goes where it lands.
	sk.open_popover(ui, pop, open)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "other")), sk.Click_Result.Clicked)
	testing.expect(t, !sk.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop Action:Other")
	testing.expect_value(t, focused_id(ui), "other")

	// A press on its anchor leaves it to the anchor's button.
	sk.open_popover(ui, pop, open)
	sk.click(ui, open)
	testing.expect(t, sk.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Action:Open")

	// Tab moves through it; focus leaving it closes it.
	sk.close_popover(ui, pop)
	sk.open_popover(ui, pop, open)
	sk.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "done")
	testing.expect(t, sk.is_popover_open(ui, pop))
	sk.key_down(ui, .Tab) // round to its anchor (where a press would not close it either)
	testing.expect_value(t, focused_id(ui), "open")
	testing.expect(t, sk.is_popover_open(ui, pop))
	sk.key_down(ui, .Tab)
	testing.expect(t, !sk.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "Close:pop")

	// The app's close: no event, and focus that was inside goes back.
	sk.focus(ui, sk.find(ui, "name"))
	sk.open_popover(ui, pop, open)
	sk.close_popover(ui, pop)
	testing.expect_value(t, take_events(ui), "")
	testing.expect_value(t, focused_id(ui), "name")

	// One with nothing to focus leaves focus where it is; opening another
	// closes it (no event: the app did).
	info := sk.find(ui, "info")
	sk.open_popover(ui, info, open)
	testing.expect_value(t, focused_id(ui), "name")
	sk.open_popover(ui, pop, sk.find(ui, "name"))
	testing.expect(t, !sk.is_popover_open(ui, info) && sk.is_popover_open(ui, pop))
	testing.expect_value(t, take_events(ui), "")

	// Removing its anchor leaves it where it was; removing it forgets it.
	sk.update(ui)
	at := sk.rect(ui, pop)
	sk.remove(ui, sk.find(ui, "name"))
	sk.update(ui)
	testing.expect(t, sk.is_popover_open(ui, pop))
	testing.expect_value(t, sk.rect(ui, pop), at)
	sk.remove(ui, pop)
	sk.open_popover(ui, info, open)
	sk.key_down(ui, .Escape)
	testing.expect(t, !sk.is_popover_open(ui, info))
}

@(private = "file")
mount_menu :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.col(id = "root", children = {sk.input(id = "name"), sk.button("After", Act.Other, id = "after")}))
	sk.mount(ui, menu_desc())
}

@(private = "file")
menu_desc :: proc() -> sk.Desc {
	return sk.menu(id = "ctx", items = {
		sk.menu_item("Copy", Act.Copy, id = "copy"),
		sk.menu_item("Cut", Act.Cut, id = "cut", disabled = true),
		sk.separator(),
		sk.menu_item("Paste", Act.Paste, id = "paste"),
		sk.menu_item("Copy link", Act.Copy_Link, id = "copy-link"),
		sk.submenu("More", id = "more", items = {sk.menu_item("Small", Act.Small, id = "small"), sk.menu_item("Large", Act.Large, id = "large")}),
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
	defer sk.destroy(ui)
	mount_menu(ui)
	ctx := sk.find(ui, "ctx")
	sk.focus(ui, sk.find(ui, "name"))
	sk.open_popover_at(ui, ctx, {50, 50})
	testing.expect_value(t, focused_id(ui), "ctx")
	steps := []struct {
		key:  sk.Key,
		want: string,
	}{{.Down, "copy"}, {.Down, "paste"}, {.Up, "copy"}, {.Up, "more"}, {.Home, "copy"}, {.End, "more"}, {.Down, "copy"}}
	for s in steps {
		sk.key_down(ui, s.key)
		testing.expectf(t, focused_id(ui) == s.want, "%v: %q, want %q", s.key, focused_id(ui), s.want)
	}
	// Type-ahead: the next item starting with the letter, the same letter
	// again the one after; a longer prefix stays while it matches; a pause
	// of a second starts over.
	sk.key_down(ui, .C)
	testing.expect_value(t, focused_id(ui), "copy-link")
	sk.key_down(ui, .C)
	testing.expect_value(t, focused_id(ui), "copy")
	sk.key_down(ui, .O)
	testing.expect_value(t, focused_id(ui), "copy")
	sk.key_down(ui, .P)
	sk.key_down(ui, .Y, {.Shift})
	sk.key_down(ui, .Space)
	testing.expect(t, !sk.is_popover_open(ui, ctx), "Space chose Copy")
	testing.expect_value(t, take_events(ui), "Action:Copy")
	testing.expect_value(t, focused_id(ui), "name")

	sk.open_popover_at(ui, ctx, {50, 50})
	sk.step_clock(ui, 1001) // "ccopy" was typed a moment ago: a pause starts over
	sk.key_down(ui, .M)
	testing.expect_value(t, focused_id(ui), "more")
	sk.step_clock(ui, 1001)
	sk.key_down(ui, .P)
	testing.expect_value(t, focused_id(ui), "paste")
	sk.key_down(ui, .X) // nothing starts with "px": focus stays
	testing.expect_value(t, focused_id(ui), "paste")
	sk.key_down(ui, .Enter)
	testing.expect_value(t, take_events(ui), "Action:Paste")
	testing.expect_value(t, focused_id(ui), "name")

	sk.open_popover_at(ui, ctx, {50, 50})
	sk.key_down(ui, .Down)
	sk.key_down(ui, .Tab)
	testing.expect(t, !sk.is_popover_open(ui, ctx))
	testing.expect_value(t, take_events(ui), "Close:ctx")
	testing.expect_value(t, focused_id(ui), "after")

	sk.open_popover_at(ui, ctx, {50, 50})
	sk.key_down(ui, .Escape)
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
	defer sk.destroy(ui)
	mount_menu(ui)
	ctx, more := sk.find(ui, "ctx"), sk.find(ui, "more")
	sub := sk.children(ui, more)[0]
	sk.focus(ui, sk.find(ui, "name"))
	sk.open_popover_at(ui, ctx, {20, 20})
	sk.update(ui)
	sk.pointer_move(ui, middle(ui, "paste"))
	testing.expect_value(t, focused_id(ui), "paste")
	visible, _ := sk.select(ui, "#paste:focus-visible")
	testing.expect(t, len(visible) == 0, "the pointer's focus shows no ring")
	sk.pointer_move(ui, middle(ui, "more"))
	testing.expect_value(t, focused_id(ui), "more")
	testing.expect(t, sk.is_popover_open(ui, sub))
	sk.update(ui)
	m, s := sk.rect(ui, more), sk.rect(ui, sub)
	testing.expect_value(t, s.x, m.x + m.w + 4)
	testing.expect_value(t, s.y, m.y - 5) // its first item level with More (4px padding, 1px border)
	sk.pointer_move(ui, middle(ui, "large"))
	testing.expect_value(t, focused_id(ui), "large")
	// Back over another item of the menu: the submenu closes.
	sk.pointer_move(ui, middle(ui, "copy"))
	testing.expect(t, !sk.is_popover_open(ui, sub))
	sk.pointer_move(ui, middle(ui, "more"))
	sk.update(ui)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "large")), sk.Click_Result.Clicked)
	testing.expect(t, !sk.is_popover_open(ui, ctx) && !sk.is_popover_open(ui, sub))
	testing.expect_value(t, take_events(ui), "Action:Large")
	testing.expect_value(t, focused_id(ui), "name")

	// Near the right edge it opens to the left.
	sk.open_popover_at(ui, ctx, {300, 20})
	sk.key_down(ui, .End)
	sk.key_down(ui, .Right)
	testing.expect_value(t, focused_id(ui), "small")
	sk.update(ui)
	m, s = sk.rect(ui, more), sk.rect(ui, sub)
	testing.expect_value(t, s.x + s.w, m.x - 4)
	// Its item stays highlighted (:open) while focus is in the submenu and
	// the pointer is elsewhere; another item is not.
	sk.pointer_move(ui, {5, 295})
	testing.expect_value(t, sk.computed_style(ui, more).background, sk.Color{0xe9, 0xeb, 0xef, 0xff})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "copy")).background, sk.Color{})
	sk.key_down(ui, .Left)
	testing.expect_value(t, focused_id(ui), "more")
	testing.expect(t, !sk.is_popover_open(ui, sub) && sk.is_popover_open(ui, ctx))
	sk.key_down(ui, .Enter)
	testing.expect_value(t, focused_id(ui), "small")
	sk.key_down(ui, .Escape)
	testing.expect_value(t, focused_id(ui), "more")
	testing.expect(t, sk.is_popover_open(ui, ctx))
	testing.expect_value(t, take_events(ui), "") // a submenu is its menu's
	// A press outside closes them all: one Close, for the menu the app opened.
	sk.key_down(ui, .Space)
	testing.expect(t, sk.is_popover_open(ui, sub))
	sk.pointer_down(ui, {399, 299})
	sk.pointer_up(ui, {399, 299})
	testing.expect(t, !sk.is_popover_open(ui, ctx) && !sk.is_popover_open(ui, sub))
	testing.expect_value(t, take_events(ui), "Close:ctx")

	// Assistive technology: a menu of menu items, More expandable.
	sk.open_popover_at(ui, ctx, {20, 20})
	sk.key_down(ui, .End)
	sk.key_down(ui, .Right)
	sk.update(ui)
	roles := make(map[string]sk.Accessible, context.temp_allocator)
	for a in sk.accessibility_tree(ui) do if id := sk.node_id(ui, a.node); id != "" do roles[id] = a
	testing.expect_value(t, roles["ctx"].role, sk.Role.Menu)
	testing.expect_value(t, roles["copy"].role, sk.Role.Menu_Item)
	testing.expect(t, .Disabled in roles["cut"].states)
	testing.expect(t, roles["more"].states & {.Expandable, .Expanded} == {.Expandable, .Expanded})
	testing.expect(t, sk.a11y_do(ui, sk.find(ui, "large"), .Activate))
	testing.expect_value(t, take_events(ui), "Action:Large")
}

// The straight way from an item to its open submenu crosses the items
// below it: they do not take the menu over, unless the pointer rests on one
// or turns away.
@(test)
submenu_stays_open_on_the_way_to_it :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 30px }", {500, 400})
	defer sk.destroy(ui)
	sk.pause_clock(ui)
	sk.mount(ui, sk.col(children = {
		sk.menu(id = "ctx", items = {
			sk.submenu("More", id = "more", items = {sk.menu_item("Small", Act.Small, class = "item"), sk.menu_item("Medium", Act.Small, class = "item"), sk.menu_item("Large", Act.Large, id = "large", class = "item")}),
			sk.menu_item("Below", Act.Copy, id = "below"),
			sk.menu_item("Last", Act.Copy, id = "last"),
		}),
	}))
	more, below := sk.find(ui, "more"), sk.find(ui, "below")
	sub := sk.children(ui, more)[0]
	open :: proc(ui: ^sk.UI, more: sk.Node) {
		sk.open_popover_at(ui, sk.find(ui, "ctx"), {20, 20})
		sk.pointer_move(ui, middle(ui, "more"))
		sk.update(ui)
		m := sk.rect(ui, more)
		sk.pointer_move(ui, {m.x + m.w - 12, m.y + m.h - 2})
	}
	open(ui, more)
	b, l := sk.rect(ui, below), sk.rect(ui, sk.find(ui, "large"))
	at := [2]f32{b.x + b.w - 4, b.y + 3} // right and down, toward Large
	sk.pointer_move(ui, at)
	testing.expect(t, sk.is_popover_open(ui, sub), "crossing an item on the way closed it")
	sk.pointer_move(ui, {l.x + 5, l.y + l.h / 2})
	testing.expect(t, sk.is_popover_open(ui, sub))
	testing.expect_value(t, focused_id(ui), "large")
	// Resting on the item on the way takes it.
	sk.close_popover(ui, sk.find(ui, "ctx"))
	open(ui, more)
	sk.pointer_move(ui, at)
	sk.step_clock(ui, 200)
	sk.update(ui)
	testing.expect(t, sk.is_popover_open(ui, sub))
	sk.step_clock(ui, 60)
	sk.update(ui)
	testing.expect(t, !sk.is_popover_open(ui, sub), "resting on another item keeps the submenu")
	testing.expect_value(t, focused_id(ui), "below")
	// So does turning away from it, at once.
	sk.close_popover(ui, sk.find(ui, "ctx"))
	open(ui, more)
	sk.pointer_move(ui, at)
	sk.pointer_move(ui, {b.x + 10, b.y + b.h / 2})
	testing.expect(t, !sk.is_popover_open(ui, sub))
	testing.expect_value(t, focused_id(ui), "below")
}

// A popover that does not fit from its anchor's start lines up with its end;
// one that fits neither way is moved into the window, a few px off its edge.
@(test)
popover_keeps_off_the_windows_edge :: proc(t: ^testing.T) {
	ui := new_ui("#end { align-self: flex-end; margin-right: 20px } #pp { width: 150px }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("At the end", Act.Copy, id = "end"),
		sk.button("At the edge", Act.Copy, id = "edge"),
		sk.popover(id = "pp", children = {sk.text("Hello")}),
	}))
	pp := sk.find(ui, "pp")
	sk.open_popover(ui, pp, sk.find(ui, "end"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pp).x + sk.rect(ui, pp).w, 380)
	sk.close_popover(ui, pp)
	sk.open_popover(ui, pp, sk.find(ui, "edge")) // it fits from its start, at the very edge
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pp).x, sk.rect(ui, sk.find(ui, "edge")).x)
	sk.add_stylesheet(ui, "wide.css", "#pp { width: 385px }")
	sk.close_popover(ui, pp)
	sk.open_popover(ui, pp, sk.find(ui, "end"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pp).x + sk.rect(ui, pp).w, 396)
}

// A menu an app sheet shows in the flow while closed: its item's submenu,
// once closed, has no box and no lines left from when it showed, in an
// incremental layout as in a whole one (a leaf's undisplayed child
// collapses as a container's does; found by fuzzing, `#root > * {
// display: grid }` over the fuzz UI's menu).
@(test)
closed_submenu_of_a_shown_menu_collapses :: proc(t: ^testing.T) {
	ui := new_ui("#ctx { display: flex }", {400, 300})
	defer sk.destroy(ui)
	mount_menu(ui)
	ctx, more, small := sk.find(ui, "ctx"), sk.find(ui, "more"), sk.find(ui, "small")
	sub := sk.children(ui, more)[0]
	sk.open_popover_at(ui, ctx, {20, 20})
	sk.update(ui)
	sk.pointer_move(ui, middle(ui, "more"))
	sk.update(ui)
	testing.expect(t, sk.is_popover_open(ui, sub) && sk.rect(ui, small).w > 0)
	sk.close_popover(ui, ctx)
	sk.update(ui)
	r := sk.rect(ui, small)
	testing.expectf(t, r.w == 0 && r.h == 0, "the closed submenu's item keeps a box: %v", r)
	// Incremental layouts after it (compared with whole ones under CHECKED).
	sk.set_text(ui, sk.find(ui, "copy"), "Copy all")
	sk.update(ui)
	sk.set_text(ui, sk.find(ui, "paste"), "Paste here")
	sk.update(ui)
	r = sk.rect(ui, small)
	testing.expect(t, r.w == 0 && r.h == 0)
}

// A submenu an app sheet shows (and offsets) while it is closed: nothing
// places it, so it sits where a leaf puts a child it does not place, the
// same after any number of layouts, whole or incremental.
@(test)
shown_closed_submenu_is_placed_by_its_item :: proc(t: ^testing.T) {
	ui := new_ui("#ctx, #more > menu { display: flex; position: relative; left: 3.5px }", {400, 300})
	defer sk.destroy(ui)
	mount_menu(ui)
	sk.update(ui)
	sub := sk.children(ui, sk.find(ui, "more"))[0]
	first := sk.rect(ui, sub)
	sk.set_text(ui, sk.find(ui, "copy"), "Copy all")
	sk.update(ui)
	sk.set_text(ui, sk.find(ui, "paste"), "Paste here")
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sub).x, first.x)
	testing.expect_value(t, sk.rect(ui, sub).y, first.y)
	item := sk.rect(ui, sk.find(ui, "more"))
	testing.expectf(t, first.x >= item.x + 3.5 && first.x < item.x + item.w + 3.5 && first.y >= item.y && first.y < item.y + item.h, "the submenu %v is not at its item %v", first, item)
}

// Driving them from a commands file: `popover` opens one at a point or
// against a node, `choose` picks a menu's item (its Action, or its
// submenu), `click` works on items as on buttons; mistakes are reported.
@(test)
menu_by_commands :: proc(t: ^testing.T) {
	run :: proc(commands: string) -> (failure: string, events: [dynamic]string) {
		ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "menu.txt", commands = commands})
		defer sk.destroy(ui)
		mount_popover(ui)
		sk.mount(ui, menu_desc())
		events = make([dynamic]string, context.temp_allocator)
		for sk.wait(ui) do for ev in sk.poll(ui) {
			if msg, ok := sk.action(ev, Act); ok do append(&events, fmt.tprintf("%v", msg))
			if ev.kind == .Close do append(&events, "Close")
		}
		return strings.clone(sk.run_failure(ui), context.temp_allocator), events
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.dropdown({"English", "Deutsch", "Français", "Türkçe", "Dansk", "Eesti"}, id = "lang")}))
	lang := sk.find(ui, "lang")
	sk.focus(ui, lang)
	steps := []struct {
		key:  sk.Key,
		want: string,
	}{{.D, "Deutsch"}, {.D, "Dansk"}, {.D, "Deutsch"}, {.A, "Deutsch"}}
	for s in steps {
		sk.key_down(ui, s.key)
		testing.expectf(t, sk.get_text(ui, lang) == s.want, "%v: %q, want %q", s.key, sk.get_text(ui, lang), s.want)
	}
	testing.expect_value(t, take_events(ui), "Change Change Change")
	sk.step_clock(ui, 1001)
	sk.key_down(ui, .T)
	testing.expect_value(t, sk.get_text(ui, lang), "Türkçe")
	sk.step_clock(ui, 1001)
	sk.key_down(ui, .E)
	sk.key_down(ui, .E)
	testing.expect_value(t, sk.get_text(ui, lang), "English")
	clear(&ui.events)

	highlight :: proc(ui: ^sk.UI) -> string {
		found, _ := sk.select(ui, "#lang option.highlight")
		return sk.get_text(ui, found[0]) if len(found) > 0 else ""
	}
	sk.key_down(ui, .Space)
	sk.update(ui)
	sk.step_clock(ui, 1001)
	sk.key_down(ui, .F)
	testing.expect_value(t, highlight(ui), "Français")
	testing.expect_value(t, sk.get_text(ui, lang), "English") // open: only the highlight moves
	// The popup shows two options (66px less its edges): a page is two.
	sk.key_down(ui, .Page_Down)
	testing.expect_value(t, highlight(ui), "Dansk")
	sk.key_down(ui, .Page_Down)
	sk.key_down(ui, .Page_Down)
	testing.expect_value(t, highlight(ui), "Eesti")
	sk.key_down(ui, .Page_Up)
	testing.expect_value(t, highlight(ui), "Türkçe")
	sk.key_down(ui, .Enter)
	testing.expect_value(t, sk.get_text(ui, lang), "Türkçe")
	testing.expect_value(t, take_events(ui), "Change")
}

// A control that takes focus from the keyboard shows its tooltip after the
// delay, until focus leaves it; Escape hides it and does nothing else; a
// click's focus shows none.
@(test)
tooltip_on_keyboard_focus :: proc(t: ^testing.T) {
	ui := new_ui("#root { padding: 40px; align-items: flex-start }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("Save", Act.Done, id = "save", tooltip = "Save the file"),
		sk.button("Plain", Act.Other, id = "plain"),
	}))
	shown :: proc(ui: ^sk.UI) -> string {
		sk.update(ui)
		for c in sk.children(ui, sk.root(ui)) do if sk.node_kind(ui, c) == .Tooltip do return sk.get_text(ui, c)
		return ""
	}
	sk.key_down(ui, .Tab)
	testing.expect_value(t, shown(ui), "")
	sk.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "Save the file")
	r := sk.rect(ui, sk.find(ui, "save"))
	for c in sk.children(ui, sk.root(ui)) do if sk.node_kind(ui, c) == .Tooltip do testing.expect_value(t, sk.rect(ui, c).y, r.y + r.h + 6)
	// The pointer coming to a node without a tooltip leaves it.
	sk.pointer_move(ui, {390, 290})
	testing.expect_value(t, shown(ui), "Save the file")
	clear(&ui.events)
	sk.key_down(ui, .Escape)
	testing.expect_value(t, shown(ui), "")
	testing.expect_value(t, take_events(ui), "") // no Key event: Escape only hid it
	sk.key_down(ui, .Escape)
	testing.expect_value(t, take_events(ui), "Key")
	sk.key_down(ui, .Tab)
	sk.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "")
	sk.key_down(ui, .Tab, {.Shift})
	sk.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "Save the file")
	sk.blur(ui)
	testing.expect_value(t, shown(ui), "")
	// Focus from a click shows none (the press hides the pointer's).
	sk.click(ui, sk.find(ui, "save"))
	sk.step_clock(ui, 500)
	testing.expect_value(t, shown(ui), "")
}
