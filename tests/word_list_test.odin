package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import "../skald/words"

// Text of scripts written without spaces breaks between the words of the lists
// an app adds (skald/word_list.odin). What is expected is what ICU 76 gives.

// The lines of `text` in a box that fits none of its words, joined by "|".
@(private = "file")
cut :: proc(ui: ^sk.UI, text: string) -> string {
	n := sk.mount(ui, sk.text(text, class = "narrow"))
	defer sk.remove(ui, n)
	sk.update(ui)
	b := strings.builder_make(context.temp_allocator)
	last := -1
	r := sk.rect(ui, n)
	for y := r.y + 10; y < r.y + r.h; y += 20 {
		sk.pointer_down(ui, {r.x + 0.1, y})
		sk.pointer_up(ui, {r.x + 0.1, y})
		_, at := sk.selection(ui, n)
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
	defer sk.destroy(ui)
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
	sk.add_stylesheet(ui, "keep.css", ".narrow { word-break: keep-all }")
	testing.expect_value(t, cut(ui, "ภาษาไทยเป็นภาษา"), "ภาษา|ไทย|เป็น|ภาษา")
	// An app's own words join them.
	testing.expect_value(t, sk.add_word_list(ui, "ซซซซฟฟฟ\r\nแซ่บ\n\n"), "")
	testing.expect_value(t, cut(ui, "แซ่บซซซซฟฟฟไทย"), "แซ่บ|ซซซซฟฟฟ|ไทย")
	for bad in ([]string{"", "\n", "word", "ไทย\nລາວ"}) do testing.expect(t, sk.add_word_list(ui, bad) != "")
}

@(test)
word_moves_know_the_words_of_a_list :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	testing.expect_value(t, words.thai(ui), "")
	TEXT :: "ภาษาไทยเป็น abc"
	n := sk.mount(ui, sk.input(TEXT))
	at :: proc(ui: ^sk.UI, n: sk.Node, key: sk.Key) -> string {
		sk.key_down(ui, key, {.Alt when ODIN_OS == .Darwin else .Ctrl})
		_, caret := sk.selection(ui, n)
		return sk.get_text(ui, n)[:caret]
	}
	sk.focus(ui, n)
	sk.key_down(ui, .Home)
	for want in ([]string{"ภาษา", "ภาษาไทย", "ภาษาไทยเป็น", TEXT}) do testing.expect_value(t, at(ui, n, .Right), want)
	for want in ([]string{"ภาษาไทยเป็น ", "ภาษาไทย", "ภาษา", ""}) do testing.expect_value(t, at(ui, n, .Left), want)
	r := sk.rect(ui, n)
	sk.pointer_down(ui, {r.x + 15, r.y + r.h / 2}, 2)
	sk.pointer_up(ui, {r.x + 15, r.y + r.h / 2})
	from, to := sk.selection(ui, n)
	testing.expect_value(t, sk.get_text(ui, n)[from:to], "ภาษา")
}

// A double click takes the word under it, up to the word's very edge, where the
// nearest caret is already the next one's.
@(test)
double_clicks_take_the_word_under_them :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	testing.expect_value(t, words.thai(ui), "")
	n := sk.mount(ui, sk.input("ภาษาไทยเป็นภาษา"))
	sk.update(ui)
	r := sk.rect(ui, n)
	press :: proc(ui: ^sk.UI, n: sk.Node, x, y: f32, clicks: int) -> (from, to: int) {
		sk.pointer_down(ui, {x, y}, clicks)
		sk.pointer_up(ui, {x, y})
		return sk.selection(ui, n)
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
