package skald

import "core:slice"
import "core:unicode/utf8"

// Bidi (UAX #9) for one line of text, which Skald shapes and reorders on
// its own: the bidi classes of its characters (bidi_tables.odin), their
// weak and neutral types resolved (W1-W7, N0-N2) as one isolating run
// sequence at the paragraph's level, the implicit levels (I1-I2), and
// white space at the line's end and before a tab back at the paragraph's
// level (L1). Explicit embeddings, overrides and isolates are not
// interpreted: their controls are boundary neutrals (BN), which the rules
// skip and which take the level of the character before them (X9).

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

// Bidi embedding levels of `text` (one line) per byte, in a paragraph right
// to left when `rtl` (temp-allocated): 0 or 2 for left-to-right characters
// and numbers, 1 for right-to-left ones (2 for numbers in a right-to-left
// paragraph). Nil for a left-to-right paragraph without right-to-left
// characters or Arabic numbers (all at 0).
@(private)
bidi_levels :: proc(text: string, rtl: bool) -> []u8 {
	if !rtl {
		needed := false
		for p := 0; p < len(text) && !needed; p += 1 {
			if text[p] < utf8.RUNE_SELF do continue
			cp, size := utf8.decode_rune_in_string(text[p:])
			c := bidi_class(cp)
			needed = c == .R || c == .AL || c == .AN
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

	// X9: the rules run over the characters other than BN.
	seq := make([dynamic]int, 0, n, context.temp_allocator)
	for c, j in orig do if c != .BN do append(&seq, j)
	m := len(seq)
	t := make([]Bidi_Class, m, context.temp_allocator)
	for j, k in seq do t[k] = orig[j]
	e: Bidi_Class = .R if rtl else .L // the embedding direction; sos and eos too
	// W1: a mark takes the type of what it follows.
	for k in 0 ..< m {
		if t[k] != .NSM do continue
		t[k] = e
		if k > 0 do t[k] = t[k - 1]
	}
	// W2, W3: a European number after Arabic letters is an Arabic number;
	// Arabic letters are right to left.
	last := e
	for &c in t {
		#partial switch c {
		case .L, .R: last = c
		case .AL:    last, c = .AL, .R
		case .EN:    if last == .AL do c = .AN
		}
	}
	// W4: one separator between two numbers of a kind joins them.
	for k in 1 ..< max(m - 1, 1) {
		if t[k] == .ES && t[k - 1] == .EN && t[k + 1] == .EN do t[k] = .EN
		if t[k] == .CS && t[k - 1] == t[k + 1] && (t[k - 1] == .EN || t[k - 1] == .AN) do t[k] = t[k - 1]
	}
	// W5: terminators next to a European number are part of it.
	for k := 0; k < m; {
		if t[k] != .ET {
			k += 1
			continue
		}
		j := k
		for j < m && t[j] == .ET do j += 1
		if (k > 0 && t[k - 1] == .EN) || (j < m && t[j] == .EN) do for q in k ..< j do t[q] = .EN
		k = j
	}
	// W6: other separators and terminators are neutral. W7: a European
	// number after left-to-right text (or at the start of a left-to-right
	// paragraph) is left to right.
	last = e
	for &c in t {
		#partial switch c {
		case .ES, .ET, .CS: c = .ON
		case .L, .R:        last = c
		case .EN:           if last == .L do c = .L
		}
	}
	bidi_brackets(t, orig, seq[:], cps, e)
	// N1, N2: neutrals between two of one direction take it, others the
	// embedding direction.
	for k := 0; k < m; {
		if strong_dir(t[k]) != .ON {
			k += 1
			continue
		}
		j := k
		for j < m && strong_dir(t[j]) == .ON do j += 1
		before, after := e, e
		if k > 0 do before = strong_dir(t[k - 1])
		if j < m do after = strong_dir(t[j])
		dir := before if before == after else e
		for q in k ..< j do t[q] = dir
		k = j
	}
	// I1, I2: the implicit levels.
	para: u8 = 1 if rtl else 0
	lv := make([]u8, n, context.temp_allocator)
	for j, k in seq {
		#partial switch t[k] {
		case .L:       lv[j] = para + 1 if rtl else para
		case .R:       lv[j] = para if rtl else para + 1
		case .EN, .AN: lv[j] = para + 1 if rtl else para + 2
		}
	}
	// X9: a BN takes the level of the character before it.
	for c, j in orig {
		if c != .BN do continue
		lv[j] = para
		if j > 0 do lv[j] = lv[j - 1]
	}
	// L1: tabs and paragraph separators, the white space before them and
	// the white space ending the line are at the paragraph's level.
	trailing := true
	for j := n - 1; j >= 0; j -= 1 {
		switch orig[j] {
		case .S, .B:  trailing = true
		case .WS, .BN:
		case .L, .R, .AL, .EN, .ES, .ET, .AN, .CS, .NSM, .ON: trailing = false
		}
		if trailing do lv[j] = para
	}
	levels := make([]u8, len(text), context.temp_allocator)
	for j in 0 ..< n do slice.fill(levels[at[j]:at[j + 1]], lv[j])
	return levels
}

// N0: paired brackets (BD16, among the neutrals of `t`) take the embedding
// direction `e` when it is inside them, else the other direction when that
// is inside and before them (or nothing strong is before them and it is
// the start's); marks after a bracket that changes follow it. `seq` maps
// `t` to the characters (`orig` classes, `cps`).
@(private = "file")
bidi_brackets :: proc(t, orig: []Bidi_Class, seq: []int, cps: []rune, e: Bidi_Class) {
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
	slice.sort_by(pairs[:], proc(a, b: [2]int) -> bool {return a[0] < b[0]})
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
			before := e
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
