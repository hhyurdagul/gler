package skald

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Hyphenation (`hyphens`): soft hyphens (U+00AD) are break opportunities
// with `manual` and `auto`; `auto` adds the points Liang's algorithm finds
// with the US English TeX patterns (assets/hyphen, the only language
// bundled) in words of ASCII letters. A line broken at either shows a
// hyphen at its end (wrap.odin, paint.odin).

@(private)
HYPH_PATTERNS := #load("../assets/hyphen/hyph-en-us.pat.txt", string)
@(private)
HYPH_EXCEPTIONS := #load("../assets/hyphen/hyph-en-us.hyp.txt", string)

// The patterns' own limits: no hyphen before 2 letters or after the last 3.
@(private)
HYPH_LEFT :: 2
@(private)
HYPH_RIGHT :: 3

@(private)
SOFT_HYPHEN :: "\u00AD"

// Built on first use (`hyphens: auto`). Keys and values slice `letters` and
// `values`.
@(private)
Hyphenator :: struct {
	ready:      bool,
	patterns:   map[string][]u8, // ".ach" -> [0 0 0 0 4]: the value before each letter and after the last
	exceptions: map[string][]u8, // "associate" -> 1 where a hyphen goes before that letter
	longest:    int,
	letters:    []u8,
	values:     []u8,
}

@(private)
hyphenator :: proc(ui: ^UI) -> ^Hyphenator {
	h := &ui.hyphenator
	if h.ready do return h
	h.ready = true
	h.patterns = make(map[string][]u8, 5000, ui.allocator)
	h.exceptions = make(map[string][]u8, 16, ui.allocator)
	h.letters = make([]u8, len(HYPH_PATTERNS) + len(HYPH_EXCEPTIONS), ui.allocator)
	h.values = make([]u8, 2 * (len(HYPH_PATTERNS) + len(HYPH_EXCEPTIONS)), ui.allocator)
	nl, nv := 0, 0
	rest := HYPH_PATTERNS
	for tok in strings.fields_iterator(&rest) {
		l0, v0 := nl, nv
		h.values[nv] = 0
		nv += 1
		for ch in transmute([]u8)tok {
			if ch >= '0' && ch <= '9' {
				h.values[nv - 1] = ch - '0'
			} else {
				h.letters[nl] = ch
				nl += 1
				h.values[nv] = 0
				nv += 1
			}
		}
		key := string(h.letters[l0:nl])
		h.patterns[key] = h.values[v0:nv]
		h.longest = max(h.longest, len(key))
	}
	rest = HYPH_EXCEPTIONS
	for tok in strings.fields_iterator(&rest) {
		l0, v0 := nl, nv
		for ch in transmute([]u8)tok {
			if ch == '-' {
				h.values[nv - 1] = 1 // before the next letter (stored at its slot below)
				continue
			}
			h.letters[nl] = ch
			nl += 1
			h.values[nv] = 0
			nv += 1
		}
		// Shift: a '-' marked the previous letter's slot; it belongs to the next.
		vals := h.values[v0:nv]
		for k := len(vals) - 1; k > 0; k -= 1 do vals[k] = vals[k - 1]
		if len(vals) > 0 do vals[0] = 0
		h.exceptions[string(h.letters[l0:nl])] = vals
	}
	return h
}

@(private)
hyphenator_destroy :: proc(ui: ^UI) {
	h := &ui.hyphenator
	if !h.ready do return
	delete(h.patterns)
	delete(h.exceptions)
	delete(h.letters, ui.allocator)
	delete(h.values, ui.allocator)
}

// Marks in `out` (indexed by byte offset into `word`, a run of ASCII
// letters) where a hyphen may break it.
@(private)
hyphenate_word :: proc(h: ^Hyphenator, word: string, out: []bool) {
	n := len(word)
	if n < HYPH_LEFT + HYPH_RIGHT do return
	w := make([]u8, n + 2, context.temp_allocator)
	w[0], w[n + 1] = '.', '.'
	for k in 0 ..< n {
		ch := word[k]
		w[k + 1] = ch + 32 if ch >= 'A' && ch <= 'Z' else ch
	}
	if ex, ok := h.exceptions[string(w[1:n + 1])]; ok {
		for k in HYPH_LEFT ..= n - HYPH_RIGHT do if ex[k] != 0 do out[k] = true
		return
	}
	points := make([]u8, n + 3, context.temp_allocator)
	for i in 0 ..< len(w) {
		for j in i + 1 ..= min(len(w), i + h.longest) {
			pat, ok := h.patterns[string(w[i:j])]
			if !ok do continue
			for v, k in pat do points[i + k] = max(points[i + k], v)
		}
	}
	// points[k + 1] is the value before word[k].
	for k in HYPH_LEFT ..= n - HYPH_RIGHT do if points[k + 1] % 2 == 1 do out[k] = true
}

// Byte offsets of `text` where a hyphenating break may go (`len(text) + 1`
// values): after each soft hyphen, and with `auto` inside words.
@(private)
hyphen_points :: proc(ui: ^UI, text: string, mode: Hyphens) -> []bool {
	out := make([]bool, len(text) + 1, context.temp_allocator)
	if mode == .None do return out
	for p := strings.index(text, SOFT_HYPHEN); p >= 0; {
		out[p + len(SOFT_HYPHEN)] = true
		next := strings.index(text[p + len(SOFT_HYPHEN):], SOFT_HYPHEN)
		p = -1 if next < 0 else p + len(SOFT_HYPHEN) + next
	}
	if mode != .Auto do return out
	h := hyphenator(ui)
	is_letter :: proc(ch: u8) -> bool {return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')}
	k := 0
	for k < len(text) {
		if !is_letter(text[k]) {
			k += 1
			continue
		}
		start := k
		for k < len(text) && is_letter(text[k]) do k += 1
		// A word next to other letters (accented, a combining mark, a soft
		// hyphen) is left alone: it is not all ASCII, or its author placed
		// the breaks. Punctuation (a curly quote, a dash, an ellipsis) or a
		// no-break space next to it does not make it another word.
		part_of_word :: proc(r: rune) -> bool {
			return r == 0xAD || unicode.is_letter(r) || unicode.is_combining(r)
		}
		if start > 0 {
			r, _ := utf8.decode_last_rune_in_string(text[:start])
			if r >= 0x80 && part_of_word(r) do continue
		}
		if k < len(text) && text[k] >= 0x80 {
			r, _ := utf8.decode_rune_in_string(text[k:])
			if part_of_word(r) do continue
		}
		hyphenate_word(h, text[start:k], out[start:k + 1])
	}
	return out
}

// The hyphen a line broken by hyphenation ends in: U+2010 when the face has
// it, else '-'.
@(private)
hyphen_text :: proc(face: ^Font_Face) -> string {
	return "\u2010" if face_covers(face, 0x2010) else "-"
}
