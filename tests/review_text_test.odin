package skald_tests

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Bugs a review of the text code found: fonts, shaping, editing.

// --- An allocator that shows use after free ---

// `backing`, but freed memory is filled with 0xDD first and a resize always
// moves: what still reads it (a freed string, a pointer into a dynamic array
// that grew) shows, in any build.
poison_allocator :: proc(backing: ^mem.Allocator) -> mem.Allocator {
	return {poison_proc, backing}
}

@(private = "file")
Poison_Head :: struct {
	base: rawptr,
	size: int,
}

@(private = "file")
poison_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	backing := (^mem.Allocator)(data)^
	drop :: proc(backing: mem.Allocator, p: rawptr, loc: runtime.Source_Code_Location) {
		if p == nil do return
		h := (^Poison_Head)(uintptr(p) - 16)^
		mem.set(p, 0xDD, h.size)
		mem.free(h.base, backing, loc)
	}
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size == 0 {
			if mode == .Resize || mode == .Resize_Non_Zeroed do drop(backing, old_memory, loc)
			return nil, nil
		}
		align := max(alignment, 16)
		raw, err := mem.alloc_bytes(size + align + 16, 16, backing, loc)
		if err != nil do return nil, err
		p := rawptr((uintptr(raw_data(raw)) + 16 + uintptr(align) - 1) &~ (uintptr(align) - 1))
		(^Poison_Head)(uintptr(p) - 16)^ = {raw_data(raw), size}
		if (mode == .Resize || mode == .Resize_Non_Zeroed) && old_memory != nil {
			h := (^Poison_Head)(uintptr(old_memory) - 16)^
			mem.copy(p, old_memory, min(size, h.size))
			drop(backing, old_memory, loc)
		}
		return ([^]byte)(p)[:size], nil
	case .Free:
		drop(backing, old_memory, loc)
		return nil, nil
	case .Free_All, .Query_Features, .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}

// new_ui on a poison allocator.
@(private = "file")
poison_ui :: proc(backing: ^mem.Allocator, css: string) -> ^sk.UI {
	context.allocator = poison_allocator(backing)
	return new_ui(css)
}

@(private = "file")
RICH_CSS :: `#root { align-items: start } #ed { width: 300px; font-size: 16px } .b { font-weight: 700 } .hide { display: none }`

// "text" in span "|" separated: each span's class and text.
@(private = "file")
rich_shape :: proc(ui: ^sk.UI, p: sk.Node) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s, k in sk.rich_spans(ui, p) {
		if k > 0 do strings.write_byte(&b, '|')
		strings.write_string(&b, s.class)
		strings.write_byte(&b, ':')
		strings.write_string(&b, s.text)
	}
	return strings.to_string(b)
}

@(private = "file")
rich_para :: proc(ui: ^sk.UI, children: []sk.Desc) -> (p: sk.Node) {
	sk.mount(ui, sk.col(id = "root", children = {sk.para(id = "ed", editable = true, children = children, ref = &p)}))
	sk.update(ui)
	sk.focus(ui, p)
	return
}

// A style set at the caret is freed when the typing takes it: the new span
// must have a copy of it by then.
@(test)
review_text_pending_style_outlives_the_edit :: proc(t: ^testing.T) {
	backing := context.allocator
	ui := poison_ui(&backing, RICH_CSS)
	defer sk.destroy(ui)
	p := rich_para(ui, {sk.span("Hello world")})
	sk.set_selection(ui, p, 5, 5)
	sk.rich_set_class(ui, p, 5, 5, "b", true)
	sk.text_input(ui, "!")
	testing.expect_value(t, rich_shape(ui, p), ":Hello|b:!|: world")
}

// A composition in a pending style splits the span at the caret for a while:
// an edit during it (the app's, or a key's) ends it, which joins the parts
// again and frees their texts, before it reads the spans.
@(test)
review_text_edit_during_a_styled_composition :: proc(t: ^testing.T) {
	backing := context.allocator
	ui := poison_ui(&backing, RICH_CSS)
	defer sk.destroy(ui)
	p := rich_para(ui, {sk.span("Hello world")})
	compose :: proc(ui: ^sk.UI, p: sk.Node) {
		sk.set_text(ui, p, "Hello world")
		sk.set_selection(ui, p, 5, 5)
		sk.rich_set_class(ui, p, 5, 5, "b", true)
		sk.set_preedit(ui, "xyz")
		sk.update(ui)
	}
	compose(ui, p)
	sk.key_down(ui, .Backspace)
	testing.expect_value(t, rich_shape(ui, p), ":Hell world")
	compose(ui, p)
	sk.rich_replace(ui, p, 0, 5, {{text = "Bye"}})
	testing.expect_value(t, rich_shape(ui, p), ":Bye world")
	compose(ui, p)
	sk.rich_set_class(ui, p, 0, 5, "b", true)
	testing.expect_value(t, rich_shape(ui, p), "b:Hello|: world")
	compose(ui, p)
	sk.set_text(ui, p, "new")
	testing.expect_value(t, rich_shape(ui, p), ":new")
}
