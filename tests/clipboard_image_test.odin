package gler_tests

import "core:testing"
import "../gler"

// Images on the clipboard (gler/clipboard_image.odin), without a window: the
// in-memory clipboard. The system's: tests/clipboard_windows_test.odin.

// A 3 × 2 image with a clear, a half clear and four solid pixels.
@(private)
CLIP_PIXELS := [24]u8{255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 10, 20, 30, 255, 200, 100, 0, 128, 0, 0, 0, 0}

@(private = "file")
last :: proc(ui: ^gler.UI) -> gler.Event {
	evs := gler.poll(ui)
	return evs[len(evs) - 1] if len(evs) > 0 else {}
}

@(test)
clipboard_holds_an_image :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	_, err := gler.clipboard_image(ui)
	testing.expect_value(t, err, "no image on the clipboard")
	testing.expect_value(t, gler.set_clipboard_image(ui, "nothing"), "no such image")

	testing.expect_value(t, gler.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:]), "")
	gler.set_clipboard(ui, "text")
	testing.expect_value(t, gler.set_clipboard_image(ui, "a"), "")
	testing.expect_value(t, gler.clipboard(ui), "") // one or the other
	png, perr := gler.clipboard_image(ui, context.temp_allocator)
	testing.expect_value(t, perr, "")
	testing.expect_value(t, gler.add_image(ui, "b", png), "")
	a, _ := gler.find_canvas(ui, "a")
	b, _ := gler.find_canvas(ui, "b")
	was, _, _ := gler.canvas_pixels(a)
	now, w, h := gler.canvas_pixels(b)
	testing.expect(t, w == 3 && h == 2)
	for p, k in was do testing.expect_value(t, now[k], p)

	gler.set_clipboard(ui, "text again")
	_, err = gler.clipboard_image(ui)
	testing.expect_value(t, err, "no image on the clipboard")
}

@(test)
pasting_an_image_is_an_event :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input("abc"))
	testing.expect_value(t, gler.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:]), "")
	testing.expect_value(t, gler.set_clipboard_image(ui, "a"), "")
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	ev := last(ui)
	root := ev.node
	testing.expect(t, ev.kind == .Paste_Image && gler.node_kind(ui, root) == .Root)
	gler.focus(ui, field)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	ev = last(ui)
	testing.expect(t, ev.kind == .Paste_Image && ev.node == field)
	testing.expect_value(t, gler.get_text(ui, field), "abc")
	// Text is pasted as ever.
	gler.set_clipboard(ui, "d")
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, last(ui).kind, gler.Event_Kind.Change)
	testing.expect_value(t, gler.get_text(ui, field), "abcd")
}

@(test)
clipboard_image_command :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "clip.txt", commands = "clipboard image pic\nkey primary+v\nclipboard image /nowhere.png\n"})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_rgba_image(ui, "pic", 3, 2, CLIP_PIXELS[:]), "")
	pasted := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Paste_Image do pasted += 1
	testing.expect_value(t, pasted, 1)
	testing.expect_value(t, gler.run_failure(ui), "clip.txt:3: clipboard image /nowhere.png: /nowhere.png: no such image")
}
