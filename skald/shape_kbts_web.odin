#+build js
package skald

import "core:c"
import kbts "vendor:kb_text_shape"

// kb_text_shape compiled to wasm32 by `make web` (web/kb_text_shape_wasm.c):
// the same C code as the native library, linked into the module. The types
// are Odin's vendored bindings'.

foreign import kbts_wasm "../build/web/kb_text_shape.wasm.o"

@(default_calling_convention = "c", link_prefix = "kbts_", private)
foreign kbts_wasm {
	CreateShapeContext :: proc(Allocator: kbts.allocator_function, AllocatorData: rawptr) -> ^kbts.shape_context ---
	DestroyShapeContext :: proc(Context: ^kbts.shape_context) ---
	ShapePushFontFromMemory :: proc(Context: ^kbts.shape_context, Memory: rawptr, Size: c.int, FontIndex: c.int) -> ^kbts.font ---
	ShapeError :: proc(Context: ^kbts.shape_context) -> kbts.shape_error ---
	ShapeBegin :: proc(Context: ^kbts.shape_context, ParagraphDirection: kbts.direction, Language: kbts.language) ---
	ShapeUtf8 :: proc(Context: ^kbts.shape_context, Utf8: [^]byte, Length: c.int, UserIdGenerationMode: kbts.user_id_generation_mode) ---
	ShapeEnd :: proc(Context: ^kbts.shape_context) ---
	ShapePushFeature :: proc(Context: ^kbts.shape_context, FeatureTag: kbts.feature_tag, Value: c.int) ---
	ShapePopFeature :: proc(Context: ^kbts.shape_context, FeatureTag: kbts.feature_tag) -> b32 ---
	ShapeRun :: proc(Context: ^kbts.shape_context, Run: ^kbts.run) -> b32 ---
	GlyphIteratorNext :: proc(It: ^kbts.glyph_iterator, Glyph: ^^kbts.glyph) -> b32 ---
	BreakEntireStringUtf8 :: proc(Direction: kbts.direction, JapaneseLineBreakStyle: kbts.japanese_line_break_style, ConfigFlags: kbts.break_config_flags, Utf8: [^]byte, Length: c.int, Breaks: [^]kbts.break_type, BreakCapacity: c.int, BreakCount: ^c.int, BreakFlags: [^]kbts.break_flags, BreakFlagCapacity: c.int, BreakFlagCount: ^c.int) ---
}

@(private)
kb_new :: proc(font: []byte) -> ^kbts.shape_context {
	ctx := CreateShapeContext(kbts_heap, nil)
	if ctx == nil do return nil
	if ShapePushFontFromMemory(ctx, raw_data(font), c.int(len(font)), 0) == nil || ShapeError(ctx) != .NONE {
		DestroyShapeContext(ctx)
		return nil
	}
	return ctx
}

@(private)
kb_free :: proc(ctx: ^kbts.shape_context) {
	DestroyShapeContext(ctx)
}

@(private)
kb_shape :: proc(ctx: ^kbts.shape_context, text: string, features: []Feature, rtl := false) {
	ShapeBegin(ctx, .KBTS_DIRECTION_RTL if rtl else .KBTS_DIRECTION_LTR, .DONT_KNOW)
	for f in features do ShapePushFeature(ctx, f.tag, c.int(f.value))
	ShapeUtf8(ctx, raw_data(text), c.int(len(text)), .SOURCE_INDEX)
	for f in features do _ = ShapePopFeature(ctx, f.tag)
	ShapeEnd(ctx)
}

@(private)
kb_run :: proc(ctx: ^kbts.shape_context, run: ^kbts.run) -> bool {
	return bool(ShapeRun(ctx, run))
}

@(private)
kb_glyph :: proc(run: ^kbts.run) -> (^kbts.glyph, bool) {
	g: ^kbts.glyph
	ok := GlyphIteratorNext(&run.Glyphs, &g)
	return g, bool(ok)
}

@(private)
kb_breaks :: proc(text: string, breaks: []kbts.break_type, rtl := false) -> int {
	flags := make([]kbts.break_flags, len(breaks), context.temp_allocator)
	nb, nf: c.int
	BreakEntireStringUtf8(.KBTS_DIRECTION_RTL if rtl else .KBTS_DIRECTION_LTR, .NORMAL, {}, raw_data(text), c.int(len(text)), raw_data(breaks), c.int(len(breaks)), &nb, raw_data(flags), c.int(len(flags)), &nf)
	return int(nb)
}
