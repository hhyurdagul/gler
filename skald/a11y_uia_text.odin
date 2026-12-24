#+build windows
package skald

import "base:runtime"
import win "core:sys/windows"
import "core:unicode"
import "core:unicode/utf8"

// A node's text to UI Automation's clients: the text pattern of fields and
// texts, and the ranges a screen reader moves over it by character, word and
// line. A range is a place in the text, not its characters: text that changes
// under one leaves it where it was, as far as the text still goes.

@(private)
uia_text := struct {
	using unknown: Uia_Unknown,
	selection:     Uia_Get,
	visible:       Uia_Get,
	of_child:      proc "system" (this: ^Uia_Slot, child: rawptr, out: ^rawptr) -> win.HRESULT,
	at_point:      proc "system" (this: ^Uia_Slot, p: [2]f64, out: ^rawptr) -> win.HRESULT,
	document:      Uia_Get,
	selectable:    Uia_Get_I32,
	// ITextProvider2
	of_annotation: proc "system" (this: ^Uia_Slot, annotation: rawptr, out: ^rawptr) -> win.HRESULT,
	caret:         proc "system" (this: ^Uia_Slot, active: ^i32, out: ^rawptr) -> win.HRESULT,
} {
	unknown = UIA_UNKNOWN,
	selection = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		// A field has a caret, an empty selection; a text one only where the
		// user selected in it.
		if .Editable not_in c.a.states && live(c.ui, c.ui.selected) != c.a.node.index {
			out^ = uia_array(nil)
			return win.S_OK
		}
		one := [1]rawptr{uia_range_of(&c, int(min(c.a.caret, c.a.anchor)), int(max(c.a.caret, c.a.anchor)))}
		out^ = uia_array(one[:])
		return win.S_OK
	},
	visible = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		if !uia_shows(c.a) {
			out^ = uia_array(nil)
			return win.S_OK
		}
		// From what is at the top left of its visible part to the bottom
		// right.
		text := a11y_text_of(c.a)
		from, to := 0, len(text)
		if at := a11y_offset_at(c.ui, c.a.node, text, {c.a.bounds.x + 1, c.a.bounds.y + 1}); at >= 0 do from = rune_offset(text, at)
		if at := a11y_offset_at(c.ui, c.a.node, text, {c.a.bounds.x + c.a.bounds.w - 1, c.a.bounds.y + c.a.bounds.h - 1}); at >= 0 do to = rune_offset(text, at)
		one := [1]rawptr{uia_range_of(&c, min(from, to), max(from, to))}
		out^ = uia_array(one[:])
		return win.S_OK
	},
	of_child = proc "system" (this: ^Uia_Slot, child: rawptr, out: ^rawptr) -> win.HRESULT {
		out^ = nil
		return COM_E_INVALIDARG // no element is a part of a text
	},
	at_point = proc "system" (this: ^Uia_Slot, p: [2]f64, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		text := a11y_text_of(c.a)
		at := a11y_offset_at(c.ui, c.a.node, text, uia_in_window(c.ui, p.x, p.y))
		if at < 0 do return COM_E_INVALIDARG
		byte_at := rune_offset(text, at)
		out^ = uia_range_of(&c, byte_at, byte_at)
		return win.S_OK
	},
	document = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		out^ = uia_range_of(&c, 0, len(a11y_text_of(c.a)))
		return win.S_OK
	},
	selectable = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(.Editable in c.a.states || selectable(c.ui, c.a.node.index)) // one, or none
		return r
	},
	of_annotation = proc "system" (this: ^Uia_Slot, annotation: rawptr, out: ^rawptr) -> win.HRESULT {
		out^ = nil
		return COM_E_INVALIDARG
	},
	caret = proc "system" (this: ^Uia_Slot, active: ^i32, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		active^ = 0
		c, r := uia_enter(this)
		if r < 0 do return r
		active^ = i32(.Focused in c.a.states && window_focused(c.ui))
		out^ = uia_range_of(&c, int(c.a.caret), int(c.a.caret))
		return win.S_OK
	},
}

// A new range over bytes `from` to `to` of the node's text.
@(private)
uia_range_of :: proc(c: ^Uia_Call, from, to: int) -> rawptr {
	return &uia_make(c.link, .Range, c.a.node, from, to).slots[0]
}

// Text units (TextUnit).
@(private)
Uia_Unit :: enum i32 {
	Character,
	Format,
	Word,
	Line,
	Paragraph,
	Page,
	Document,
}

// Begins a call on a range: also its node's text, with its ends within it.
@(private)
uia_enter_range :: proc(this: ^Uia_Slot) -> (c: Uia_Call, text: string, r: win.HRESULT) {
	c, r = uia_enter(this)
	if r < 0 do return
	text = a11y_text_of(c.a)
	o := this.object
	o.from = rune_start(text, clamp(o.from, 0, len(text)))
	o.to = rune_start(text, clamp(o.to, o.from, len(text)))
	return
}

// The range another range pointer from outside is, when it is one of ours
// over the same text (nil else): the caller's to release.
@(private)
uia_other_range :: proc(this: ^Uia_Slot, other: ^^Uia_Unknown) -> ^Uia_Object {
	if other == nil do return nil
	found: rawptr
	if other^.query((^Uia_Slot)(other), &IID_OWN_RANGE, &found) < 0 do return nil
	o := (^Uia_Slot)(found).object
	if o.link != this.object.link || o.node != this.object.node {
		uia_release(&o.slots[0])
		return nil
	}
	return o
}

// Where `text`'s units begin, and its end: from 0 up, at least [0, ...,
// len(text)] with every unit between two of them (an empty last line is at
// the end itself, twice).
@(private)
uia_stops :: proc(c: ^Uia_Call, text: string, unit: Uia_Unit) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	append(&out, 0)
	switch unit {
	case .Character:
		bounds := grapheme_bounds(c.ui, text)
		for at in 1 ..< len(text) do if bounds[at] do append(&out, at)
	case .Word: // a word and the spaces after it
		space :: proc(ch: u8) -> bool {return ch == ' ' || ch == '\t' || ch == '\n'}
		for at in 1 ..< len(text) do if space(text[at - 1]) && !space(text[at]) do append(&out, at)
	case .Line, .Paragraph:
		if lines := a11y_visual_lines(c.ui, c.a, text) if unit == .Line else nil; lines != nil {
			// (Offsets in characters, ascending.)
			chars, k := i32(0), 1
			for _, at in text {
				if k < len(lines) && lines[k] == chars {
					append(&out, at)
					k += 1
				}
				chars += 1
			}
		} else {
			for at in 1 ..< len(text) do if text[at - 1] == '\n' do append(&out, at)
		}
		if len(text) > 0 && text[len(text) - 1] == '\n' do append(&out, len(text))
	case .Format, .Page, .Document: // the text has one format and no pages
	}
	append(&out, len(text))
	return out[:]
}

// The unit (its place in `stops`) that offset `at` is in: at the text's end
// the last.
@(private)
uia_unit_at :: proc(stops: []int, at: int) -> int {
	k := 0
	for s, j in stops[:len(stops) - 1] do if s <= at do k = j
	return k
}

// Offset `at` moved over `count` units, and how many it moved: from inside a
// unit, back to its start or on to the next one's is one.
@(private)
uia_moved :: proc(stops: []int, at, count: int) -> (to, moved: int) {
	to = at
	for moved < count {
		next := -1
		for s in stops do if s > to {
			next = s
			break
		}
		if next < 0 do break
		to = next
		moved += 1
	}
	for moved > count {
		before := -1
		#reverse for s in stops do if s < to {
			before = s
			break
		}
		if before < 0 do break
		to = before
		moved -= 1
	}
	return
}

@(private)
uia_range := struct {
	using unknown:    Uia_Unknown,
	clone:            Uia_Get,
	compare:          proc "system" (this: ^Uia_Slot, other: ^^Uia_Unknown, out: ^i32) -> win.HRESULT,
	compare_ends:     proc "system" (this: ^Uia_Slot, end: i32, other: ^^Uia_Unknown, other_end: i32, out: ^i32) -> win.HRESULT,
	expand:           proc "system" (this: ^Uia_Slot, unit: Uia_Unit) -> win.HRESULT,
	find_attribute:   proc "system" (this: ^Uia_Slot, id: i32, value: Uia_Variant, backward: win.BOOL, out: ^rawptr) -> win.HRESULT,
	find_text:        proc "system" (this: ^Uia_Slot, text: win.BSTR, backward, ignore_case: win.BOOL, out: ^rawptr) -> win.HRESULT,
	attribute:        proc "system" (this: ^Uia_Slot, id: i32, out: ^Uia_Variant) -> win.HRESULT,
	rects:            Uia_Get,
	element:          Uia_Get,
	text:             proc "system" (this: ^Uia_Slot, max_length: i32, out: ^win.BSTR) -> win.HRESULT,
	move:             proc "system" (this: ^Uia_Slot, unit: Uia_Unit, count: i32, out: ^i32) -> win.HRESULT,
	move_end:         proc "system" (this: ^Uia_Slot, end: i32, unit: Uia_Unit, count: i32, out: ^i32) -> win.HRESULT,
	move_end_to:      proc "system" (this: ^Uia_Slot, end: i32, other: ^^Uia_Unknown, other_end: i32) -> win.HRESULT,
	select:           Uia_Act,
	add_to:           Uia_Act,
	remove_from:      Uia_Act,
	show:             proc "system" (this: ^Uia_Slot, to_top: win.BOOL) -> win.HRESULT,
	children:         Uia_Get,
} {
	unknown = UIA_UNKNOWN,
	clone = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, _, r := uia_enter_range(this)
		if r >= 0 do out^ = uia_range_of(&c, this.object.from, this.object.to)
		return r
	},
	compare = proc "system" (this: ^Uia_Slot, other: ^^Uia_Unknown, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = 0
		_, _, r := uia_enter_range(this)
		if r < 0 do return r
		if o := uia_other_range(this, other); o != nil {
			out^ = i32(o.from == this.object.from && o.to == this.object.to)
			uia_release(&o.slots[0])
		}
		return win.S_OK
	},
	compare_ends = proc "system" (this: ^Uia_Slot, end: i32, other: ^^Uia_Unknown, other_end: i32, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = 0
		_, _, r := uia_enter_range(this)
		if r < 0 do return r
		o := uia_other_range(this, other)
		if o == nil do return COM_E_INVALIDARG
		out^ = i32((this.object.from if end == 0 else this.object.to) - (o.from if other_end == 0 else o.to))
		uia_release(&o.slots[0])
		return win.S_OK
	},
	expand = proc "system" (this: ^Uia_Slot, unit: Uia_Unit) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, text, r := uia_enter_range(this)
		if r < 0 do return r
		o := this.object
		if unit == .Character && o.from == len(text) { // after the last: none
			o.to = o.from
			return win.S_OK
		}
		stops := uia_stops(&c, text, unit)
		k := uia_unit_at(stops, o.from)
		o.from, o.to = stops[k], stops[k + 1]
		return win.S_OK
	},
	find_attribute = proc "system" (this: ^Uia_Slot, id: i32, value: Uia_Variant, backward: win.BOOL, out: ^rawptr) -> win.HRESULT {
		out^ = nil
		return win.S_OK
	},
	find_text = proc "system" (this: ^Uia_Slot, wanted: win.BSTR, backward, ignore_case: win.BOOL, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, text, r := uia_enter_range(this)
		if r < 0 do return r
		sought := uia_string(wanted)
		if sought == "" do return COM_E_INVALIDARG
		// How many bytes at the start of `s` are `sought`, 0 for not.
		starts_with :: proc(s, sought: string, ignore_case: bool) -> int {
			at := 0
			for want in sought {
				if at >= len(s) do return 0
				got, n := utf8.decode_rune_in_string(s[at:])
				if got != want && !(ignore_case && unicode.to_lower(got) == unicode.to_lower(want)) do return 0
				at += n
			}
			return at
		}
		from, to := this.object.from, this.object.to
		for _, at in text[from:to] {
			n := starts_with(text[from + at:to], sought, bool(ignore_case))
			if n == 0 do continue
			if out^ != nil do uia_release((^Uia_Slot)(out^))
			out^ = uia_range_of(&c, from + at, from + at + n)
			if !backward do break
		}
		return win.S_OK
	},
	attribute = proc "system" (this: ^Uia_Slot, id: i32, out: ^Uia_Variant) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = {}
		c, _, r := uia_enter_range(this)
		if r < 0 do return r
		if id == 40015 { // IsReadOnly
			out^ = uia_v_bool(!uia_writable(c.a))
			return win.S_OK
		}
		out.vt = VT_UNKNOWN
		return c.b.core.UiaGetReservedNotSupportedValue(&out.unknown)
	},
	rects = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, _, r := uia_enter_range(this)
		if r < 0 do return r
		boxes := a11y_text_rects(c.ui, c.a, this.object.from, this.object.to)
		out^ = SafeArrayCreateVector(VT_R8, 0, win.ULONG(4 * len(boxes)))
		for box, k in boxes {
			numbers := transmute([4]f64)uia_on_screen(c.ui, box)
			for &v, j in numbers {
				index := win.LONG(4 * k + j)
				SafeArrayPutElement(out^, &index, &v)
			}
		}
		return win.S_OK
	},
	element = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r >= 0 do out^ = uia_give(uia_element(c.ui, c.a.node))
		return r
	},
	text = proc "system" (this: ^Uia_Slot, max_length: i32, out: ^win.BSTR) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		if max_length < -1 do return COM_E_INVALIDARG
		_, text, r := uia_enter_range(this)
		if r < 0 do return r
		wide := win.utf8_to_utf16(text[this.object.from:this.object.to], context.temp_allocator)
		if n := int(max_length); n >= 0 && n < len(wide) {
			if n > 0 && wide[n] >= 0xdc00 && wide[n] < 0xe000 do n -= 1 // not half a character
			wide = wide[:n]
		}
		out^ = SysAllocStringLen(raw_data(wide), win.UINT(len(wide)))
		return win.S_OK
	},
	move = proc "system" (this: ^Uia_Slot, unit: Uia_Unit, count: i32, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = 0
		c, text, r := uia_enter_range(this)
		if r < 0 do return r
		if count == 0 do return win.S_OK
		o := this.object
		stops := uia_stops(&c, text, unit)
		if o.from == o.to { // a caret stays one
			to, moved := uia_moved(stops, o.from, int(count))
			o.from, o.to = to, to
			out^ = i32(moved)
			return win.S_OK
		}
		// A range moves as whole units: it is the one it begins in, then that
		// many further.
		at := uia_unit_at(stops, o.from)
		to := clamp(at + int(count), 0, len(stops) - 2)
		o.from, o.to = stops[to], stops[to + 1]
		out^ = i32(to - at)
		return win.S_OK
	},
	move_end = proc "system" (this: ^Uia_Slot, end: i32, unit: Uia_Unit, count: i32, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = 0
		c, text, r := uia_enter_range(this)
		if r < 0 do return r
		o := this.object
		to, moved := uia_moved(uia_stops(&c, text, unit), o.from if end == 0 else o.to, int(count))
		uia_set_end(o, end, to)
		out^ = i32(moved)
		return win.S_OK
	},
	move_end_to = proc "system" (this: ^Uia_Slot, end: i32, other: ^^Uia_Unknown, other_end: i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		_, text, r := uia_enter_range(this)
		if r < 0 do return r
		o := uia_other_range(this, other)
		if o == nil do return COM_E_INVALIDARG
		uia_set_end(this.object, end, rune_start(text, clamp(o.from if other_end == 0 else o.to, 0, len(text))))
		uia_release(&o.slots[0])
		return win.S_OK
	},
	select = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_range_select(this, this.object.from, this.object.to)
	},
	add_to = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, _, r := uia_enter_range(this)
		if r < 0 do return r
		if c.a.caret != c.a.anchor do return UIA_E_INVALIDOPERATION // a text has one
		return uia_range_select(this, this.object.from, this.object.to)
	},
	remove_from = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_range_select(this, this.object.to, this.object.to)
	},
	show = proc "system" (this: ^Uia_Slot, to_top: win.BOOL) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r < 0 do return r
		if !c.ui.window.os.pumping do return RPC_E_SERVERCALL_RETRYLATER
		a11y_scroll(c.ui, c.a.node, .Anywhere)
		return uia_acted(c.ui, true)
	},
	children = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		out^ = uia_array(nil)
		return win.S_OK
	},
}

// Moves one end of a range; past the other end it takes that along.
@(private)
uia_set_end :: proc(o: ^Uia_Object, end: i32, at: int) {
	if end == 0 {
		o.from = at
		o.to = max(o.to, at)
	} else {
		o.to = at
		o.from = min(o.from, at)
	}
}

@(private)
uia_range_select :: proc(this: ^Uia_Slot, from, to: int) -> win.HRESULT {
	c, r := uia_enter_act(this)
	if r < 0 do return r
	text := a11y_text_of(c.a)
	return uia_acted(c.ui, a11y_select(c.ui, c.a.node, text, int(a11y_chars(text, from)), int(a11y_chars(text, to))))
}
