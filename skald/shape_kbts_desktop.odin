#+build !js
package skald

import "base:runtime"
import kbts "vendor:kb_text_shape"

// kb_text_shape through Odin's vendored native library. The web build links
// the same C code compiled to wasm (shape_kbts_web.odin).

@(private)
kb_new :: proc(font: []byte, index: int, heap: ^runtime.Allocator) -> ^kbts.shape_context {
	ctx := kbts.CreateShapeContext(kbts_heap, heap)
	if ctx == nil do return nil
	if kbts.ShapePushFontFromMemory(ctx, font, i32(index)) == nil || kbts.ShapeError(ctx) != .NONE {
		kbts.DestroyShapeContext(ctx)
		return nil
	}
	return ctx
}

@(private)
kb_free :: proc(ctx: ^kbts.shape_context) {
	if ctx != nil do kbts.DestroyShapeContext(ctx)
}

// Shapes `text` (one direction: right to left when `rtl`; glyphs come in
// visual order) with `features` set; read the result with kb_run and
// kb_glyph. `latin`: it is one left-to-right run of Latin (latin_run), so
// kb_text_shape need not look for the runs' ends.
@(private)
kb_shape :: proc(ctx: ^kbts.shape_context, text: string, features: []Feature, rtl := false, latin := false) {
	kbts.ShapeBegin(ctx, .KBTS_DIRECTION_RTL if rtl else .KBTS_DIRECTION_LTR, .DONT_KNOW)
	for f in features do kbts.ShapePushFeature(ctx, f.tag, f.value)
	if latin {
		kbts.ShapeBeginManualRuns(ctx)
		kbts.ShapeNextManualRun(ctx, .KBTS_DIRECTION_LTR, .LATIN)
	}
	kbts.ShapeUtf8(ctx, text, .SOURCE_INDEX)
	if latin do kbts.ShapeEndManualRuns(ctx)
	for f in features do _ = kbts.ShapePopFeature(ctx, f.tag)
	kbts.ShapeEnd(ctx)
}

@(private)
kb_run :: proc(ctx: ^kbts.shape_context, run: ^kbts.run) -> bool {
	r, ok := kbts.ShapeRun(ctx)
	run^ = r
	return bool(ok)
}

@(private)
kb_glyph :: proc(run: ^kbts.run) -> (^kbts.glyph, bool) {
	g, ok := kbts.GlyphIteratorNext(&run.Glyphs)
	return g, bool(ok)
}

// The streaming break API (kb_breaks in shape.odin drives it).
@(private)
kb_break_begin :: proc(state: ^kbts.break_state) {
	kbts.BreakBegin(state, .KBTS_DIRECTION_LTR, .NORMAL, {})
}

@(private)
kb_break_add :: proc(state: ^kbts.break_state, cp: rune, size: int, last: bool) {
	kbts.BreakAddCodepoint(state, cp, i32(size), b32(last))
}

@(private)
kb_break_next :: proc(state: ^kbts.break_state, b: ^kbts.break_type) -> bool {
	r, ok := kbts.Break(state)
	b^ = r
	return bool(ok)
}
