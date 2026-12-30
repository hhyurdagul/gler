package gler

import "core:fmt"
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

// Puts `text` on the clipboard as `set_clipboard` does, and `html` with it as what that looks
// like: mail, office programs and browsers take the HTML, fields of text take the text. `html` is
// a piece of a document ("<p>One <b>two</b></p>"), UTF-8. On phones the text goes alone.
set_clipboard_html :: proc(ui: ^UI, text, html: string) {
	if html == "" || !is_window_open(ui) {
		next := clone(html, ui.main.allocator) if html != "" else "" // (it may be what goes)
		set_clipboard(ui, text)
		ui.main.clip_html = next // (that took the last one away)
		return
	}
	record_clipboard(ui, text)
	rich_clip_clear(ui)
	window_clipboard_set_html(text, html)
}

// What Windows has as "HTML Format": lines that say at which bytes the document and the
// copied part of it start and end, and the document. The copied part, "" when the lines make
// no sense: they are another program's, and may say anything.
// Internal: may change in any release.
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
	if from < len(head) || to < from || to > len(data) do return "" // (the lines themselves are no part of it)
	return data[from:to]
}

// The same the other way: `html` as Windows wants it; temp-allocated.
// Internal: may change in any release.
windows_html_of :: proc(html: string) -> string {
	HEAD :: "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n"
	OPEN, CLOSE :: "<html><body><!--StartFragment-->", "<!--EndFragment--></body></html>"
	size := len(fmt.tprintf(HEAD, 0, 0, 0, 0))
	from := size + len(OPEN)
	to := from + len(html)
	return strings.concatenate({fmt.tprintf(HEAD, size, to + len(CLOSE), from, to), OPEN, html, CLOSE}, context.temp_allocator)
}
