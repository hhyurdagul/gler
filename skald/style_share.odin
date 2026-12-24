package skald

// Nodes with equal styles share one (`Node_Data.style`): the rows of a list,
// and every leaf no rule tells apart, hold a pointer instead of 632 bytes
// each. A shared style is never written: a node whose style changes takes
// another (`style_set`). One that a transition or an animation moves has its
// own, overwritten at each tick.
@(private)
Shared_Block :: struct {
	using style: Style, // first: a node's `style` points here
	hash:        u64,   // its key in `UI.styles`, 0 when it is one node's own
	refs:        u32,   // nodes that hold it
}

// The style of a node not styled yet: all zero, held by any number.
@(private)
NO_STYLE: Shared_Block

// Whether two styles are the same, byte for byte (pooled values by their
// record). In words, which the compiler takes several at a time.
@(private)
equal_styles :: proc(a, b: ^Style) -> bool {
	x, y := (^Style_Words)(a), (^Style_Words)(b)
	changed: u32
	for w in 0 ..< len(x) do changed |= x[w] ~ y[w]
	return changed == 0
}

@(private)
style_hash :: proc(s: ^Style) -> u64 {
	h: u64 = 0xcbf29ce484222325
	// (A multiplication alone never carries a difference down: values that
	// differ in their high bits, as floats do, collided.)
	for w in (^[size_of(Style) / 8]u64)(s) {
		h = (h ~ w) * 0x9E3779B97F4A7C15
		h ~= h >> 32
	}
	for w in (^Style_Words)(s)[size_of(Style) / 8 * 2:] do h = (h ~ u64(w)) * 0x9E3779B97F4A7C15
	return max(h, 1)
}

// Gives node `i` the style `s` (copied); `own`: it will change every frame,
// so it is not looked up among the shared ones.
@(private)
style_set :: proc(ui: ^UI, i: u32, s: ^Style, own := false) {
	have := (^Shared_Block)(ui.nodes[i].style)
	if own && have.refs == 1 {
		if have.hash != 0 do delete_key(&ui.styles, have.hash)
		have.hash = 0
		have.style = s^
		return
	}
	h: u64
	b: ^Shared_Block
	took := ui.memo.took
	if took != nil && took.block != nil && !own && equal_styles(&took.block.style, s) {
		b = took.block // as its like had it
	} else if !own {
		// (An equal style behind a hash that was freed is found no more: it
		// is only held twice.)
		for h = style_hash(s);; h += 1 {
			b = ui.styles[h] // nil: no style has it
			if b == nil || equal_styles(&b.style, s) do break
		}
	}
	if b == nil {
		b = new(Shared_Block, ui.allocator)
		b.style, b.hash = s^, h
		if h != 0 do ui.styles[h] = b
	}
	if took != nil && took.block == nil && !own {
		took.block = b
		b.refs += 1
	}
	b.refs += 1
	ui.nodes[i].style = &b.style
	style_unref(ui, have)
}

// Takes node `i`'s style away: it is going.
@(private)
style_drop :: proc(ui: ^UI, i: u32) {
	have := (^Shared_Block)(ui.nodes[i].style)
	ui.nodes[i].style = &NO_STYLE.style
	style_unref(ui, have)
}

@(private)
style_unref :: proc(ui: ^UI, b: ^Shared_Block) {
	if b == &NO_STYLE do return
	b.refs -= 1
	if b.refs > 0 do return
	when CHECKED do assert(b.hash == 0 || b.hash - style_hash(&b.style) < 64, "skald: a shared style was written to")
	if b.hash != 0 do delete_key(&ui.styles, b.hash)
	free(b, ui.allocator)
}
