package gler

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// Formatted text on the clipboard. Browsers, mail and office programs put what is copied
// there twice: as text (`clipboard`, edit.odin) and as HTML, with its links, lists and tables.

// The HTML of what is on the clipboard, "" when it has none; temp-allocated. It is as the
// other program wrote it, and that may be anything: a whole document or a piece of one, with
// tags that are not closed, scripts and styles. Gler's own fields paste the text; an app
// that takes formatting in reads this when a paste comes to it (set_document_part). In a browser
// it is the paste event's, as with `clipboard`.
@(require_results)
clipboard_html :: proc(ui: ^UI) -> string {
	html := window_clipboard_html() if is_window_open(ui) else ui.main.clip_html
	return html if utf8.valid_string(html) else ""
}

// The clipboard without a window holds `text`, and `html` as what it looks like.
@(private)
clipboard_take_html :: proc(ui: ^UI, text, html: string) {
	set_clipboard(ui, text) // (its HTML goes)
	ui.main.clip_html = clone(html, ui.main.allocator)
}

// What Windows has as "HTML Format": lines that say at which bytes the document and the
// copied part of it start and end, and the document. The copied part, "" when the lines make no sense.
@(private)
windows_html :: proc(data: string) -> string {
	at :: proc(data, name: string) -> int {
		k := strings.index(data, name)
		if k < 0 do return -1
		line := data[k + len(name):]
		if end := strings.index_any(line, "\r\n"); end >= 0 do line = line[:end]
		return strconv.parse_int(strings.trim_space(line), 10) or_else -1
	}
	head := data
	if k := strings.index_byte(data, '<'); k >= 0 do head = data[:k] // (the page may hold the same words)
	from, to := at(head, "StartFragment:"), at(head, "EndFragment:")
	if from < 0 || to < 0 do from, to = at(head, "StartHTML:"), at(head, "EndHTML:")
	if from < 0 || to < from || to > len(data) do return ""
	return data[from:to]
}
