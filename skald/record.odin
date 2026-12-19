package skald

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"

// Recording: what a person does in the window, and the input commands an
// agent sends, written as a commands file that `APP run FILE` replays.
// Buttons and inputs are recorded by key (`click #save`), so a replay
// survives layout changes; other clicks and drags by position. Typed text
// becomes `type`, other keys `key`; consecutive ones merge into one line, as
// do wheel steps at one point and window resizes.

@(private)
Recording :: struct {
	path:     string, // absolute, owned
	file:     Sys_File,
	allocator: runtime.Allocator,
	commands: int, // complete lines written to the file
	err:      string, // the first write or close error, owned; "" while all is well
	merging:  Record_Merge,
	typed:    strings.Builder,
	keys:     strings.Builder,
	altgr:    int, // len(keys) + 1 before the key that may be AltGr's was added (take_back_altgr), 0 = none
	wheel_at: [2]f32,
	wheel:    [2]f32,
	size:     [2]f32, // last recorded window size
	pressing: bool,
	press_at: [2]f32,
	press_key: string, // key of the button or input pressed, "" for anything else
	press_clicks: int,
	press_mods: Mods,
	dragged:  bool,
	click:    string, // the click being merged (Click): its target (a quoted key, or "X Y"), owned
	clicks:   int,    // ...presses in a row so far
	click_mods: Mods,
}

@(private)
Record_Merge :: enum u8 {
	None,
	Typed,
	Keys,
	Wheel,
	Click, // clicks in a row at one place, one `click --clicks N` line
}

@(private)
DRAG_THRESHOLD :: 3 // px the pointer moves while held before a click becomes a drag

// Starts recording input to `path` (created or truncated): what reaches the
// UI through the window or the input procs, and input commands as sent.
// Returns an error message, "" on success.
start_recording :: proc(ui: ^UI, path: string) -> string {
	when !SKALD_TOOLING {
		return "recording is not compiled in (-define:SKALD_TOOLING=false)"
	} else {
		if ui.recording != nil do return fmt.tprintf("already recording to %s", ui.recording.path)
		f, err := sys_create(path)
		if err != "" do return err
		if herr := sys_append(f, "# Recorded by skald; replay with: APP run FILE\n"); herr != "" {
			sys_close(f)
			return fmt.tprintf("cannot write %s: %s", path, herr)
		}
		r := new(Recording, ui.allocator)
		r.allocator = ui.allocator
		r.path = strings.clone(absolute(path), ui.allocator)
		r.file = f
		r.typed = strings.builder_make(ui.allocator)
		r.keys = strings.builder_make(ui.allocator)
		ui.recording = r
		record_size(ui)
		return ""
	}
}

// Stops recording; returns the file's path (temp allocated), the number of
// commands written and the first error writing or closing the file, "" when
// the file is complete (temp allocated). Does nothing when not recording.
stop_recording :: proc(ui: ^UI) -> (path: string, commands: int, err: string) {
	r := ui.recording
	if r == nil do return "", 0, ""
	record_flush(ui)
	if cerr := sys_close(r.file); cerr != "" do record_failed(r, cerr)
	path = strings.clone(r.path, context.temp_allocator)
	commands = r.commands
	err = strings.clone(r.err, context.temp_allocator)
	delete(r.err, ui.allocator)
	delete(r.path, ui.allocator)
	delete(r.press_key, ui.allocator)
	delete(r.click, ui.allocator)
	strings.builder_destroy(&r.typed)
	strings.builder_destroy(&r.keys)
	free(r, ui.allocator)
	ui.recording = nil
	return
}

@(private)
record_line :: proc(ui: ^UI, line: string) {
	record_flush(ui)
	write_record_line(ui.recording, line)
}

// Writes one line in one write. Only a line that was written whole counts;
// after the first failure nothing more is written (the file is incomplete
// anyway) and `r.err` keeps the reason.
@(private)
write_record_line :: proc(r: ^Recording, line: string) {
	if r.err != "" do return
	if err := sys_append(r.file, strings.concatenate({line, "\n"}, context.temp_allocator)); err != "" {
		record_failed(r, err)
		return
	}
	r.commands += 1
}

@(private)
record_failed :: proc(r: ^Recording, err: string) {
	if r.err == "" do r.err = strings.clone(err, r.allocator)
}

// Writes the merged line in progress, if any.
@(private)
record_flush :: proc(ui: ^UI) {
	r := ui.recording
	switch r.merging {
	case .None:
	case .Typed:
		write_record_line(r, fmt.tprintf("type %s", quote_arg(strings.to_string(r.typed))))
		strings.builder_reset(&r.typed)
	case .Keys:
		write_record_line(r, fmt.tprintf("key%s", strings.to_string(r.keys)))
		strings.builder_reset(&r.keys)
		r.altgr = 0
	case .Wheel:
		write_record_line(r, fmt.tprintf("wheel %v %v %v %v", math.round(r.wheel_at.x), math.round(r.wheel_at.y), math.round(r.wheel.x), math.round(r.wheel.y)))
		r.wheel = {}
	case .Click:
		write_record_line(r, fmt.tprintf("click%s%s %s", fmt.tprintf(" --clicks %d", r.clicks) if r.clicks > 1 else "", mods_flag(r.click_mods), r.click))
		delete(r.click, r.allocator)
		r.click = ""
	}
	r.merging = .None
}

// ` --mods ctrl+shift` for a click with modifiers, "" without.
@(private)
mods_flag :: proc(mods: Mods) -> string {
	if mods == {} do return ""
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " --mods ")
	for m in Mod do if m in mods {
		if strings.builder_len(b) > len(" --mods ") do strings.write_byte(&b, '+')
		strings.write_string(&b, MOD_NAMES[m])
	}
	return strings.to_string(b)
}

@(private)
record_merge :: proc(ui: ^UI, kind: Record_Merge) {
	if ui.recording.merging != kind do record_flush(ui)
	ui.recording.merging = kind
}

// Input commands are recorded as sent, once they ran (or were accepted).
@(private)
recorded_command :: proc(cmd: string) -> bool {
	switch cmd {
	case "click", "drag", "drop", "hover", "move", "down", "up", "focus", "blur", "type", "key", "fill", "choose", "slide", "wheel", "scroll", "size", "popover":
		return true
	}
	return false
}

// The recording that direct input goes to: none while a command runs (the
// command itself is recorded).
@(private)
live_recording :: proc(ui: ^UI) -> ^Recording {
	return nil if ui.in_command else ui.recording
}

// How far below the window's top the app's content starts: the height of
// Skald's title bar, which `APP run` does not have. A recording is made in
// the app's space, as a run replays it: points move up by this, the size
// leaves it out, and presses on the bar are not recorded.
@(private)
record_top :: proc(ui: ^UI) -> f32 {
	t := ui.titlebar
	if t == 0 || .Alive not_in ui.nodes[t].flags || hidden(ui, t) do return 0
	r := ui.nodes[t].rect
	return max(0, r.y + r.h + ui.nodes[t].style.margin[2])
}

@(private)
record_size :: proc(ui: ^UI) {
	when SKALD_TOOLING {
		r := ui.recording
		if r == nil || r.size == ui.size do return
		r.size = ui.size
		record_line(ui, fmt.tprintf("size %v %v", math.round(ui.size.x), math.round(ui.size.y - record_top(ui))))
	}
}

@(private)
record_press :: proc(ui: ^UI, pos: [2]f32, clicks: int, mods: Mods) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil do return
		update(ui)
		if in_titlebar(ui, hit_test(ui, pos)) do return // window chrome: nothing to replay
		r.pressing, r.press_at, r.dragged = true, pos, false
		r.press_clicks, r.press_mods = clicks, mods
		delete(r.press_key, ui.allocator)
		r.press_key = ""
		_, _, _, on_bar := scrollbar_at(ui, pos)
		if hit := hit_test(ui, pos); hit != 0 && !on_bar {
			// A control, or the clickable box the press is in, is recorded by
			// its key (`click KEY` replays at its center) when that does the
			// same: the press was at the center, or where it was does not
			// matter (not a slider's value or a field's caret) and the
			// center has the same thing to act on (not a button inside a
			// clickable box). Else by the point.
			target := hit if is_control(ui.nodes[hit].kind) else clickable_box_of(ui, hit)
			if target != 0 {
				center, shown := aim_point(ui, target)
				at_center := shown && abs(center.x - pos.x) <= 0.5 && abs(center.y - pos.y) <= 0.5
				k := ui.nodes[target].kind
				anywhere := k != .Slider && !is_field(k) && shown && actionable(ui, hit_test(ui, center)) == actionable(ui, hit) && is_ancestor_or_self(ui, target, hit_test(ui, center))
				if at_center || anywhere do r.press_key = strings.clone(node_key(ui, target), ui.allocator)
			}
		}
	}
}

@(private)
record_motion :: proc(ui: ^UI, pos: [2]f32) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil || !r.pressing do return
		d := pos - r.press_at
		if d.x * d.x + d.y * d.y > DRAG_THRESHOLD * DRAG_THRESHOLD do r.dragged = true
	}
}

@(private)
record_release :: proc(ui: ^UI, pos: [2]f32) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil || !r.pressing do return
		record_motion(ui, pos) // a release away from the press is a drag, even without motion events
		r.pressing = false
		top := record_top(ui)
		p := [2]f32{math.round(r.press_at.x), math.round(r.press_at.y - top)}
		if r.dragged {
			record_line(ui, fmt.tprintf("down %v %v", p.x, p.y))
			record_line(ui, fmt.tprintf("up %v %v", math.round(pos.x), math.round(pos.y - top)))
			return
		}
		target := quote_arg(r.press_key) if r.press_key != "" else fmt.tprintf("%v %v", p.x, p.y)
		// The next click of a run (a double or triple click) at the same
		// place adds to the one before.
		if r.merging == .Click && r.click == target && r.press_clicks == r.clicks + 1 && r.press_mods == r.click_mods {
			r.clicks += 1
			return
		}
		record_flush(ui)
		r.merging = .Click
		r.click = strings.clone(target, r.allocator)
		r.clicks, r.click_mods = 1, r.press_mods
	}
}

// A press of a button other than the left one, recorded as a click of it
// where it was (its release ends it there).
@(private)
record_aux :: proc(ui: ^UI, pos: [2]f32, button: Mouse_Button, mods: Mods) {
	when SKALD_TOOLING {
		if live_recording(ui) == nil do return
		update(ui)
		if in_titlebar(ui, hit_test(ui, pos)) do return
		record_line(ui, fmt.tprintf("click --button %s%s %v %v", MOUSE_BUTTON_NAMES[button], mods_flag(mods), math.round(pos.x), math.round(pos.y - record_top(ui))))
	}
}

// A press that ended without a release (pointer_cancel): a drag is recorded
// as one (it moved things), a press that did not move as nothing.
@(private)
record_cancel :: proc(ui: ^UI) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil || !r.pressing do return
		r.pressing = false
		if !r.dragged do return
		top := record_top(ui)
		record_line(ui, fmt.tprintf("down %v %v", math.round(r.press_at.x), math.round(r.press_at.y - top)))
		record_line(ui, fmt.tprintf("up %v %v", math.round(ui.pointer.x), math.round(ui.pointer.y - top)))
	}
}

@(private)
record_wheel :: proc(ui: ^UI, pos, delta: [2]f32) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil do return
		at := pos - {0, record_top(ui)}
		// Turns at one place in one direction add up (pointer_wheel); one
		// that turns back is a line of its own.
		if r.merging == .Wheel && (r.wheel_at != at || !wheel_turns_add(r.wheel, delta)) do record_flush(ui)
		record_merge(ui, .Wheel)
		r.wheel_at = at
		r.wheel += delta
	}
}

// A real keyboard sends a printable key both as a key and as the text it
// types: while an input has focus, the text alone is recorded (`type`), so a
// replay does not type it twice. A key that may be AltGr's is recorded
// until the text it typed takes it back (record_take_back_key).
@(private)
record_key :: proc(ui: ^UI, key: Key, mods: Mods) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil do return
		r.altgr = 0
		if is_printable_key(key) && mods & TYPING_BLOCKERS == {} && focused_input(ui) != 0 do return
		record_merge(ui, .Keys)
		if may_be_altgr(key, mods) && focused_input(ui) != 0 do r.altgr = strings.builder_len(r.keys) + 1
		strings.write_byte(&r.keys, ' ')
		strings.write_string(&r.keys, key_string(key, mods))
	}
}

// Drops the key record_key added last: AltGr pressed it, and the text it
// typed is recorded instead (take_back_altgr).
@(private)
record_take_back_key :: proc(ui: ^UI) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil || r.altgr == 0 do return
		resize(&r.keys.buf, r.altgr - 1)
		r.altgr = 0
		if len(r.keys.buf) == 0 do r.merging = .None
	}
}

@(private)
record_text :: proc(ui: ^UI, text: string) {
	when SKALD_TOOLING {
		r := live_recording(ui)
		if r == nil || text == "" do return
		record_merge(ui, .Typed)
		strings.write_string(&r.typed, text)
	}
}

// One command argument, always quoted, as `split_words` reads it back (keys
// and typed text may hold spaces, quotes, backslashes, tabs or newlines). A
// command is one line: a carriage return (a CR LF line break) is dropped.
// Recordings and `ctl` (command_line) write arguments with it.
@(private)
quote_arg :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '"')
	for ch in transmute([]u8)s {
		switch ch {
		case '"', '\\': strings.write_byte(&b, '\\')
		case '\n':
			strings.write_string(&b, `\n`)
			continue
		case '\t':
			strings.write_string(&b, `\t`)
			continue
		case '\r':
			continue
		}
		strings.write_byte(&b, ch)
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}
