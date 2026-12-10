#+build !js
package skald

import kbts "vendor:kb_text_shape"

// kb_text_shape through Odin's vendored native library. The web build links
// the same C code compiled to wasm (shape_kbts_web.odin).

@(private)
kb_new :: proc(font: []byte) -> ^kbts.shape_context {
	ctx := kbts.CreateShapeContext(kbts_heap, nil)
	if ctx == nil do return nil
	if kbts.ShapePushFontFromMemory(ctx, font, 0) == nil || kbts.ShapeError(ctx) != .NONE {
		kbts.DestroyShapeContext(ctx)
		return nil
	}
	return ctx
}

@(private)
kb_free :: proc(ctx: ^kbts.shape_context) {
	kbts.DestroyShapeContext(ctx)
}

// Shapes `text` (one direction: right to left when `rtl`; glyphs come in
// visual order) with `features` set; read the result with kb_run and
// kb_glyph.
@(private)
kb_shape :: proc(ctx: ^kbts.shape_context, text: string, features: []Feature, rtl := false) {
	kbts.ShapeBegin(ctx, .KBTS_DIRECTION_RTL if rtl else .KBTS_DIRECTION_LTR, .DONT_KNOW)
	for f in features do kbts.ShapePushFeature(ctx, f.tag, f.value)
	kbts.ShapeUtf8(ctx, text, .SOURCE_INDEX)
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

// Unicode breaks of `text` into `breaks` (directions resolved in a
// paragraph that is right to left when `rtl`); returns how many there are.
@(private)
kb_breaks :: proc(text: string, breaks: []kbts.break_type, rtl := false) -> int {
	flags := make([]kbts.break_flags, len(breaks), context.temp_allocator)
	nb, nf: i32
	kbts.BreakEntireStringUtf8(.KBTS_DIRECTION_RTL if rtl else .KBTS_DIRECTION_LTR, .NORMAL, {}, text, breaks, &nb, flags, &nf)
	return int(nb)
}
