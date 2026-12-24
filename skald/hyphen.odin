package skald

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:unicode"
import "core:unicode/utf8"

// Hyphenation (`hyphens`): soft hyphens (U+00AD) are break opportunities
// with `manual` and `auto`; `auto` adds the points Liang's algorithm finds
// with the TeX patterns of the text's language (`lang`, from the node or
// its nearest ancestor that has one: the root's is the document's). US
// English is bundled (assets/hyphen) and used where no language is given or
// it is English; the app adds others (`add_hyphenation`, or the
// `skald/hyphen` package's German, French, Spanish and Turkish), and text
// in a language without patterns gets no `auto` points. A line broken at
// either shows a hyphen at its end (wrap.odin, paint_text.odin).

@(private)
HYPH_PATTERNS := #load("../assets/hyphen/hyph-en-us.pat.txt", string)
@(private)
HYPH_EXCEPTIONS := #load("../assets/hyphen/hyph-en-us.hyp.txt", string)

@(private)
SOFT_HYPHEN :: "\u00AD"

// Symbols a trie can have (a word's characters and '.' for its ends): the
// bits of a node's mask below its point count.
@(private)
HYPH_MAX_SYMBOLS :: 58
@(private)
HYPH_NONE :: 255 // no symbol: a character the patterns do not have

// Patterns as a trie. A node's children are consecutive from `first`, one
// per bit of its mask, in symbol order; a node that ends a pattern holds
// the pattern's nonzero values in `points` from `at`.
@(private)
Hyph_Node :: struct {
	mask:  u64, // bit k: a child for symbol k; from bit HYPH_MAX_SYMBOLS on, how many points the node has
	first: u32, // the first child
	at:    u32, // the first point
}

// A pattern's value `value` before its letter at `pos` (its length: after
// the last).
@(private)
Hyph_Point :: struct {
	pos, value: u8,
}

// The compact layout of a trie of a small alphabet (Latin letters alone:
// US English), 8 bytes a node and 1 a point: at most HYPH_SMALL_SYMBOLS
// symbols, 65,536 nodes and points, patterns of at most 15 letters and 31
// values. A point is its position << 4 | its value.
@(private)
HYPH_SMALL_SYMBOLS :: 27
@(private)
Hyph_Small_Node :: struct {
	mask:  u32, // bit k: a child for symbol k; from bit HYPH_SMALL_SYMBOLS on, how many points the node has
	first: u16,
	at:    u16,
}

// A trie is in one of the two layouts: `small` and `small_points`, else
// `nodes` and `points`.
@(private)
Hyph_Trie :: struct {
	nodes:        []Hyph_Node,
	points:       []Hyph_Point,
	small:        []Hyph_Small_Node,
	small_points: []u8,
	ascii:       [128]u8, // an ASCII character's symbol, HYPH_NONE for none
	others:      []rune,  // the other characters of the patterns, sorted: symbols from `first_other` on
	first_other: u8,
	dot:         u8,      // the symbol of '.', a word's ends
	exceptions:  string,  // words with hyphens at their breaks, separated by white space
	left, right: u8,      // no break before `left` letters or after the last `right`
	turkic:      bool,    // I lowercases to ı and İ to i (Turkish, Azerbaijani)
}

// A language the app added (add_hyphenation): its tag, lowercase.
@(private)
Hyph_Lang :: struct {
	tag:  string,
	trie: Hyph_Trie,
}

// How a text hyphenates: its `hyphens`, and for `auto` the patterns of its
// language (hyph_lang: HYPH_EN_US, an added language's index + 1, or
// HYPH_NO_LANG).
@(private)
Hyph :: struct {
	mode: Hyphens,
	lang: i32,
}
@(private)
HYPH_EN_US :: 0
@(private)
HYPH_NO_LANG :: -1
@(private)
HYPH_INHERIT :: -2 // a run in its paragraph's language (Text_Run.lang)

// The US English trie, which every UI shares: built from HYPH_PATTERNS on
// the first `hyphens: auto` in English of the process, once (UIs run on
// several threads), in memory never freed, and only read after.
@(private = "file")
hyph_en_us: Hyph_Trie
@(private = "file")
hyph_once: sync.Once

// The shared US English trie, built on first use (en-us: no break before 2
// letters or after the last 3).
@(private)
hyph_patterns :: proc() -> ^Hyph_Trie {
	sync.once_do(&hyph_once, proc() {
		ok := hyph_build(&hyph_en_us, HYPH_PATTERNS, HYPH_EXCEPTIONS, 2, 3, false, runtime.heap_allocator())
		assert(ok, "skald: the bundled hyphenation patterns build")
	})
	return &hyph_en_us
}

// Adds the TeX hyphenation patterns `patterns` (Liang's: letters with
// digits between them, '.' for a word's ends, separated by white space; the
// `.pat.txt` files of hyph-utf8) for language `lang` (a BCP 47 tag, "de"),
// with the words `exceptions` (`.hyp.txt`: words with a '-' at each break)
// and no break before `left` letters or after the last `right` (the
// patterns' hyphenmins). `hyphens: auto` uses them for text whose `lang`
// (set_lang, `Desc.lang`, the root's for the document) is `lang` or a
// variant of it ("de-CH" takes "de" when there is no "de-CH"). Turkish and
// Azerbaijani lowercase I to ı. Returns an error, adding nothing, when the
// patterns are not of that form or have more than 57 characters. Adding
// a language already there replaces it. The patterns are copied into a trie
// held by the UI; `skald/hyphen` has German, French, Spanish and Turkish.
@(require_results)
add_hyphenation :: proc(ui: ^UI, lang: string, patterns: string, exceptions := "", left := 2, right := 2) -> string {
	if lang == "" do return "no language given"
	t: Hyph_Trie
	tag := strings.to_lower(lang, ui.allocator)
	primary := tag[:strings.index_byte(tag, '-')] if strings.index_byte(tag, '-') >= 0 else tag
	if !hyph_build(&t, patterns, exceptions, clamp(left, 1, 32), clamp(right, 1, 32), primary == "tr" || primary == "az", ui.allocator) {
		delete(tag, ui.allocator)
		return "not hyphenation patterns (letters with digits between them, at most 57 characters each)"
	}
	for &l in ui.hyph_langs do if l.tag == tag {
		hyph_free(&l.trie, ui.allocator)
		delete(tag, ui.allocator)
		l.trie = t
		hyph_changed(ui)
		return ""
	}
	if ui.hyph_langs == nil do ui.hyph_langs = make([dynamic]Hyph_Lang, ui.allocator)
	append(&ui.hyph_langs, Hyph_Lang{tag, t})
	hyph_changed(ui)
	return ""
}

// Text laid out with `hyphens: auto` may break elsewhere now.
@(private = "file")
hyph_changed :: proc(ui: ^UI) {
	for _, &tb in ui.fonts.breaks do if tb.hyphens != nil {
		delete(tb.hyphens, ui.allocator)
		tb.hyphens = nil
	}
	ui.dirty += {.Layout, .Paint}
}

// Frees the languages the app added (destroy).
@(private)
hyph_free_langs :: proc(ui: ^UI) {
	for &l in ui.hyph_langs {
		hyph_free(&l.trie, ui.allocator)
		delete(l.tag, ui.allocator)
	}
	delete(ui.hyph_langs)
}

@(private = "file")
hyph_free :: proc(t: ^Hyph_Trie, allocator: runtime.Allocator) {
	delete(t.nodes, allocator)
	delete(t.points, allocator)
	delete(t.small, allocator)
	delete(t.small_points, allocator)
	delete(t.others, allocator)
	delete(t.exceptions, allocator)
}

// Sets the language of `node` and its subtree (a BCP 47 tag, "de", "fr-CA";
// "" for its parent's): `hyphens: auto` hyphenates its text by that
// language's patterns (add_hyphenation). The root's language is the
// document's. Text whose language (its own, or its nearest ancestor's) is
// unset or English uses the bundled US English patterns; one in a language
// without patterns is not hyphenated, as in browsers. A span with a
// language of its own hyphenates its words by it (its paragraph's
// `hyphens` holds), else takes its paragraph's.
set_lang :: proc(ui: ^UI, node: Node, lang: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if node_ext(ui, i).lang == lang do return
	next := clone(lang, ui.allocator) // before the old one goes: `lang` may be a slice of it
	x := make_ext(ui, i)
	delete(x.lang, ui.allocator)
	x.lang = next
	mark_layout_subtree(ui, i)
	ui.dirty += {.Paint}
}

// The language of node `i` (set_lang), "" for none.
get_lang :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	return node_ext(ui, index_of(ui, node, loc)).lang
}

// The byte offsets of `text` where `hyphens: auto` may break a line of
// text in language `lang` (as `set_lang` takes it; "" for no language: US
// English): after its soft hyphens, and inside its words where the
// language's patterns put a hyphen. In ascending order, allocated with
// `allocator`; for a language without patterns, its soft hyphens' alone.
hyphenate :: proc(ui: ^UI, text: string, lang: string, allocator := context.allocator) -> []int {
	points := hyphen_points(ui, text, {.Auto, lang_index(ui, lang)})
	out := make([dynamic]int, allocator)
	for on, p in points do if on do append(&out, p)
	return out[:]
}

// The patterns `hyphens: auto` uses for node `i`'s text: those of its
// language (its own, else its nearest ancestor's): an added language whose
// tag is it, or its primary subtag; English and no language at all take the
// bundled US English ones; HYPH_NO_LANG for other languages.
@(private)
hyph_lang :: proc(ui: ^UI, i: u32) -> i32 {
	lang: string
	for a := i; a != 0 && lang == ""; a = ui.nodes[a].parent do lang = node_ext(ui, a).lang
	return lang_index(ui, lang)
}

// hyph_lang for language tag `lang`.
@(private)
lang_index :: proc(ui: ^UI, lang: string) -> i32 {
	if lang == "" do return HYPH_EN_US
	primary := lang[:strings.index_byte(lang, '-')] if strings.index_byte(lang, '-') >= 0 else lang
	for l, k in ui.hyph_langs do if strings.equal_fold(l.tag, lang) do return i32(k + 1)
	for l, k in ui.hyph_langs do if strings.equal_fold(l.tag, primary) do return i32(k + 1)
	return HYPH_EN_US if strings.equal_fold(primary, "en") else HYPH_NO_LANG
}

// The trie of `lang` (hyph_lang), nil for none.
@(private)
hyph_trie :: proc(ui: ^UI, lang: i32) -> ^Hyph_Trie {
	if lang == HYPH_EN_US do return hyph_patterns()
	if lang <= 0 || int(lang) > len(ui.hyph_langs) do return nil
	return &ui.hyph_langs[lang - 1].trie
}

// Character `r`'s symbol in `t`, HYPH_NONE when the patterns lack it.
@(private)
hyph_symbol :: #force_inline proc(t: ^Hyph_Trie, r: rune) -> u32 {
	if r >= 0 && r < 128 do return u32(t.ascii[r])
	lo, hi := 0, len(t.others)
	for lo < hi {
		mid := (lo + hi) / 2
		if t.others[mid] < r do lo = mid + 1
		else do hi = mid
	}
	return u32(t.first_other) + u32(lo) if lo < len(t.others) && t.others[lo] == r else HYPH_NONE
}

// `r` lowercase, as the patterns are written.
@(private = "file")
hyph_lower :: #force_inline proc(t: ^Hyph_Trie, r: rune) -> rune {
	if t.turkic && (r == 'I' || r == 'İ') do return 'ı' if r == 'I' else 'i'
	if r < 128 do return r + 32 if r >= 'A' && r <= 'Z' else r
	return unicode.to_lower(r)
}

// Builds `t` from TeX patterns (hyph-utf8's form) and exceptions: first with
// each node's children as a list sorted by symbol (in temp memory), then
// laid out breadth first so that a node's children are consecutive. False
// for patterns not of that form, or of more than HYPH_MAX_SYMBOLS - 1
// characters.
@(private = "file")
hyph_build :: proc(t: ^Hyph_Trie, patterns, exceptions: string, left, right: int, turkic: bool, allocator: runtime.Allocator) -> bool {
	Temp_Node :: struct {
		child, next: i32, // the first child; the next sibling (-1: none)
		symbol:      u32,
		at:          u32, // its points
		count:       u32,
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	t^ = {left = u8(left), right = u8(right), turkic = turkic}
	// The alphabet: ASCII characters first, then the others, each in order.
	seen_ascii: [128]bool
	others := make([dynamic]rune, context.temp_allocator)
	digits := 0
	for r in patterns {
		switch {
		case r >= '0' && r <= '9':
			digits += 1
		case unicode.is_white_space(r):
		case r < 128:
			seen_ascii[r] = true
		case:
			append(&others, r)
		}
	}
	if strings.trim_space(patterns) == "" do return false
	sort_by(others[:], proc(a, b: rune) -> bool {return a < b})
	unique := 0
	for r, k in others do if k == 0 || r != others[unique - 1] {
		others[unique] = r
		unique += 1
	}
	n := 0
	for &s in t.ascii do s = HYPH_NONE
	for seen, ch in seen_ascii do if seen {
		t.ascii[ch] = u8(n)
		n += 1
	}
	if t.ascii['.'] == HYPH_NONE {
		t.ascii['.'] = u8(n) // in no pattern, a word's ends all the same
		n += 1
	}
	t.dot = t.ascii['.']
	t.first_other = u8(n)
	if n + unique > HYPH_MAX_SYMBOLS do return false
	t.others = make([]rune, unique, allocator)
	copy(t.others, others[:unique])

	nodes := make([dynamic]Temp_Node, 0, 1024, context.temp_allocator)
	append(&nodes, Temp_Node{child = -1, next = -1})
	points := make([dynamic]Hyph_Point, 0, digits, context.temp_allocator)
	rest := patterns
	for tok in strings.fields_iterator(&rest) {
		k := i32(0)
		at := len(points)
		pos := 0
		for r in tok {
			if r >= '0' && r <= '9' {
				if r != '0' do append(&points, Hyph_Point{u8(min(pos, 255)), u8(r - '0')})
				continue
			}
			pos += 1
			s := hyph_symbol(t, r)
			// The child for `s`, in its place among the sorted children.
			link := &nodes[k].child
			for link^ >= 0 && nodes[link^].symbol < s do link = &nodes[link^].next
			if link^ < 0 || nodes[link^].symbol != s {
				append(&nodes, Temp_Node{child = -1, next = link^, symbol = s})
				link = &nodes[k].child // `nodes` may have moved
				for link^ >= 0 && nodes[link^].symbol < s do link = &nodes[link^].next
				link^ = i32(len(nodes) - 1)
			}
			k = link^
		}
		if pos == 0 || pos > 255 || len(points) - at >= 1 << (64 - HYPH_MAX_SYMBOLS) {
			hyph_free(t, allocator)
			return false // digits alone, or a pattern too long
		}
		nodes[k].at, nodes[k].count = u32(at), u32(len(points) - at)
	}
	// The compact layout when the trie fits it.
	small := n + unique <= HYPH_SMALL_SYMBOLS && len(nodes) <= 1 << 16 && len(points) <= 1 << 16
	for p in points do small &&= p.pos < 16
	for tn in nodes do small &&= tn.count < 1 << (32 - HYPH_SMALL_SYMBOLS)
	if small {
		t.small = make([]Hyph_Small_Node, len(nodes), allocator)
		t.small_points = make([]u8, len(points), allocator)
		for p, k in points do t.small_points[k] = p.pos << 4 | p.value
	} else {
		t.nodes = make([]Hyph_Node, len(nodes), allocator)
		t.points = make([]Hyph_Point, len(points), allocator)
		copy(t.points, points[:])
	}
	// Breadth first: node `order[f]` lands at f, its children at `next`
	// on.
	order := make([]i32, len(nodes), context.temp_allocator)
	next := 1
	for f in 0 ..< len(nodes) {
		tn := nodes[order[f]]
		mask := u64(tn.count) << (HYPH_SMALL_SYMBOLS if small else HYPH_MAX_SYMBOLS)
		first := next
		for c := tn.child; c >= 0; c = nodes[c].next {
			mask |= 1 << nodes[c].symbol
			order[next] = c
			next += 1
		}
		if small {
			t.small[f] = {u32(mask), u16(first), u16(tn.at)}
		} else {
			t.nodes[f] = {mask, u32(first), tn.at}
		}
	}
	t.exceptions = strings.clone(exceptions, allocator)
	return true
}

// Marks in `out` (indexed by byte offset into `word`, len(word) + 1
// values) where a hyphen may break `word`, whose letters are all the
// patterns' (`syms`: their symbols, lowercase; `offs`: where each starts).
@(private)
hyphenate_word :: proc(t: ^Hyph_Trie, word: string, syms: []u32, offs: []int, out: []bool) {
	n := len(syms)
	left, right := int(t.left), int(t.right)
	if n < left + right do return
	if hyph_exception(t, word, offs, out) do return
	// The word between dots; points[k + 1] is the value before letter k.
	// On the stack unless the word is long.
	w_buf, p_buf: [64]u32
	w := w_buf[:n + 2] if n + 3 <= len(w_buf) else make([]u32, n + 2, context.temp_allocator)
	points := p_buf[:n + 3] if n + 3 <= len(p_buf) else make([]u32, n + 3, context.temp_allocator)
	w[0], w[n + 1] = u32(t.dot), u32(t.dot)
	copy(w[1:], syms)
	if t.small != nil {
		hyph_match(t.small, t.small_points, w, points)
	} else {
		hyph_match(t.nodes, t.points, w, points)
	}
	for k in left ..= n - right do if points[k + 1] % 2 == 1 do out[offs[k]] = true
}

// Liang's matching of word `w` (symbols, between dots) in a trie of either
// layout: `points[k]` the highest value before symbol k.
@(private = "file")
hyph_match :: proc(nodes: []$N, pts: []$P, w, points: []u32) {
	SHIFT :: HYPH_SMALL_SYMBOLS when N == Hyph_Small_Node else HYPH_MAX_SYMBOLS
	SYMBOLS :: u64(1) << SHIFT - 1
	for i in 0 ..< len(w) {
		k := 0
		for j in i ..< len(w) {
			bit := u64(1) << w[j]
			m := u64(nodes[k].mask)
			if m & SYMBOLS & bit == 0 do break
			k = int(nodes[k].first) + int(intrinsics.count_ones(m & (bit - 1)))
			node := nodes[k]
			for p in pts[node.at:][:u64(node.mask) >> SHIFT] {
				when P == u8 {
					at, value := i + int(p >> 4), u32(p & 15)
				} else {
					at, value := i + int(p.pos), u32(p.value)
				}
				points[at] = max(points[at], value)
			}
		}
	}
}

// When `word` (its letters starting at `offs`) is one of the exceptions
// (letter case aside), marks its hyphens in `out`.
@(private = "file")
hyph_exception :: proc(t: ^Hyph_Trie, word: string, offs: []int, out: []bool) -> bool {
	if t.exceptions == "" do return false
	rest := t.exceptions
	words: for tok in strings.fields_iterator(&rest) {
		k := 0
		for r in tok {
			if r == '-' do continue
			if k == len(offs) do continue words
			c, _ := utf8.decode_rune_in_string(word[offs[k]:])
			if hyph_lower(t, c) != r do continue words
			k += 1
		}
		if k != len(offs) do continue
		k = 0
		for r in tok {
			if r != '-' {
				k += 1
			} else if k >= int(t.left) && k <= len(offs) - int(t.right) {
				out[offs[k]] = true
			}
		}
		return true
	}
	return false
}

// Byte offsets of `text` where a hyphenating break may go (`len(text) + 1`
// values; read-only, valid until the next update), or nil where there is
// none: after each soft hyphen, and with `auto` inside words, by the
// patterns of `hy.lang`. `auto`'s are computed once per text and language
// (Text_Breaks.hyphens: rewrapping a paragraph takes them again), the soft
// hyphens alone found by a byte scan.
@(private)
hyphen_points :: proc(ui: ^UI, text: string, hy: Hyph) -> []bool {
	switch hy.mode {
	case .None:   return nil
	case .Manual: return soft_hyphen_points(text, nil)
	case .Auto:
	}
	t := hyph_trie(ui, hy.lang)
	if t == nil do return soft_hyphen_points(text, nil)
	tb := text_breaks_entry(ui, text)
	if tb.hyphens != nil && tb.hyph_lang != hy.lang {
		delete(tb.hyphens, ui.allocator)
		tb.hyphens = nil
	}
	if tb.hyphens == nil {
		tb.hyphens = auto_hyphen_points(t, text, make([]bool, len(text) + 1, ui.allocator))
		tb.hyph_lang = hy.lang
	}
	return tb.hyphens
}

// hyphen_points of text[p0:p1], a paragraph of a node's displayed text
// with `runs`: a span with a language of its own (Text_Run.lang)
// hyphenates its words by that language's patterns, as CSS takes each
// element's language (a word across spans of two languages is two
// words); without one, the paragraph's (`hy`) for all of it.
@(private)
run_hyphen_points :: proc(ui: ^UI, text: string, p0, p1: int, runs: []Text_Run, hy: Hyph) -> []bool {
	para := text[p0:p1]
	if hy.mode != .Auto || runs == nil do return hyphen_points(ui, para, hy)
	lang_of :: #force_inline proc(r: Text_Run, hy: Hyph) -> i32 {return hy.lang if r.lang == HYPH_INHERIT else r.lang}
	mixed := false
	for r in runs do if r.start < p1 && r.end > p0 && lang_of(r, hy) != hy.lang do mixed = true
	if !mixed do return hyphen_points(ui, para, hy)
	out := make([]bool, len(para) + 1, context.temp_allocator)
	at := p0
	for at < p1 {
		// The stretch from `at` in one language.
		lang, end := hy.lang, p1
		for r, k in runs {
			if r.end <= at || r.start > at do continue
			lang = lang_of(r, hy)
			end = min(r.end, p1)
			for q := k + 1; q < len(runs) && runs[q].start < p1 && lang_of(runs[q], hy) == lang; q += 1 do end = min(runs[q].end, p1)
			break
		}
		if end <= at do end = p1
		if seg := hyphen_points(ui, text[at:end], {.Auto, lang}); seg != nil {
			for v, k in seg do if v do out[at - p0 + k] = true
		}
		at = end
	}
	return out
}

// Marks the offset after each soft hyphen of `text` in `out` (made in the
// temp allocator at the first one when nil); returns it.
@(private = "file")
soft_hyphen_points :: proc(text: string, out: []bool) -> []bool {
	out := out
	#assert(SOFT_HYPHEN == "\xC2\xAD")
	p := 0
	for {
		k := strings.index_byte(text[p:], 0xC2)
		if k < 0 do break
		p += k + 1
		if p == len(text) || text[p] != 0xAD do continue
		p += 1
		if out == nil do out = make([]bool, len(text) + 1, context.temp_allocator)
		out[p] = true
	}
	return out
}

// hyphens: auto's points of `text` in `out` (len(text) + 1 values) by the
// patterns `t`: in each word (a run of letters, combining marks, soft
// hyphens and the patterns' other characters, French's apostrophes) whose
// characters the patterns all have. A word with others (an accented letter
// English patterns lack, a combining mark, a soft hyphen: its author placed
// the breaks) is left alone; punctuation (a curly quote, a dash, an
// ellipsis), a digit or a no-break space next to it is no part of it.
@(private = "file")
auto_hyphen_points :: proc(t: ^Hyph_Trie, text: string, out: []bool) -> []bool {
	soft_hyphen_points(text, out)
	part_of_word :: #force_inline proc(t: ^Hyph_Trie, r: rune) -> bool {
		if r < 128 do return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r != '.' && t.ascii[r] != HYPH_NONE)
		return r == 0xAD || unicode.is_letter(r) || unicode.is_combining(r) || hyph_symbol(t, r) != HYPH_NONE
	}
	s_buf: [64]u32
	o_buf: [64]int
	p := 0
	for p < len(text) {
		r, size := rune(text[p]), 1
		if r >= 0x80 do r, size = utf8.decode_rune_in_string(text[p:])
		if !part_of_word(t, r) {
			p += size
			continue
		}
		start := p
		syms: [dynamic]u32 // a long word's symbols
		n := 0
		known := true
		for p < len(text) {
			r, size = rune(text[p]), 1
			if r >= 0x80 do r, size = utf8.decode_rune_in_string(text[p:])
			if !part_of_word(t, r) do break
			s := hyph_symbol(t, hyph_lower(t, r))
			if s == HYPH_NONE || s == u32(t.dot) do known = false
			if known {
				if n < len(s_buf) {
					s_buf[n], o_buf[n] = s, p - start
				} else {
					if syms == nil {
						syms = make([dynamic]u32, 0, 2 * len(s_buf), context.temp_allocator)
						append(&syms, ..s_buf[:])
					}
					append(&syms, s)
				}
				n += 1
			}
			p += size
		}
		if !known do continue
		if n <= len(s_buf) {
			hyphenate_word(t, text[start:p], s_buf[:n], o_buf[:n], out[start:p + 1])
			continue
		}
		// A long word: its offsets again, off the stack.
		offs := make([]int, n, context.temp_allocator)
		k := 0
		for q := start; q < p; k += 1 {
			offs[k] = q - start
			_, sz := utf8.decode_rune_in_string(text[q:])
			q += sz
		}
		hyphenate_word(t, text[start:p], syms[:], offs, out[start:p + 1])
	}
	return out
}

// The hyphen a line broken by hyphenation ends in: U+2010 when the face has
// it, else '-'.
@(private)
hyphen_text :: proc(face: ^Font_Face) -> string {
	return "\u2010" if face_covers(face, 0x2010) else "-"
}
