package gler_svg

import "core:math"
import "core:strconv"
import "core:strings"
import raster "../../raster"

// Attribute and property values: numbers, lengths, colors, paints and
// transforms. A value that does not parse is as if it were not given.

// The largest coordinate kept: past it numbers are clamped, so sums and
// squares of them stay finite in f32.
MAX_COORD :: 1e7

// White space, then a comma and white space after it when `comma`.
@(private)
skip_space :: proc(s: ^string, comma := true) {
	t := s^
	for len(t) > 0 && is_space(t[0]) do t = t[1:]
	if comma && len(t) > 0 && t[0] == ',' {
		t = t[1:]
		for len(t) > 0 && is_space(t[0]) do t = t[1:]
	}
	s^ = t
}

// The number at the start of `s` (an SVG number: sign, digits, a fraction,
// an exponent), taken off it; clamped to ±MAX_COORD. False, `s` as it was,
// when it starts with none.
@(private)
scan_number :: proc(s: ^string) -> (f32, bool) {
	t := s^
	i := 0
	if i < len(t) && (t[i] == '-' || t[i] == '+') do i += 1
	digits := false
	for i < len(t) && t[i] >= '0' && t[i] <= '9' {
		i += 1
		digits = true
	}
	if i < len(t) && t[i] == '.' {
		j := i + 1
		frac := false
		for j < len(t) && t[j] >= '0' && t[j] <= '9' {
			j += 1
			frac = true
		}
		if frac || digits do i = j
		digits ||= frac
	}
	if !digits do return 0, false
	if i < len(t) && (t[i] == 'e' || t[i] == 'E') {
		j := i + 1
		if j < len(t) && (t[j] == '-' || t[j] == '+') do j += 1
		if j < len(t) && t[j] >= '0' && t[j] <= '9' {
			for j < len(t) && t[j] >= '0' && t[j] <= '9' do j += 1
			i = j
		}
	}
	v, ok := strconv.parse_f64(t[:i])
	if !ok do return 0, false
	s^ = t[i:]
	if v != v do return 0, false
	return f32(clamp(v, -MAX_COORD, MAX_COORD)), true
}

// `v` as one number and nothing else (white space around it).
@(private)
parse_number :: proc(v: string) -> (n: f32, ok: bool) {
	s := strings.trim_space(v)
	n = scan_number(&s) or_return
	return n, s == ""
}

// A length: a number with a unit (px or none, pt, pc, mm, cm, in, em
// and ex at a 16 px font) or a percentage of `ref`, in user units.
@(private)
parse_length :: proc(v: string, ref: f32) -> (l: f32, ok: bool) {
	s := strings.trim_space(v)
	n := scan_number(&s) or_return
	k: f32 = 1
	switch strings.to_lower(s, context.temp_allocator) {
	case "", "px": k = 1
	case "pt": k = 4.0 / 3
	case "pc": k = 16
	case "mm": k = 96 / 25.4
	case "cm": k = 96 / 2.54
	case "in": k = 96
	case "em": k = 16
	case "ex": k = 8
	case "%": k = ref / 100
	case: return 0, false
	}
	return clamp(n * k, -MAX_COORD, MAX_COORD), true
}

// A list of numbers or lengths (stroke-dasharray, points, viewBox),
// separated by white space or commas (temp-allocated); false when anything
// else is in it.
@(private)
parse_list :: proc(v: string, ref: f32, lengths: bool, max_items := 1 << 20) -> (list: []f32, ok: bool) {
	out := make([dynamic]f32, 0, 8, context.temp_allocator)
	s := v
	skip_space(&s, false)
	for len(s) > 0 {
		if len(out) >= max_items do return nil, false
		n := scan_number(&s) or_return
		if lengths && len(s) > 0 && !is_space(s[0]) && s[0] != ',' {
			// The unit after it.
			j := 0
			for j < len(s) && !is_space(s[j]) && s[j] != ',' do j += 1
			unit := s[:j]
			s = s[j:]
			n = (parse_length(strings.concatenate({"1", unit}, context.temp_allocator), ref) or_return) * n
		}
		append(&out, n)
		skip_space(&s)
	}
	return out[:], true
}

// A color: #rgb, #rgba, #rrggbb, #rrggbbaa, rgb()/rgba() and hsl()/hsla()
// (numbers or percentages, commas or spaces, an alpha after a comma or a
// slash), a named color, `transparent`, or `currentColor` (`current`).
@(private)
parse_color :: proc(v: string) -> (c: [4]u8, current: bool, ok: bool) {
	s := strings.trim_space(v)
	if len(s) == 0 do return
	if s[0] == '#' {
		h := s[1:]
		digit :: proc(c: u8) -> (u8, bool) {
			switch c {
			case '0' ..= '9': return c - '0', true
			case 'a' ..= 'f': return c - 'a' + 10, true
			case 'A' ..= 'F': return c - 'A' + 10, true
			}
			return 0, false
		}
		d: [8]u8
		if len(h) != 3 && len(h) != 4 && len(h) != 6 && len(h) != 8 do return
		for k in 0 ..< len(h) do d[k] = digit(h[k]) or_return
		switch len(h) {
		case 3, 4:
			c = {d[0] * 17, d[1] * 17, d[2] * 17, 255}
			if len(h) == 4 do c[3] = d[3] * 17
		case:
			c = {d[0] * 16 + d[1], d[2] * 16 + d[3], d[4] * 16 + d[5], 255}
			if len(h) == 8 do c[3] = d[6] * 16 + d[7]
		}
		return c, false, true
	}
	lower := strings.to_lower(s, context.temp_allocator)
	if lower == "currentcolor" do return {}, true, true
	open := strings.index_byte(lower, '(')
	if open < 0 {
		for n in raster.NAMED_COLORS do if n.name == lower do return n.color, false, true
		return
	}
	fn := strings.trim_space(lower[:open])
	if !strings.has_suffix(lower, ")") do return
	args := lower[open + 1:len(lower) - 1]
	vals: [4]f32
	pct: [4]bool
	n := 0
	for {
		skip_space(&args, false)
		if len(args) == 0 do break
		if n == 4 do return
		if n == 3 {
			// An alpha: after a comma or a slash.
			if args[0] == '/' do args = args[1:]
			skip_space(&args, false)
		}
		vals[n] = scan_number(&args) or_return
		if strings.has_prefix(args, "%") {
			pct[n] = true
			args = args[1:]
		} else if n == 0 && (fn == "hsl" || fn == "hsla") && strings.has_prefix(args, "deg") {
			args = args[3:]
		}
		n += 1
		skip_space(&args)
	}
	if n < 3 do return
	alpha: f32 = 1
	if n == 4 do alpha = vals[3] / 100 if pct[3] else vals[3]
	to_u8 :: proc(x: f32) -> u8 {
		return u8(math.round(clamp(x, 0, 1) * 255))
	}
	switch fn {
	case "rgb", "rgba":
		for k in 0 ..< 3 do c[k] = to_u8(vals[k] / 100 if pct[k] else vals[k] / 255)
	case "hsl", "hsla":
		// CSS Color 4's hsl to rgb.
		h := vals[0] - 360 * math.floor(vals[0] / 360)
		sat, l := clamp(vals[1] / 100, 0, 1), clamp(vals[2] / 100, 0, 1)
		for n, k in ([3]f32{0, 8, 4}) {
			x := n + h / 30
			x -= 12 * math.floor(x / 12)
			c[k] = to_u8(l - sat * min(l, 1 - l) * max(-1, min(x - 3, 9 - x, 1)))
		}
	case:
		return
	}
	c[3] = to_u8(alpha)
	return c, false, true
}

// A paint: none, a color, currentColor, or url(#id) with a fallback after
// it (none or a color) for a reference that does not paint.
Paint :: struct {
	kind:     enum u8 {
		None,
		Color,
		Current,
		Url,
	},
	color:    [4]u8,
	url:      string, // the id, without '#'
	fallback: enum u8 {
		None, // none given: the reference not painting paints nothing
		Color,
		Current,
	},
}

@(private)
parse_paint :: proc(v: string) -> (p: Paint, ok: bool) {
	s := strings.trim_space(v)
	if s == "none" do return {kind = .None}, true
	if strings.has_prefix(s, "url(") {
		end := strings.index_byte(s, ')')
		if end < 0 do return
		ref := strings.trim(s[4:end], " \t\r\n'\"")
		if !strings.has_prefix(ref, "#") do return {kind = .None}, true // another file's: not read
		p = {kind = .Url, url = ref[1:]}
		rest := strings.trim_space(s[end + 1:])
		if rest == "" || rest == "none" do return p, true
		c, current := parse_color(rest) or_return
		p.color = c
		p.fallback = .Current if current else .Color
		return p, true
	}
	c, current := parse_color(s) or_return
	return {kind = .Current if current else .Color, color = c}, true
}

// A transform list: matrix(), translate(), scale(), rotate() (about a
// point too), skewX(), skewY(), applied left to right.
@(private)
parse_transform :: proc(v: string) -> (m: raster.Affine, ok: bool) {
	m = raster.IDENTITY
	s := v
	for {
		skip_space(&s)
		if len(s) == 0 do break
		j := strings.index_byte(s, '(')
		if j < 0 do return
		name := strings.trim_space(s[:j])
		s = s[j + 1:]
		args: [6]f32
		n := 0
		for {
			skip_space(&s, false)
			if len(s) > 0 && s[0] == ')' {
				s = s[1:]
				break
			}
			if n == 6 do return
			args[n] = scan_number(&s) or_return
			n += 1
			skip_space(&s)
		}
		t: raster.Affine
		rad :: proc(deg: f32) -> f32 {return deg * math.PI / 180}
		switch {
		case name == "matrix" && n == 6:
			t = {args[0], args[1], args[2], args[3], args[4], args[5]}
		case name == "translate" && (n == 1 || n == 2):
			t = raster.affine_translate(args[0], args[1])
		case name == "scale" && (n == 1 || n == 2):
			t = {args[0], 0, 0, args[1] if n == 2 else args[0], 0, 0}
		case name == "rotate" && (n == 1 || n == 3):
			a := rad(args[0])
			cs, sn := math.cos(a), math.sin(a)
			t = {cs, sn, -sn, cs, 0, 0}
			if n == 3 do t = raster.affine_mul(raster.affine_translate(args[1], args[2]), raster.affine_mul(t, raster.affine_translate(-args[1], -args[2])))
		case name == "skewX" && n == 1:
			t = {1, 0, math.tan(rad(args[0])), 1, 0, 0}
		case name == "skewY" && n == 1:
			t = {1, math.tan(rad(args[0])), 0, 1, 0, 0}
		case:
			return
		}
		m = raster.affine_mul(m, t)
	}
	return m, true
}
