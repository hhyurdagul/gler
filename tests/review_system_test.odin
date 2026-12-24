package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
Rs_Msg :: enum {Go, Tick, Part, Other}

@(private = "file")
rs_ui :: proc(commands := "", control := "") -> ^sk.UI {
	return sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "rs.txt", control = control})
}

// --- Widgets ---

@(private = "file")
Mounts :: struct {
	name:  string,
	log:   ^strings.Builder,
	other: ^sk.Node, // removed by its on_mount
	adds:  bool,     // its on_mount adds a widget "late" and logs when it is done
}

@(private = "file")
mounts :: proc(m: Mounts, ref: ^sk.Node = nil, children: []sk.Desc = nil) -> sk.Desc {
	s := new_clone(m, context.temp_allocator)
	d := sk.widget(sk.col(children = children), s, proc(ui: ^sk.UI, node: sk.Node, m: ^Mounts, ev: sk.Event) -> bool {
		return false
	}, on_mount = proc(ui: ^sk.UI, node: sk.Node, m: ^Mounts) {
		fmt.sbprintf(m.log, "%s ", m.name)
		if m.other != nil do sk.remove(ui, m.other^)
		if m.adds {
			sk.add(ui, node, mounts({name = "late", log = m.log}))
			fmt.sbprintf(m.log, "/%s ", m.name)
		}
	})
	d.ref = ref
	return d
}

// A widget's on_mount removes another widget of the same mount, whose own
// on_mount is still to come: that one is not called (it was called with no
// widget at its node, a crash).
@(test)
review_system_on_mount_removes_a_widget_not_told_yet :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	log := strings.builder_make(context.temp_allocator)
	second: sk.Node
	sk.mount(ui, sk.col(children = {
		mounts({name = "a", log = &log, other = &second}),
		mounts({name = "b", log = &log}, &second),
		mounts({name = "c", log = &log}),
	}))
	testing.expect_value(t, strings.to_string(log), "a c ")
	testing.expect(t, !sk.valid(ui, second))
}

// A mount inside an on_mount tells its own widgets, not the ones of the
// mount around it: a widget still comes after all of its parts.
@(test)
review_system_nested_mounts_tell_parts_first :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	log := strings.builder_make(context.temp_allocator)
	sk.mount(ui, mounts({name = "outer", log = &log}, children = {mounts({name = "inner", log = &log, adds = true})}))
	testing.expect_value(t, strings.to_string(log), "inner late /inner outer ")
}

// A widget removes a part and does not consume the part's event: nobody
// after it gets an event about a node that is gone.
@(test)
review_system_widget_event_of_a_removed_part_goes_with_it :: proc(t: ^testing.T) {
	Part :: struct {part: sk.Node}
	ui := new_ui()
	defer sk.destroy(ui)
	s := new_clone(Part{}, context.temp_allocator)
	sk.mount(ui, sk.widget(sk.col(children = {sk.button("x", Rs_Msg.Part, id = "x", ref = &s.part)}), s, proc(ui: ^sk.UI, node: sk.Node, s: ^Part, ev: sk.Event) -> bool {
		if ev.kind == .Action do sk.remove(ui, s.part)
		return false
	}))
	sk.click(ui, sk.find(ui, "x"))
	stale := 0
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind != .Key && !sk.valid(ui, ev.node) do stale += 1
	testing.expect_value(t, stale, 0)
}
