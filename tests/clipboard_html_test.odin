package gler_tests

import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// Formatted text on the clipboard (gler/clipboard_html.odin), without a window. The
// system's: tests/clipboard_html_system_test.odin.

@(private = "file")
paste_ui :: proc() -> (ui: ^gler.UI, part, plain: gler.Node) {
	ui = new_ui()
	box := gler.mount(ui, gler.col())
	part = gler.add(ui, box, gler.para(editable = true, id = "part"))
	gler.set_document_part(ui, part, box)
	plain = gler.add(ui, box, gler.input(id = "plain"))
	gler.update(ui)
	return
}

// What another program does.
@(private = "file")
put :: proc(ui: ^gler.UI, text: string, html := "") {
	delete(ui.clipboard, ui.allocator)
	delete(ui.clip_html, ui.allocator)
	ui.clipboard, ui.clip_html = strings.clone(text, ui.allocator), strings.clone(html, ui.allocator)
}

@(test)
clipboard_holds_html :: proc(t: ^testing.T) {
	ui, part, plain := paste_ui()
	defer gler.destroy(ui)
	testing.expect_value(t, gler.clipboard_html(ui), "")
	put(ui, "é", "<a href='https://a.b'>é</a>")
	testing.expect_value(t, gler.clipboard(ui), "é")
	testing.expect_value(t, gler.clipboard_html(ui), "<a href='https://a.b'>é</a>")

	// A field takes the text.
	gler.focus(ui, plain)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, plain), "é")

	// A paragraph of a document leaves it to the app, though it is one line.
	gler.focus(ui, part)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	events := gler.poll(ui)
	last := events[len(events) - 1]
	testing.expect(t, last.kind == .Key && last.command == .Paste && last.node == part)
	testing.expect_value(t, gler.rich_text(ui, part), "")

	// Text that comes after it has none, nor has an image.
	gler.set_clipboard(ui, "é")
	testing.expect_value(t, gler.clipboard_html(ui), "")
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.rich_text(ui, part), "é")
	put(ui, "x", "<b>x</b>")
	testing.expect_value(t, gler.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:]), "")
	testing.expect_value(t, gler.set_clipboard_image(ui, "a"), "")
	testing.expect_value(t, gler.clipboard_html(ui), "")

	// The app's own: both are there, and the next text has none.
	gler.set_clipboard_html(ui, "1\t2", "<table><tr><td>1</td><td>2</td></tr></table>")
	testing.expect_value(t, gler.clipboard(ui), "1\t2")
	testing.expect_value(t, gler.clipboard_html(ui), "<table><tr><td>1</td><td>2</td></tr></table>")
	gler.set_clipboard_html(ui, gler.clipboard(ui), gler.clipboard_html(ui)) // (what is there itself)
	testing.expect_value(t, gler.clipboard_html(ui), "<table><tr><td>1</td><td>2</td></tr></table>")
	_, wrong := gler.clipboard_image(ui, context.temp_allocator)
	testing.expect(t, wrong != "")
	gler.set_clipboard_html(ui, "3", "")
	testing.expect_value(t, gler.clipboard(ui), "3")
	testing.expect_value(t, gler.clipboard_html(ui), "")

	// Bytes that are no text are none.
	put(ui, "x", "\xff\xfe<b>")
	testing.expect_value(t, gler.clipboard_html(ui), "")
}

// What Windows holds as "HTML Format" is another program's: lines that point nowhere, backwards, past
// the end or into themselves give nothing, and what Gler writes itself reads back.
@(test)
windows_html_lines_may_say_anything :: proc(t: ^testing.T) {
	for html in ([]string{"<b>\u00e9</b>", "", "a", "StartFragment:0 <!--StartFragment-->"}) {
		testing.expect_value(t, gler.windows_html(gler.windows_html_of(html)), html)
	}
	other := "Version:0.9\r\nStartHTML:0000000105\r\nEndHTML:0000000185\r\nStartFragment:0000000141\r\nEndFragment:0000000149\r\n<html>\r\n<body>\r\n<!--StartFragment--><b>x</b><!--EndFragment-->\r\n</body>\r\n</html>"
	testing.expect_value(t, gler.windows_html(other), "<b>x</b>")
	testing.expect_value(t, gler.windows_html("StartHTML:26\r\nEndHTML:34\r\n<i>y</i>"), "<i>y</i>")
	for lines in ([]string {
		"", "<", "StartFragment:", "StartFragment:5\r\nEndFragment:", "StartFragment:-5\r\nEndFragment:3\r\n<b>", "StartFragment:35\r\nEndFragment:34\r\n<b>abc</b>",
		"StartFragment:0\r\nEndFragment:99999999999999999999999999\r\n<b>", "StartFragment:9223372036854775807\r\nEndFragment:9223372036854775807\r\n<b>",
		"StartFragment:0x4\r\nEndFragment:0x8\r\n<b>abc</b>", "EndFragment:3\r\nStartFragment:1", "StartFragment:+3\r\nEndFragment:+6\r\n<b>abc</b>",
		"StartFragment: 3 \r\nEndFragment:\t6\r\n<b>abc</b>", "StartFragment:3\nEndFragment:6", "StartHTML:-1\r\nEndHTML:-1\r\nStartFragment:1_0\r\nEndFragment:2_0\r\n<b>aaaaaaaaaaaaaaaaaaaa</b>",
	}) {
		testing.expectf(t, gler.windows_html(lines) == "", "%q gave %q", lines, gler.windows_html(lines))
	}
}

// A replay pastes the same: with the formatting, with lines, and then the text alone.
@(test)
recording_keeps_pasted_html :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-html-%d.txt", os.get_pid())
	defer os.remove(path)
	ui, part, _ := paste_ui()
	gler.focus(ui, part)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	paste :: proc(ui: ^gler.UI, text: string, html := "") {
		put(ui, text, html)
		gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	}
	paste(ui, "a", "<b class=\"x\">a</b>\n")
	paste(ui, "a\nb")
	paste(ui, "a")
	_, _, err := gler.stop_recording(ui)
	gler.destroy(ui)
	testing.expect_value(t, err, "")
	data, _ := os.read_entire_file(path, context.temp_allocator)
	text := string(data)
	mod := "super" when ODIN_OS == .Darwin else "ctrl"
	for want in ([]string{`clipboard html "<b class=\"x\">a</b>\n" "a"`, `clipboard set "a\nb"`, `clipboard set "a"`}) {
		testing.expect(t, strings.contains(text, strings.concatenate({want, "\nkey ", mod, "+v\n"}, context.temp_allocator)), text)
	}
}

@(test)
clipboard_html_command :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "clip.txt", commands = "clipboard html \"<i>a</i>\" \"a\"\nkey primary+v\nclipboard html x\n"})
	defer gler.destroy(ui)
	box := gler.mount(ui, gler.col())
	part := gler.add(ui, box, gler.para(editable = true))
	gler.set_document_part(ui, part, box)
	gler.focus(ui, part)
	html := ""
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Key && ev.command == .Paste do html = gler.clipboard_html(ui)
	testing.expect_value(t, html, "<i>a</i>")
	testing.expect(t, strings.contains(gler.run_failure(ui), "clip.txt:3: clipboard html x: usage: clipboard | "), gler.run_failure(ui))
}
