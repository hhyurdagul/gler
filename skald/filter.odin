package skald

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import css "css"
import raster "raster"

// CSS `filter` and `backdrop-filter`: lists of filter functions, kept with
// their lengths' units until the style is computed (raster/filter.odin
// applies them).

@(private)
Filter_Spec :: struct {
	kind:    raster.Filter_Kind,
	amount:  f32,       // the factor, or hue-rotate's degrees
	lengths: [3]Length, // blur: radius; drop-shadow: x, y, blur radius
	color:   Color,
	current: bool, // drop-shadow without a color: currentcolor
}

@(private)
Filter_Specs :: struct {
	ops:   [raster.MAX_FILTERS]Filter_Spec,
	count: u8,
}

// `none`, or filter functions separated by spaces.
@(private)
parse_filters :: proc(name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	prop := Prop.Backdrop_Filter if name == "backdrop-filter" else Prop.Filter
	list: Filter_Specs
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{prop, value_ptr(out, list)})
		return ""
	}
	for c in comps {
		if c.tok.kind == .Url || (c.tok.kind == .Function && strings.to_lower(c.tok.text, context.temp_allocator) == "url") {
			return fmt.tprintf("'%s' with url() (SVG filters) is not supported", name)
		}
		if c.tok.kind != .Function do return fmt.tprintf("invalid value %s in '%s' (expected none or filter functions)", css.token_string(c.tok), name)
		if int(list.count) == raster.MAX_FILTERS do return fmt.tprintf("'%s' takes at most %d functions", name, raster.MAX_FILTERS)
		op, err := parse_filter_fn(c)
		if err != "" do return err
		list.ops[list.count] = op
		list.count += 1
	}
	append(out, Prop_Value{prop, value_ptr(out, list)})
	return ""
}

@(private)
parse_filter_fn :: proc(c: Component) -> (op: Filter_Spec, err: string) {
	fn := c.tok.text
	name := strings.to_lower(fn, context.temp_allocator)
	args, serr := split_components(c.args)
	if serr != "" do return {}, serr
	for a in args do if a.tok.kind == .Comma do return {}, fmt.tprintf("'%s()' takes values separated by spaces", fn)
	op.amount = 1
	switch name {
	case "blur":
		op.kind = .Blur
		if len(args) > 1 do return {}, "'blur()' takes one length"
		if len(args) == 1 {
			op.lengths[0], err = parse_length(args[0], fn, {})
		}
	case "brightness", "contrast", "grayscale", "invert", "opacity", "saturate", "sepia":
		switch name {
		case "brightness": op.kind = .Brightness
		case "contrast":   op.kind = .Contrast
		case "grayscale":  op.kind = .Grayscale
		case "invert":     op.kind = .Invert
		case "opacity":    op.kind = .Opacity
		case "saturate":   op.kind = .Saturate
		case "sepia":      op.kind = .Sepia
		}
		if len(args) > 1 do return {}, fmt.tprintf("'%s()' takes one number or percentage", fn)
		if len(args) == 1 {
			a := args[0]
			#partial switch a.tok.kind {
			case .Number:     op.amount = clamp_length(f32(a.tok.num))
			case .Percentage: op.amount = clamp_length(f32(a.tok.num)) / 100
			case:             return {}, fmt.tprintf("invalid value %s in '%s()' (expected a number or percentage)", css.token_string(a.tok), fn)
			}
			if op.amount < 0 do return {}, fmt.tprintf("negative value in '%s()'", fn)
		}
	case "hue-rotate":
		op.kind, op.amount = .Hue_Rotate, 0
		if len(args) > 1 do return {}, "'hue-rotate()' takes one angle"
		if len(args) == 1 do op.amount, err = parse_angle(args[0], fn)
	case "drop-shadow":
		op.kind, op.current = .Drop_Shadow, true
		lengths := 0
		have_color := false
		for a in args {
			if a.tok.kind == .Dimension || a.tok.kind == .Number {
				if lengths == 3 do return {}, "'drop-shadow()' takes at most three lengths (x y blur)"
				l, e := parse_length(a, fn, {.Negative})
				if e != "" do return {}, e
				if lengths == 2 && l.value < 0 do return {}, "negative blur in 'drop-shadow()'"
				op.lengths[lengths] = l
				lengths += 1
				continue
			}
			if have_color do return {}, "'drop-shadow()' takes a single color"
			col, e := parse_color(a)
			if e != "" do return {}, e
			if rgba, is_color := col.(Color); is_color do op.color, op.current = rgba, false
			have_color = true
		}
		if lengths < 2 do return {}, "'drop-shadow()' needs an x and a y offset"
	case:
		return {}, fmt.tprintf("unknown filter function '%s()' (expected blur, brightness, contrast, drop-shadow, grayscale, hue-rotate, invert, opacity, saturate or sepia)", fn)
	}
	return
}

// The filters in px at font size `fs`: blur's radius and a drop shadow's
// blur are Gaussian standard deviations (unlike box-shadow's blur radius,
// twice its sigma; Chromium agrees).
@(private)
filters_px :: proc(v: Filter_Specs, fs: f32, current: Color) -> raster.Filters {
	em :: proc(l: Length, fs: f32) -> f32 {
		return em_px(l.value, fs) if l.unit == .Em else l.value
	}
	f := raster.Filters{count = v.count}
	for k in 0 ..< int(v.count) {
		sp := v.ops[k]
		op := raster.Filter_Op{kind = sp.kind, amount = sp.amount}
		#partial switch sp.kind {
		case .Blur:
			op.amount = em(sp.lengths[0], fs)
		case .Drop_Shadow:
			op.offset = {em(sp.lengths[0], fs), em(sp.lengths[1], fs)}
			op.amount = em(sp.lengths[2], fs)
			op.color = current if sp.current else sp.color
		}
		f.ops[k] = op
	}
	return f
}

// `f` at `scale` device px per px under the box's transform `m`, in the paint
// arena (nil when empty). Filters work on the window's pixels: a shadow's
// offset turns and scales with the box here, and a blur scales with it
// (by the smaller of the axes' scales where they differ: one blur is round).
@(private)
paint_filters :: proc(ui: ^UI, f: ^raster.Filters, scale: f32, m := raster.IDENTITY) -> ^raster.Filters {
	if f.count == 0 do return nil
	stretch := min(math.sqrt(m.a * m.a + m.c * m.c), math.sqrt(m.b * m.b + m.d * m.d)) * scale
	out := new(raster.Filters, mem.dynamic_arena_allocator(&ui.paint_arena))
	out^ = f^
	for &op in out.ops[:out.count] {
		#partial switch op.kind {
		// Blur sigmas are limited here, so the CPU and the GPU blur by the same.
		case .Blur: op.amount = raster.blur_sigma(op.amount * stretch)
		case .Drop_Shadow:
			op.amount = raster.blur_sigma(op.amount * stretch)
			o := op.offset * scale
			op.offset = {clamp_length(m.a * o.x + m.c * o.y), clamp_length(m.b * o.x + m.d * o.y)}
		}
	}
	return out
}
