package skald

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// CSS Color 4 functions: rgb(), hsl(), hwb(), lab(), lch(), oklab(),
// oklch(), color() (srgb, srgb-linear, display-p3, xyz, xyz-d50, xyz-d65)
// and color-mix(). Colors resolve when the stylesheet is parsed, to 8-bit
// sRGB; out-of-gamut colors are clipped per channel. `none` components
// count as 0. Relative colors (`from`) and currentcolor inside color-mix()
// are not supported.

@(private)
Channel_Kind :: enum u8 {
	Number,
	Percent,
	Angle, // degrees
	None,
}

@(private)
Channel :: struct {
	v:    f64,
	kind: Channel_Kind,
}

// The largest magnitude a color component takes: past it the conversions
// (cubes, products, sums of infinities) would overflow to NaN, and every
// color that large clips to the same channel anyway.
@(private)
COLOR_CHANNEL_MAX :: 1e12

@(private)
clamp_channel :: proc(v: f64) -> f64 {
	return clamp(v, -COLOR_CHANNEL_MAX, COLOR_CHANNEL_MAX) if v == v else 0
}

// The three channels and the alpha of a color function, in either the
// legacy comma syntax (when `legacy_ok`) or the space syntax with `/ alpha`.
@(private)
read_channels :: proc(comps: []Component, fn: string, legacy_ok: bool) -> (ch: [3]Channel, alpha: f64, err: string) {
	alpha = 1
	legacy := false
	for c in comps do if c.tok.kind == .Comma do legacy = true
	if legacy && !legacy_ok do return {}, 0, fmt.tprintf("'%s()' takes space-separated values", fn)
	vals := make([dynamic]Channel, context.temp_allocator)
	if legacy {
		// Every value separated by a comma, no other separators.
		for c, k in comps do if (c.tok.kind == .Comma) != (k % 2 == 1) do return {}, 0, fmt.tprintf("'%s()' mixes commas and spaces", fn)
		if len(comps) % 2 == 0 do return {}, 0, fmt.tprintf("'%s()' ends with a comma", fn)
	}
	slash_at := -1
	for c in comps {
		t := c.tok
		#partial switch t.kind {
		case .Comma:
			continue
		case .Delim:
			if t.text == "/" && !legacy && slash_at < 0 {
				slash_at = len(vals)
				continue
			}
		case .Number:
			append(&vals, Channel{clamp_channel(t.num), .Number})
			continue
		case .Percentage:
			append(&vals, Channel{clamp_channel(t.num), .Percent})
			continue
		case .Dimension:
			a, aerr := parse_angle(c, fn)
			if aerr != "" do return {}, 0, aerr
			append(&vals, Channel{f64(a), .Angle})
			continue
		case .Ident:
			if strings.equal_fold(t.text, "none") {
				append(&vals, Channel{0, .None})
				continue
			}
			if strings.equal_fold(t.text, "from") do return {}, 0, fmt.tprintf("relative colors ('%s(from ...)') are not supported", fn)
		}
		return {}, 0, fmt.tprintf("unexpected %s in '%s()'", css.token_string(t), fn)
	}
	n := len(vals)
	has_alpha := (legacy && n == 4) || (slash_at == 3 && n == 4)
	if n != 3 && !has_alpha do return {}, 0, fmt.tprintf("'%s()' takes three values and an optional alpha", fn)
	if slash_at >= 0 && slash_at != 3 do return {}, 0, fmt.tprintf("the alpha in '%s()' comes after the three values", fn)
	for k in 0 ..< 3 do ch[k] = vals[k]
	if has_alpha {
		a := vals[3]
		#partial switch a.kind {
		case .Number:  alpha = a.v
		case .Percent: alpha = a.v / 100
		case .None:    alpha = 0
		case:          return {}, 0, fmt.tprintf("invalid alpha in '%s()'", fn)
		}
	}
	return ch, clamp(alpha, 0, 1), ""
}

// A channel as a number, percentages scaled so 100% is `full`.
@(private)
num :: proc(c: Channel, full: f64, fn: string) -> (f64, string) {
	switch c.kind {
	case .Number:  return c.v, ""
	case .Percent: return c.v / 100 * full, ""
	case .None:    return 0, ""
	case .Angle:
	}
	return 0, fmt.tprintf("unexpected angle in '%s()'", fn)
}

// A hue in degrees: a number or an angle.
@(private)
hue :: proc(c: Channel, fn: string) -> (f64, string) {
	switch c.kind {
	case .Number, .Angle: return c.v, ""
	case .None:           return 0, ""
	case .Percent:
	}
	return 0, fmt.tprintf("a hue in '%s()' is a number or an angle", fn)
}

@(private)
parse_color_function :: proc(c: Component) -> (Value, string) {
	fn := strings.to_lower(c.tok.text, context.temp_allocator)
	comps, serr := split_components(c.args)
	if serr != "" do return nil, serr
	if fn == "color-mix" do return color_mix(comps)
	if fn == "color" do return color_space_function(comps)
	ch, alpha, err := read_channels(comps, fn, fn == "rgb" || fn == "rgba" || fn == "hsl" || fn == "hsla")
	if err != "" do return nil, err
	rgb: [3]f64 // sRGB 0..1
	switch fn {
	case "rgb", "rgba":
		for k in 0 ..< 3 {
			v, e := num(ch[k], 255, fn)
			if e != "" do return nil, e
			rgb[k] = v / 255
		}
	case "hsl", "hsla":
		h, e1 := hue(ch[0], fn)
		s, e2 := num(ch[1], 100, fn)
		l, e3 := num(ch[2], 100, fn)
		if e := first_error(e1, e2, e3); e != "" do return nil, e
		rgb = hsl_to_rgb(h, s / 100, l / 100)
	case "hwb":
		h, e1 := hue(ch[0], fn)
		w, e2 := num(ch[1], 100, fn)
		b, e3 := num(ch[2], 100, fn)
		if e := first_error(e1, e2, e3); e != "" do return nil, e
		rgb = hwb_to_rgb(h, w / 100, b / 100)
	case "lab", "lch":
		l, e1 := num(ch[0], 100, fn)
		x, e2 := num(ch[1], 125 if fn == "lab" else 150, fn)
		y: f64
		e3: string
		if fn == "lab" {
			y, e3 = num(ch[2], 125, fn)
		} else {
			h: f64
			h, e3 = hue(ch[2], fn)
			x, y = polar_to_ab(max(x, 0), h) // a negative chroma is 0
		}
		if e := first_error(e1, e2, e3); e != "" do return nil, e
		rgb = gamma(xyz_to_linear(d50_to_d65(lab_to_xyz_d50({l, x, y}))))
	case "oklab", "oklch":
		l, e1 := num(ch[0], 1, fn)
		x, e2 := num(ch[1], 0.4, fn)
		y: f64
		e3: string
		if fn == "oklab" {
			y, e3 = num(ch[2], 0.4, fn)
		} else {
			h: f64
			h, e3 = hue(ch[2], fn)
			x, y = polar_to_ab(max(x, 0), h)
		}
		if e := first_error(e1, e2, e3); e != "" do return nil, e
		rgb = gamma(oklab_to_linear({l, x, y}))
	case:
		return nil, fmt.tprintf("unsupported color function '%s()'", c.tok.text)
	}
	return to_color(rgb, alpha), ""
}

@(private)
first_error :: proc(errs: ..string) -> string {
	for e in errs do if e != "" do return e
	return ""
}

// `color(space c1 c2 c3 [/ alpha])`.
@(private)
color_space_function :: proc(comps: []Component) -> (Value, string) {
	if len(comps) == 0 || comps[0].tok.kind != .Ident do return nil, "'color()' starts with a color space"
	space := strings.to_lower(comps[0].tok.text, context.temp_allocator)
	ch, alpha, err := read_channels(comps[1:], "color", false)
	if err != "" do return nil, err
	v: [3]f64
	for k in 0 ..< 3 {
		v[k], err = num(ch[k], 1, "color")
		if err != "" do return nil, err
	}
	rgb: [3]f64
	switch space {
	case "srgb":            rgb = v
	case "srgb-linear":     rgb = gamma(v)
	case "display-p3":      rgb = gamma(xyz_to_linear(mat3(P3_TO_XYZ, linear(v))))
	case "xyz", "xyz-d65":  rgb = gamma(xyz_to_linear(v))
	case "xyz-d50":         rgb = gamma(xyz_to_linear(d50_to_d65(v)))
	case:                   return nil, fmt.tprintf("unsupported color space '%s' in 'color()' (srgb, srgb-linear, display-p3, xyz, xyz-d50, xyz-d65)", comps[0].tok.text)
	}
	return to_color(rgb, alpha), ""
}

// `color-mix(in <space> [<hue-method> hue], <color> [<p>], <color> [<p>])`.
@(private)
color_mix :: proc(comps: []Component) -> (Value, string) {
	items, err := comma_items(comps, "color-mix")
	if err != "" do return nil, err
	if len(items) != 3 do return nil, "'color-mix()' takes 'in <space>' and two colors"
	head := items[0]
	if len(head) < 2 || head[0].tok.kind != .Ident || head[0].tok.text != "in" || head[1].tok.kind != .Ident do return nil, "'color-mix()' starts with 'in <color space>'"
	space := strings.to_lower(head[1].tok.text, context.temp_allocator)
	method := "shorter"
	have_method := len(head) == 4
	if len(head) == 4 && head[3].tok.kind == .Ident && head[3].tok.text == "hue" && head[2].tok.kind == .Ident {
		method = head[2].tok.text
		switch method {
		case "shorter", "longer", "increasing", "decreasing":
		case: return nil, fmt.tprintf("invalid hue method '%s' in 'color-mix()'", method)
		}
	} else if len(head) != 2 {
		return nil, "'color-mix()' starts with 'in <color space> [<method> hue]'"
	}
	cols: [2]Color
	pct: [2]f64
	given: [2]bool
	for k in 0 ..< 2 {
		item := items[k + 1]
		have_color := false
		for p in item {
			if p.tok.kind == .Percentage && !given[k] {
				pct[k], given[k] = p.tok.num, true
				continue
			}
			if have_color do return nil, "'color-mix()' takes a color and an optional percentage per side"
			v, cerr := parse_color(p)
			if cerr != "" do return nil, cerr
			col, ok := v.(Color)
			if !ok do return nil, "currentcolor inside 'color-mix()' is not supported"
			cols[k], have_color = col, true
		}
		if !have_color do return nil, "'color-mix()' needs two colors"
	}
	switch {
	case !given[0] && !given[1]: pct = {50, 50}
	case !given[0]:              pct[0] = 100 - pct[1]
	case !given[1]:              pct[1] = 100 - pct[0]
	}
	if pct[0] < 0 || pct[1] < 0 || pct[0] > 100 || pct[1] > 100 do return nil, "percentages in 'color-mix()' are between 0% and 100%"
	sum := pct[0] + pct[1]
	if sum == 0 do return nil, "the percentages in 'color-mix()' add up to 0%"
	t := pct[1] / sum
	alpha_scale := min(sum, 100) / 100
	// To the space (premultiplied), mix, and back. A hue is powerless when
	// the color is achromatic there (gray, white, black, `transparent`): it
	// takes the other color's hue instead of dragging the mix around the wheel.
	to_space :: proc(c: Color, space: string) -> (v: [3]f64, alpha: f64, polar: int, powerless, ok: bool) {
		rgb := [3]f64{f64(c[0]) / 255, f64(c[1]) / 255, f64(c[2]) / 255}
		alpha = f64(c[3]) / 255
		polar = -1
		switch space {
		case "srgb":                   v = rgb
		case "srgb-linear":            v = linear(rgb)
		case "display-p3":             v = gamma(xyz_to_p3(linear_to_xyz(linear(rgb))))
		case "xyz", "xyz-d65":         v = linear_to_xyz(linear(rgb))
		case "xyz-d50":                v = d65_to_d50(linear_to_xyz(linear(rgb)))
		case "lab":                    v = xyz_d50_to_lab(d65_to_d50(linear_to_xyz(linear(rgb))))
		case "lch":
			v, polar = to_polar(xyz_d50_to_lab(d65_to_d50(linear_to_xyz(linear(rgb))))), 2
			powerless = v[1] < ACHROMATIC_LCH
		case "oklab":                  v = linear_to_oklab(linear(rgb))
		case "oklch":
			v, polar = to_polar(linear_to_oklab(linear(rgb))), 2
			powerless = v[1] < ACHROMATIC_OKLCH
		case "hsl":                    v, polar, powerless = rgb_to_hsl(rgb), 0, rgb[0] == rgb[1] && rgb[1] == rgb[2]
		case "hwb":                    v, polar, powerless = rgb_to_hwb(rgb), 0, rgb[0] == rgb[1] && rgb[1] == rgb[2]
		case:                          return {}, 0, -1, false, false
		}
		return v, alpha, polar, powerless, true
	}
	from_space :: proc(v: [3]f64, space: string) -> [3]f64 {
		switch space {
		case "srgb":           return v
		case "srgb-linear":    return gamma(v)
		case "display-p3":     return gamma(xyz_to_linear(mat3(P3_TO_XYZ, linear(v))))
		case "xyz", "xyz-d65": return gamma(xyz_to_linear(v))
		case "xyz-d50":        return gamma(xyz_to_linear(d50_to_d65(v)))
		case "lab":            return gamma(xyz_to_linear(d50_to_d65(lab_to_xyz_d50(v))))
		case "lch":            return gamma(xyz_to_linear(d50_to_d65(lab_to_xyz_d50(from_polar(v)))))
		case "oklab":          return gamma(oklab_to_linear(v))
		case "oklch":          return gamma(oklab_to_linear(from_polar(v)))
		case "hsl":            return hsl_to_rgb(v[0], v[1], v[2])
		case "hwb":            return hwb_to_rgb(v[0], v[1], v[2])
		}
		return v
	}
	a, aa, pa, a_powerless, oka := to_space(cols[0], space)
	b, ab, _, b_powerless, _ := to_space(cols[1], space)
	if !oka do return nil, fmt.tprintf("unsupported color space '%s' in 'color-mix()'", head[1].tok.text)
	polar := pa
	if polar < 0 && have_method do return nil, fmt.tprintf("'%s hue' in 'color-mix()' needs a polar color space (hsl, hwb, lch, oklch), not '%s'", method, space)
	if polar >= 0 {
		h0, h1 := a[polar], b[polar]
		// A powerless hue takes the other color's.
		if a_powerless do h0 = h1
		if b_powerless do h1 = h0
		d := h1 - h0
		switch method {
		case "shorter":
			if d > 180 do h0 += 360
			else if d < -180 do h1 += 360
		case "longer":
			if d > 0 && d < 180 do h0 += 360
			else if d > -180 && d <= 0 do h1 += 360
		case "increasing":
			if d < 0 do h1 += 360
		case "decreasing":
			if d > 0 do h0 += 360
		}
		a[polar], b[polar] = h0, h1
	}
	alpha := aa * (1 - t) + ab * t
	out: [3]f64
	for k in 0 ..< 3 {
		if k == polar {
			out[k] = a[k] * (1 - t) + b[k] * t
		} else if alpha > 0 {
			out[k] = (a[k] * aa * (1 - t) + b[k] * ab * t) / alpha
		}
	}
	if polar >= 0 do out[polar] = math.mod(out[polar], 360)
	return to_color(from_space(out, space), alpha * alpha_scale), ""
}

// --- Conversions (CSS Color 4 sample code) ---

@(private)
M3 :: [3][3]f64

@(private)
mat3 :: proc(m: M3, v: [3]f64) -> [3]f64 {
	return {m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2], m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2], m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2]}
}

@(private)
LINEAR_TO_XYZ :: M3{{0.41239079926595934, 0.357584339383878, 0.1804807884018343}, {0.21263900587151027, 0.715168678767756, 0.07219231536073371}, {0.01933081871559182, 0.11919477979462598, 0.9505321522496607}}
@(private)
XYZ_TO_LINEAR :: M3{{3.2409699419045226, -1.537383177570094, -0.4986107602930034}, {-0.9692436362808796, 1.8759675015077202, 0.04155505740717559}, {0.05563007969699366, -0.20397695888897652, 1.0569715142428786}}
@(private)
D50_TO_D65 :: M3{{0.955473421488075, -0.02309845494876471, 0.06325924320057072}, {-0.0283697093338637, 1.0099953980813041, 0.021041441191917323}, {0.012314014864481998, -0.020507649298898964, 1.330365926242124}}
@(private)
D65_TO_D50 :: M3{{1.0479297925449969, 0.022946870601609652, -0.05019226628920524}, {0.02962780877005599, 0.9904344267538799, -0.017073799063418826}, {-0.009243040646204504, 0.015055191490298152, 0.7518742814281371}}
@(private)
P3_TO_XYZ :: M3{{0.4865709486482162, 0.26566769316909306, 0.1982172852343625}, {0.2289745640697488, 0.6917385218365064, 0.079286914093745}, {0, 0.04511338185890264, 1.043944368900976}}
@(private)
XYZ_TO_P3 :: M3{{2.493496911941425, -0.9313836179191238, -0.40271078445071684}, {-0.8294889695615747, 1.762664060318346, 0.023624685841943584}, {0.03584583024378436, -0.07617238926804178, 0.9568845240076872}}
@(private)
OKLAB_TO_LMS :: M3{{1, 0.3963377773761749, 0.2158037573099136}, {1, -0.1055613458156586, -0.0638541728258133}, {1, -0.0894841775298119, -1.2914855480194092}}
@(private)
LMS_TO_XYZ :: M3{{1.2268798758459243, -0.5578149944602171, 0.2813910456659647}, {-0.0405757452148008, 1.1122868032803170, -0.0717110580655164}, {-0.0763729366746601, -0.4214933324022432, 1.5869240198367816}}
@(private)
XYZ_TO_LMS :: M3{{0.8190224379967030, 0.3619062600528904, -0.1288737815209879}, {0.0329836539323885, 0.9292868615863434, 0.0361446663506424}, {0.0481771893596242, 0.2642395317527308, 0.6335478284694309}}
@(private)
LMS_TO_OKLAB :: M3{{0.2104542683093140, 0.7936177747023054, -0.0040720430116193}, {1.9779985324311684, -2.4285922420485799, 0.4505937096174110}, {0.0259040424655478, 0.7827717124575296, -0.8086757660831525}}
@(private)
D50_WHITE :: [3]f64{0.3457 / 0.3585, 1, (1 - 0.3457 - 0.3585) / 0.3585}

@(private)
linear :: proc(c: [3]f64) -> (out: [3]f64) {
	for v, k in c {
		a := abs(v)
		out[k] = math.sign(v) * (a / 12.92 if a <= 0.04045 else math.pow((a + 0.055) / 1.055, 2.4))
	}
	return
}

@(private)
gamma :: proc(c: [3]f64) -> (out: [3]f64) {
	for v, k in c {
		a := abs(v)
		out[k] = math.sign(v) * (12.92 * a if a <= 0.0031308 else 1.055 * math.pow(a, 1 / 2.4) - 0.055)
	}
	return
}

@(private) linear_to_xyz :: proc(v: [3]f64) -> [3]f64 {return mat3(LINEAR_TO_XYZ, v)}
@(private) xyz_to_linear :: proc(v: [3]f64) -> [3]f64 {return mat3(XYZ_TO_LINEAR, v)}
@(private) d50_to_d65 :: proc(v: [3]f64) -> [3]f64 {return mat3(D50_TO_D65, v)}
@(private) d65_to_d50 :: proc(v: [3]f64) -> [3]f64 {return mat3(D65_TO_D50, v)}

@(private) xyz_to_p3 :: proc(v: [3]f64) -> [3]f64 {return mat3(XYZ_TO_P3, v)}

// The chroma below which a hue is powerless: far above what converting a
// gray from 8-bit sRGB leaves (1e-8 in oklch, 1e-13 in lch), far below the
// chroma of the least colorful non-gray (0.0015 in oklch, 0.2 in lch).
@(private)
ACHROMATIC_OKLCH :: 1e-4
@(private)
ACHROMATIC_LCH :: 1e-2

@(private)
KAPPA :: 24389.0 / 27.0
@(private)
EPSILON :: 216.0 / 24389.0

@(private)
lab_to_xyz_d50 :: proc(lab: [3]f64) -> [3]f64 {
	f1 := (lab[0] + 16) / 116
	f0 := lab[1] / 500 + f1
	f2 := f1 - lab[2] / 200
	x := f0 * f0 * f0 if f0 * f0 * f0 > EPSILON else (116 * f0 - 16) / KAPPA
	y := math.pow((lab[0] + 16) / 116, 3) if lab[0] > KAPPA * EPSILON else lab[0] / KAPPA
	z := f2 * f2 * f2 if f2 * f2 * f2 > EPSILON else (116 * f2 - 16) / KAPPA
	return {x * D50_WHITE[0], y * D50_WHITE[1], z * D50_WHITE[2]}
}

@(private)
xyz_d50_to_lab :: proc(xyz: [3]f64) -> [3]f64 {
	f: [3]f64
	white := D50_WHITE
	for k in 0 ..< 3 {
		t := xyz[k] / white[k]
		f[k] = math.cbrt(t) if t > EPSILON else (KAPPA * t + 16) / 116
	}
	return {116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2])}
}

@(private)
oklab_to_linear :: proc(lab: [3]f64) -> [3]f64 {
	lms := mat3(OKLAB_TO_LMS, lab)
	for &v in lms do v = v * v * v
	return xyz_to_linear(mat3(LMS_TO_XYZ, lms))
}

@(private)
linear_to_oklab :: proc(rgb: [3]f64) -> [3]f64 {
	lms := mat3(XYZ_TO_LMS, linear_to_xyz(rgb))
	for &v in lms do v = math.cbrt(v)
	return mat3(LMS_TO_OKLAB, lms)
}

@(private)
polar_to_ab :: proc(c, h: f64) -> (f64, f64) {
	r := h * math.PI / 180
	return c * math.cos(r), c * math.sin(r)
}

@(private)
to_polar :: proc(v: [3]f64) -> [3]f64 {
	h := math.atan2(v[2], v[1]) * 180 / math.PI
	if h < 0 do h += 360
	return {v[0], math.sqrt(v[1] * v[1] + v[2] * v[2]), h}
}

@(private)
from_polar :: proc(v: [3]f64) -> [3]f64 {
	a, b := polar_to_ab(v[1], v[2])
	return {v[0], a, b}
}

@(private)
hsl_to_rgb :: proc(hue, sat, light: f64) -> [3]f64 {
	h := math.mod(hue, 360)
	if h < 0 do h += 360
	f :: proc(n, h, s, l: f64) -> f64 {
		k := math.mod(n + h / 30, 12)
		a := s * min(l, 1 - l)
		return l - a * max(-1, min(k - 3, 9 - k, 1))
	}
	s, l := clamp(sat, 0, 1), clamp(light, 0, 1)
	return {f(0, h, s, l), f(8, h, s, l), f(4, h, s, l)}
}

@(private)
hwb_to_rgb :: proc(h, white, black: f64) -> [3]f64 {
	w, b := clamp(white, 0, 1), clamp(black, 0, 1)
	if w + b >= 1 {
		g := w / (w + b)
		return {g, g, g}
	}
	rgb := hsl_to_rgb(h, 1, 0.5)
	for &v in rgb do v = v * (1 - w - b) + w
	return rgb
}

@(private)
rgb_to_hsl :: proc(rgb: [3]f64) -> [3]f64 {
	hi, lo := max(rgb[0], rgb[1], rgb[2]), min(rgb[0], rgb[1], rgb[2])
	l := (hi + lo) / 2
	d := hi - lo
	h, s: f64
	if d != 0 {
		s = 0 if l == 0 || l == 1 else (hi - l) / min(l, 1 - l)
		switch hi {
		case rgb[0]: h = (rgb[1] - rgb[2]) / d + (6 if rgb[1] < rgb[2] else 0)
		case rgb[1]: h = (rgb[2] - rgb[0]) / d + 2
		case:        h = (rgb[0] - rgb[1]) / d + 4
		}
		h *= 60
	}
	return {h, s, l}
}

@(private)
rgb_to_hwb :: proc(rgb: [3]f64) -> [3]f64 {
	hsl := rgb_to_hsl(rgb)
	return {hsl[0], min(rgb[0], rgb[1], rgb[2]), 1 - max(rgb[0], rgb[1], rgb[2])}
}

@(private)
to_color :: proc(rgb: [3]f64, alpha: f64) -> Color {
	c: Color
	to_u8 :: proc(v: f64) -> u8 {
		return u8(math.round(clamp(v, 0, 1) * 255)) if v == v else 0
	}
	for k in 0 ..< 3 do c[k] = to_u8(rgb[k])
	c[3] = to_u8(alpha)
	return c
}
