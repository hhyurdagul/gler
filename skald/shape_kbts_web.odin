#+build js
package skald

import "base:runtime"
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
	ShapeBeginManualRuns :: proc(Context: ^kbts.shape_context) ---
	ShapeNextManualRun :: proc(Context: ^kbts.shape_context, Direction: kbts.direction, Script: kbts.script) ---
	ShapeEndManualRuns :: proc(Context: ^kbts.shape_context) ---
	ShapePushFeature :: proc(Context: ^kbts.shape_context, FeatureTag: kbts.feature_tag, Value: c.int) ---
	ShapePopFeature :: proc(Context: ^kbts.shape_context, FeatureTag: kbts.feature_tag) -> b32 ---
	ShapeRun :: proc(Context: ^kbts.shape_context, Run: ^kbts.run) -> b32 ---
	GlyphIteratorNext :: proc(It: ^kbts.glyph_iterator, Glyph: ^^kbts.glyph) -> b32 ---
	BreakBegin :: proc(State: ^kbts.break_state, ParagraphDirection: kbts.direction, JapaneseLineBreakStyle: kbts.japanese_line_break_style, ConfigFlags: kbts.break_config_flags) ---
	BreakAddCodepoint :: proc(State: ^kbts.break_state, Codepoint: rune, PositionIncrement: c.int, EndOfText: b32) ---
	Break :: proc(State: ^kbts.break_state, Break: ^kbts.break_type) -> b32 ---
}

@(private)
kb_new :: proc(font: []byte, index: int, heap: ^runtime.Allocator) -> ^kbts.shape_context {
	ctx := CreateShapeContext(kbts_heap, heap)
	if ctx == nil do return nil
	if ShapePushFontFromMemory(ctx, raw_data(font), c.int(len(font)), c.int(index)) == nil || ShapeError(ctx) != .NONE {
		DestroyShapeContext(ctx)
		return nil
	}
	return ctx
}

@(private)
kb_free :: proc(ctx: ^kbts.shape_context) {
	if ctx != nil do DestroyShapeContext(ctx)
}

@(private)
kb_shape :: proc(ctx: ^kbts.shape_context, text: string, features: []Feature, rtl := false, latin := false) {
	ShapeBegin(ctx, .KBTS_DIRECTION_RTL if rtl else .KBTS_DIRECTION_LTR, .DONT_KNOW)
	for f in features do ShapePushFeature(ctx, f.tag, c.int(f.value))
	if latin {
		ShapeBeginManualRuns(ctx)
		ShapeNextManualRun(ctx, .KBTS_DIRECTION_LTR, .LATIN)
	}
	ShapeUtf8(ctx, raw_data(text), c.int(len(text)), .SOURCE_INDEX)
	if latin do ShapeEndManualRuns(ctx)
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

// The streaming break API (kb_breaks in shape.odin drives it).
@(private)
kb_break_begin :: proc(state: ^kbts.break_state) {
	BreakBegin(state, .KBTS_DIRECTION_LTR, .NORMAL, {})
}

@(private)
kb_break_add :: proc(state: ^kbts.break_state, cp: rune, size: int, last: bool) {
	BreakAddCodepoint(state, cp, c.int(size), b32(last))
}

@(private)
kb_break_next :: proc(state: ^kbts.break_state, b: ^kbts.break_type) -> bool {
	return bool(Break(state, b))
}
