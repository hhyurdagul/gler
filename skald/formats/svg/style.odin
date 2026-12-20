package skald_svg

import "core:math"
import "core:strings"

// Properties: presentation attributes, then the declarations of a `style`
// attribute (`fill: red; stroke-width: 2`), which win. `inherit` takes the
// parent's value; a value that does not parse is ignored.

Cap :: enum u8 {
	Butt,
	Round,
	Square,
}

Join :: enum u8 {
	Miter,
	Round,
	Bevel,
}

Style :: struct {
	fill, stroke:                 Paint,
	fill_opacity, stroke_opacity: f32,
	stroke_width:                 f32, // user units
	miter_limit:                  f32,
	dash:                         []f32,
	dash_offset:                  f32,
	cap:                          Cap,
	join:                         Join,
	evenodd:                      bool,
	hidden:                       bool, // visibility: hidden or collapse
	color:                        [4]u8,
	given_color:                  bool, // `color` is the one the image is drawn with (not set in it)
	// Not inherited:
	opacity:                      f32,
	display_none:                 bool,
	stop_color:                   [4]u8,
	stop_current:                 bool,
	stop_opacity:                 f32,
}

// The style of the root's parent: every property's initial value, `color`
// the one the image is drawn with.
@(private)
initial_style :: proc(color: [4]u8) -> Style {
	return {
		fill = {kind = .Color, color = {0, 0, 0, 255}},
		fill_opacity = 1,
		stroke_opacity = 1,
		stroke_width = 1,
		miter_limit = 4,
		color = color,
		given_color = true,
		opacity = 1,
		stop_color = {0, 0, 0, 255},
		stop_opacity = 1,
	}
}

// Element `e`'s style, its parent's being `parent`, in a viewport of
// `vp` user units (percentages).
@(private)
element_style :: proc(e: ^Element, parent: ^Style, vp: [2]f32) -> Style {
	st := parent^
	st.opacity, st.display_none = 1, false
	st.stop_color, st.stop_current, st.stop_opacity = {0, 0, 0, 255}, false, 1
	inline := ""
	for a in e.attrs {
		if a.name == "style" {
			inline = a.value
			continue
		}
		apply_property(&st, parent, a.name, a.value, vp)
	}
	for decl in strings.split_iterator(&inline, ";") {
		colon := strings.index_byte(decl, ':')
		if colon < 0 do continue
		name := strings.to_lower(strings.trim_space(decl[:colon]), context.temp_allocator)
		value := strings.trim_space(decl[colon + 1:])
		if strings.has_suffix(value, "!important") do value = strings.trim_space(value[:len(value) - len("!important")])
		apply_property(&st, parent, name, value, vp)
	}
	return st
}

// Sets property `name` (one this reader knows; others are ignored).
@(private)
apply_property :: proc(st, parent: ^Style, name, raw: string, vp: [2]f32) {
	v := strings.trim_space(raw)
	inherit := v == "inherit"
	opacity :: proc(v: string) -> (o: f32, ok: bool) {
		s := strings.trim_space(v)
		n := scan_number(&s) or_return
		if s == "%" do return clamp(n / 100, 0, 1), true
		return clamp(n, 0, 1), s == ""
	}
	switch name {
	case "fill", "stroke":
		dst := &st.fill if name == "fill" else &st.stroke
		if inherit {
			dst^ = parent.fill if name == "fill" else parent.stroke
		} else if p, ok := parse_paint(v); ok {
			dst^ = p
		}
	case "fill-opacity", "stroke-opacity", "opacity", "stop-opacity":
		dst := &st.fill_opacity
		src := parent.fill_opacity
		switch name {
		case "stroke-opacity": dst, src = &st.stroke_opacity, parent.stroke_opacity
		case "opacity": dst, src = &st.opacity, parent.opacity
		case "stop-opacity": dst, src = &st.stop_opacity, parent.stop_opacity
		}
		if inherit do dst^ = src
		else if o, ok := opacity(v); ok do dst^ = o
	case "stroke-width":
		if inherit do st.stroke_width = parent.stroke_width
		else if w, ok := parse_length(v, diagonal(vp)); ok && w >= 0 do st.stroke_width = w
	case "stroke-miterlimit":
		if inherit do st.miter_limit = parent.miter_limit
		else if m, ok := parse_number(v); ok && m >= 1 do st.miter_limit = m
	case "stroke-linecap":
		switch v {
		case "inherit": st.cap = parent.cap
		case "butt": st.cap = .Butt
		case "round": st.cap = .Round
		case "square": st.cap = .Square
		}
	case "stroke-linejoin":
		switch v {
		case "inherit": st.join = parent.join
		case "miter", "miter-clip", "arcs": st.join = .Miter
		case "round": st.join = .Round
		case "bevel": st.join = .Bevel
		}
	case "stroke-dasharray":
		if inherit {
			st.dash = parent.dash
		} else if v == "none" {
			st.dash = nil
		} else if d, ok := parse_list(v, diagonal(vp), true, 1024); ok {
			st.dash = d
			for x in d do if x < 0 do st.dash = nil // an error: none
		}
	case "stroke-dashoffset":
		if inherit do st.dash_offset = parent.dash_offset
		else if o, ok := parse_length(v, diagonal(vp)); ok do st.dash_offset = o
	case "fill-rule":
		switch v {
		case "inherit": st.evenodd = parent.evenodd
		case "nonzero": st.evenodd = false
		case "evenodd": st.evenodd = true
		}
	case "color":
		if inherit {
			st.color, st.given_color = parent.color, parent.given_color
		} else if c, current, ok := parse_color(v); ok {
			st.color, st.given_color = parent.color if current else c, parent.given_color && current
		}
	case "display":
		st.display_none = v == "none"
	case "visibility":
		switch v {
		case "inherit": st.hidden = parent.hidden
		case "visible": st.hidden = false
		case "hidden", "collapse": st.hidden = true
		}
	case "stop-color":
		if inherit {
			st.stop_color, st.stop_current = parent.stop_color, parent.stop_current
		} else if c, current, ok := parse_color(v); ok {
			st.stop_color, st.stop_current = c, current
		}
	}
}

// What a percentage of a length that is neither horizontal nor vertical
// is of: the viewport's diagonal over √2.
@(private)
diagonal :: proc(vp: [2]f32) -> f32 {
	return math.sqrt((vp.x * vp.x + vp.y * vp.y) / 2)
}
