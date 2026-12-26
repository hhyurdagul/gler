package gler

import "core:time"
import raster "raster"

// The platform contract: the one interface between the core and a platform
// (docs/DESIGN.md, "Platform contract", lists every procedure, who calls it
// and its threading rules). A platform is a set of files selected by build
// tags, each defining the same procedures with the same signatures, as
// sys_desktop.odin and sys_web.odin do for files and the process:
//
//   - the window (window.odin: SDL3 on the desktop; web.odin: a canvas):
//     `Platform_Window` and the `window_*` procedures below, the surface the
//     GPU draws on, input, the IME, the cursor, the clipboard, waiting and
//     being woken, lifecycle;
//   - the GPU device request (gpu_native.odin, synchronous; web.odin,
//     asynchronous) and the driver helpers (gpu_linux.odin, gpu_other.odin);
//   - the accessibility backend (a11y_atspi.odin, a11y_uia.odin, a11y_ns.odin,
//     a11y_web.odin, a11y_other.odin): `A11y_Backend`, `a11y_backend_sync`, `_poll`,
//     `_destroy`;
//   - files, process and arguments (sys_desktop.odin, sys_web.odin).
//
// What the core keeps of a window is `Window`; the platform's own state is
// its `os` field. The core calls the platform only on the main thread, and
// only `window_wake` may be called from other threads (`post`, the window's watcher,
// one thread for every descriptor the app serves). The platform hands
// input to the core through the procedures in input.odin, edit.odin and
// focus.odin (pointer_down, key_down, text_input, set_preedit, ...), sizes
// through window_sized and media_sync, and lifecycle through the
// procedures at the end of this file.

// How a window draws its frames. `Pending` until the platform knows (a
// browser looking for a WebGPU adapter): frames are skipped meanwhile, the UI
// still updating and answering commands. `Gpu` draws with wgpu (frames are
// skipped too while `gpu.ready` is false: a device still coming, or being
// started again after it was lost); `Cpu` rasterizes them with `gler/raster`
// and hands them to the platform's `window_blit`: without a GPU, or `Gpu_Preference.Off`.
@(private)
Window_Backend :: enum u8 {
	Pending,
	Gpu,
	Cpu,
}

// A phone or tablet: one window as large as the screen, of which the system
// keeps the edges, and no title bar.
@(private)
MOBILE :: ODIN_PLATFORM_SUBTARGET == .Android || ODIN_PLATFORM_SUBTARGET == .iPhone || ODIN_PLATFORM_SUBTARGET == .iPhoneSimulator

// Whether a phone's app is driven like the others: a build for trying it, over
// adb (android_control_open), or in Apple's simulator, whose apps are the Mac's.
@(private)
PHONE_CONTROL :: (ODIN_PLATFORM_SUBTARGET == .Android || ODIN_PLATFORM_SUBTARGET == .iPhoneSimulator) && ODIN_DEBUG

// The window as the core sees it. The platform sets `open`, `scale`,
// `pixel_size` and `backend` and keeps `os`; present.odin does the rest.
@(private)
Window :: struct {
	os:               Platform_Window,
	open:             bool,
	backend:          Window_Backend,
	gpu:              Gpu,           // with the CPU backend only `history` and `atlas_epoch` (present_frame's)
	cpu_frame:        raster.Canvas, // the CPU backend's frame, kept for partial redraws
	scale:            f32,           // physical px per logical px
	pixel_size:       [2]u32,        // of what the UI draws
	surface_size:     [2]u32,        // of the whole window: more where the system keeps its edges (a phone's status bar)
	place:            [2]u32,        // px of the UI's top-left corner in it
	presented_frame:  u64,
	needs_redraw:     bool,
	exposed:          bool,   // the screen lost what it showed (window_exposed): the CPU backend puts all of the next frame there
	suspended:        bool,   // the app is in the background (window_suspend): no frames
	fullscreen:       bool,   // (window_control.odin)
	maximized:        bool,
	hidden:           bool,   // the app took it off the screen (hide_window): no frames
	icon:             ^raster.Image, // set_window_icon's (in `images`); the main window's is the later ones' too
	normal_size:      [2]f32, // the size before it was maximized or fullscreen
	text_input:       Text_Input, // what the platform's text input (IME) is on for (window_set_text_input)
	ime_area:         [5]i32, // ...and the area last sent to it
	ime_place:        Ime_Place, // ...and where it types, as it knows (text_input_sync)
	composing:        bool,      // the input method holds a composition
	blurred:          bool,      // another window has the keyboard (its caret does not show)
	presented_at:     time.Tick, // the last frame reached the screen
	frame_due:        time.Tick, // when the next one may (frame_left_ms)
	present_failures: u32,    // frames in a row that did not reach the screen (present_retry_ms)
	gpu_losses:       u32,    // GPU devices (or surfaces) lost since the window opened
	gpu_recent:       u32,       // ...in a row, each within a minute of the last (GPU_LOSSES_MAX)
	gpu_lost_at:      time.Tick, // ...the last
	gpu_frames:       u32,    // frames that reached the screen through the GPU (tests: web_smoke.py)
	gpu_error:        bool,      // starting the GPU again failed and was reported
	gpu_failed:       time.Tick, // ...last when (it is tried again after present_retry_ms)
	watcher:          ^Fd_Watcher, // the one thread that wakes the window: for the control socket and the accessibility bus (fd_watch.odin)
}

// True while the app shows a window: false for headless apps, command runs
// (`run FILE`) and tests, which have no screen (and a paused clock).
is_window_open :: proc(ui: ^UI) -> bool {
	return ui.window.open
}

// Where the system's input method types: a field, and the caret in it.
@(private)
Ime_Place :: struct {
	node:          Node,
	caret, anchor: i32,
	length:        int, // of its text
	purpose:       Input_Purpose,
}

@(private)
ime_place :: proc(ui: ^UI) -> Ime_Place {
	i := focused_input(ui)
	if i == 0 do return {}
	n := ui.nodes[i]
	return {handle(ui, i), n.caret, n.anchor, len(n.text), input_purpose(ui)}
}

// The input method did what was just done to the field: it knows.
@(private)
ime_typed :: proc(ui: ^UI) {
	ui.window.ime_place = ime_place(ui)
}

// Whether what the input method sends is of a composition whose field lost the
// focus, or its caret its place, meanwhile. It is told now, and begins anew.
@(private)
ime_is_late :: proc(ui: ^UI) -> bool {
	if !ui.window.composing || ime_place(ui) == ui.window.ime_place do return false
	text_input_sync(ui)
	return true
}

// Brings the platform's text input up to date: on while a field has focus,
// its IME placed at the caret (`ime_area`). Calls `window_set_text_input`
// only when that changed. The desktop syncs it before each frame; the web
// also after each input event, after the accessibility mirror (which moves
// the IME's textarea).
//
// An input method keeps what it composes, and a phone's keyboard the word before
// the caret, to correct it. When another field has the focus, or the caret went
// elsewhere other than by its typing, that is no longer there: it starts again
// (`again`), or it would go on in the wrong place.
@(private)
text_input_sync :: proc(ui: ^UI) {
	w := &ui.window
	area, _ := ime_area(ui)
	mode := text_input_mode(ui)
	place := ime_place(ui)
	again := mode == w.text_input && (place.node != w.ime_place.node || (place != w.ime_place && (MOBILE || w.composing)))
	w.ime_place = place
	if mode == w.text_input && !again && (mode == .Off || area == w.ime_area) do return
	w.text_input = mode
	w.ime_area = area if mode != .Off else {}
	if again do w.composing = false
	window_set_text_input(ui, mode, area, again)
}

// Whether a key that has no name, and types `char`, is a Key event: where
// nothing takes the text it types.
@(private)
char_only :: proc(ui: ^UI, char: rune, mods: Mods) -> bool {
	return char != 0 && mods & TYPING_BLOCKERS == {} && focused_input(ui) == 0
}

// Shows the cursor of whatever is under the pointer (CSS `cursor`), with its
// image if one loaded; the platform keeps what it made and changes nothing
// when it is the same.
@(private)
cursor_sync :: proc(ui: ^UI) {
	if ui.pointer.x < 0 do return // outside the window
	c, ref := cursor_spec_at(ui, ui.pointer)
	img, _, hot, has_img := cursor_image(ui, ref)
	if !has_img do ref, img = 0, nil
	window_set_cursor(ui, c, ref, img, hot)
}

// Draws the current frame if it changed since the last one on screen, with
// the IME and the cursor brought up to date first.
@(private)
window_present :: proc(ui: ^UI) {
	text_input_sync(ui)
	cursor_sync(ui)
	present_frame(ui)
	window_shown(ui)
}

// Changes the window's title (`Config.title` until then; "" is "Gler"): in
// its title bar, the system's window list and for assistive technology; in a
// browser, the page's title. Without a window `tree` shows it.
set_window_title :: proc(ui: ^UI, title: string) {
	if ui.config.title == title do return
	next := clone(title, ui.allocator) // before the old one goes: `title` may be a slice of it
	delete(ui.config.title, ui.allocator)
	ui.config.title = next
	ui.dirty += {.Paint}
	if bar := live(ui, ui.titlebar); bar != 0 do set_node_text(ui, ui.nodes[bar].first_child, window_title(ui))
	if is_window_open(ui) do window_set_title(ui, window_title(ui))
}

@(private)
window_title :: proc(ui: ^UI) -> string {
	return ui.config.title if ui.config.title != "" else "Gler"
}

// Keeps the window `ui` open, and what was to close with it (its opener, or
// the app): the app's answer to a Close_Request event, given while it handles
// the batch the event is in. It closes the window itself
// later with `close_window` (after its question about unsaved work, say);
// `quit` would end the app, whichever window `ui` is, without asking
// the others. In a browser the user is asked whether to leave the page. Does
// nothing at other times. (`close_window`, `quit`, the command of that name
// and the end of a commands file close without asking the app.)
//
//	case .Close_Request:
//		if app.unsaved {
//			gler.refuse_close(ui)
//			gler.open_dialog(ui, app.unsaved_dialog)
//		}
refuse_close :: proc(ui: ^UI) {
	g := ui.closing
	if g == nil || ui.close_answer == .Agreed do return
	for w in ui.main.windows do if w.closing == g {
		w.closing = nil
		if w.close_answer != .Asked do continue
		// It need not hear of it any more.
		for ev, k in w.events do if ev.kind == .Close_Request {
			ordered_remove(&w.events, k)
			break
		}
	}
}

// Closes the window as its close button does, for an app's own "Close": the app
// gets its Close_Request and may refuse. (`close_window` does not ask.)
ask_to_close :: proc(ui: ^UI) {
	close_begin(ui)
}

// Ends the app as the system's Quit does, for an app's own: every window gets a
// Close_Request (`source` .Quit), and one that is refused keeps the app going.
// (`quit` does not ask.)
ask_to_quit :: proc(ui: ^UI) {
	close_begin(ui.main, .Quit)
}

// Where a window's answer to its Close_Request stands (UI.closing).
@(private)
Close_Answer :: enum u8 {
	Asked,  // the event waits in `events`
	Told,   // it is in the batch the app handles: `refuse_close` is a no
	Agreed, // the app handled it and did not refuse
}

// The user asked to close the window, or the system to end the app (`why`
// .Quit: the main window's): it hears of it first. Once it lets it happen the
// windows that go with it are asked too (close_settle), and all close when none
// refuses.
@(private)
close_request :: proc(ui: ^UI, why := Event_Source.None) {
	if ui.closing == nil && !ui.quit && !ui.main.quit do record_close(ui)
	close_begin(ui, why)
}

// The same when the app asks (what made it ask is in a recording already).
@(private)
close_begin :: proc(ui: ^UI, why := Event_Source.None) {
	if ui.closing != nil || ui.quit || ui.main.quit do return
	close_ask(ui, ui, why)
}

// Asks `w` whether it closes, for the closing of `g`.
@(private)
close_ask :: proc(w, g: ^UI, why: Event_Source) {
	w.closing, w.close_answer = g, .Asked
	append(&w.events, Event{kind = .Close_Request, node = handle(w, w.root), source = why})
}

// Whether `w` closes with `ui`: every window with the main one, else those
// attached to it, and to them.
@(private)
closes_with :: proc(w, ui: ^UI) -> bool {
	if ui == ui.main do return w != ui
	for o := w; o != nil && o.config.attached; o = o.opener do if o.opener == ui do return true
	return false
}

// The app gets the batch just made: whether its answer is in it.
@(private)
close_told :: proc(ui: ^UI) {
	if ui.closing == nil || ui.close_answer != .Asked do return
	for ev in ui.batch do if ev.kind == .Close_Request do ui.close_answer = .Told
}

// The app handled the batches it was given: a window told of its closing
// that did not refuse agreed to it. One asked to close for itself then has
// those that close with it asked, and closes (the main one: the app ends) once
// all of them agreed, whichever closing they were asked for. Windows that go
// anyway (close_window) are not waited for.
@(private)
close_settle :: proc(ui: ^UI) {
	for w in ui.main.windows do if w.closing != nil && w.close_answer == .Told do w.close_answer = .Agreed
	for g in ui.main.windows {
		if g.closing != g || g.close_answer != .Agreed do continue
		agreed := true
		for w in ui.main.windows do if closes_with(w, g) && !window_going(w) {
			if w.closing == nil do close_ask(w, g, .Quit if g == g.main else .Opener)
			agreed &&= w.close_answer == .Agreed
		}
		if agreed do g.quit, g.closing = true, nil
	}
}

// --- Lifecycle: the platform reports these ---

// The window took the keyboard's focus, or lost it.
@(private)
window_focus_moved :: proc(ui: ^UI, has: bool) {
	ui.window.blurred = !has
	if !has {
		close_dropdown(ui)
		dismiss_menus(ui)
	}
	append(&ui.events, Event{kind = .Window_Focus if has else .Window_Blur, node = handle(ui, ui.root)})
}

// The window's contents were lost (exposed again, the compositor dropped
// its buffer): the frame is shown again.
@(private)
window_exposed :: proc(ui: ^UI) {
	ui.window.needs_redraw, ui.window.exposed = true, true
}

// The app goes to the background (a phone's home screen): no frames are
// drawn or retried until `window_resume`. The surface may not outlive the
// background (Android takes it away), so the GPU is let go and started
// again on the next frame after the resume.
@(private)
window_suspend :: proc(ui: ^UI) {
	w := &ui.window
	if w.suspended do return
	w.suspended = true
	if w.backend != .Gpu do return
	when ODIN_PLATFORM_SUBTARGET == .Android do pipelines_save()
	gpu_destroy(&w.gpu)
}

@(private)
window_resume :: proc(ui: ^UI) {
	w := &ui.window
	if !w.suspended do return
	w.suspended = false
	w.needs_redraw = true
}
