package skald_tests

import "core:testing"
import sk "../skald"

// Images on the clipboard (skald/clipboard_image.odin), without a window: the
// in-memory clipboard. The system's: tests/clipboard_windows_test.odin.

// A 3 × 2 image with a clear, a half clear and four solid pixels.
@(private)
CLIP_PIXELS := [24]u8{255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 10, 20, 30, 255, 200, 100, 0, 128, 0, 0, 0, 0}

@(private = "file")
last :: proc(ui: ^sk.UI) -> sk.Event {
	evs := sk.poll(ui)
	return evs[len(evs) - 1] if len(evs) > 0 else {}
}

@(test)
clipboard_holds_an_image :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	_, err := sk.clipboard_image(ui)
	testing.expect_value(t, err, "no image on the clipboard")
	testing.expect_value(t, sk.set_clipboard_image(ui, "nothing"), "no such image")

	testing.expect_value(t, sk.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:]), "")
	sk.set_clipboard(ui, "text")
	testing.expect_value(t, sk.set_clipboard_image(ui, "a"), "")
	testing.expect_value(t, sk.clipboard(ui), "") // one or the other
	png, perr := sk.clipboard_image(ui, context.temp_allocator)
	testing.expect_value(t, perr, "")
	testing.expect_value(t, sk.add_image(ui, "b", png), "")
	a, _ := sk.find_canvas(ui, "a")
	b, _ := sk.find_canvas(ui, "b")
	was, _, _ := sk.canvas_pixels(a)
	now, w, h := sk.canvas_pixels(b)
	testing.expect(t, w == 3 && h == 2)
	for p, k in was do testing.expect_value(t, now[k], p)

	sk.set_clipboard(ui, "text again")
	_, err = sk.clipboard_image(ui)
	testing.expect_value(t, err, "no image on the clipboard")
}

@(test)
pasting_an_image_is_an_event :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	field := sk.mount(ui, sk.input("abc"))
	testing.expect_value(t, sk.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:]), "")
	testing.expect_value(t, sk.set_clipboard_image(ui, "a"), "")
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	ev := last(ui)
	root := ev.node
	testing.expect(t, ev.kind == .Paste_Image && sk.node_kind(ui, root) == .Root)
	sk.focus(ui, field)
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	ev = last(ui)
	testing.expect(t, ev.kind == .Paste_Image && ev.node == field)
	testing.expect_value(t, sk.get_text(ui, field), "abc")
	// Text is pasted as ever.
	sk.set_clipboard(ui, "d")
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, last(ui).kind, sk.Event_Kind.Change)
	testing.expect_value(t, sk.get_text(ui, field), "abcd")
}

@(test)
clipboard_image_command :: proc(t: ^testing.T) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "clip.txt", commands = "clipboard image pic\nkey primary+v\nclipboard image /nowhere.png\n"})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_rgba_image(ui, "pic", 3, 2, CLIP_PIXELS[:]), "")
	pasted := 0
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Paste_Image do pasted += 1
	testing.expect_value(t, pasted, 1)
	testing.expect_value(t, sk.run_failure(ui), "clip.txt:3: clipboard image /nowhere.png: /nowhere.png: no such image")
}
