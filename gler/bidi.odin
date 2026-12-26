package gler

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"

// Bidi (UAX #9) for one line of text, which Gler shapes and reorders on
// its own: the bidi classes of its characters (bidi_tables.odin); the
// explicit embeddings, overrides and isolates (X1-X8: LRE, RLE, LRO, RLO,
// PDF, LRI, RLI, FSI, PDI, to a depth of 125, FSI's direction by P2 and P3
// over what it isolates); the controls X9 removes (embedding, override and
// PDF controls, boundary neutrals) skipped by the rules after; the
// isolating run sequences (X10), each resolving its weak and neutral types
// (W1-W7, N0-N2) between its sos and eos; the implicit levels (I1-I2); and
// white space and isolate controls at the line's end and before a tab
// back at the paragraph's level (L1). It agrees with every case of
// Unicode 16's BidiTest.txt and BidiCharacterTest.txt (tests/
// bidi_conformance_test.odin, with GLER_UCD_DIR).

@(private)
Bidi_Class :: enum u8 {
	L,
	R,
	AL,
	EN,
	ES,
	ET,
	AN,
	CS,
	NSM,
	BN,
	B,
	S,
	WS,
	ON,
	// The explicit formatting characters (X1-X8).
	LRE,
	RLE,
	LRO,
	RLO,
	PDF,
	LRI,
	RLI,
	FSI,
	PDI,
}

@(private)
bidi_class :: proc(cp: rune) -> Bidi_Class {
	lo, hi := 0, len(BIDI_STARTS)
	for hi - lo > 1 {
		mid := (lo + hi) / 2
		if BIDI_STARTS[mid] <= u32(cp) do lo = mid
		else do hi = mid
	}
	return BIDI_RUN_CLASSES[lo]
}

// The direction a resolved class counts as for neutrals (N0, N1): numbers
// count as right to left; .ON for neutrals.
@(private = "file")
strong_dir :: #force_inline proc(c: Bidi_Class) -> Bidi_Class {
	#partial switch c {
	case .L:            return .L
	case .R, .EN, .AN: return .R
	}
	return .ON
}

// The level a character X9 removes resolves to (bidi_resolve).
BIDI_REMOVED :: 255

// The deepest embedding level (BD2).
@(private = "file")
BIDI_MAX_DEPTH :: 125

// The embedding levels UAX #9 resolves for `text` taken as one line of one
// paragraph: one per character (rune), BIDI_REMOVED for those rule X9
// removes (embedding and override controls, PDF, boundary neutrals), and
// the paragraph's level, `paragraph` (0: left to right, 1: right to left)
// or, with -1, what rules P2 and P3 find (1 when its first strong
// character outside isolates is right to left, else 0). Gler shapes and
// reorders each line of text by these levels (with `direction` giving the
// paragraph's); allocated with `allocator`.
// Internal: may change in any release.
bidi_resolve :: proc(text: string, paragraph := -1, allocator := context.allocator) -> (levels: []u8, paragraph_level: int) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	n := utf8.rune_count_in_string(text)
	orig := make([]Bidi_Class, n, context.temp_allocator)
	cps := make([]rune, n, context.temp_allocator)
	k := 0
	for cp in text {
		orig[k], cps[k] = bidi_class(cp), cp
		k += 1
	}
	lv, para := bidi_resolve_classes(orig, cps, paragraph)
	levels = make([]u8, n, allocator)
	copy(levels, lv)
	return levels, int(para)
}

// The order a line's pieces show in, left to right, from their levels in
// reading order: each run of pieces at a level or above reversed, from the
// highest level down to the lowest odd one (UAX #9 L2).
@(private)
visual_order :: proc(levels: []u8) -> []int {
	order := make([]int, len(levels), context.temp_allocator)
	top, low_odd := u8(0), u8(255)
	for lv, k in levels {
		order[k] = k
		top = max(top, lv)
		if lv & 1 == 1 do low_odd = min(low_odd, lv)
	}
	for lv := top; lv >= low_odd && lv > 0; lv -= 1 {
		k := 0
		for k < len(order) {
			if levels[order[k]] < lv {
				k += 1
				continue
			}
			j := k
			for j < len(order) && levels[order[j]] >= lv do j += 1
			slice.reverse(order[k:j])
			k = j
		}
	}
	return order
}

// Bidi embedding levels of `text` (one line) per byte, in a paragraph right
// to left when `rtl` (temp-allocated), as `bidi_resolve` finds them; a
// character X9 removes takes the level of the one before it (the
// paragraph's at the start). Nil for a left-to-right paragraph without
// right-to-left characters, Arabic numbers or controls that could raise a
// level to odd (all at even levels: shown in the text's order).
@(private)
bidi_levels :: proc(text: string, rtl: bool) -> []u8 {
	if !rtl {
		needed := false
		for p := 0; p < len(text) && !needed; p += 1 {
			if text[p] < utf8.RUNE_SELF do continue
			cp, size := utf8.decode_rune_in_string(text[p:])
			#partial switch bidi_class(cp) {
			case .R, .AL, .AN, .RLE, .RLO, .RLI, .FSI: needed = true
			}
			p += size - 1
		}
		if !needed do return nil
	}
	n := utf8.rune_count_in_string(text)
	at := make([]int, n + 1, context.temp_allocator) // byte offset of each character (and len(text))
	orig := make([]Bidi_Class, n, context.temp_allocator)
	cps := make([]rune, n, context.temp_allocator)
	count := 0
	for cp, p in text {
		at[count], orig[count], cps[count] = p, bidi_class(cp), cp
		count += 1
	}
	at[n] = len(text)
	lv, para := bidi_resolve_classes(orig, cps, 1 if rtl else 0)
	for &l, j in lv do if l == BIDI_REMOVED do l = lv[j - 1] if j > 0 else para
	levels := make([]u8, len(text), context.temp_allocator)
	for j in 0 ..< n do slice.fill(levels[at[j]:at[j + 1]], lv[j])
	return levels
}

// UAX #9 over characters of classes `orig` (codepoints `cps`, for paired
// brackets) in a paragraph at level `paragraph` (-1: P2, P3): each one's
// level (BIDI_REMOVED: removed by X9) and the paragraph's (temp-allocated).
@(private = "file")
bidi_resolve_classes :: proc(orig: []Bidi_Class, cps: []rune, paragraph: int) -> (lv: []u8, para: u8) {
	n := len(orig)
	lv = make([]u8, n, context.temp_allocator)
	t := make([]Bidi_Class, n, context.temp_allocator) // the types the rules resolve
	copy(t, orig)
	is_isolate :: #force_inline proc(c: Bidi_Class) -> bool {return c == .LRI || c == .RLI || c == .FSI}
	// BD9: each isolate initiator's matching PDI (-1: none), and whether a
	// PDI matches one. A paragraph separator ends every isolate.
	match := make([]int, n, context.temp_allocator)
	matched := make([]bool, n, context.temp_allocator)
	{
		open := make([dynamic]int, context.temp_allocator)
		for c, j in orig {
			match[j] = -1
			switch {
			case is_isolate(c):
				append(&open, j)
			case c == .PDI && len(open) > 0:
				match[pop(&open)] = j
				matched[j] = true
			case c == .B:
				clear(&open)
			}
		}
	}
	// P2, P3: the first strong character's direction in orig[from:to],
	// skipping what isolates hold; -1 for none.
	first_strong :: proc(orig: []Bidi_Class, match: []int, from, to: int) -> int {
		for j := from; j < to; j += 1 {
			#partial switch orig[j] {
			case .L:             return 0
			case .R, .AL:        return 1
			case .B:             return -1
			case .LRI, .RLI, .FSI:
				if match[j] < 0 do return -1
				j = match[j]
			}
		}
		return -1
	}
	para = u8(paragraph) if paragraph >= 0 else u8(max(first_strong(orig, match, 0, n), 0))

	// X1-X8: the explicit levels and overrides.
	Entry :: struct {
		level:    u8,
		override: Bidi_Class, // .L, .R, or .ON for none
		isolate:  bool,
	}
	stack: [BIDI_MAX_DEPTH + 2]Entry
	top := 0
	stack[0] = {para, .ON, false}
	overflow_isolates, overflow_embeddings, valid_isolates := 0, 0, 0
	removed := make([]bool, n, context.temp_allocator)
	for c, j in orig {
		cur := stack[top]
		#partial switch c {
		case .RLE, .LRE, .RLO, .LRO:
			odd := c == .RLE || c == .RLO
			next := (cur.level + 1) | 1 if odd else (cur.level + 2) & ~u8(1)
			if next <= BIDI_MAX_DEPTH && overflow_isolates == 0 && overflow_embeddings == 0 {
				top += 1
				stack[top] = {next, .R if c == .RLO else .L if c == .LRO else .ON, false}
			} else if overflow_isolates == 0 {
				overflow_embeddings += 1
			}
			lv[j], removed[j] = cur.level, true
		case .RLI, .LRI, .FSI:
			lv[j] = cur.level
			if cur.override != .ON do t[j] = cur.override
			odd := c == .RLI
			if c == .FSI do odd = first_strong(orig, match, j + 1, match[j] if match[j] >= 0 else n) == 1
			next := (cur.level + 1) | 1 if odd else (cur.level + 2) & ~u8(1)
			if next <= BIDI_MAX_DEPTH && overflow_isolates == 0 && overflow_embeddings == 0 {
				valid_isolates += 1
				top += 1
				stack[top] = {next, .ON, true}
			} else {
				overflow_isolates += 1
			}
		case .PDI:
			if overflow_isolates > 0 {
				overflow_isolates -= 1
			} else if valid_isolates > 0 {
				overflow_embeddings = 0
				for !stack[top].isolate do top -= 1
				top -= 1
				valid_isolates -= 1
			}
			lv[j] = stack[top].level
			if stack[top].override != .ON do t[j] = stack[top].override
		case .PDF:
			if overflow_isolates == 0 {
				if overflow_embeddings > 0 {
					overflow_embeddings -= 1
				} else if !cur.isolate && top > 0 {
					top -= 1
				}
			}
			lv[j], removed[j] = cur.level, true
		case .B:
			// X8: a paragraph's end ends everything.
			lv[j] = para
			top, overflow_isolates, overflow_embeddings, valid_isolates = 0, 0, 0, 0
		case .BN:
			lv[j], removed[j] = cur.level, true
		case:
			lv[j] = cur.level
			if cur.override != .ON do t[j] = cur.override
		}
	}

	// X10: the level runs of what X9 keeps, joined into isolating run
	// sequences where an isolate initiator ends one and its matching PDI
	// starts another.
	kept := make([dynamic]int, 0, n, context.temp_allocator)
	for j in 0 ..< n do if !removed[j] do append(&kept, j)
	run_start := make([dynamic]int, 0, 8, context.temp_allocator) // each run's first index into `kept`
	run_of := make([]int, n, context.temp_allocator)                  // a kept character's run
	for j, q in kept {
		if q == 0 || lv[j] != lv[kept[q - 1]] do append(&run_start, q)
		run_of[j] = len(run_start) - 1
	}
	append(&run_start, len(kept))
	seq := make([dynamic]int, 0, len(kept), context.temp_allocator)
	for r in 0 ..< len(run_start) - 1 {
		if matched[kept[run_start[r]]] do continue // it goes on a sequence an isolate initiator ended
		clear(&seq)
		rr := r
		for {
			for q in run_start[rr] ..< run_start[rr + 1] do append(&seq, kept[q])
			last := seq[len(seq) - 1]
			if !is_isolate(orig[last]) || match[last] < 0 do break
			rr = run_of[match[last]]
		}
		level := lv[seq[0]]
		// sos, eos: by the higher of its level and the level beside it.
		before, after := para, para
		for j := seq[0] - 1; j >= 0; j -= 1 do if !removed[j] {
			before = lv[j]
			break
		}
		last := seq[len(seq) - 1]
		if !is_isolate(orig[last]) do for j in last + 1 ..< n do if !removed[j] {
			after = lv[j]
			break
		}
		sos: Bidi_Class = .R if max(level, before) & 1 == 1 else .L
		eos: Bidi_Class = .R if max(level, after) & 1 == 1 else .L
		bidi_sequence(t, orig, seq[:], cps, level, sos, eos)
	}

	// I1, I2: the implicit levels.
	for j in kept {
		odd := lv[j] & 1 == 1
		#partial switch t[j] {
		case .L:       if odd do lv[j] += 1
		case .R:       if !odd do lv[j] += 1
		case .EN, .AN: lv[j] += 1 if odd else 2
		}
	}
	// L1: segment and paragraph separators, the white space and isolate
	// controls before them and those ending the line are at the
	// paragraph's level (what X9 removed among them is skipped).
	trailing := true
	for j := n - 1; j >= 0; j -= 1 {
		#partial switch orig[j] {
		case .S, .B:                                trailing = true
		case .WS, .LRI, .RLI, .FSI, .PDI:
		case .BN, .LRE, .RLE, .LRO, .RLO, .PDF: continue
		case:                                       trailing = false
		}
		if trailing do lv[j] = para
	}
	for j in 0 ..< n do if removed[j] do lv[j] = BIDI_REMOVED
	return lv, para
}

// W1-W7, N0-N2 over isolating run sequence `seq` (indices into `t`, the
// types, and `orig`, `cps`) at embedding level `level`, between `sos` and
// `eos`.
@(private = "file")
bidi_sequence :: proc(t, orig: []Bidi_Class, seq: []int, cps: []rune, level: u8, sos, eos: Bidi_Class) {
	m := len(seq)
	ts := make([]Bidi_Class, m, context.temp_allocator)
	for j, k in seq do ts[k] = t[j]
	// W1: a mark takes the type of what it follows (an isolate control:
	// neutral).
	for k in 0 ..< m {
		if ts[k] != .NSM do continue
		ts[k] = sos
		if k > 0 {
			#partial switch ts[k - 1] {
			case .LRI, .RLI, .FSI, .PDI: ts[k] = .ON
			case:                        ts[k] = ts[k - 1]
			}
		}
	}
	// W2, W3: a European number after Arabic letters is an Arabic number;
	// Arabic letters are right to left.
	last := sos
	for &c in ts {
		#partial switch c {
		case .L, .R: last = c
		case .AL:    last, c = .AL, .R
		case .EN:    if last == .AL do c = .AN
		}
	}
	// W4: one separator between two numbers of a kind joins them.
	for k in 1 ..< max(m - 1, 1) {
		if ts[k] == .ES && ts[k - 1] == .EN && ts[k + 1] == .EN do ts[k] = .EN
		if ts[k] == .CS && ts[k - 1] == ts[k + 1] && (ts[k - 1] == .EN || ts[k - 1] == .AN) do ts[k] = ts[k - 1]
	}
	// W5: terminators next to a European number are part of it.
	for k := 0; k < m; {
		if ts[k] != .ET {
			k += 1
			continue
		}
		j := k
		for j < m && ts[j] == .ET do j += 1
		if (k > 0 && ts[k - 1] == .EN) || (j < m && ts[j] == .EN) do for q in k ..< j do ts[q] = .EN
		k = j
	}
	// W6: other separators and terminators are neutral. W7: a European
	// number after left-to-right text (or a left-to-right sos) is left to
	// right.
	last = sos
	for &c in ts {
		#partial switch c {
		case .ES, .ET, .CS: c = .ON
		case .L, .R:        last = c
		case .EN:           if last == .L do c = .L
		}
	}
	e: Bidi_Class = .R if level & 1 == 1 else .L // the embedding direction
	bidi_brackets(ts, orig, seq, cps, e, sos)
	// N1, N2: neutrals (isolate controls among them) between two of one
	// direction take it, others the embedding direction.
	for k := 0; k < m; {
		if strong_dir(ts[k]) != .ON {
			k += 1
			continue
		}
		j := k
		for j < m && strong_dir(ts[j]) == .ON do j += 1
		before := strong_dir(ts[k - 1]) if k > 0 else sos
		after := strong_dir(ts[j]) if j < m else eos
		dir := before if before == after else e
		for q in k ..< j do ts[q] = dir
		k = j
	}
	for j, k in seq do t[j] = ts[k]
}

// N0: paired brackets (BD16, among the neutrals of `t`) take the embedding
// direction `e` when it is inside them, else the other direction when that
// is inside and before them (or nothing strong is before them and `sos`
// is it); marks after a bracket that changes follow it. `seq` maps `t` to
// the characters (`orig` classes, `cps`).
@(private = "file")
bidi_brackets :: proc(t, orig: []Bidi_Class, seq: []int, cps: []rune, e, sos: Bidi_Class) {
	// The opening bracket whose pair `cp` closes (0 for none), or `cp` when
	// it opens one; U+2329 and U+232A are their canonical equivalents
	// U+3008 and U+3009.
	canonical :: proc(cp: rune) -> rune {
		switch cp {
		case 0x2329: return 0x3008
		case 0x232A: return 0x3009
		}
		return cp
	}
	opening :: proc(cp: rune) -> (open: rune, closes: bool) {
		c := canonical(cp)
		for b in BIDI_BRACKETS {
			if b[0] == c do return c, false
			if b[1] == c do return b[0], true
		}
		return 0, false
	}
	Open :: struct {
		cp: rune,
		at: int,
	}
	stack := make([dynamic]Open, 0, 63, context.temp_allocator)
	pairs := make([dynamic][2]int, context.temp_allocator)
	scan: for k in 0 ..< len(t) {
		if t[k] != .ON do continue
		open, closes := opening(cps[seq[k]])
		if open == 0 do continue
		if !closes {
			if len(stack) == 63 do break scan
			append(&stack, Open{open, k})
			continue
		}
		for s := len(stack) - 1; s >= 0; s -= 1 {
			if stack[s].cp != open do continue
			append(&pairs, [2]int{stack[s].at, k})
			resize(&stack, s)
			break
		}
	}
	sort_by(pairs[:], proc(a, b: [2]int) -> bool {return a[0] < b[0]})
	opposite: Bidi_Class = .L if e == .R else .R
	for pr in pairs {
		inside_e, inside_o := false, false
		for k in pr[0] + 1 ..< pr[1] {
			d := strong_dir(t[k])
			inside_e ||= d == e
			inside_o ||= d == opposite
		}
		if !inside_e && !inside_o do continue
		dir := e
		if !inside_e {
			before := sos
			for k := pr[0] - 1; k >= 0; k -= 1 {
				if d := strong_dir(t[k]); d != .ON {
					before = d
					break
				}
			}
			if before == opposite do dir = opposite
		}
		for b in pr {
			t[b] = dir
			for k := b + 1; k < len(t) && orig[seq[k]] == .NSM; k += 1 do t[k] = dir
		}
	}
}
