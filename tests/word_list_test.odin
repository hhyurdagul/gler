package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import "../gler/words"

// Text of scripts written without spaces breaks between the words of the lists
// an app adds (gler/word_list.odin). What is expected is what ICU 76 gives.

// The lines of `text` in a box that fits none of its words, joined by "|".
@(private = "file")
cut :: proc(ui: ^gler.UI, text: string) -> string {
	n := gler.mount(ui, gler.text(text, class = "narrow"))
	defer gler.remove(ui, n)
	gler.update(ui)
	b := strings.builder_make(context.temp_allocator)
	last := -1
	r := gler.rect(ui, n)
	for y := r.y + 10; y < r.y + r.h; y += 20 {
		gler.pointer_down(ui, {r.x + 0.1, y})
		gler.pointer_up(ui, {r.x + 0.1, y})
		_, at := gler.selection(ui, n)
		if at <= last do continue
		if last >= 0 {
			strings.write_string(&b, strings.trim_right_space(text[last:at]))
			strings.write_byte(&b, '|')
		}
		last = at
	}
	strings.write_string(&b, text[max(last, 0):])
	return strings.to_string(b)
}

@(test)
text_without_spaces_breaks_between_words :: proc(t: ^testing.T) {
	ui := new_ui(".narrow { font-size: 16px; line-height: 20px; width: 1px; overflow-wrap: normal; align-self: flex-start }", {900, 900})
	defer gler.destroy(ui)
	THAI :: "ภาษาไทยเป็นภาษาที่มีระดับเสียง"
	testing.expect_value(t, cut(ui, THAI), THAI)
	testing.expect_value(t, words.thai(ui), "")
	testing.expect_value(t, words.lao(ui), "")
	testing.expect_value(t, words.khmer(ui), "")
	testing.expect_value(t, words.myanmar(ui), "")
	for want in ([]string {
		"ภาษา|ไทย|เป็น|ภาษา|ที่|มี|ระดับ|เสียง",
		"ต่างๆ|นานา|ประเทศ|กรุงเทพฯ|เป็น|เมือง|หลวง", // a word said twice, and one cut short
		"ab(ภาษา|ไทย)cd",
		"แซ่|บซซซซฟฟฟ|ไทย", // in no list
		"ພາສາ|ລາວ|ເປັນ|ພາສາ|ທາງການ",
		"ភាសាខ្មែរ|ជា|ភាសាផ្លូវការ",
		"မြန်မာဘာသာ|စကား|သည်|ရုံးသုံးဘာသာ",
	}) {
		text, _ := strings.remove_all(want, "|", context.temp_allocator)
		testing.expect_value(t, cut(ui, text), want)
	}
	// `keep-all` keeps words whole, and these are words.
	gler.add_stylesheet(ui, "keep.css", ".narrow { word-break: keep-all }")
	testing.expect_value(t, cut(ui, "ภาษาไทยเป็นภาษา"), "ภาษา|ไทย|เป็น|ภาษา")
	// An app's own words join them.
	testing.expect_value(t, gler.add_word_list(ui, "ซซซซฟฟฟ\r\nแซ่บ\n\n"), "")
	testing.expect_value(t, cut(ui, "แซ่บซซซซฟฟฟไทย"), "แซ่บ|ซซซซฟฟฟ|ไทย")
	for bad in ([]string{"", "\n", "word", "ไทย\nລາວ"}) do testing.expect(t, gler.add_word_list(ui, bad) != "")
}

@(test)
word_moves_know_the_words_of_a_list :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	testing.expect_value(t, words.thai(ui), "")
	TEXT :: "ภาษาไทยเป็น abc"
	n := gler.mount(ui, gler.input(TEXT))
	at :: proc(ui: ^gler.UI, n: gler.Node, key: gler.Key) -> string {
		gler.key_down(ui, key, {.Alt when ODIN_OS == .Darwin else .Ctrl})
		_, caret := gler.selection(ui, n)
		return gler.get_text(ui, n)[:caret]
	}
	gler.focus(ui, n)
	gler.key_down(ui, .Home)
	for want in ([]string{"ภาษา", "ภาษาไทย", "ภาษาไทยเป็น", TEXT}) do testing.expect_value(t, at(ui, n, .Right), want)
	for want in ([]string{"ภาษาไทยเป็น ", "ภาษาไทย", "ภาษา", ""}) do testing.expect_value(t, at(ui, n, .Left), want)
	r := gler.rect(ui, n)
	gler.pointer_down(ui, {r.x + 15, r.y + r.h / 2}, clicks = 2)
	gler.pointer_up(ui, {r.x + 15, r.y + r.h / 2})
	from, to := gler.selection(ui, n)
	testing.expect_value(t, gler.get_text(ui, n)[from:to], "ภาษา")
}

// A double click takes the word under it, up to the word's very edge, where the
// nearest caret is already the next one's.
@(test)
double_clicks_take_the_word_under_them :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	testing.expect_value(t, words.thai(ui), "")
	n := gler.mount(ui, gler.input("ภาษาไทยเป็นภาษา"))
	gler.update(ui)
	r := gler.rect(ui, n)
	press :: proc(ui: ^gler.UI, n: gler.Node, x, y: f32, clicks: int) -> (from, to: int) {
		gler.pointer_down(ui, {x, y}, clicks = clicks)
		gler.pointer_up(ui, {x, y})
		return gler.selection(ui, n)
	}
	was_from, was_to := -1, -1
	seen := 0
	for x := r.x + 12; x < r.x + 100; x += 1 {
		from, to := press(ui, n, x, r.y + r.h / 2, 2)
		if from != was_from && was_to >= 0 {
			_, before := press(ui, n, x - 1, r.y + r.h / 2, 1)
			_, after := press(ui, n, x, r.y + r.h / 2, 1)
			testing.expectf(t, before == from && after == from && was_to == from, "at %v the word is %d-%d after %d-%d, with carets at %d and %d", x, from, to, was_from, was_to, before, after)
			seen += 1
		}
		was_from, was_to = from, to
	}
	testing.expect(t, seen >= 2)
}
