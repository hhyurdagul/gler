package skald

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:unicode"
import "core:unicode/utf8"

// Hyphenation (`hyphens`): soft hyphens (U+00AD) are break opportunities
// with `manual` and `auto`; `auto` adds the points Liang's algorithm finds
// with the US English TeX patterns (assets/hyphen, the only language
// bundled) in words of ASCII letters. A line broken at either shows a
// hyphen at its end (wrap.odin, paint_text.odin).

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

// The patterns as a trie that every UI shares: built from HYPH_PATTERNS on
// the first `hyphens: auto` of the process, once (UIs run on several
// threads), into static memory, and only read after. A node's children
// are consecutive from `first`, one per bit of its mask, in symbol order
// (a-z, then '.' for a word's ends); a node that ends a pattern holds the
// pattern's nonzero values in `points`.
@(private)
HYPH_NODES :: 8399 // the patterns' distinct prefixes and the root
@(private)
HYPH_POINTS :: 5691 // the patterns' digits
@(private)
HYPH_SYMBOLS :: 27
@(private)
HYPH_SYMBOL_MASK :: 1 << HYPH_SYMBOLS - 1

@(private)
Hyph_Node :: struct {
	mask:  u32, // bit k: a child for symbol k; from bit HYPH_SYMBOLS on, how many points the node has
	first: u16, // the first child
	at:    u16, // the first point
}

@(private)
Hyph_Trie :: struct {
	nodes:  [HYPH_NODES]Hyph_Node,
	points: [HYPH_POINTS]u8, // position << 4 | value: the value before the pattern's letter at `position` (its length: after the last)
}

@(private = "file")
hyph_trie: Hyph_Trie
@(private = "file")
hyph_once: sync.Once

// The shared trie, built on first use.
@(private)
hyph_patterns :: proc() -> ^Hyph_Trie {
	sync.once_do(&hyph_once, hyph_build)
	return &hyph_trie
}

// A letter's symbol in the trie; HYPH_SYMBOLS for anything else.
@(private)
hyph_symbol :: #force_inline proc(ch: u8) -> u32 {
	switch ch {
	case 'a' ..= 'z': return u32(ch - 'a')
	case '.':         return HYPH_SYMBOLS - 1
	}
	return HYPH_SYMBOLS
}

// Builds the trie: first with each node's children as a list sorted by
// symbol (in temp memory), then laid out breadth first so that a node's
// children are consecutive.
@(private = "file")
hyph_build :: proc() {
	Temp_Node :: struct {
		child, next: i32, // the first child; the next sibling (-1: none)
		symbol:      u32,
		at:          u16, // its points
		count:       u32,
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	nodes := make([dynamic]Temp_Node, 0, HYPH_NODES, context.temp_allocator)
	append(&nodes, Temp_Node{child = -1, next = -1})
	points := 0
	rest := HYPH_PATTERNS
	for tok in strings.fields_iterator(&rest) {
		k := i32(0)
		at := points
		pos := u8(0)
		for ch in transmute([]u8)tok {
			if ch >= '0' && ch <= '9' {
				if ch != '0' {
					hyph_trie.points[points] = pos << 4 | (ch - '0')
					points += 1
				}
				continue
			}
			pos += 1
			s := hyph_symbol(ch)
			assert(s < HYPH_SYMBOLS, "hyphenation patterns hold only a-z and '.'")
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
		nodes[k].at, nodes[k].count = u16(at), u32(points - at)
	}
	assert(len(nodes) == HYPH_NODES && points == HYPH_POINTS, "HYPH_NODES and HYPH_POINTS match the patterns")
	// Breadth first: node `order[f]` lands at f, its children at `next`
	// on.
	order := make([]i32, len(nodes), context.temp_allocator)
	next := 1
	for f in 0 ..< len(nodes) {
		t := nodes[order[f]]
		out := &hyph_trie.nodes[f]
		out.first, out.at = u16(next), t.at
		out.mask = t.count << HYPH_SYMBOLS
		for c := t.child; c >= 0; c = nodes[c].next {
			out.mask |= 1 << nodes[c].symbol
			order[next] = c
			next += 1
		}
	}
}

// Marks in `out` (indexed by byte offset into `word`, a run of ASCII
// letters) where a hyphen may break it.
@(private)
hyphenate_word :: proc(word: string, out: []bool) {
	n := len(word)
	if n < HYPH_LEFT + HYPH_RIGHT do return
	if hyph_exception(word, out) do return
	// The word between dots, lowercase; points[k + 1] is the value before
	// word[k]. On the stack unless the word is long.
	w_buf, p_buf: [64]u8
	w := w_buf[:n + 2] if n + 3 <= len(w_buf) else make([]u8, n + 2, context.temp_allocator)
	points := p_buf[:n + 3] if n + 3 <= len(p_buf) else make([]u8, n + 3, context.temp_allocator)
	w[0], w[n + 1] = '.', '.'
	for k in 0 ..< n {
		ch := word[k]
		w[k + 1] = ch + 32 if ch >= 'A' && ch <= 'Z' else ch
	}
	t := hyph_patterns()
	for i in 0 ..< len(w) {
		k := 0
		for j in i ..< len(w) {
			bit := u32(1) << hyph_symbol(w[j])
			m := t.nodes[k].mask
			if m & HYPH_SYMBOL_MASK & bit == 0 do break
			k = int(t.nodes[k].first) + int(intrinsics.count_ones(m & (bit - 1)))
			node := t.nodes[k]
			for p in t.points[node.at:][:node.mask >> HYPH_SYMBOLS] {
				at := i + int(p >> 4)
				points[at] = max(points[at], p & 15)
			}
		}
	}
	for k in HYPH_LEFT ..= n - HYPH_RIGHT do if points[k + 1] % 2 == 1 do out[k] = true
}

// When `word` is one of the exceptions (letter case aside), marks its
// hyphens in `out`.
@(private = "file")
hyph_exception :: proc(word: string, out: []bool) -> bool {
	lower :: proc(ch: u8) -> u8 {return ch + 32 if ch >= 'A' && ch <= 'Z' else ch}
	rest := HYPH_EXCEPTIONS
	words: for tok in strings.fields_iterator(&rest) {
		k := 0
		for ch in transmute([]u8)tok {
			if ch == '-' do continue
			if k == len(word) || lower(word[k]) != ch do continue words
			k += 1
		}
		if k != len(word) do continue
		k = 0
		for ch in transmute([]u8)tok {
			if ch != '-' {
				k += 1
			} else if k >= HYPH_LEFT && k <= len(word) - HYPH_RIGHT {
				out[k] = true
			}
		}
		return true
	}
	return false
}

// Byte offsets of `text` where a hyphenating break may go (`len(text) + 1`
// values; read-only, valid until the next update), or nil where there is
// none: after each soft hyphen, and with `auto` inside words. `auto`'s are
// computed once per text (Text_Breaks.hyphens: rewrapping a paragraph
// takes them again), the soft hyphens alone found by a byte scan.
@(private)
hyphen_points :: proc(ui: ^UI, text: string, mode: Hyphens) -> []bool {
	switch mode {
	case .None:   return nil
	case .Manual: return soft_hyphen_points(text, nil)
	case .Auto:
	}
	tb := text_breaks_entry(ui, text)
	if tb.hyphens == nil do tb.hyphens = auto_hyphen_points(text, make([]bool, len(text) + 1, ui.allocator))
	return tb.hyphens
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

// hyphens: auto's points of `text` in `out` (len(text) + 1 values).
@(private = "file")
auto_hyphen_points :: proc(text: string, out: []bool) -> []bool {
	soft_hyphen_points(text, out)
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
		hyphenate_word(text[start:k], out[start:k + 1])
	}
	return out
}

// The hyphen a line broken by hyphenation ends in: U+2010 when the face has
// it, else '-'.
@(private)
hyphen_text :: proc(face: ^Font_Face) -> string {
	return "\u2010" if face_covers(face, 0x2010) else "-"
}
