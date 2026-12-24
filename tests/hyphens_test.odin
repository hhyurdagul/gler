package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import hyphen "../skald/hyphen"
import raster "../skald/raster"

// Soft hyphens: invisible and zero-width unless a line breaks there
// (hyphens: manual, the initial value), when the line ends in a hyphen;
// hyphens: none never breaks there; auto adds the patterns' points.
@(test)
hyphens_break_words_with_a_hyphen :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000 }
.max { display: grid; grid-template-columns: max-content }
.min { display: grid; grid-template-columns: min-content }
.narrow { width: 70px }
#none { hyphens: none }
#auto_min, #auto_narrow { hyphens: auto }
`, {500, 400})
	defer sk.destroy(ui)
	SHY :: "extra\u00ADordinary"
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "max", children = {sk.text(SHY, id = "shy_w")}),
		sk.col(class = "max", children = {sk.text("extraordinary", id = "plain_w")}),
		sk.text(SHY, id = "manual", class = "narrow"),
		sk.text(SHY, id = "none", class = "narrow"),
		sk.col(class = "max", children = {sk.text("extra\u2010", id = "head")}),
		sk.col(class = "min", children = {sk.text("hyphenation", id = "auto_min")}),
		sk.col(class = "min", children = {sk.text("hyphenation", id = "manual_min")}),
		sk.text("Characteristically", id = "auto_narrow", class = "narrow"),
	}))
	sk.update(ui)
	r :: proc(ui: ^sk.UI, id: string) -> sk.Rect {return sk.rect(ui, sk.find(ui, id))}
	testing.expect_value(t, r(ui, "shy_w").w, r(ui, "plain_w").w)
	testing.expect_value(t, r(ui, "manual").h, 40)
	testing.expect_value(t, r(ui, "none").h, 20)
	testing.expectf(t, r(ui, "auto_min").w < r(ui, "manual_min").w / 2, "auto hyphenation shrinks min-content: %v of %v", r(ui, "auto_min").w, r(ui, "manual_min").w)
	testing.expectf(t, r(ui, "auto_narrow").h >= 40, "a long word hyphenates over lines: %v", r(ui, "auto_narrow").h)

	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	// The first line of #manual shows "extra" and a hyphen: its ink ends
	// where "extra‐" (U+2010) ends, its second line starts "ordinary".
	ink_end :: proc(c: ^raster.Canvas, x0, y0, w: int) -> int {
		last := -1
		for x in x0 ..< x0 + w do for y in y0 ..< y0 + 20 do if raster.pixel(c, x, y).r < 128 {
			last = x
			break
		}
		return last
	}
	manual, head := r(ui, "manual"), r(ui, "head")
	testing.expect_value(t, ink_end(&c, int(manual.x), int(manual.y), 70) - int(manual.x), ink_end(&c, int(head.x), int(head.y), 70) - int(head.x))
	// A hyphenated line fits its box.
	narrow := r(ui, "auto_narrow")
	testing.expectf(t, ink_end(&c, int(narrow.x), int(narrow.y), 120) < int(narrow.x) + 70, "hyphenated line within 70px")
}

// A right-to-left line broken at a hyphen shows the hyphen at its left:
// the selection highlight and hit testing follow the glyphs as painted.
@(test)
hyphens_right_to_left_selection :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff }
#t { width: 60px; direction: rtl; font-size: 16px; line-height: 20px; color: #000000; user-select: text }
#t::selection { background-color: #00ff00 }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("extra\u00ADordinary", id = "t")}))
	node := sk.find(ui, "t")
	sk.update(ui)
	r := sk.rect(ui, node)
	// A click makes the node the selection's, then select "extra".
	sk.pointer_down(ui, {r.x + 5, r.y + 5})
	sk.pointer_up(ui, {r.x + 5, r.y + 5})
	sk.set_selection(ui, node, 0, 5)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	ink0, ink1, hl0, hl1 := -1, -1, -1, -1
	for x in int(r.x) ..< int(r.x + r.w) + 10 do for y in int(r.y) ..< int(r.y) + 20 {
		p := raster.pixel(&c, x, y)
		if p.r < 100 && p.b < 100 && p.g < 100 {
			if ink0 < 0 do ink0 = x
			ink1 = x
		}
		if p.g > 200 && p.r < 100 {
			if hl0 < 0 do hl0 = x
			hl1 = x
		}
	}
	// "extra" ends at the right of the line; the hyphen (left) is not selected.
	testing.expectf(t, hl1 >= ink1 - 1 && hl0 > ink0 + 3, "highlight %d..%d, ink %d..%d", hl0, hl1, ink0, ink1)
	// A click just right of "e" (about 9 px wide) lands after it.
	sk.pointer_down(ui, {f32(hl0) + 10, r.y + 10})
	sk.pointer_up(ui, {f32(hl0) + 10, r.y + 10})
	_, caret := sk.selection(ui, node)
	testing.expect_value(t, caret, 1)
}

// A word beside punctuation that is not a letter (curly quotes, an ellipsis)
// or a no-break space is still a word of ASCII letters: it hyphenates. One
// beside an accented letter is left alone.
@(test)
hyphens_auto_works_beside_curly_punctuation :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000 }
.min { display: grid; grid-template-columns: min-content }
.auto { hyphens: auto }
`, {500, 400})
	defer sk.destroy(ui)
	words := [?]string{"hyphenation", "\u201Chyphenation\u201D", "hyphenation\u2026", "\u00A0hyphenation", "hyphenation\u00E9"}
	kids := make([dynamic]sk.Desc, context.temp_allocator)
	for w, k in words {
		append(&kids, sk.col(class = "min", children = {sk.text(w, id = fmt.tprintf("m%d", k))}))
		append(&kids, sk.col(class = "min auto", children = {sk.text(w, id = fmt.tprintf("a%d", k))}))
	}
	sk.mount(ui, sk.col(id = "root", children = kids[:]))
	sk.update(ui)
	for w, k in words {
		manual := sk.rect(ui, sk.find(ui, fmt.tprintf("m%d", k))).w
		auto := sk.rect(ui, sk.find(ui, fmt.tprintf("a%d", k))).w
		if k == 4 {
			testing.expectf(t, auto == manual, "%q beside an accented letter is left alone: %v of %v", w, auto, manual)
		} else {
			testing.expectf(t, auto < manual * 0.6, "%q hyphenates: min-content %v of %v", w, auto, manual)
		}
	}
}

// `text` with a '-' at each of `points` (byte offsets).
@(private = "file")
with_hyphens :: proc(text: string, points: []int) -> string {
	out := make([dynamic]u8, context.temp_allocator)
	prev := 0
	for p in points {
		append(&out, text[prev:p])
		append(&out, '-')
		prev = p
	}
	append(&out, text[prev:])
	return string(out[:])
}

// The languages of skald/hyphen break words as their dictionaries (and TeX,
// with the same hyph-utf8 patterns) do: German, French (its apostrophes
// inside words), Spanish and Turkish (İ and I lowercase as Turkish has it)
// with left and right minimums of 2. US English is there without adding
// it; a language without patterns gets soft hyphens alone; a variant tag
// takes its language's patterns, and a language added twice keeps the
// last patterns.
@(test)
hyphens_languages_from_hyph_utf8 :: proc(t: ^testing.T) {
	ui := new_ui("")
	defer sk.destroy(ui)
	testing.expect(t, hyphen.german(ui) == "", "German patterns")
	testing.expect(t, hyphen.french(ui) == "", "French patterns")
	testing.expect(t, hyphen.spanish(ui) == "", "Spanish patterns")
	testing.expect(t, hyphen.turkish(ui) == "", "Turkish patterns")
	cases := [?][3]string {
		{"de", "Silbentrennung", "Sil-ben-tren-nung"},
		{"de", "Donaudampfschifffahrt", "Do-nau-dampf-schiff-fahrt"},
		{"de-AT", "Straße", "Stra-ße"},
		{"DE", "Grundstücksverkehrsgenehmigungszuständigkeitsübertragungsverordnung", "Grund-stücks-ver-kehrs-ge-neh-mi-gungs-zu-stän-dig-keits-über-tra-gungs-ver-ord-nung"},
		{"fr", "hyphénation", "hy-phé-na-tion"},
		{"fr", "anticonstitutionnellement", "an-ti-cons-ti-tu-tion-nel-le-ment"},
		{"fr", "aujourd\u2019hui", "au-jour-d\u2019hui"},
		{"fr-CA", "l'homme", "l'homme"},
		{"es", "murciélago dirección", "mur-cié-la-go di-rec-ción"},
		{"tr", "İstanbul", "İs-tan-bul"},
		{"tr", "KİTAPLIK kitaplık", "Kİ-TAP-LIK ki-tap-lık"},
		{"", "hyphenation", "hy-phen-ation"},
		{"en-GB", "hyphenation", "hy-phen-ation"},
		{"ja", "hyphenation extra\u00ADordinary", "hyphenation extra\u00AD-ordinary"},
		{"de", "Silbentrennung naïve 3D-Druck", "Sil-ben-tren-nung naï-ve 3D-Druck"},
	}
	for c in cases {
		got := with_hyphens(c[1], sk.hyphenate(ui, c[1], c[0], context.temp_allocator))
		testing.expectf(t, got == c[2], "%s %q: got %q, want %q", c[0], c[1], got, c[2])
	}
	// Patterns of another form are refused; adding again replaces.
	testing.expect(t, sk.add_hyphenation(ui, "xx", "") != "", "no patterns")
	testing.expect(t, sk.add_hyphenation(ui, "", "a1b") != "", "no tag")
	testing.expect(t, sk.add_hyphenation(ui, "de", "b e g i l r s t u 1n") == "", "German again, a break before each n")
	testing.expect_value(t, with_hyphens("Silbentrennung", sk.hyphenate(ui, "Silbentrennung", "de", context.temp_allocator)), "Silbe-ntre-n-nu-ng")
	// A word with a letter the patterns lack is left alone.
	testing.expect_value(t, with_hyphens("Silbentrennungk", sk.hyphenate(ui, "Silbentrennungk", "de", context.temp_allocator)), "Silbentrennungk")
}

// hyphens: auto takes the patterns of the text's language: its own `lang`,
// else its nearest ancestor's, the root's being the document's; text in a
// language without patterns is not hyphenated. Changing a language lays
// out again.
@(test)
hyphens_auto_follows_lang :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; hyphens: auto }
.min { display: grid; grid-template-columns: min-content }
`, {500, 400})
	defer sk.destroy(ui)
	_ = hyphen.german(ui)
	WORD :: "Donaudampfschifffahrt"
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "min", children = {sk.text(WORD, id = "doc")}),
		sk.col(class = "min", lang = "ja", children = {sk.text(WORD, id = "ja")}),
		sk.col(class = "min", lang = "ja", children = {sk.text(WORD, id = "own", lang = "de-CH")}),
		sk.col(class = "min", children = {sk.text("Do\u2010nau\u2010dampf\u2010schiff\u2010fahrt", id = "pieces")}),
	}))
	sk.update(ui)
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	whole := w(ui, "ja")
	testing.expectf(t, w(ui, "own") < whole * 0.4, "its own lang (de-CH: de) hyphenates it: %v of %v", w(ui, "own"), whole)
	// The widest German piece is "schiff" with its hyphen (the min-content
	// of the word written with hyphens, whose hyphens are breaks too).
	testing.expectf(t, abs(w(ui, "own") - w(ui, "pieces")) < 1, "German pieces: %v, written out %v", w(ui, "own"), w(ui, "pieces"))
	doc_en := w(ui, "doc")
	sk.set_lang(ui, sk.root(ui), "de")
	sk.update(ui)
	testing.expectf(t, abs(w(ui, "doc") - w(ui, "pieces")) < 1, "the document's lang: %v, want %v (as en-us: %v)", w(ui, "doc"), w(ui, "pieces"), doc_en)
	testing.expect_value(t, w(ui, "ja"), whole) // its own column's lang still holds
	testing.expect_value(t, sk.get_lang(ui, sk.root(ui)), "de")
	sk.set_lang(ui, sk.find(ui, "own"), "")
	sk.update(ui)
	testing.expect_value(t, w(ui, "own"), whole) // its column's: ja
}

// A span with a language of its own hyphenates its words by that
// language's patterns, as CSS takes each element's; the rest of its
// paragraph keeps the paragraph's.
@(test)
hyphens_auto_follows_a_spans_lang :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; hyphens: auto }
.min { display: grid; grid-template-columns: min-content }
`, {500, 400})
	defer sk.destroy(ui)
	_ = hyphen.german(ui)
	WORD :: "Donaudampfschifffahrt"
	sk.mount(ui, sk.col(id = "root", lang = "ja", children = {
		sk.col(class = "min", children = {sk.para(id = "de", children = {sk.span("x "), sk.span(WORD, lang = "de")})}),
		sk.col(class = "min", children = {sk.para(id = "ja", children = {sk.span("x "), sk.span(WORD)})}),
		sk.col(class = "min", children = {sk.text("Do\u2010nau\u2010dampf\u2010schiff\u2010fahrt", id = "pieces")}),
		sk.col(class = "min", lang = "de", children = {sk.para(id = "mixed", children = {sk.span(WORD, lang = "ja"), sk.span(" Silbentrennung")})}),
	}))
	sk.update(ui)
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	testing.expectf(t, abs(w(ui, "de") - w(ui, "pieces")) < 1, "the span's German: %v, written out %v", w(ui, "de"), w(ui, "pieces"))
	testing.expectf(t, w(ui, "ja") > w(ui, "pieces") * 2, "the paragraph's Japanese: no hyphens (%v)", w(ui, "ja"))
	// The Japanese span is whole, wider than the German word's pieces.
	testing.expectf(t, abs(w(ui, "mixed") - w(ui, "ja")) < 1, "a Japanese span in German text stays whole: %v of %v", w(ui, "mixed"), w(ui, "ja"))
	// Its lang changed: laid out again.
	span, _ := sk.last_child(ui, sk.find(ui, "de"))
	sk.set_lang(ui, span, "")
	sk.update(ui)
	testing.expect_value(t, w(ui, "de"), w(ui, "ja"))
}
