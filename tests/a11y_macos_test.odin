#+build darwin
package gler_tests

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "../gler"

// The macOS backend (gler/a11y_ns*.odin) through a real client: an app with
// a window runs in a process of its own, and the test reads and drives it
// with the AXUIElement API, as VoiceOver does. AppKit wants a process's main
// thread, and the test runner runs tests on others: the app is this same
// program started again with GLER_AX_TEST_APP set, which runs it before the
// runner starts (`ax_app_start`). The client needs the user's permission
// (System Settings, Privacy & Security, Accessibility), which GitHub's
// runners give; without it the test is skipped, and fails in CI.

@(private = "file")
AX_CSS :: `
#root { padding: 8px; gap: 4px; align-items: flex-start; font-size: 12px }
#root > * { flex-shrink: 0 }
#scroller { height: 40px; width: 200px; overflow: auto }
#scroller > * { height: 20px; flex-shrink: 0 }
#rows { height: 40px; width: 200px }
#pic { width: 20px; height: 20px }
#notes { height: 48px; width: 220px }
#name, #count { width: 200px }
#find { width: 100px }
#split { width: 6px; height: 20px }
.cells { gap: 6px }
#invisible { display: none }
`

@(private = "file")
Ax_Msg :: enum {
	Idle,
	Inc,
	Card,
	Drop,
	Open,
	Close,
	Say,
	Status,
	Alarm,
	Pick,
	Fold,
	Finish,
}

// --- The app ---

@(init, private = "file")
ax_app_start :: proc "contextless" () {
	context = runtime.default_context()
	if os.get_env("GLER_AX_TEST_APP", context.temp_allocator) == "" do return
	_ = os.set_env("SDL_VIDEO_DRIVER", "cocoa")
	_ = os.unset_env("GLER_A11Y")
	tracked: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracked, context.allocator)
	context.allocator = mem.tracking_allocator(&tracked)
	ax_app()
	for _, leak in tracked.allocation_map do fmt.println("leak:", leak.size, "bytes at", leak.location)
	for bad in tracked.bad_free_array do fmt.println("bad free at", bad.location)
	fmt.println("end")
	os.exit(0)
}

@(private = "file")
ax_app :: proc() {
	ui, err := gler.try_create({title = "Accessible", size = {520, 760}, quiet = true, ignore_args = true, no_system_fonts = true, no_control = true, titlebar = .System})
	if ui == nil {
		fmt.println("no window:", err)
		return
	}
	gler.add_stylesheet(ui, "ax.css", AX_CSS)
	_, _ = gler.add_canvas(ui, "quarters", 8, 8)
	clicks, status, doomed, dialog, far, load, folder, leaf, row, alarm, find, split: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {
		gler.heading("Everything", 2, id = "title"),
		gler.row(role = .Toolbar, label = "Tools", id = "tools", children = {
			gler.button("Add one", Ax_Msg.Inc, id = "inc", tooltip = "Adds one to the count"),
			gler.button("Not now", Ax_Msg.Inc, id = "disabled", disabled = true),
			gler.button("Drop", Ax_Msg.Drop, id = "drop"),
			gler.button("Ask", Ax_Msg.Open, id = "ask"),
			gler.button("Say", Ax_Msg.Say, id = "say"),
			gler.button("Status", Ax_Msg.Status, id = "set-status"),
			gler.button("Alarm", Ax_Msg.Alarm, id = "set-alarm"),
			gler.button("Finish", Ax_Msg.Finish, id = "finish"),
		}),
		gler.text("0 clicks", id = "clicks", ref = &clicks),
		gler.text("Wait\nfor it", id = "status", role = .Status, ref = &status),
		gler.text("Doomed", id = "doomed", ref = &doomed),
		gler.row(children = {
			gler.checkbox("Agree", id = "agree"),
			gler.toggle("Wifi", true, id = "wifi"),
			gler.clickable(gler.col(id = "card", children = {gler.text("A card"), gler.text("to press")}), Ax_Msg.Card),
			gler.image("quarters", id = "pic", label = "Four squares"),
		}),
		gler.row(children = {
			gler.text("Name", id = "name-label"),
			gler.input("héllo 😀 wörld", placeholder = "Your name", id = "name", labelled_by = "name-label", required = true),
			gler.input("hunter2", id = "secret", label = "Secret", password = true),
		}),
		gler.textarea("one\ntwo 😀 three\nfour", id = "notes", label = "Notes", invalid = true),
		gler.row(children = {
			gler.dropdown({"Red", "Green", "Blue"}, 1, id = "color", label = "Color"),
			gler.slider(40, 0, 100, 5, id = "volume", label = "Volume"),
			gler.radio_group({"Small", "Large"}, 1, id = "size", label = "Size"),
		}),
		gler.tabs({"First", "Second"}, {gler.text("Page one"), gler.text("Page two")}, id = "tabs", label = "Pages"),
		gler.para(id = "para", children = {gler.span("Read "), gler.link("the manual", Ax_Msg.Card, id = "link")}),
		gler.separator(id = "line"),
		gler.row(children = {
			gler.input("a", id = "find", label = "Find", ref = &find),
			gler.clickable(gler.col(id = "split", role = .Splitter, label = "Panes", ref = &split), Ax_Msg.Idle),
		}),
		gler.col(role = .Progress_Bar, label = "Loading", id = "load", ref = &load),
		gler.row(children = {
			gler.col(role = .Tree, label = "Files", id = "tree", children = {
				gler.clickable(gler.row(role = .Tree_Item, id = "folder", ref = &folder, children = {gler.text("Folder")}), Ax_Msg.Fold),
				gler.row(role = .Tree_Item, id = "leaf", ref = &leaf, children = {gler.text("Leaf")}),
			}),
			gler.col(role = .Table, label = "People", id = "table", children = {
				gler.row(role = .Table_Row, class = "cells", children = {gler.text("First", role = .Column_Header), gler.text("Last", role = .Column_Header)}),
				gler.clickable(gler.row(role = .Table_Row, class = "cells", id = "row", ref = &row, children = {gler.text("Ada", role = .Cell), gler.text("Lovelace", role = .Cell, id = "cell")}), Ax_Msg.Pick),
			}),
			gler.input("3", id = "count", label = "Count", role = .Spin_Button),
		}),
		gler.list(1000, 20, id = "rows", label = "Rows"),
		gler.col(id = "scroller", children = {gler.text("near"), gler.text("b"), gler.text("c"), gler.text("d"), gler.text("e"), gler.text("far", id = "far", ref = &far)}),
		gler.col(role = .Navigation, label = "Site", id = "nav", children = {gler.text("Home")}),
		gler.text("", id = "alarm", role = .Alert, ref = &alarm),
		gler.text("Hidden", id = "invisible"),
	}))
	gler.mount(ui, gler.dialog(id = "dialog", labelled_by = "question", ref = &dialog, children = {
		gler.heading("Really?", 3, id = "question"),
		gler.button("No", Ax_Msg.Close, id = "no"),
	}))
	gler.set_range_value(ui, load, 0.25, 0, 1)
	gler.set_range_value(ui, split, 200, 100, 300)
	gler.set_active_row(ui, find, row) // as a list under a search field
	gler.set_expanded(ui, folder, true)
	set_level :: proc(ui: ^gler.UI, n: gler.Node, level: int) {gler.set_role(ui, n, .Tree_Item, level)}
	set_level(ui, folder, 1)
	set_level(ui, leaf, 2)
	gler.after(ui, 1000, Ax_Msg.Idle)
	count := 0
	held: ^NS.Array // elements of ours, kept past the end of the UI
	loop: for gler.wait(ui) {
		defer free_all(context.temp_allocator)
		for ev in gler.poll(ui) {
			#partial switch ev.kind {
			case .Fill:
				if gler.is_valid(ui, ev.node) do gler.add(ui, ev.node, gler.text(fmt.tprintf("Row %d", ev.index + 1)))
			case .Change:
				fmt.println("change", gler.get_text(ui, ev.node))
			case .Submit:
				fmt.println("submit", gler.get_text(ui, ev.node))
			case .Context_Menu:
				fmt.println("menu")
			case .Action:
				msg := gler.action(ev, Ax_Msg) or_continue
				switch msg {
				case .Idle:
					// A second went by with nobody looking: no tree yet.
					r := gler.rect(ui, gler.find(ui, "inc"))
					fmt.println("ready", ui.a11y_backend.asked, ui.a11y_backend.built, len(ui.a11y_backend.elements), r.x, r.y, r.w, r.h, ui.size.y)
				case .Inc:
					count += 1
					gler.set_text(ui, clicks, fmt.tprintf("%d clicks", count))
				case .Card: fmt.println("card")
				case .Drop: gler.remove(ui, doomed)
				case .Open: gler.open_dialog(ui, dialog)
				case .Close: gler.close_dialog(ui, dialog)
				case .Say: gler.announce(ui, "Söid", .Assertive)
				case .Status: gler.set_text(ui, status, "Done")
				case .Alarm: gler.set_text(ui, alarm, "Fire")
				case .Pick: gler.set_row_selected(ui, row, true)
				case .Fold: gler.set_expanded(ui, folder, false)
				case .Finish:
					held = ax_hold(ui)
					break loop
				}
			}
		}
	}
	gler.destroy(ui)
	ax_check_gone(held)
	fmt.println("destroyed")
	// A client that kept elements may ask them still: AppKit answers it while
	// the run loop runs.
	CF.RunLoopRunInMode(CF.kRunLoopDefaultMode, 3, false)
	ax_check_gone(held)
	intrinsics.objc_send(rawptr, held, "release")
}

// Every element of the window, retained.
@(private = "file")
ax_hold :: proc(ui: ^gler.UI) -> ^NS.Array {
	NS.scoped_autoreleasepool()
	all := NS.MutableArray.alloc()->init()
	collect :: proc(all: ^NS.Array, from: ^NS.Object) {
		children := intrinsics.objc_send(^NS.Array, from, "accessibilityChildren")
		for k in 0 ..< intrinsics.objc_send(NS.UInteger, children, "count") {
			child := intrinsics.objc_send(^NS.Object, children, "objectAtIndex:", k)
			intrinsics.objc_send(rawptr, all, "addObject:", child)
			collect(all, child)
		}
	}
	collect((^NS.Array)(all), ui.a11y_backend.view)
	return (^NS.Array)(all)
}

// What was kept past the end of its UI answers that it is gone.
@(private = "file")
ax_check_gone :: proc(held: ^NS.Array) {
	NS.scoped_autoreleasepool()
	n := intrinsics.objc_send(NS.UInteger, held, "count")
	bad := 0
	for k in 0 ..< n {
		e := intrinsics.objc_send(^NS.Object, held, "objectAtIndex:", k)
		names := intrinsics.objc_send(^NS.Array, e, "accessibilityAttributeNames")
		if intrinsics.objc_send(NS.UInteger, names, "count") != 0 do bad += 1
		for name in ([]cstring{"AXRole", "AXValue", "AXParent", "AXChildren", "AXPosition"}) {
			if intrinsics.objc_send(rawptr, e, "accessibilityAttributeValue:", ax_name(name)) != nil do bad += 1
		}
		intrinsics.objc_send(rawptr, e, "accessibilityPerformAction:", ax_name("AXPress"))
		intrinsics.objc_send(rawptr, e, "accessibilitySetValue:forAttribute:", ax_name("x"), ax_name("AXValue"))
		if !intrinsics.objc_send(bool, e, "accessibilityIsIgnored") do bad += 1
		_ = intrinsics.objc_send(NS.Rect, e, "accessibilityFrame")
	}
	fmt.println("held", n, "bad", bad)
}

// --- The client ---

@(private = "file")
Ax :: distinct rawptr // AXUIElementRef

foreign import application_services "system:ApplicationServices.framework"

@(default_calling_convention = "c", private = "file")
foreign application_services {
	AXIsProcessTrusted :: proc() -> bool ---
	AXUIElementCreateApplication :: proc(pid: i32) -> Ax ---
	AXUIElementSetMessagingTimeout :: proc(e: Ax, seconds: f32) -> i32 ---
	AXUIElementCopyAttributeNames :: proc(e: Ax, names: ^^NS.Object) -> i32 ---
	AXUIElementCopyAttributeValue :: proc(e: Ax, name: ^NS.String, value: ^^NS.Object) -> i32 ---
	AXUIElementIsAttributeSettable :: proc(e: Ax, name: ^NS.String, settable: ^bool) -> i32 ---
	AXUIElementSetAttributeValue :: proc(e: Ax, name: ^NS.String, value: ^NS.Object) -> i32 ---
	AXUIElementCopyParameterizedAttributeNames :: proc(e: Ax, names: ^^NS.Object) -> i32 ---
	AXUIElementCopyParameterizedAttributeValue :: proc(e: Ax, name: ^NS.String, param: ^NS.Object, value: ^^NS.Object) -> i32 ---
	AXUIElementCopyActionNames :: proc(e: Ax, names: ^^NS.Object) -> i32 ---
	AXUIElementPerformAction :: proc(e: Ax, name: ^NS.String) -> i32 ---
	AXUIElementCopyElementAtPosition :: proc(app: Ax, x, y: f32, e: ^Ax) -> i32 ---
	AXValueCreate :: proc(type: u32, value: rawptr) -> ^NS.Object ---
	AXValueGetValue :: proc(value: ^NS.Object, type: u32, out: rawptr) -> bool ---
	AXObserverCreateWithInfoCallback :: proc(pid: i32, callback: proc "c" (observer: rawptr, e: Ax, name: ^NS.String, info: ^NS.Object, data: rawptr), out: ^rawptr) -> i32 ---
	AXObserverAddNotification :: proc(observer: rawptr, e: Ax, name: ^NS.String, data: rawptr) -> i32 ---
	AXObserverGetRunLoopSource :: proc(observer: rawptr) -> CF.RunLoopSourceRef ---
}

@(private = "file")
Ax_Range :: struct {
	at, len: i64,
}

@(private = "file")
Ax_Kind :: enum u32 {
	Point = 1,
	Size  = 2,
	Rect  = 3,
	Range = 4,
}

@(private = "file")
ax_name :: proc(s: cstring) -> ^NS.String {
	return intrinsics.objc_send(^NS.String, NS.String, "stringWithUTF8String:", s)
}

@(private = "file")
ax_str :: proc(s: string) -> ^NS.String {
	return ax_name(strings.clone_to_cstring(s, context.temp_allocator))
}

@(private = "file")
ax_auto :: proc(o: ^NS.Object) -> ^NS.Object {
	if o != nil do CF.Autorelease(CF.TypeRef(o))
	return o
}

@(private = "file")
ax_get :: proc(e: Ax, name: string) -> ^NS.Object {
	v: ^NS.Object
	if e == nil || AXUIElementCopyAttributeValue(e, ax_str(name), &v) != 0 do return nil
	return ax_auto(v)
}

@(private = "file")
ax_describe :: proc(o: ^NS.Object) -> string {
	if o == nil do return "-"
	text := intrinsics.objc_send(^NS.String, o, "description")
	return strings.clone(string(intrinsics.objc_send(cstring, text, "UTF8String")), context.temp_allocator)
}

@(private = "file")
ax_text :: proc(e: Ax, name: string) -> string {
	return ax_describe(ax_get(e, name))
}

@(private = "file")
ax_items :: proc(o: ^NS.Object) -> []Ax {
	if o == nil do return nil
	out := make([]Ax, int(intrinsics.objc_send(NS.UInteger, (^NS.Array)(o), "count")), context.temp_allocator)
	for &e, k in out do e = Ax(intrinsics.objc_send(rawptr, (^NS.Array)(o), "objectAtIndex:", NS.UInteger(k)))
	return out
}

@(private = "file")
ax_list :: proc(e: Ax, name: string) -> []Ax {
	return ax_items(ax_get(e, name))
}

@(private = "file")
ax_names :: proc(e: Ax, copy: proc "c" (e: Ax, names: ^^NS.Object) -> i32) -> string {
	v: ^NS.Object
	if copy(e, &v) != 0 do return "-"
	b := strings.builder_make(context.temp_allocator)
	for item, k in ax_items(ax_auto(v)) {
		if k > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, ax_describe((^NS.Object)(item)))
	}
	return strings.to_string(b)
}

// The element whose AXIdentifier is `id`.
@(private = "file")
ax_find :: proc(e: Ax, id: string) -> Ax {
	if ax_text(e, "AXIdentifier") == id do return e
	for c in ax_list(e, "AXChildren") do if found := ax_find(c, id); found != nil do return found
	return nil
}

@(private = "file")
ax_dump :: proc(b: ^strings.Builder, e: Ax, depth: int) {
	for _ in 0 ..< depth do strings.write_byte(b, ' ')
	fmt.sbprintf(b, "%s/%s '%s' #%s", ax_text(e, "AXRole"), ax_text(e, "AXSubrole"), ax_text(e, "AXRoleDescription"), ax_text(e, "AXIdentifier"))
	for name in ([]string{"AXTitle", "AXDescription", "AXValue"}) do if v := ax_text(e, name); v != "-" && v != "" do fmt.sbprintf(b, " %s=%s", name[2:3], v[:min(len(v), 30)])
	at, size := ax_frame(e)
	fmt.sbprintfln(b, " %.0f,%.0f %.0fx%.0f", at.x, at.y, size.x, size.y)
	if depth < 12 do for c in ax_list(e, "AXChildren") do ax_dump(b, c, depth + 1)
}

@(private = "file")
ax_frame :: proc(e: Ax) -> (at, size: [2]f64) {
	if v := ax_get(e, "AXPosition"); v != nil do AXValueGetValue(v, u32(Ax_Kind.Point), &at)
	if v := ax_get(e, "AXSize"); v != nil do AXValueGetValue(v, u32(Ax_Kind.Size), &size)
	return
}

@(private = "file")
ax_range :: proc(o: ^NS.Object) -> (r: Ax_Range) {
	r = {-1, -1}
	if o != nil do AXValueGetValue(o, u32(Ax_Kind.Range), &r)
	return
}

@(private = "file")
ax_range_value :: proc(at, len: i64) -> ^NS.Object {
	r := Ax_Range{at, len}
	return ax_auto(AXValueCreate(u32(Ax_Kind.Range), &r))
}

@(private = "file")
ax_number :: proc(v: f64) -> ^NS.Object {
	return intrinsics.objc_send(^NS.Object, NS.Number, "numberWithDouble:", v)
}

@(private = "file")
ax_ask :: proc(e: Ax, name: string, param: ^NS.Object) -> ^NS.Object {
	v: ^NS.Object
	if AXUIElementCopyParameterizedAttributeValue(e, ax_str(name), param, &v) != 0 do return nil
	return ax_auto(v)
}

@(private = "file")
Ax_Client :: struct {
	t:        ^testing.T,
	app, win: Ax,
	heard:    [dynamic]string, // "NAME #id" and "AXAnnouncementRequested text"
	ctx:      runtime.Context,
}

// Expects `attr` of #id to become `want` (the app handles what a request did
// after it answered).
@(private = "file")
ax_expect :: proc(c: ^Ax_Client, id, attr, want: string, loc := #caller_location) {
	e := ax_find(c.win, id)
	if !testing.expectf(c.t, e != nil, "no element #%s", id, loc = loc) do return
	got: string
	for _ in 0 ..< 40 {
		got = ax_text(e, attr)
		if got == want do return
		ax_listen(0.05)
	}
	testing.expectf(c.t, false, "#%s %s: got '%s', expected '%s'", id, attr, got, want, loc = loc)
}

@(private = "file")
ax_do :: proc(c: ^Ax_Client, id, action: string, loc := #caller_location) {
	err := AXUIElementPerformAction(ax_find(c.win, id), ax_str(action))
	testing.expectf(c.t, err == 0, "%s on #%s: error %d", action, id, err, loc = loc)
}

@(private = "file")
ax_set :: proc(c: ^Ax_Client, id, attr: string, value: ^NS.Object, loc := #caller_location) {
	err := AXUIElementSetAttributeValue(ax_find(c.win, id), ax_str(attr), value)
	testing.expectf(c.t, err == 0, "setting %s of #%s: error %d", attr, id, err, loc = loc)
}

@(private = "file")
ax_settable :: proc(c: ^Ax_Client, id, attr: string, want: bool, loc := #caller_location) {
	got: bool
	AXUIElementIsAttributeSettable(ax_find(c.win, id), ax_str(attr), &got)
	testing.expectf(c.t, got == want, "#%s %s settable: %v", id, attr, got, loc = loc)
}

// Hears what the app posts for so long.
@(private = "file")
ax_listen :: proc(seconds: f64) {
	CF.RunLoopRunInMode(CF.kRunLoopDefaultMode, CF.TimeInterval(seconds), false)
}

@(private = "file")
ax_heard :: proc "c" (observer: rawptr, e: Ax, name: ^NS.String, info: ^NS.Object, data: rawptr) {
	c := (^Ax_Client)(data)
	context = c.ctx
	what := ax_describe(name)
	if what == "AXAnnouncementRequested" {
		info := (^NS.Dictionary)(info)
		append(&c.heard, fmt.tprintf("%s %s %s", what, ax_describe(intrinsics.objc_send(^NS.Object, info, "objectForKey:", ax_name("AXAnnouncementKey"))), ax_describe(intrinsics.objc_send(^NS.Object, info, "objectForKey:", ax_name("AXPriorityKey")))))
		return
	}
	append(&c.heard, fmt.tprintf("%s #%s", what, ax_text(e, "AXIdentifier")))
}

@(private = "file")
ax_expect_heard :: proc(c: ^Ax_Client, want: string, loc := #caller_location) {
	for _ in 0 ..< 40 {
		for h in c.heard do if h == want do return
		ax_listen(0.05)
	}
	testing.expectf(c.t, false, "not heard: %s (last heard: %s)", want, strings.join(c.heard[max(len(c.heard) - 6, 0):], ", ", context.temp_allocator), loc = loc)
}

// The next line the app prints; false at its end, or when none comes.
@(private = "file")
ax_line :: proc(f: ^os.File) -> (string, bool) {
	b := strings.builder_make(context.temp_allocator)
	start := time.tick_now()
	for {
		if some, err := os.pipe_has_data(f); err == nil && !some {
			if time.tick_since(start) > 10 * time.Second do return strings.to_string(b), false
			time.sleep(time.Millisecond)
			continue
		}
		ch: [1]u8
		n, err := os.read(f, ch[:])
		if err != nil || n == 0 do return strings.to_string(b), strings.builder_len(b) > 0
		if ch[0] == '\n' do return strings.to_string(b), true
		strings.write_byte(&b, ch[0])
	}
}

@(test)
a11y_macos_client :: proc(t: ^testing.T) {
	sync.guard(&screen_lock)
	NS.scoped_autoreleasepool()
	if !AXIsProcessTrusted() {
		if os.get_env("CI", context.temp_allocator) != "" {
			testing.expect(t, false, "a11y_macos_client: this process may not use the accessibility API")
		} else {
			log.warn("a11y_macos_client: no accessibility permission (System Settings, Privacy & Security, Accessibility: the terminal); the client test did NOT run")
		}
		return
	}
	exe, exe_err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, exe_err == nil) do return
	r, w, pipe_err := os.pipe()
	if !testing.expect(t, pipe_err == nil) do return
	defer os.close(r)
	env := make([dynamic]string, context.temp_allocator)
	all, _ := os.environ(context.temp_allocator)
	append(&env, ..all)
	append(&env, "GLER_AX_TEST_APP=1")
	app, start_err := os.process_start({command = {exe}, env = env[:], stdout = w, stderr = os.stderr})
	os.close(w)
	if !testing.expectf(t, start_err == nil, "starting the app: %v", start_err) do return
	defer _, _ = os.process_wait(app)
	defer _ = os.process_kill(app)

	// Nobody asked yet: no tree and no elements after a second with a window.
	line, _ := ax_line(r)
	if !testing.expectf(t, strings.has_prefix(line, "ready false false 0 "), "the app says: %s", line) do return
	place: [5]f64 // #inc in the window's content, and the content's height
	for word, k in strings.fields(line, context.temp_allocator)[4:] do place[k] = parse_px(word)

	c := Ax_Client{t = t, app = AXUIElementCreateApplication(i32(app.pid)), heard = make([dynamic]string, context.temp_allocator), ctx = context}
	defer CF.Release(CF.TypeRef(c.app))
	AXUIElementSetMessagingTimeout(c.app, 5)
	for _ in 0 ..< 100 {
		if windows := ax_list(c.app, "AXWindows"); len(windows) > 0 {
			c.win = windows[0]
			break
		}
		time.sleep(50 * time.Millisecond)
	}
	if !testing.expect(t, c.win != nil, "the app has no window for assistive technology") do return

	observer: rawptr
	testing.expect_value(t, AXObserverCreateWithInfoCallback(i32(app.pid), ax_heard, &observer), 0)
	defer CF.Release(CF.TypeRef(observer))
	for name in ([]string{"AXFocusedUIElementChanged", "AXValueChanged", "AXTitleChanged", "AXSelectedTextChanged", "AXLayoutChanged", "AXAnnouncementRequested", "AXRowCollapsed", "AXSelectedRowsChanged", "AXSelectedChildrenChanged"}) {
		err := AXObserverAddNotification(observer, c.app, ax_str(name), &c)
		testing.expectf(t, err == 0, "observing %s: error %d", name, err)
	}
	source := AXObserverGetRunLoopSource(observer)
	CF.RunLoopAddSource(CF.RunLoopGetCurrent(), source, CF.kRunLoopDefaultMode)
	defer CF.RunLoopRemoveSource(CF.RunLoopGetCurrent(), source, CF.kRunLoopDefaultMode)

	dump := strings.builder_make(context.temp_allocator)
	ax_dump(&dump, c.win, 0)
	defer if testing.failed(t) do log.infof("the window as the client saw it:\n%s", strings.to_string(dump))

	ax_check_tree(&c)
	ax_check_places(&c, place)
	ax_check_actions(&c, r)
	ax_check_text(&c)

	// An element held past its node's end, and all of them past the UI's.
	doomed := ax_find(c.win, "doomed")
	testing.expect(t, doomed != nil)
	err := AXObserverAddNotification(observer, doomed, ax_str("AXUIElementDestroyed"), &c)
	testing.expectf(t, err == 0, "observing #doomed's end: error %d", err)
	clear(&c.heard)
	ax_do(&c, "drop", "AXPress")
	ax_expect_heard(&c, "AXUIElementDestroyed #-")
	testing.expect_value(t, ax_text(doomed, "AXValue"), "-")
	testing.expect(t, ax_find(c.win, "doomed") == nil)
	inc := ax_find(c.win, "inc")
	ax_do(&c, "finish", "AXPress")
	for {
		said, more := ax_line(r)
		if !testing.expect(t, more, "the app ended before it destroyed its UI") do return
		if strings.has_prefix(said, "held") do testing.expectf(t, strings.has_suffix(said, " bad 0") && said != "held 0 bad 0", "past the UI's end: %s", said)
		if said == "destroyed" do break
	}
	testing.expect_value(t, ax_text(inc, "AXRole"), "-")
	testing.expect(t, AXUIElementPerformAction(inc, ax_str("AXPress")) != 0)
	ended := false
	for {
		said := ax_line(r) or_break
		if said == "end" do ended = true
		testing.expectf(t, !strings.has_prefix(said, "leak") && !strings.has_prefix(said, "bad free"), "the app: %s", said)
	}
	testing.expect(t, ended, "the app did not end by itself")
}

@(private = "file")
parse_px :: proc(s: string) -> f64 {
	v, _ := strconv.parse_f64(s)
	return v
}

// Roles, names, values and states, as they are at the start.
@(private = "file")
ax_check_tree :: proc(c: ^Ax_Client) {
	t := c.t
	testing.expect_value(t, ax_text(c.win, "AXRole"), "AXWindow")
	testing.expect_value(t, ax_text(c.win, "AXTitle"), "Accessible")
	Want :: struct {
		id, attr, value: string,
	}
	wants := []Want {
		{"title", "AXRole", "AXHeading"},
		{"title", "AXTitle", "Everything"},
		{"title", "AXValue", "2"},
		{"title", "AXRoleDescription", "heading"},
		{"tools", "AXRole", "AXToolbar"},
		{"tools", "AXDescription", "Tools"},
		{"inc", "AXRole", "AXButton"},
		{"inc", "AXTitle", "Add one"},
		{"inc", "AXHelp", "Adds one to the count"},
		{"inc", "AXEnabled", "1"},
		{"disabled", "AXEnabled", "0"},
		{"clicks", "AXRole", "AXStaticText"},
		{"clicks", "AXValue", "0 clicks"},
		{"status", "AXSubrole", "AXApplicationStatus"},
		{"status", "AXARIALive", "polite"},
		{"agree", "AXRole", "AXCheckBox"},
		{"agree", "AXTitle", "Agree"},
		{"agree", "AXValue", "0"},
		{"wifi", "AXSubrole", "AXSwitch"},
		{"wifi", "AXValue", "1"},
		{"card", "AXRole", "AXButton"},
		{"card", "AXTitle", "A card to press"},
		{"pic", "AXRole", "AXImage"},
		{"pic", "AXDescription", "Four squares"},
		{"name", "AXRole", "AXTextField"},
		{"name", "AXValue", "héllo 😀 wörld"},
		{"name", "AXPlaceholderValue", "Your name"},
		{"name", "AXRequired", "1"},
		{"name", "AXInvalid", "false"},
		{"secret", "AXSubrole", "AXSecureTextField"},
		{"secret", "AXValue", "•••••••"},
		{"secret", "AXDescription", "Secret"},
		{"notes", "AXRole", "AXTextArea"},
		{"notes", "AXInvalid", "true"},
		{"color", "AXRole", "AXPopUpButton"},
		{"color", "AXDescription", "Color"},
		{"color", "AXValue", "Green"},
		{"color", "AXExpanded", "0"},
		{"volume", "AXRole", "AXSlider"},
		{"volume", "AXValue", "40"},
		{"volume", "AXMinValue", "0"},
		{"volume", "AXMaxValue", "100"},
		{"volume", "AXOrientation", "AXHorizontalOrientation"},
		{"size", "AXRole", "AXRadioGroup"},
		{"link", "AXRole", "AXLink"},
		{"line", "AXRole", "AXSplitter"},
		{"split", "AXRole", "AXSplitter"},
		{"split", "AXValue", "200"},
		{"split", "AXMaxValue", "300"},
		{"split", "AXOrientation", "AXVerticalOrientation"},
		{"load", "AXRole", "AXProgressIndicator"},
		{"load", "AXValue", "0.25"},
		{"tree", "AXRole", "AXOutline"},
		{"tree", "AXRowCount", "2"},
		{"folder", "AXSubrole", "AXOutlineRow"},
		{"folder", "AXDescription", "Folder"},
		{"folder", "AXDisclosing", "1"},
		{"leaf", "AXDisclosureLevel", "1"},
		{"table", "AXRole", "AXTable"},
		{"table", "AXRowCount", "2"},
		{"table", "AXColumnCount", "2"},
		{"row", "AXSubrole", "AXTableRow"},
		{"row", "AXIndex", "1"},
		{"cell", "AXRole", "AXCell"},
		{"count", "AXRole", "AXTextField"},
		{"rows", "AXRole", "AXList"},
		{"nav", "AXSubrole", "AXLandmarkNavigation"},
		{"nav", "AXRoleDescription", "navigation"},
	}
	for w in wants {
		e := ax_find(c.win, w.id)
		testing.expectf(t, e != nil, "no element #%s", w.id)
		got := ax_text(e, w.attr)
		testing.expectf(t, got == w.value, "#%s %s: got '%s', expected '%s'", w.id, w.attr, got, w.value)
	}
	testing.expect(t, ax_find(c.win, "invisible") == nil)
	testing.expect_value(t, ax_text(Ax(ax_get(ax_find(c.win, "name"), "AXTitleUIElement")), "AXIdentifier"), "name-label")
	testing.expect_value(t, ax_text(Ax(ax_get(ax_find(c.win, "leaf"), "AXDisclosedByRow")), "AXIdentifier"), "folder")
	testing.expect_value(t, ax_text(Ax(ax_get(ax_find(c.win, "inc"), "AXParent")), "AXIdentifier"), "tools")
	testing.expect_value(t, ax_text(Ax(ax_get(ax_find(c.win, "tools"), "AXParent")), "AXRole"), "AXWindow")
	testing.expect_value(t, ax_text(Ax(ax_get(ax_find(c.win, "inc"), "AXWindow")), "AXRole"), "AXWindow")
	at := NS.UInteger(2)
	values := []^NS.Object{ax_number(1), ax_number(1)}
	cell := ax_ask(ax_find(c.win, "table"), "AXCellForColumnAndRow", intrinsics.objc_send(^NS.Object, NS.Array, "arrayWithObjects:count:", raw_data(values), at))
	testing.expect_value(t, ax_text(Ax(cell), "AXIdentifier"), "cell")
	tabs := ax_role(c.win, "AXTabGroup")
	testing.expect_value(t, len(ax_list(tabs, "AXTabs")), 2)
	testing.expect_value(t, ax_text(Ax(ax_get(tabs, "AXValue")), "AXTitle"), "First")
	testing.expect_value(t, ax_names(ax_find(c.win, "inc"), AXUIElementCopyActionNames), "AXPress AXShowMenu AXScrollToVisible")
	testing.expect_value(t, ax_names(ax_find(c.win, "disabled"), AXUIElementCopyActionNames), "AXScrollToVisible")
}

// The first element with `role`.
@(private = "file")
ax_role :: proc(e: Ax, role: string) -> Ax {
	if ax_text(e, "AXRole") == role do return e
	for c in ax_list(e, "AXChildren") do if found := ax_role(c, role); found != nil do return found
	return nil
}

// Where elements are on screen, and which one is at a point.
@(private = "file")
ax_check_places :: proc(c: ^Ax_Client, place: [5]f64) {
	t := c.t
	inc := ax_find(c.win, "inc")
	at, size := ax_frame(inc)
	win_at, win_size := ax_frame(c.win)
	// A client's screen has its origin at the top left; the content is at the
	// bottom of the window, under its title bar.
	want := [2]f64{win_at.x + place[0], win_at.y + win_size.y - place[4] + place[1]}
	testing.expectf(t, abs(at.x - want.x) <= 1 && abs(at.y - want.y) <= 1, "#inc is at %v, expected %v", at, want)
	testing.expectf(t, abs(size.x - place[2]) <= 1 && abs(size.y - place[3]) <= 1, "#inc is %v, expected %v", size, place)
	hit: Ax
	err := AXUIElementCopyElementAtPosition(c.app, f32(at.x + size.x / 2), f32(at.y + size.y / 2), &hit)
	if testing.expectf(t, err == 0 && hit != nil, "no element at #inc's middle: error %d", err) {
		testing.expect_value(t, ax_text(hit, "AXIdentifier"), "inc")
		CF.Release(CF.TypeRef(hit))
	}
}

// What a client can do, the app's events for it, and what it hears.
@(private = "file")
ax_check_actions :: proc(c: ^Ax_Client, r: ^os.File) {
	t := c.t
	said :: proc(t: ^testing.T, r: ^os.File, want: string, loc := #caller_location) {
		line, _ := ax_line(r)
		testing.expect_value(t, line, want, loc)
	}
	ax_do(c, "inc", "AXPress")
	ax_expect(c, "clicks", "AXValue", "1 clicks")
	ax_expect_heard(c, "AXValueChanged #clicks")
	ax_do(c, "card", "AXPress")
	said(t, r, "card")
	ax_do(c, "agree", "AXPress")
	ax_expect(c, "agree", "AXValue", "1")
	ax_expect_heard(c, "AXValueChanged #agree")
	said(t, r, "change Agree")
	// (AppKit passes on an action the element does not name: nothing happens.)
	AXUIElementPerformAction(ax_find(c.win, "disabled"), ax_str("AXPress"))
	ax_listen(0.2)
	testing.expect_value(t, ax_text(ax_find(c.win, "clicks"), "AXValue"), "1 clicks")

	ax_settable(c, "volume", "AXValue", true)
	ax_set(c, "volume", "AXValue", ax_number(70))
	ax_expect(c, "volume", "AXValue", "70")
	said(t, r, "change 70")
	ax_expect_heard(c, "AXValueChanged #volume")
	ax_do(c, "volume", "AXIncrement")
	ax_expect(c, "volume", "AXValue", "75")
	said(t, r, "change 75")
	ax_do(c, "volume", "AXDecrement")
	ax_expect(c, "volume", "AXValue", "70")
	said(t, r, "change 70")

	ax_settable(c, "agree", "AXFocused", true)
	ax_settable(c, "clicks", "AXFocused", false)
	ax_set(c, "agree", "AXFocused", ax_number(1))
	ax_expect(c, "agree", "AXFocused", "1")
	ax_expect_heard(c, "AXFocusedUIElementChanged #agree")
	AXUIElementSetAttributeValue(c.app, ax_str("AXFrontmost"), ax_number(1))
	focused := ""
	for _ in 0 ..< 60 {
		focused = ax_text(Ax(ax_get(c.app, "AXFocusedUIElement")), "AXIdentifier")
		if focused == "agree" do break
		ax_listen(0.05)
	}
	testing.expect_value(t, focused, "agree")
	// A field whose user is on a row: the row has the focus.
	ax_set(c, "find", "AXFocused", ax_number(1))
	ax_expect(c, "row", "AXFocused", "1")
	ax_expect_heard(c, "AXFocusedUIElementChanged #row")

	second := ax_list(ax_role(c.win, "AXTabGroup"), "AXTabs")[1]
	testing.expect_value(t, AXUIElementPerformAction(second, ax_str("AXPress")), 0)
	said(t, r, "change Second")
	testing.expect_value(t, ax_text(second, "AXValue"), "1")

	// A dropdown opens, its options are there, and one can be picked.
	ax_settable(c, "color", "AXExpanded", true)
	ax_set(c, "color", "AXExpanded", ax_number(1))
	ax_expect(c, "color", "AXExpanded", "1")
	menu := ax_role(c.win, "AXMenu")
	options := ax_list(menu, "AXChildren")
	if testing.expect_value(t, len(options), 3) {
		testing.expect_value(t, ax_text(options[2], "AXTitle"), "Blue")
		testing.expect_value(t, ax_text(options[1], "AXSelected"), "1")
		testing.expect_value(t, AXUIElementPerformAction(options[2], ax_str("AXPress")), 0)
		ax_expect(c, "color", "AXValue", "Blue")
		said(t, r, "change Blue")
	}
	ax_do(c, "color", "AXShowMenu")
	ax_expect(c, "color", "AXExpanded", "1")
	ax_do(c, "color", "AXCancel")
	ax_expect(c, "color", "AXExpanded", "0")

	ax_do(c, "row", "AXPress")
	ax_expect(c, "row", "AXSelected", "1")
	ax_expect_heard(c, "AXSelectedRowsChanged #table")
	ax_do(c, "folder", "AXPress")
	ax_expect(c, "folder", "AXDisclosing", "0")
	ax_expect_heard(c, "AXRowCollapsed #folder")

	// Scrolled into view.
	_, size := ax_frame(ax_find(c.win, "far"))
	testing.expect_value(t, size.y, 0)
	ax_do(c, "far", "AXScrollToVisible")
	_, size = ax_frame(ax_find(c.win, "far"))
	testing.expectf(t, size.y > 10, "#far is %v high in view", size.y)

	ax_do(c, "inc", "AXShowMenu")
	said(t, r, "menu")
	ax_do(c, "say", "AXPress")
	ax_expect_heard(c, "AXAnnouncementRequested Söid 90")
	ax_do(c, "set-status", "AXPress")
	ax_expect_heard(c, "AXAnnouncementRequested Done 50")
	ax_do(c, "set-alarm", "AXPress")
	ax_expect_heard(c, "AXAnnouncementRequested Fire 90")

	// While a dialog is open it is all there is; closing it gives the rest back.
	clear(&c.heard)
	ax_do(c, "ask", "AXPress")
	ax_expect_heard(c, "AXFocusedUIElementChanged #no")
	ax_expect_heard(c, "AXLayoutChanged #-")
	testing.expect_value(t, ax_text(ax_find(c.win, "dialog"), "AXModal"), "1")
	testing.expect_value(t, ax_text(ax_find(c.win, "dialog"), "AXSubrole"), "AXApplicationDialog")
	testing.expect_value(t, ax_text(ax_find(c.win, "dialog"), "AXDescription"), "Really?")
	testing.expect(t, ax_find(c.win, "inc") == nil)
	ax_do(c, "dialog", "AXCancel")
	for _ in 0 ..< 40 do if ax_find(c.win, "dialog") != nil do ax_listen(0.05)
	testing.expect(t, ax_find(c.win, "dialog") == nil)
	testing.expect(t, ax_find(c.win, "inc") != nil)
}

// Text by range in UTF-16 units ("héllo 😀 wörld": the emoji is two), the
// selection, and editing.
@(private = "file")
ax_check_text :: proc(c: ^Ax_Client) {
	t := c.t
	name := ax_find(c.win, "name")
	testing.expect_value(t, ax_text(name, "AXNumberOfCharacters"), "14")
	testing.expect_value(t, ax_describe(ax_ask(name, "AXStringForRange", ax_range_value(6, 4))), "😀 w")
	testing.expect_value(t, ax_range(ax_ask(name, "AXRangeForIndex", ax_number(7))), Ax_Range{6, 2})
	ax_settable(c, "name", "AXSelectedTextRange", true)
	ax_set(c, "name", "AXSelectedTextRange", ax_range_value(6, 2))
	ax_expect(c, "name", "AXSelectedText", "😀")
	testing.expect_value(t, ax_range(ax_get(name, "AXSelectedTextRange")), Ax_Range{6, 2})
	ax_expect_heard(c, "AXSelectedTextChanged #name")
	box: [4]f64
	if v := ax_ask(name, "AXBoundsForRange", ax_range_value(0, 1)); testing.expect(t, v != nil) do AXValueGetValue(v, u32(Ax_Kind.Rect), &box)
	at, size := ax_frame(name)
	testing.expectf(t, box[0] >= at.x && box[1] >= at.y && box[0] + box[2] < at.x + size.x / 3 && box[1] + box[3] <= at.y + size.y && box[2] > 2, "the first letter is at %v in %v %v", box, at, size)
	point := [2]f64{box[0] + box[2] / 2, box[1] + box[3] / 2}
	testing.expect_value(t, ax_range(ax_ask(name, "AXRangeForPosition", ax_auto(AXValueCreate(u32(Ax_Kind.Point), &point)))).len, 1)

	ax_settable(c, "name", "AXSelectedText", true)
	ax_set(c, "name", "AXSelectedText", ax_name("ü"))
	ax_expect(c, "name", "AXValue", "héllo ü wörld")
	ax_expect_heard(c, "AXValueChanged #name")
	ax_set(c, "name", "AXValue", ax_name("Zoë"))
	ax_expect(c, "name", "AXValue", "Zoë")
	ax_do(c, "name", "AXConfirm")

	notes := ax_find(c.win, "notes") // "one\ntwo 😀 three\nfour"
	testing.expect_value(t, ax_describe(ax_ask(notes, "AXLineForIndex", ax_number(9))), "1")
	testing.expect_value(t, ax_range(ax_ask(notes, "AXRangeForLine", ax_number(1))), Ax_Range{4, 13})
	testing.expect_value(t, ax_range(ax_ask(notes, "AXRangeForLine", ax_number(2))), Ax_Range{17, 4})
	testing.expect(t, ax_range(ax_ask(notes, "AXRangeForLine", ax_number(9))).len <= 0) // (AppKit answers an empty range for none)
	ax_set(c, "notes", "AXSelectedTextRange", ax_range_value(17, 0))
	ax_expect(c, "notes", "AXInsertionPointLineNumber", "2")
	// Past the end, and a value of the wrong kind: nothing breaks.
	testing.expect_value(t, ax_describe(ax_ask(notes, "AXStringForRange", ax_range_value(17, 1 << 40))), "four")
	AXUIElementSetAttributeValue(notes, ax_str("AXSelectedTextRange"), ax_name("no range"))
	AXUIElementSetAttributeValue(notes, ax_str("AXValue"), ax_number(3))
	ax_expect(c, "notes", "AXSelectedText", "")
	// A label's text is read the same way.
	testing.expect_value(t, ax_describe(ax_ask(ax_find(c.win, "clicks"), "AXStringForRange", ax_range_value(2, 6))), "clicks")
}
