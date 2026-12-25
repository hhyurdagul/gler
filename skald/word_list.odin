package skald

import "core:strings"
import "core:unicode/utf8"

// Words of scripts written without spaces between them: Thai, Lao, Khmer and
// Myanmar. Where a word ends takes a list of words, which an app adds
// (`add_word_list`); without one such text breaks at its spaces alone.
//
// A run of the script is cut by ICU's algorithm (dictbe.cpp), so lines break
// where browsers break them: of the words the list has at a place, the longest
// that two more words can follow; what is in no list goes with a short word
// before it, up to where a word begins again.

@(private)
Word_List :: struct {
	script: Spaceless,
	text:   string, // the app's
	words:  []Word_At, // sorted
}

@(private)
Word_At :: struct {
	at, len: u32, // bytes of Word_List.text
}

@(private)
Spaceless :: enum u8 {
	None,
	Thai,
	Lao,
	Khmer,
	Myanmar,
}

// Adds words of Thai, Lao, Khmer or Myanmar, one a line, by which lines of such
// text break between words, word moves stop and a double click selects. All of a
// list is in one script, which its first word tells; several lists of one script
// add up. `words` is not copied: it must stay as long as the UI (`#load` of a
// file does). `skald/words` has a list for each of the four. Returns an error,
// adding nothing, when they are not words of one of these scripts.
@(require_results)
add_word_list :: proc(ui: ^UI, words: string) -> string {
	NOT :: "not words of Thai, Lao, Khmer or Myanmar, one a line"
	n := 0
	script: Spaceless
	rest := words
	for line in strings.split_lines_iterator(&rest) do if line != "" {
		r, _ := utf8.decode_rune_in_string(line)
		s := spaceless(r)
		if script == .None do script = s
		if s == .None || s != script do return NOT
		n += 1
	}
	if n == 0 || i64(len(words)) > i64(max(u32)) do return NOT
	l := Word_List{script = script, text = words, words = make([]Word_At, n, ui.allocator)}
	rest, n = words, 0
	sorted := true
	last := ""
	for line in strings.split_lines_iterator(&rest) do if line != "" {
		l.words[n] = {u32(uintptr(raw_data(line)) - uintptr(raw_data(words))), u32(len(line))}
		sorted &&= last <= line
		last = line
		n += 1
	}
	if !sorted {
		sort_by_ctx(l.words, words, proc(text: string, a, b: Word_At) -> bool {
			return text[a.at:][:a.len] < text[b.at:][:b.len]
		})
	}
	if ui.word_lists == nil do ui.word_lists = make([dynamic]Word_List, ui.allocator)
	append(&ui.word_lists, l)
	breaks_clear(ui)
	ui.dirty += {.Layout, .Paint}
	return ""
}

@(private)
word_lists_free :: proc(ui: ^UI) {
	for l in ui.word_lists do delete(l.words, ui.allocator)
	delete(ui.word_lists)
}

// The script of a letter or mark whose lines need a word list (line breaking
// class SA of UAX #14).
@(private)
spaceless :: proc(r: rune) -> Spaceless {
	switch r {
	case 0x0E01 ..= 0x0E3A, 0x0E40 ..= 0x0E4E: return .Thai
	case 0x0E81 ..= 0x0ECE, 0x0EDC ..= 0x0EDF: return .Lao
	case 0x1780 ..= 0x17D3, 0x17D7, 0x17DC, 0x17DD: return .Khmer
	case 0x1000 ..= 0x103F, 0x1050 ..= 0x108F, 0x109A ..= 0x109F, 0xA9E0 ..= 0xA9EF, 0xA9FA ..= 0xA9FE, 0xAA60 ..= 0xAA7F: return .Myanmar
	}
	return .None
}

// Whether a word may begin with `r`, and end with it, for finding where words
// begin again after one that is in no list.
@(private = "file")
may_begin :: proc(s: Spaceless, r: rune) -> bool {
	switch s {
	case .None:
	case .Thai:    return r >= 0x0E01 && r <= 0x0E2E || r >= 0x0E40 && r <= 0x0E44
	case .Lao:     return r >= 0x0E81 && r <= 0x0EAE || r >= 0x0EC0 && r <= 0x0EC4 || r == 0x0EDC || r == 0x0EDD
	case .Khmer:   return r >= 0x1780 && r <= 0x17B3
	case .Myanmar: return r >= 0x1000 && r <= 0x102A
	}
	return false
}

@(private = "file")
may_end :: proc(s: Spaceless, r: rune) -> bool {
	#partial switch s {
	case .Thai:  return r != 0x0E31 && !(r >= 0x0E40 && r <= 0x0E44)
	case .Lao:   return !(r >= 0x0EC0 && r <= 0x0EC4)
	case .Khmer: return r != 0x17D2
	}
	return true
}

@(private = "file")
is_mark :: proc(r: rune) -> bool {
	switch r {
	case 0x0E31, 0x0E34 ..= 0x0E3A, 0x0E47 ..= 0x0E4E: return true
	case 0x0EB1, 0x0EB4 ..= 0x0EBC, 0x0EC8 ..= 0x0ECE: return true
	case 0x17B4 ..= 0x17D3, 0x17DD: return true
	case 0x102B ..= 0x103E, 0x1056 ..= 0x1059, 0x105E ..= 0x1060, 0x1062 ..= 0x1064, 0x1067 ..= 0x106D, 0x1071 ..= 0x1074: return true
	case 0x1082 ..= 0x108D, 0x108F, 0x109A ..= 0x109D, 0xA9E5, 0xAA7B ..= 0xAA7D: return true
	}
	return false
}

// Marks in `tb` where a line may break in the runs of `text` that a list has
// words for.
@(private)
word_list_breaks :: proc(ui: ^UI, text: string, tb: ^Text_Breaks) {
	runes := make([dynamic]rune, context.temp_allocator)
	starts := make([dynamic]int, context.temp_allocator)
	script: Spaceless
	flush :: proc(ui: ^UI, script: Spaceless, runes: []rune, starts: []int, tb: ^Text_Breaks) {
		if script == .None do return
		for l in ui.word_lists do if l.script == script {
			c := Cutter{ui = ui, script = script, runes = runes}
			cut_words(&c)
			for p in c.cuts do if tb.grapheme[starts[p]] do tb.line[starts[p]] = true
			return
		}
	}
	for r, p in text {
		s := spaceless(r)
		if s != script {
			flush(ui, script, runes[:], starts[:], tb)
			clear(&runes)
			clear(&starts)
			script = s
		}
		if s == .None do continue
		append(&runes, r)
		append(&starts, p)
	}
	flush(ui, script, runes[:], starts[:], tb)
}

// Whether a word of a list ends at `p` of `text`, between two of its letters
// (`line`: word_list_line).
@(private)
word_list_edge :: proc(line: []bool, text: string, p: int) -> bool {
	if len(line) == 0 || p <= 0 || p >= len(text) || !line[p] do return false
	r, _ := utf8.decode_rune_in_string(text[p:])
	return spaceless(r) != .None
}

// `word_list_edge`'s `line` for `text`: where its lines may break; nil without lists.
@(private)
word_list_line :: proc(ui: ^UI, text: string) -> []bool {
	return text_breaks(ui, text).line if len(ui.word_lists) > 0 else nil
}

// --- ICU's algorithm ---

@(private = "file")
Cutter :: struct {
	ui:     ^UI,
	script: Spaceless,
	runes:  []rune,
	cuts:   [dynamic]int, // where words end, before the last
	ahead:  [3]Possible,  // the word looked for and the two after it, by turns
}

// The words that begin at one place, by length in runes, shortest first.
@(private = "file")
Possible :: struct {
	at:        int, // the place + 1; 0: not looked for yet
	count:     int,
	lengths:   [20]int,
	prefix:    int, // how much of what is there looks like a word
	marked:    int,
	current:   int,
}

@(private = "file")
cut_words :: proc(c: ^Cutter) {
	AS_SHORT :: 3 // runes: a word this long takes nothing after it; what shares as many with a word is one
	n := len(c.runes)
	c.cuts = make([dynamic]int, context.temp_allocator)
	if n < (5 if c.script == .Thai else 4) do return // no two words
	found := 0
	for at := 0; at < n; {
		size := 0
		w := &c.ahead[found % 3]
		if look(c, w, at) > 0 {
			best: if w.count > 1 && at + w.lengths[w.current] < n {
				for {
					second := &c.ahead[(found + 1) % 3]
					from := at + w.lengths[w.current]
					if look(c, second, from) > 0 {
						w.marked = w.current
						if from + second.lengths[second.current] >= n do break best
						for {
							if look(c, &c.ahead[(found + 2) % 3], from + second.lengths[second.current]) > 0 do break best
							if second.current == 0 do break
							second.current -= 1
						}
					}
					if w.current == 0 do break
					w.current -= 1
				}
			}
			size = w.lengths[w.marked]
			found += 1
		}
		if at + size < n && size < AS_SHORT {
			next := &c.ahead[found % 3]
			if look(c, next, at + size) <= 0 && (size == 0 || next.prefix < AS_SHORT) {
				// In no list: up to where a word begins.
				p := at + size
				for {
					before := c.runes[p]
					p += 1
					if p >= n do break
					if may_end(c.script, before) && may_begin(c.script, c.runes[p]) && look(c, &c.ahead[(found + 1) % 3], p) > 0 do break
				}
				if size == 0 do found += 1
				size = p - at
			}
		}
		for at + size < n && is_mark(c.runes[at + size]) do size += 1
		if c.script == .Thai && at + size < n && size > 0 && look(c, &c.ahead[found % 3], at + size) <= 0 {
			// The sign of a word cut short, and that of one said twice.
			SHORT, TWICE :: 0x0E2F, 0x0E46
			if before := c.runes[at + size - 1]; c.runes[at + size] == SHORT && before != SHORT && before != TWICE do size += 1
			if at + size < n && c.runes[at + size] == TWICE && c.runes[at + size - 1] != TWICE do size += 1
		}
		at += size
		if at < n do append(&c.cuts, at)
	}
}

// Finds the words that begin at `at`, once; the longest is the one to try.
@(private = "file")
look :: proc(c: ^Cutter, w: ^Possible, at: int) -> int {
	if w.at != at + 1 {
		w^ = {at = at + 1}
		for &l in c.ui.word_lists do if l.script == c.script do matches(&l, c.runes[at:], w)
	}
	w.current = w.count - 1
	w.marked = w.current
	return w.count
}

// Adds the words of `l` that `runes` begins with. (Those that go on as `runes`
// does lie together in a sorted list: a rune more is a smaller part of it.)
@(private = "file")
matches :: proc(l: ^Word_List, runes: []rune, w: ^Possible) {
	// The first of words[lo:hi] whose bytes from `depth` are not before `key`,
	// or are after it.
	bound :: proc(l: ^Word_List, lo, hi, depth: int, key: string, after: bool) -> int {
		lo, hi := lo, hi
		for lo < hi {
			mid := (lo + hi) / 2
			word := l.text[l.words[mid].at:][:l.words[mid].len]
			part := word[depth:min(depth + len(key), len(word))]
			if part < key || after && part == key do lo = mid + 1
			else do hi = mid
		}
		return lo
	}
	lo, hi, depth := 0, len(l.words), 0
	for r, k in runes {
		bytes, size := utf8.encode_rune(r)
		key := string(bytes[:size])
		lo = bound(l, lo, hi, depth, key, false)
		hi = bound(l, lo, hi, depth, key, true)
		w.prefix = max(w.prefix, k + 1) // (with the first rune that fits no word, as ICU counts)
		if lo == hi do return
		depth += size
		if int(l.words[lo].len) != depth do continue
		at := 0
		for at < w.count && w.lengths[at] < k + 1 do at += 1
		if w.count < len(w.lengths) && (at == w.count || w.lengths[at] != k + 1) {
			copy(w.lengths[at + 1:w.count + 1], w.lengths[at:w.count])
			w.lengths[at] = k + 1
			w.count += 1
		}
		if hi - lo == 1 do return // no longer word begins with this one
	}
}
