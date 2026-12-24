package skald_svg

import "core:math"
import "core:strings"
import raster "../../raster"

// Linear and radial gradients: their stops (offset, stop-color,
// stop-opacity), gradientUnits, gradientTransform and spreadMethod, and
// what they take from the gradient their href references (up to
// MAX_GRADIENT_LINKS of them): attributes they do not set, and the stops
// when they have none. Colors are interpolated unpremultiplied, as Chromium
// does; at most MAX_STOPS stops are read.

MAX_STOPS :: 256

@(private)
Stop :: struct {
	offset: f32,
	color:  [4]f32, // straight alpha, 0..1
}

@(private)
Gradient :: struct {
	found:  bool, // the reference is a gradient
	radial: bool,
	inv:    raster.Affine, // device px → the gradient's space
	v:      [6]f32, // linear: x1 y1 x2 y2; radial: cx cy r fx fy fr
	spread: enum u8 {
		Pad,
		Reflect,
		Repeat,
	},
	stops:  []Stop,
}

// The gradient element `id` as a paint of a shape whose bounding box is
// `bbox` (user units), under `xf`: whether it paints, and when it paints
// one color (a single stop, a line of no length, a radius of 0) that color
// (premultiplied).
@(private)
gradient_of :: proc(ctx: ^Ctx, id: i32, bbox: raster.Rect, xf: raster.Affine, vp: [2]f32) -> (g: Gradient, painted, solid: bool, color: [4]f32) {
	el := &ctx.doc.elements[id]
	if el.name != "linearGradient" && el.name != "radialGradient" do return
	g.found = true
	g.radial = el.name == "radialGradient"
	chain: [MAX_GRADIENT_LINKS]i32
	n := 0
	for at := id; n < MAX_GRADIENT_LINKS; {
		chain[n] = at
		n += 1
		e := &ctx.doc.elements[at]
		if !read_attrs(ctx, e) do return
		href, has := attr(e, "href")
		if !has do href, has = attr(e, "xlink:href")
		href = strings.trim_space(href)
		if !has || !strings.has_prefix(href, "#") do break
		next, found := ctx.ids[href[1:]]
		if !found do break
		ne := &ctx.doc.elements[next]
		if ne.name != "linearGradient" && ne.name != "radialGradient" do break
		seen := false
		for c in chain[:n] do seen ||= c == next
		if seen do break
		at = next
	}
	// An attribute from the first gradient of the chain that has it (the
	// geometry only from gradients of the same kind).
	lookup :: proc(ctx: ^Ctx, chain: []i32, name: string, same_kind: bool) -> (string, bool) {
		first := ctx.doc.elements[chain[0]].name
		for c in chain {
			e := &ctx.doc.elements[c]
			if same_kind && e.name != first do continue
			if v, ok := attr(e, name); ok do return v, true
		}
		return "", false
	}
	chain_ := chain[:n]
	user := false
	if u, ok := lookup(ctx, chain_, "gradientUnits", false); ok do user = strings.trim_space(u) == "userSpaceOnUse"
	gt := raster.IDENTITY
	if t, ok := lookup(ctx, chain_, "gradientTransform", false); ok {
		if m, ok2 := parse_transform(t); ok2 do gt = m
	}
	if s, ok := lookup(ctx, chain_, "spreadMethod", false); ok {
		switch strings.trim_space(s) {
		case "reflect": g.spread = .Reflect
		case "repeat": g.spread = .Repeat
		}
	}
	g.stops = gradient_stops(ctx, id, chain_, vp)
	stops := g.stops
	if len(stops) == 0 do return
	last := stops[len(stops) - 1].color
	last_pm := [4]f32{last[0] * last[3], last[1] * last[3], last[2] * last[3], last[3]}
	if len(stops) == 1 do return g, true, true, last_pm
	// The geometry: fractions of the bounding box, or user units.
	coord :: proc(ctx: ^Ctx, chain: []i32, name, def: string, user: bool, ref: f32) -> f32 {
		v, ok := lookup(ctx, chain, name, true)
		if !ok do v = def
		if user {
			l, ok2 := parse_length(v, ref)
			if !ok2 do l, _ = parse_length(def, ref)
			return l
		}
		s := strings.trim_space(v)
		x, ok2 := scan_number(&s)
		if !ok2 || (s != "" && s != "%") {
			s = def
			x, _ = scan_number(&s)
		}
		return x / 100 if s == "%" else x
	}
	diag := diagonal(vp)
	if g.radial {
		g.v[0] = coord(ctx, chain_, "cx", "50%", user, vp.x)
		g.v[1] = coord(ctx, chain_, "cy", "50%", user, vp.y)
		g.v[2] = coord(ctx, chain_, "r", "50%", user, diag)
		_, has_fx := lookup(ctx, chain_, "fx", true)
		_, has_fy := lookup(ctx, chain_, "fy", true)
		g.v[3] = coord(ctx, chain_, "fx", "50%", user, vp.x) if has_fx else g.v[0]
		g.v[4] = coord(ctx, chain_, "fy", "50%", user, vp.y) if has_fy else g.v[1]
		g.v[5] = max(coord(ctx, chain_, "fr", "0%", user, diag), 0)
		if !(g.v[2] > 0) do return g, true, true, last_pm
	} else {
		g.v[0] = coord(ctx, chain_, "x1", "0%", user, vp.x)
		g.v[1] = coord(ctx, chain_, "y1", "0%", user, vp.y)
		g.v[2] = coord(ctx, chain_, "x2", "100%", user, vp.x)
		g.v[3] = coord(ctx, chain_, "y2", "0%", user, vp.y)
		if g.v[0] == g.v[2] && g.v[1] == g.v[3] do return g, true, true, last_pm
	}
	m := xf
	if !user {
		if !(bbox.w > 0) || !(bbox.h > 0) do return // an empty box: not painted
		m = raster.affine_mul(m, raster.Affine{bbox.w, 0, 0, bbox.h, bbox.x, bbox.y})
	}
	m = raster.affine_mul(m, gt)
	inv, ok := raster.affine_invert(m)
	if !ok do return
	g.inv = inv
	return g, true, false, {}
}

// The gradient's color (premultiplied, 0..1) at device point `p`.
@(private)
gradient_at :: proc(g: ^Gradient, p: [2]f32) -> [4]f32 {
	q := raster.affine_apply(g.inv, p.x, p.y)
	t: f32
	if !g.radial {
		d := [2]f32{g.v[2] - g.v[0], g.v[3] - g.v[1]}
		t = ((q.x - g.v[0]) * d.x + (q.y - g.v[1]) * d.y) / (d.x * d.x + d.y * d.y)
	} else {
		// The largest t whose circle (center from the focus to the
		// center, radius from fr to r) passes through q, at a radius of 0
		// or more.
		f := [2]f32{g.v[3], g.v[4]}
		cd := [2]f32{g.v[0] - f.x, g.v[1] - f.y}
		fr, dr := g.v[5], g.v[2] - g.v[5]
		pd := q - f
		a := cd.x * cd.x + cd.y * cd.y - dr * dr
		b := pd.x * cd.x + pd.y * cd.y + fr * dr
		c := pd.x * pd.x + pd.y * pd.y - fr * fr
		if abs(a) < 1e-6 * max(cd.x * cd.x + cd.y * cd.y, dr * dr, 1e-12) {
			if b == 0 do return {}
			t = c / (2 * b)
			if fr + t * dr < 0 do return {}
		} else {
			disc := b * b - a * c
			if disc < 0 do return {}
			r := math.sqrt(disc)
			t1, t2 := (b + r) / a, (b - r) / a
			if t1 < t2 do t1, t2 = t2, t1
			if fr + t1 * dr >= 0 do t = t1
			else if fr + t2 * dr >= 0 do t = t2
			else do return {}
		}
	}
	if t != t do return {}
	switch g.spread {
	case .Pad:
		t = clamp(t, 0, 1)
	case .Repeat:
		t -= math.floor(t)
	case .Reflect:
		t = abs(t - 2 * math.floor(t / 2))
		if t > 1 do t = 2 - t
	}
	s := g.stops
	col := s[len(s) - 1].color
	if t <= s[0].offset {
		col = s[0].color
	} else if t < s[len(s) - 1].offset {
		// The first stop past t, by bisection: there can be MAX_STOPS.
		lo, hi := 1, len(s) - 1
		for lo < hi {
			mid := (lo + hi) / 2
			if t < s[mid].offset do hi = mid
			else do lo = mid + 1
		}
		a, b := s[lo - 1], s[lo]
		col = a.color + (b.color - a.color) * ((t - a.offset) / (b.offset - a.offset))
	}
	return {col[0] * col[3], col[1] * col[3], col[2] * col[3], col[3]}
}

// The stops of gradient `id` (`chain`: it and the gradients its href leads
// to): those of the first of the chain that has any, read once per drawing.
@(private)
gradient_stops :: proc(ctx: ^Ctx, id: i32, chain: []i32, vp: [2]f32) -> []Stop {
	if s, ok := ctx.stops[id]; ok do return s
	stops := make([dynamic]Stop, 0, 8, context.temp_allocator)
	base := initial_style(ctx.color)
	for c in chain {
		gst := element_style(&ctx.doc.elements[c], &base, vp)
		for s := ctx.doc.elements[c].first; s >= 0 && len(stops) < MAX_STOPS; s = ctx.doc.elements[s].next {
			se := &ctx.doc.elements[s]
			if se.name != "stop" do continue
			if !read_attrs(ctx, se) do break
			sst := element_style(se, &gst, vp)
			off: f32
			if o, ok := attr(se, "offset"); ok {
				str := strings.trim_space(o)
				if v, ok2 := scan_number(&str); ok2 {
					off = v / 100 if str == "%" else v
				}
			}
			off = clamp(off, 0, 1)
			if len(stops) > 0 do off = max(off, stops[len(stops) - 1].offset)
			col := sst.stop_color
			if sst.stop_current {
				col = sst.color
				ctx.uses_color ||= sst.given_color
			}
			a := f32(col[3]) / 255 * sst.stop_opacity
			append(&stops, Stop{off, {f32(col[0]) / 255, f32(col[1]) / 255, f32(col[2]) / 255, a}})
		}
		if len(stops) > 0 do break
	}
	ctx.stops[id] = stops[:]
	return stops[:]
}
