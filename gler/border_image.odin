package gler

import "core:fmt"
import "core:math"
import css "css"
import raster "raster"

// CSS border-image (Backgrounds 3 §6): an image (url() or a gradient) cut
// into nine slices by `border-image-slice`, drawn over the border image area
// (the border box grown by `border-image-outset`): corners into the corners
// `border-image-width` makes, edges stretched, repeated, rounded or spaced
// along their side (`border-image-repeat`), the middle only with `fill`. It
// replaces the border's styles; border-radius does not clip it. Each piece
// is drawn through a transform mapping the image onto it, with the slice as
// its mask, so both renderers draw it with their image and gradient paths.

// Four sides of border-image-slice, -width or -outset as written.
Border_Image_Sides :: struct {
	lengths: [4]Length, // Auto: auto (widths only)
	number:  [4]bool,   // a number: image px (slice) or times the border width
	fill:    bool,      // slice: draw the middle too
}

Image_Repeat :: enum u8 {
	Stretch,
	Repeat,
	Round,
	Space,
}

@(private)
IMAGE_REPEAT_OPTIONS := []Keyword_Option {
	{"stretch", u8(Image_Repeat.Stretch)},
	{"repeat", u8(Image_Repeat.Repeat)},
	{"round", u8(Image_Repeat.Round)},
	{"space", u8(Image_Repeat.Space)},
}

// Initial values: slice 100%, width 1, outset 0.
@(private)
BI_SLICE_INITIAL :: Border_Image_Sides{lengths = {{100, .Percent}, {100, .Percent}, {100, .Percent}, {100, .Percent}}}
@(private)
BI_WIDTH_INITIAL :: Border_Image_Sides{lengths = {{1, .Px}, {1, .Px}, {1, .Px}, {1, .Px}}, number = {true, true, true, true}}
@(private)
BI_OUTSET_INITIAL :: Border_Image_Sides{number = {true, true, true, true}}

// Em lengths as px (the cascade resolves rem and viewport units first).
@(private)
bi_px :: proc(s: Border_Image_Sides, font_size: f32) -> Border_Image_Sides {
	out := s
	for &l, k in out.lengths do if l.unit == .Em && !out.number[k] do l = {em_px(l.value, font_size), .Px}
	return out
}

// Whether a border image draws instead of the border's styles: a gradient,
// or a url image that loaded.
@(private)
border_image_ready :: proc(ui: ^UI, s: ^Style) -> bool {
	if s.border_image == 0 do return false
	im := bg_images(ui, s.border_image)[0]
	if im.kind != .Url do return true
	img := lookup_image(ui, im.url)
	return img.w > 0 && img.drawn == nil // (a GPU canvas is none)
}
// 1-4 sides of numbers and what `prop` allows (slice: %, fill; width: lengths,
// %, auto; outset: lengths), expanded the CSS way.
@(private)
parse_bi_sides :: proc(comps: []Component, prop: Prop) -> (s: Border_Image_Sides, err: string) {
	name := PROP_INFO[prop].name
	n := 0
	for c in comps {
		if prop == .Border_Image_Slice && c.tok.kind == .Ident && c.tok.text == "fill" {
			if s.fill do return {}, "'fill' is repeated in 'border-image-slice'"
			s.fill = true
			continue
		}
		if n == 4 do return {}, fmt.tprintf("'%s' takes one to four values", name)
		#partial switch c.tok.kind {
		case .Number:
			if c.tok.num < 0 do return {}, fmt.tprintf("'%s' cannot be negative", name)
			s.lengths[n], s.number[n] = {clamp_length(f32(c.tok.num)), .Px}, true
		case .Ident:
			if prop != .Border_Image_Width || c.tok.text != "auto" do return {}, fmt.tprintf("invalid value %s for '%s'", css.token_string(c.tok), name)
			s.lengths[n] = {}
		case:
			if prop == .Border_Image_Slice && c.tok.kind != .Percentage do return {}, fmt.tprintf("'%s' takes numbers and percentages", name)
			allow: Length_Allows = {.Percent} if prop != .Border_Image_Outset else {}
			l, e := parse_length(c, name, allow)
			if e != "" do return {}, e
			s.lengths[n] = l
		}
		n += 1
	}
	if n == 0 do return {}, fmt.tprintf("'%s' needs a value", name)
	expand_sides(&s.lengths, n)
	expand_sides(&s.number, n)
	return
}

// One or two of stretch, repeat, round, space (horizontal, vertical): a
// Keyword holding both.
@(private)
parse_bi_repeat :: proc(comps: []Component) -> (Value, string) {
	if len(comps) == 0 || len(comps) > 2 do return nil, "'border-image-repeat' takes one or two of stretch, repeat, round, space"
	r: [2]u8
	for c, k in comps {
		v, err := parse_keyword(c, "border-image-repeat", IMAGE_REPEAT_OPTIONS)
		if err != "" do return nil, err
		r[k] = u8(v.(Keyword))
	}
	if len(comps) == 1 do r[1] = r[0]
	return Keyword(r[0] | r[1] << 4), ""
}

// `none` or one image, as a one-layer background list.
@(private)
parse_bi_source :: proc(ui: ^UI, comps: []Component) -> (Value, string) {
	if len(comps) != 1 do return nil, "'border-image-source' takes none or one image"
	if comps[0].tok.kind == .Ident && comps[0].tok.text == "none" do return Bg_Ref(0), ""
	im, err := parse_bg_image(comps[0])
	if err != "" do return nil, err
	return new_bg_list(ui, Bg_List{images = {im}}), ""
}

// The border-image-* longhands and the shorthand: `source || slice [/
// width | / width? / outset]? || repeat`.
@(private)
parse_border_image :: proc(ui: ^UI, name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	switch name {
	case "border-image-source":
		v, err := parse_bi_source(ui, comps)
		if err != "" do return err
		append(out, Prop_Value{.Border_Image_Source, v})
		return ""
	case "border-image-slice", "border-image-width", "border-image-outset":
		prop := Prop.Border_Image_Slice if name == "border-image-slice" else .Border_Image_Width if name == "border-image-width" else .Border_Image_Outset
		s, err := parse_bi_sides(comps, prop)
		if err != "" do return err
		append(out, Prop_Value{prop, value_ptr(out, s)})
		return ""
	case "border-image-repeat":
		v, err := parse_bi_repeat(comps)
		if err != "" do return err
		append(out, Prop_Value{.Border_Image_Repeat, v})
		return ""
	}
	source: Value = Bg_Ref(0)
	slice, width, outset := BI_SLICE_INITIAL, BI_WIDTH_INITIAL, BI_OUTSET_INITIAL
	repeat: Value = Keyword(0)
	have_source, have_slice, have_repeat := false, false, false
	k := 0
	for k < len(comps) {
		c := comps[k]
		is_keyword := c.tok.kind == .Ident && c.tok.text != "fill" && c.tok.text != "none"
		if is_keyword {
			j := k
			for j < len(comps) && j - k < 2 && comps[j].tok.kind == .Ident && comps[j].tok.text != "fill" && comps[j].tok.text != "none" do j += 1
			if have_repeat do return "two repeats in 'border-image'"
			v, err := parse_bi_repeat(comps[k:j])
			if err != "" do return err
			repeat, have_repeat, k = v, true, j
			continue
		}
		if c.tok.kind == .Number || c.tok.kind == .Percentage || (c.tok.kind == .Ident && c.tok.text == "fill") {
			if have_slice do return "two slices in 'border-image'"
			// The slice runs to a '/' or the next image or keyword.
			j := k
			for j < len(comps) && (comps[j].tok.kind == .Number || comps[j].tok.kind == .Percentage || (comps[j].tok.kind == .Ident && comps[j].tok.text == "fill")) do j += 1
			err: string
			if slice, err = parse_bi_sides(comps[k:j], .Border_Image_Slice); err != "" do return err
			have_slice, k = true, j
			// `/ width`, `/ width / outset`, `/ / outset`.
			for part in 0 ..< 2 {
				if k >= len(comps) || comps[k].tok.kind != .Delim || comps[k].tok.text != "/" do break
				k += 1
				j = k
				for j < len(comps) && !(comps[j].tok.kind == .Delim && comps[j].tok.text == "/") && comps[j].tok.kind != .Function && comps[j].tok.kind != .Url && !(comps[j].tok.kind == .Ident && comps[j].tok.text != "auto") do j += 1
				if j == k {
					if part == 1 do return "'border-image' needs an outset after the second '/'"
					// Only `/ / outset` has nothing between the slashes.
					if k >= len(comps) || comps[k].tok.kind != .Delim || comps[k].tok.text != "/" do return "'border-image' needs a width or an outset after '/'"
					continue
				}
				prop := Prop.Border_Image_Width if part == 0 else .Border_Image_Outset
				if part == 0 {
					if width, err = parse_bi_sides(comps[k:j], prop); err != "" do return err
				} else {
					if outset, err = parse_bi_sides(comps[k:j], prop); err != "" do return err
				}
				k = j
			}
			continue
		}
		if have_source do return "two images in 'border-image'"
		v, err := parse_bi_source(ui, comps[k:k + 1])
		if err != "" do return err
		source, have_source, k = v, true, k + 1
	}
	append(out, Prop_Value{.Border_Image_Source, source}, Prop_Value{.Border_Image_Slice, value_ptr(out, slice)}, Prop_Value{.Border_Image_Width, value_ptr(out, width)},
		Prop_Value{.Border_Image_Outset, value_ptr(out, outset)}, Prop_Value{.Border_Image_Repeat, repeat})
	return ""
}

// The border image area's growth past the border box per side, logical px.
@(private)
bi_outsets :: proc(ui: ^UI, s: ^Style) -> [4]f32 {
	o: [4]f32
	outset := &style_border_image(ui, s).outset
	for k in 0 ..< 4 {
		l := outset.lengths[k]
		o[k] = l.value * s.border_width[k] if outset.number[k] else l.value
	}
	return o
}

// Draws node `i`'s border image over its border box `r` (physical px,
// device `border`). False when it has none or its image is missing (the
// border's styles draw then).
@(private)
paint_border_image :: proc(ui: ^UI, s: ^Style, r: Rect, border: [4]f32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) -> bool {
	if s.border_image == 0 do return false
	im := bg_images(ui, s.border_image)[0]
	o := bi_outsets(ui, s) * scale
	sizes := style_border_image(ui, s)
	area := snap(Rect{r.x - o[3], r.y - o[0], r.w + o[1] + o[3], r.h + o[0] + o[2]})
	if area.w <= 0 || area.h <= 0 do return true
	// The image's own space: a url image's pixels, a gradient over the area.
	img: ^raster.Image
	size := [2]f32{area.w, area.h}
	px := scale // image px per slice number
	if im.kind == .Url {
		img = lookup_image(ui, im.url)
		if img.w == 0 || img.drawn != nil do return false
		size, px = {f32(img.w), f32(img.h)}, 1
	}
	slice: [4]f32
	for k in 0 ..< 4 {
		l := sizes.slice.lengths[k]
		full := size.y if k % 2 == 0 else size.x
		slice[k] = min(l.value * px if sizes.slice.number[k] else l.value / 100 * full, full)
	}
	// Widths: numbers times the border width, % of the area, auto the slice.
	w: [4]f32
	for k in 0 ..< 4 {
		l := sizes.width.lengths[k]
		switch {
		case sizes.width.number[k]: w[k] = l.value * border[k]
		case l.unit == .Auto:       w[k] = slice[k] / px * scale
		case l.unit == .Percent:    w[k] = l.value / 100 * (area.h if k % 2 == 0 else area.w)
		case l.unit == .Calc:       w[k] = calc_px(ui, l, (area.h if k % 2 == 0 else area.w) / scale) * scale
		case:                       w[k] = l.value * scale
		}
	}
	f: f32 = 1
	if w[1] + w[3] > area.w do f = min(f, area.w / (w[1] + w[3]))
	if w[0] + w[2] > area.h do f = min(f, area.h / (w[0] + w[2]))
	w *= f

	sx := [4]f32{0, slice[3], size.x - slice[1], size.x}
	sy := [4]f32{0, slice[0], size.y - slice[2], size.y}
	// The pieces meet on whole px, as Chromium snaps them (down, from 64ths; two edges
	// anti-aliased on one pixel would leave a seam of what is below).
	cuts :: proc(at, span, before, after: f32) -> [4]f32 {
		b, a := math.floor(before + 1.0 / 128), math.floor(after + 1.0 / 128)
		if before + after >= span do return {at, at + min(b, span), at + min(b, span), at + span}
		return {at, at + b, at + span - a, at + span}
	}
	dx, dy := cuts(area.x, area.w, w[3], w[1]), cuts(area.y, area.h, w[0], w[2])
	ratio :: proc(a, b: f32) -> f32 {return a / b if b > 0 else 0}
	// An edge's tiles keep the slice's aspect at the edge's width; the
	// middle scales by the top (else bottom) and left (else right) edges.
	kx_mid, ky_mid := ratio(dy[1] - dy[0], slice[0]), ratio(dx[1] - dx[0], slice[3])
	if kx_mid <= 0 do kx_mid = ratio(dy[3] - dy[2], slice[2])
	if ky_mid <= 0 do ky_mid = ratio(dx[3] - dx[2], slice[1])
	rep := s.border_image_repeat
	for cy in 0 ..< 3 do for cx in 0 ..< 3 {
		if cx == 1 && cy == 1 && !sizes.slice.fill do continue
		src := Rect{sx[cx], sy[cy], sx[cx + 1] - sx[cx], sy[cy + 1] - sy[cy]}
		dst := Rect{dx[cx], dy[cy], dx[cx + 1] - dx[cx], dy[cy + 1] - dy[cy]}
		if src.w <= 0 || src.h <= 0 || dst.w <= 0 || dst.h <= 0 do continue
		tile := [2]f32{dst.w, dst.h}
		modes := [2]Image_Repeat{.Stretch, .Stretch}
		if cx == 1 {
			modes.x = rep.x
			k := kx_mid if cy == 1 else dst.h / src.h
			tile.x = src.w * (k if k > 0 else 1)
		}
		if cy == 1 {
			modes.y = rep.y
			k := ky_mid if cx == 1 else dst.w / src.w
			tile.y = src.h * (k if k > 0 else 1)
		}
		first, step: [2]f32
		count: [2]int
		first.x, step.x, tile.x, count.x = tile_run(modes.x, dst.x, dst.w, tile.x)
		first.y, step.y, tile.y, count.y = tile_run(modes.y, dst.y, dst.h, tile.y)
		// An image wraps on repeated and rounded axes in one draw (tiles
		// drawn apart would leave seams where they meet mid-pixel).
		wrap := [2]bool{img != nil && (modes.x == .Repeat || modes.x == .Round), img != nil && (modes.y == .Repeat || modes.y == .Round)}
		if wrap.x do count.x = 1
		if wrap.y do count.y = 1
		if count.x > 4096 || count.y > 4096 || count.x * count.y > 4096 do continue
		for ty in 0 ..< count.y do for tx in 0 ..< count.x {
			t := Rect{first.x + f32(tx) * step.x, first.y + f32(ty) * step.y, tile.x, tile.y}
			vis := intersect(t, dst)
			if wrap.x do vis.x, vis.w = dst.x, dst.w
			if wrap.y do vis.y, vis.h = dst.y, dst.h
			if vis.w <= 0 || vis.h <= 0 do continue
			if img != nil {
				append(out, Draw_Image{image = img, dest = t, mask = vis, src = src, opacity = opacity, repeat = wrap})
				continue
			}
			// The gradient maps onto the tile by p' = e + k p; the visible
			// part is the mask, in destination space (no transform: an
			// anisotropic one would blur the edges' anti-aliasing), its
			// sides on whole px so tiles that touch meet without a seam.
			k := [2]f32{t.w / src.w, t.h / src.h}
			e := [2]f32{t.x - src.x * k.x, t.y - src.y * k.y}
			whole := Rect{e.x, e.y, size.x * k.x, size.y * k.y}
			whole_px := snap(vis)
			if modes.x != .Space do vis.x, vis.w = whole_px.x, whole_px.w
			if modes.y != .Space do vis.y, vis.h = whole_px.y, whole_px.h
			if vis.w <= 0 || vis.h <= 0 do continue
			from := len(out)
			paint_gradient(ui, s, im, {0, 0, size.x, size.y}, vis, {}, {}, opacity, scale, out)
			// Its geometry is tile-relative: centers scale by k, directions
			// and inverse radii by 1/k (a conic one keeps its angles).
			for &cmd in out[from:] do if g, ok := &cmd.(Draw_Gradient); ok {
				g.tile = raster.Rect(whole)
				g.geom.xy *= k
				if g.kind != .Conic do g.geom.zw /= k
			}
		}
	}
	return true
}

// The most tiles a border image draws in one cell, per axis: past it a
// pattern is too fine and the cell is left empty.
@(private)
MAX_TILES :: 4096

// `n` tiles as a count, at most MAX_TILES + 1 (an infinite or huge number is
// not safe to cast).
@(private)
tile_count :: proc(n: f32) -> int {
	return int(min(math.ceil(n), MAX_TILES + 1))
}

// Tiles along one axis of a slice's cell: the first's position, the step,
// the tile size and the count (repeat: centered, cut at the ends; round: a
// whole number stretched to fit; space: whole tiles, the rest between).
@(private)
tile_run :: proc(mode: Image_Repeat, start, span, tile: f32) -> (first, step, size: f32, count: int) {
	if tile <= 0 do return start, span, span, 1
	switch mode {
	case .Stretch:
		return start, span, span, 1
	case .Repeat:
		// One tile centered, the rest outward from it.
		center := start + (span - tile) / 2
		before := math.ceil((center - start) / tile)
		first = center - before * tile
		return first, tile, tile, tile_count((start + span - first) / tile)
	case .Round:
		n := max(1, math.round(span / tile))
		if math.is_inf(n) do return start, span, span, MAX_TILES + 1 // too fine to draw
		return start, span / n, span / n, tile_count(n)
	case .Space:
		n := math.floor(span / tile)
		if n < 1 do return start, 0, tile, 0
		if n > MAX_TILES do return start, span, span, MAX_TILES + 1
		gap := (span - n * tile) / (n + 1)
		return start + gap, tile + gap, tile, int(n)
	}
	return start, span, span, 1
}
