// Gler UI shader: one instanced quad per box, glyph or image, in paint order.
// Coverage math matches gler/raster (pixel-center samples, 1px ramp), and
// colors are premultiplied, blended with (One, OneMinusSrcAlpha). Shapes are
// in local coordinates: the affine of an instance's state maps them to the
// window (CSS transforms), and the fragment stage maps each pixel back.

// What gpu.odin writes, by its names (less their GPU_ prefix): the
// instance kinds, the flags in has_border, the filter passes (Filter_Pass),
// border styles (raster.Line_Style) and blend modes (raster.Blend_Mode).
// gpu_check_shader (gpu.odin) holds each to the Odin value in CHECKED
// builds.
const KIND_BOX: u32 = 0u;
const KIND_GLYPH: u32 = 1u;
const KIND_IMAGE: u32 = 2u;
const KIND_SHADOW: u32 = 3u;
const KIND_LINEAR: u32 = 4u; // gradients: GPU_KIND_GRADIENT + raster.Gradient_Kind
const KIND_RADIAL: u32 = 5u;
const KIND_CONIC: u32 = 6u;
const KIND_BORDER: u32 = 7u;
const KIND_LAYER: u32 = 8u;
const KIND_FILTER: u32 = 9u;
const KIND_MIX: u32 = 10u;
const KIND_POLYGON: u32 = 11u;
const KIND_MOVED: u32 = 256u; // set on the kind (vs_main → info.x) of a transformed instance; kinds are below it
const CLIP_LINK_SHIFT: u32 = 9u; // above KIND_MOVED on info.x: the texel of the first shaped clip around the state's (0: none)
const BOX_BORDER: u32 = 1u; // box: has a border (an inner edge of its own)
const REPEAT_X: u32 = 1u; // image, gradient: its tile repeats along x
const REPEAT_Y: u32 = 2u;
const IMAGE_TILE: u32 = 4u; // image: a tile of a large one: its quad does not grow
const REPEATING: u32 = 4u; // gradient: a repeating one
const SPACE_SHIFT: u32 = 3u; // gradient: its color space (raster.Gradient_Space) from this bit
const SPACE_SRGB: u32 = 0u;
const SPACE_SRGB_LINEAR: u32 = 1u;
const SPACE_DISPLAY_P3: u32 = 2u;
const SPACE_XYZ_D65: u32 = 3u;
const SPACE_XYZ_D50: u32 = 4u;
const SPACE_LAB: u32 = 5u;
const SPACE_LCH: u32 = 6u;
const SPACE_OKLAB: u32 = 7u;
const SPACE_OKLCH: u32 = 8u;
const SPACE_HSL: u32 = 9u;
const SPACE_HWB: u32 = 10u;
const GLYPH_CONTRAST: u32 = 1u; // glyph: through the text contrast in stroke (raster.Text_Gamma)
const GLYPH_DEVICE: u32 = 2u; // glyph: in window px already (rasterized through the transform), drawn without it
const SHADOW_INSET: u32 = 1u;
const POLYGON_EVENODD: u32 = 1u; // polygon: the even-odd rule; its edge count above, from bit POLYGON_COUNT_SHIFT
const POLYGON_COUNT_SHIFT: u32 = 1u;
const POLYGON_ROW: i32 = 512; // a polygon's edge texels to a row of the image atlas
const POLYGON_PROBE_ALONG: i32 = 32; // whether a polygon's edge separates inside from outside is read 1/32 px from its ends at most
const POLYGON_PROBE_ACROSS: i32 = 256; // ...and 1/256 px to its sides
const FILTER_MIRROR: u32 = 256u; // filter: mirror at the box's edges; the pass below it
const FILTER_COLOR: u32 = 0u;
const FILTER_BLUR_X: u32 = 1u;
const FILTER_BLUR_Y: u32 = 2u;
const FILTER_SHADOW_X: u32 = 3u;
const FILTER_SHADOW_Y: u32 = 4u;
const FILTER_OVER: u32 = 5u;
const FILTER_LUMINANCE: u32 = 6u;
const FILTER_MASK: u32 = 7u;
const FILTER_DOWN_FIRST: u32 = 8u;
const FILTER_SHADOW_DOWN: u32 = 9u;
const FILTER_DOWN: u32 = 10u;
const FILTER_UP: u32 = 11u;
const FILTER_SHADOW_UP: u32 = 12u;
const SIDE_STYLE_BITS: u32 = 4u; // border: each side's style in stroke.x, side i at bit SIDE_STYLE_BITS * i
const STYLE_SOLID: u32 = 0u;
const STYLE_DOTTED: u32 = 1u;
const STYLE_DASHED: u32 = 2u;
const STYLE_DOUBLE: u32 = 3u;
const STYLE_GROOVE: u32 = 4u;
const STYLE_RIDGE: u32 = 5u;
const STYLE_INSET: u32 = 6u;
const STYLE_OUTSET: u32 = 7u;
const BLEND_NORMAL: u32 = 0u;
const BLEND_MULTIPLY: u32 = 1u;
const BLEND_SCREEN: u32 = 2u;
const BLEND_OVERLAY: u32 = 3u;
const BLEND_DARKEN: u32 = 4u;
const BLEND_LIGHTEN: u32 = 5u;
const BLEND_COLOR_DODGE: u32 = 6u;
const BLEND_COLOR_BURN: u32 = 7u;
const BLEND_HARD_LIGHT: u32 = 8u;
const BLEND_SOFT_LIGHT: u32 = 9u;
const BLEND_DIFFERENCE: u32 = 10u;
const BLEND_EXCLUSION: u32 = 11u;
const BLEND_HUE: u32 = 12u;
const BLEND_SATURATION: u32 = 13u;
const BLEND_COLOR: u32 = 14u;
const BLEND_LUMINOSITY: u32 = 15u;
const BLEND_PLUS_LIGHTER: u32 = 16u;
const BLEND_MASK_SUBTRACT: u32 = 17u;
const BLEND_MASK_INTERSECT: u32 = 18u;
const BLEND_MASK_EXCLUDE: u32 = 19u;
const DATA_ROW: u32 = 2048u; // texels to a row of the data texture

struct Globals {
	viewport: vec2f, // target texture's size in physical px
	origin: vec2f, // the window px of its top-left texel (group textures cover part of the window)
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(0) @binding(1) var atlas: texture_2d<f32>;
@group(0) @binding(2) var images: texture_2d<f32>; // premultiplied RGBA
@group(0) @binding(3) var image_sampler: sampler;
@group(0) @binding(4) var data: texture_2d<u32>; // the frame's data: states, gradient stops (gpu.odin Gpu_Frame.data)
@group(1) @binding(0) var layer: texture_2d<f32>; // a group's pixels (KIND_LAYER), premultiplied
@group(1) @binding(1) var backdrop: texture_2d<f32>; // a copy of what is under it

struct In {
	@builtin(vertex_index) vi: u32,
	@location(0) rect: vec4f,
	@location(1) radii: vec4u, // per corner: f16 x (low), y (high)
	@location(2) inner: vec4f,
	@location(3) inner_radii: vec4u, // or a rect's float bits
	@location(4) fill: vec4f,
	@location(5) stroke: vec4f,
	@location(6) params: vec4u, // KIND_BORDER: side colors; gradient: its stops; shadow: box radii
	@location(7) kind: u32,
	@location(8) has_border: u32,
	@location(9) state: u32, // the first texel of its state in `data` (gpu.odin gpu_state)
};

struct Out {
	@builtin(position) pos: vec4f,
	@location(0) @interpolate(flat) rect: vec4f,
	@location(1) @interpolate(flat) radii: vec4u,
	@location(2) @interpolate(flat) inner: vec4f,
	@location(3) @interpolate(flat) inner_radii: vec4u,
	@location(4) @interpolate(flat) fill: vec4f,
	@location(5) @interpolate(flat) stroke: vec4f,
	@location(6) @interpolate(flat) info: vec4u, // kind (| KIND_MOVED: transformed | the outer clips' link << CLIP_LINK_SHIFT), has_border
	@location(7) @interpolate(flat) clip: vec4f, // x0, y0, x1, y1
	@location(8) @interpolate(flat) params: vec4u,
	@location(9) @interpolate(flat) inv: vec4f, // window → local: 2x2
	@location(10) @interpolate(flat) clip_inv: vec4f, // window → shaped clip space: 2x2
	@location(11) @interpolate(flat) inv_t: vec4f, // their translations
	@location(12) @interpolate(flat) clip_shape: vec4f, // w < 0: no shaped clip
	@location(13) @interpolate(flat) clip_radii: vec4u,
};

// Texel i of the frame's data (DATA_ROW to a row).
fn data_at(i: u32) -> vec4u {
	return textureLoad(data, vec2u(i % DATA_ROW, i / DATA_ROW), 0);
}

@vertex
fn vs_main(v: In) -> Out {
	var corners = array<vec2f, 6>(
		vec2f(0.0, 0.0), vec2f(1.0, 0.0), vec2f(0.0, 1.0),
		vec2f(0.0, 1.0), vec2f(1.0, 0.0), vec2f(1.0, 1.0),
	);
	// Its state: the clip, the transform (a, b, c, d; e, f, px per unit
	// and the shaped clip's), their inverses, the shaped clip and the link
	// to the shaped clips around it.
	let s = v.state;
	let xf = bitcast<vec4f>(data_at(s + 1u));
	let xt = bitcast<vec4f>(data_at(s + 2u));
	// A glyph rasterized through the transform is drawn without it.
	let device = v.kind == KIND_GLYPH && (v.has_border & GLYPH_DEVICE) != 0u;
	let m = mat2x2f(xf.xy, xf.zw);
	let moved = !device && (any(xf != vec4f(1.0, 0.0, 0.0, 1.0)) || any(xt.xy != vec2f(0.0)));
	// A transformed quad grows by a pixel across each edge for its
	// anti-aliasing ramp (the local units a px spans across an edge of
	// normal x, and of normal y: raster.ramp_reach); so does a box's (a
	// fill or border, KIND_BOX and KIND_BORDER) or gradient's whose edges
	// fall between pixel centers: the half-covered pixel past a fractional
	// edge (a decoration starting mid-pixel, a content box after a
	// fractional padding) is drawn, as on the CPU.
	var margin = vec2f(0.0);
	if (v.kind == KIND_IMAGE && (v.has_border & IMAGE_TILE) != 0u) {
		// (Beside another: image_tiles.odin.)
	} else if (moved) {
		let inv = bitcast<vec4f>(data_at(s + 3u));
		margin = vec2f(length(inv.xz), length(inv.yw));
	} else if (v.kind == KIND_BOX || (v.kind >= KIND_LINEAR && v.kind <= KIND_BORDER)) {
		margin = vec2f(1.0);
	}
	var quad = v.rect;
	if (v.kind >= KIND_LINEAR && v.kind <= KIND_CONIC) {
		// A tile that does not repeat covers nothing outside it.
		let tile = bitcast<vec4f>(v.inner_radii);
		let repeats = (vec2u(v.has_border) & vec2u(REPEAT_X, REPEAT_Y)) != vec2u(0u);
		let lo = select(max(quad.xy, tile.xy), quad.xy, repeats);
		let hi = select(min(quad.xy + quad.zw, tile.xy + tile.zw), quad.xy + quad.zw, repeats);
		quad = vec4f(lo, max(hi - lo, vec2f(0.0)));
	}
	let local = quad.xy - margin + corners[v.vi] * (quad.zw + 2.0 * margin);
	let p = select(m * local + xt.xy, local, device);
	var o: Out;
	o.pos = vec4f((p.x - globals.origin.x) / globals.viewport.x * 2.0 - 1.0, 1.0 - (p.y - globals.origin.y) / globals.viewport.y * 2.0, 0.0, 1.0);
	o.rect = v.rect;
	o.radii = v.radii;
	o.inner = v.inner;
	o.inner_radii = v.inner_radii;
	o.fill = v.fill;
	o.stroke = v.stroke;
	o.info = vec4u(v.kind | select(0u, KIND_MOVED, moved) | (data_at(s + 8u).x << CLIP_LINK_SHIFT), v.has_border, 0u, 0u);
	o.clip = bitcast<vec4f>(data_at(s));
	o.params = v.params;
	o.inv = bitcast<vec4f>(data_at(s + 3u));
	o.inv_t = bitcast<vec4f>(data_at(s + 4u));
	o.clip_inv = bitcast<vec4f>(data_at(s + 5u));
	o.clip_shape = bitcast<vec4f>(data_at(s + 6u));
	o.clip_radii = data_at(s + 7u);
	return o;
}

// Coverage of a pixel whose center is local distance d (negative inside)
// from an edge of local unit normal n, under m (the window → local linear
// map): a ramp a window px wide across the edge, d / |mᵀn| px
// (raster.ramp); nothing under a singular map.
fn ramp(d: f32, n: vec2f, m: mat2x2f) -> f32 {
	let l = length(transpose(m) * n);
	if (!(l > 0.0)) {
		return 0.0;
	}
	return clamp(0.5 - d / l, 0.0, 1.0);
}

// Coverage of a rounded box at sample point p with the corner radii `rad`
// (x, y) of `corners`: the signed distance in window px (raster.rounded_px:
// across a side, the local distance over the px its normal spans under m,
// the window → local linear map; past a square corner, to the corner or the
// line of the side it faces in px; on an elliptical corner, to first order
// but no nearer than the sides' lines; a corner beside p's quadrant counts
// where it reaches past the middle) mapped to a 1px anti-aliasing ramp.
fn coverage_at(r: vec4f, rad: mat3x2f, p: vec2f, m: mat2x2f) -> f32 {
	let half = r.zw * 0.5;
	let q = p - (r.xy + half);
	let sg = select(vec2f(1.0), vec2f(-1.0), q < vec2f(0.0));
	let dd = max(r.xy - p, p - (r.xy + r.zw)); // (raster.past)
	let t = transpose(m);
	let nn = vec2f(length(t[0]), length(t[1])); // the local units a px spans across normal x, y
	if (!(nn.x > 0.0 && nn.y > 0.0)) {
		return 0.0;
	}
	let h = dd / nn;
	let e = dd + rad[0];
	var d = max(h.x, h.y);
	if (e.x > 0.0 && e.y > 0.0 && rad[0].x > 0.0 && rad[0].y > 0.0) {
		d = max(ellipse_px(e / rad[0], rad[0], sg, t), d);
	} else if (dd.x > 0.0 && dd.y > 0.0) {
		// From the corner to p and along its sides, in px (times det m).
		let mv = vec4f(m[0], m[1]); // a, b, c, d
		let w = sg * dd;
		let v = vec2f(mv.w * w.x - mv.z * w.y, mv.x * w.y - mv.y * w.x);
		if (dot(v, vec2f(-sg.x * mv.w, sg.x * mv.y)) > 0.0) {
			d = h.y;
		} else if (dot(v, vec2f(sg.y * mv.z, -sg.y * mv.x)) > 0.0) {
			d = h.x;
		} else {
			d = length(v) / abs(mv.x * mv.w - mv.y * mv.z);
		}
	}
	let ex = vec2f(rad[1].x - half.x - abs(q.x), dd.y + rad[1].y);
	if (ex.x > 0.0 && ex.y > 0.0 && rad[1].y > 0.0) {
		d = max(ellipse_px(ex / rad[1], rad[1], vec2f(-sg.x, sg.y), t), d);
	}
	let ey = vec2f(dd.x + rad[2].x, rad[2].y - half.y - abs(q.y));
	if (ey.x > 0.0 && ey.y > 0.0 && rad[2].x > 0.0) {
		d = max(ellipse_px(ey / rad[2], rad[2], vec2f(sg.x, -sg.y), t), d);
	}
	return clamp(0.5 - d, 0.0, 1.0);
}

// The distance in px, to first order, from the ellipse of radii rad to the
// point u (over the radii) of the quarter towards sg.
fn ellipse_px(u: vec2f, rad: vec2f, sg: vec2f, t: mat2x2f) -> f32 {
	let l = length(u);
	return (l - 1.0) * l / length(t * (sg * u / rad));
}

// The packed radii (top-left, top-right, bottom-right, bottom-left) of the
// corner whose quadrant offset q falls in, of the one beside it across x and
// of the one across y.
fn corners(radii: vec4u, q: vec2f) -> mat3x2f {
	let left = select(radii.yz, radii.xw, q.x < 0.0); // (top, bottom) on q's side
	let right = select(radii.xw, radii.yz, q.x < 0.0);
	let own = select(left.yx, left.xy, q.y < 0.0);
	return mat3x2f(unpack2x16float(own.x), unpack2x16float(select(right.y, right.x, q.y < 0.0)), unpack2x16float(own.y));
}

fn coverage(r: vec4f, radii: vec4u, p: vec2f, m: mat2x2f) -> f32 {
	return coverage_at(r, corners(radii, p - (r.xy + r.zw * 0.5)), p, m);
}

// erf to about 5e-4 (the CPU rasterizer uses the same approximation).
fn erf(x: f32) -> f32 {
	let s = select(-1.0, 1.0, x >= 0.0);
	let a = abs(x);
	var y = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
	y = y * y;
	return s - s / (y * y);
}

fn gaussian(x: f32, sigma: f32) -> f32 {
	return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * 3.14159265) * sigma);
}

// How much a corner of radii rad takes off the row y in from its side.
fn corner_cut(rad: vec2f, y: f32) -> f32 {
	if (y >= rad.y) {
		return 0.0;
	}
	let v = 1.0 - y / rad.y;
	return rad.x * (1.0 - sqrt(max(0.0, 1.0 - v * v)));
}

// Coverage of rounded box r blurred by a Gaussian of sigma: exact along x
// between the box's edges, 4 samples within 3 sigma along y (as
// raster.blurred_box).
fn blurred_box(r: vec4f, radii: vec4u, sigma: f32, p: vec2f, m: mat2x2f) -> f32 {
	if (r.z <= 0.0 || r.w <= 0.0) {
		return 0.0;
	}
	if (sigma < 0.01) {
		return coverage(r, radii, p, m);
	}
	let tl = unpack2x16float(radii.x);
	let tr = unpack2x16float(radii.y);
	let br = unpack2x16float(radii.z);
	let bl = unpack2x16float(radii.w);
	let q = p - r.xy;
	let lo = clamp(q.y - 3.0 * sigma, 0.0, r.w);
	let hi = clamp(q.y + 3.0 * sigma, 0.0, r.w);
	let step = (hi - lo) / 4.0;
	let k = sqrt(0.5) / sigma;
	var at = lo + step * 0.5;
	var value = 0.0;
	for (var i = 0; i < 4; i++) {
		let left = max(corner_cut(tl, at), corner_cut(bl, r.w - at));
		let right = r.z - max(corner_cut(tr, at), corner_cut(br, r.w - at));
		if (left < right) {
			value += 0.5 * (erf((q.x - left) * k) - erf((q.x - right) * k)) * gaussian(q.y - at, sigma) * step;
		}
		at += step;
	}
	return clamp(value, 0.0, 1.0);
}

// Kind 7 (raster/border.odin): border sides in their own colors and styles.

// Box r inset by d (top, right, bottom, left), and its coverage with the
// outer radii inset to match, unclamped (raster.inset_radii).
fn inset_coverage(r: vec4f, outer: vec4u, d: vec4f, p: vec2f, m: mat2x2f) -> f32 {
	let s = vec4f(r.x + d.w, r.y + d.x, r.z - d.y - d.w, r.w - d.x - d.z);
	let q = p - (s.xy + s.zw * 0.5);
	let x = select(d.yw, d.wy, q.x < 0.0); // the insets on q's side, on the other
	let y = select(d.zx, d.xz, q.y < 0.0);
	let rad = corners(outer, q) - mat3x2f(x.x, y.x, x.y, y.x, x.x, y.y);
	let none = vec2f(0.0);
	return coverage_at(s, mat3x2f(max(rad[0], none), max(rad[1], none), max(rad[2], none)), p, m);
}

fn luminance(c: vec3f) -> f32 {
	let l = select(pow((c + 0.055) / 1.055, vec3f(2.4)), c / 12.92, c <= vec3f(0.04045));
	return dot(l, vec3f(0.2126, 0.7152, 0.0722));
}

// Blink's Color::Light and Color::Dark (raster.lighten, raster.darken).
fn lighten(c: vec4f) -> vec4f {
	let v = max(c.r, max(c.g, c.b));
	if (v == 0.0) {
		return vec4f(vec3f(84.0 / 255.0), c.a);
	}
	let m = min(1.0, v + 0.33) / v;
	return vec4f(floor(m * c.rgb * 255.99998) / 255.0, c.a);
}

fn darken(c: vec4f) -> vec4f {
	let v = max(c.r, max(c.g, c.b));
	if (v == 0.0) {
		return vec4f(vec3f(171.0 / 255.0), c.a);
	}
	let m = max(0.0, (v - 0.33) / v);
	return vec4f(floor(m * c.rgb * 255.99998) / 255.0, c.a);
}

// The dark and lit faces of groove, ridge, inset and outset (raster.bevel).
fn bevel(c: vec4f) -> array<vec4f, 2> {
	let l = luminance(c.rgb);
	if (l <= luminance(vec3f(32.0 / 255.0))) {
		let d = lighten(c);
		return array<vec4f, 2>(d, lighten(d));
	}
	return array<vec4f, 2>(darken(c), select(lighten(c), c, l > luminance(vec3f(235.0 / 255.0))));
}

fn premul(c: vec4f, o: f32) -> vec4f {
	let a = c.a * o;
	return vec4f(c.rgb * a, a);
}

// A side's dashes (STYLE_DASHED) or dots (STYLE_DOTTED) fitted to its
// length: dash, period, count (0: solid), round dots (raster.dash_pattern).
fn dash_pattern(style: u32, w: f32, len: f32) -> vec4f {
	var dash = w;
	var gap = w;
	if (style == STYLE_DASHED) {
		if (w < 3.0) {
			dash = 3.0 * w;
			gap = 2.0 * w;
		} else {
			dash = 2.0 * w;
		}
	} else if (style != STYLE_DOTTED) {
		return vec4f(0.0);
	}
	if (w <= 0.0) {
		return vec4f(0.0);
	}
	if (style == STYLE_DASHED) {
		if (len <= 2.0 * dash) {
			return vec4f(0.0);
		}
		if (len <= 2.0 * dash + gap) {
			let fit = len / (2.0 * dash + gap);
			return vec4f(dash * fit, (dash + gap) * fit, 2.0, 0.0);
		}
	}
	let round_dots = select(0.0, 1.0, style == STYLE_DOTTED && w > 3.0);
	if (len < 2.0 * dash) {
		return vec4f(dash, 2.0 * dash, 1.0, round_dots);
	}
	var n = floor((len + gap) / (dash + gap));
	let less = len - n * dash;
	let more = less - dash;
	if (more >= 0.0 && (n < 2.0 || abs(less / (n - 1.0) - gap) >= abs(more / n - gap))) {
		n += 1.0;
	}
	return vec4f(dash, dash + (len - n * dash) / (n - 1.0), n, round_dots);
}

// Side i's premultiplied color at p, `depth` px in from its outer edge,
// times its coverage (raster.side_paint).
fn side_paint(f: Out, i: u32, p: vec2f, depth: f32, m: mat2x2f, cov_out: f32, cov_in: f32, ws: vec4f) -> vec4f {
	let style = (u32(f.stroke.x) >> (SIDE_STYLE_BITS * i)) & ((1u << SIDE_STYLE_BITS) - 1u);
	let op = f.stroke.y;
	let c = unpack4x8unorm(f.params[i]);
	let w = ws[i];
	let ring = max(cov_out - cov_in, 0.0);
	let top_left = i == 0u || i == 3u;
	if (style == STYLE_INSET || style == STYLE_OUTSET) {
		let b = bevel(c);
		return premul(select(b[1], b[0], top_left == (style == STYLE_INSET)), op) * ring;
	}
	if (style == STYLE_DOUBLE && w >= 3.0) {
		let thirds = floor(ws / 3.0 + 0.5);
		let c1 = min(inset_coverage(f.rect, f.radii, thirds, p, m), cov_out);
		let c2 = min(inset_coverage(f.rect, f.radii, ws - thirds, p, m), cov_out);
		return premul(c, op) * (cov_out - c1 + max(c2 - cov_in, 0.0));
	}
	if ((style == STYLE_GROOVE || style == STYLE_RIDGE) && w >= 2.0) {
		let b = bevel(c);
		let outer_dark = top_left == (style == STYLE_GROOVE);
		let lower = floor(ws * 0.5);
		let halves = select(vec4f(ceil(ws.x * 0.5), lower.yz, ceil(ws.w * 0.5)), lower, any(f.radii != vec4u(0u)));
		let mid = clamp(inset_coverage(f.rect, f.radii, halves, p, m), cov_in, cov_out);
		return premul(select(b[1], b[0], outer_dark), op) * (cov_out - mid) + premul(select(b[0], b[1], outer_dark), op) * (mid - cov_in);
	}
	if (style == STYLE_DOTTED || style == STYLE_DASHED) {
		let r = f.rect;
		let pt = dash_pattern(style, w, select(r.w, r.z, i % 2u == 0u));
		if (pt.z > 0.0) {
			var u: f32;
			if (i == 0u) {
				u = p.x - r.x;
			} else if (i == 1u) {
				u = p.y - r.y;
			} else if (i == 2u) {
				u = r.x + r.z - p.x;
			} else {
				u = r.y + r.w - p.y;
			}
			// The side's directions: along it (clockwise) and inward
			// (raster side_along, side_depth).
			var along = array<vec2f, 4>(vec2f(1.0, 0.0), vec2f(0.0, 1.0), vec2f(-1.0, 0.0), vec2f(0.0, -1.0));
			var inward = array<vec2f, 4>(vec2f(0.0, 1.0), vec2f(-1.0, 0.0), vec2f(0.0, -1.0), vec2f(1.0, 0.0));
			if (pt.w > 0.0) {
				let j = clamp(floor((u - pt.x * 0.5) / pt.y + 0.5), 0.0, pt.z - 1.0);
				let v = along[i] * (u - pt.x * 0.5 - j * pt.y) + inward[i] * (depth - w * 0.5); // from the dot's center
				let l = length(v);
				var n = along[i];
				if (l > 0.0) {
					n = v / l;
				}
				return premul(c, op) * (ramp(l - pt.x * 0.5, n, m) * cov_out);
			}
			let at = u - floor(u / pt.y) * pt.y;
			var sd: f32;
			if (at < pt.x) {
				sd = -min(at, pt.x - at);
			} else {
				sd = min(at - pt.x, pt.y - at);
			}
			return premul(c, op) * (ring * ramp(sd, along[i], m));
		}
	}
	return premul(c, op) * ring;
}

// The border at p: the side p is deepest in (relative to its width), the
// runner-up blended in across the corner line (raster.border_at).
fn border_at(f: Out, p: vec2f, m: mat2x2f, cov_out: f32, cov_in: f32) -> vec4f {
	let r = f.rect;
	let ws = vec4f(f.inner.y - r.y, r.x + r.z - f.inner.x - f.inner.z, r.y + r.w - f.inner.y - f.inner.w, f.inner.x - r.x);
	let edge = vec4f(p.y - r.y, r.x + r.z - p.x, r.y + r.w - p.y, p.x - r.x);
	var a = 4u;
	var b = 4u;
	var da = 3.4e38;
	var db = 3.4e38;
	for (var i = 0u; i < 4u; i++) {
		if (ws[i] <= 0.0) {
			continue;
		}
		let d = edge[i] / ws[i];
		if (d < da) {
			b = a;
			db = da;
			a = i;
			da = d;
		} else if (d < db) {
			b = i;
			db = d;
		}
	}
	if (a == 4u) {
		return vec4f(0.0);
	}
	var col = side_paint(f, a, p, edge[a], m, cov_out, cov_in, ws);
	if (b < 4u) {
		// Across the corner line: db - da grows along g.
		var normals = array<vec2f, 4>(vec2f(0.0, 1.0), vec2f(-1.0, 0.0), vec2f(0.0, -1.0), vec2f(1.0, 0.0));
		let g = normals[b] / ws[b] - normals[a] / ws[a];
		let l = length(g);
		var t = 1.0;
		if (l > 0.0) {
			t = 1.0 - ramp((db - da) / l, g / l, m);
		}
		if (t < 1.0) {
			col = col * t + side_paint(f, b, p, edge[b], m, cov_out, cov_in, ws) * (1.0 - t);
		}
	}
	return col;
}

// A glyph mask texel, 0 outside the glyph.
fn mask_at(origin: vec2i, size: vec2i, t: vec2i) -> f32 {
	if (t.x < 0 || t.y < 0 || t.x >= size.x || t.y >= size.y) {
		return 0.0;
	}
	return textureLoad(atlas, origin + t, 0).r;
}

// Blend modes (raster/composite.odin): B(cb, cs) per channel, not premultiplied.
fn hard_light(cb: f32, cs: f32) -> f32 {
	if (cs <= 0.5) {
		return cb * 2.0 * cs;
	}
	let s = 2.0 * cs - 1.0;
	return cb + s - cb * s;
}

fn blend_channel(m: u32, cb: f32, cs: f32) -> f32 {
	if (m == BLEND_MULTIPLY) { return cb * cs; }
	if (m == BLEND_SCREEN) { return cb + cs - cb * cs; }
	if (m == BLEND_OVERLAY) { return hard_light(cs, cb); }
	if (m == BLEND_DARKEN) { return min(cb, cs); }
	if (m == BLEND_LIGHTEN) { return max(cb, cs); }
	if (m == BLEND_COLOR_DODGE) {
		if (cb <= 0.0) { return 0.0; }
		if (cs >= 1.0) { return 1.0; }
		return min(1.0, cb / (1.0 - cs));
	}
	if (m == BLEND_COLOR_BURN) {
		if (cb >= 1.0) { return 1.0; }
		if (cs <= 0.0) { return 0.0; }
		return 1.0 - min(1.0, (1.0 - cb) / cs);
	}
	if (m == BLEND_HARD_LIGHT) { return hard_light(cb, cs); }
	if (m == BLEND_SOFT_LIGHT) {
		if (cs <= 0.5) { return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb); }
		var d = sqrt(cb);
		if (cb <= 0.25) { d = ((16.0 * cb - 12.0) * cb + 4.0) * cb; }
		return cb + (2.0 * cs - 1.0) * (d - cb);
	}
	if (m == BLEND_DIFFERENCE) { return abs(cb - cs); }
	if (m == BLEND_EXCLUSION) { return cb + cs - 2.0 * cb * cs; }
	return cs;
}

fn lum(c: vec3f) -> f32 {
	return 0.3 * c.r + 0.59 * c.g + 0.11 * c.b;
}

fn set_lum(c: vec3f, l: f32) -> vec3f {
	var o = c + (l - lum(c));
	let m = lum(o);
	let n = min(o.r, min(o.g, o.b));
	let x = max(o.r, max(o.g, o.b));
	if (n < 0.0) {
		if (m != n) { o = m + (o - m) * m / (m - n); } else { o = vec3f(0.0); }
	}
	if (x > 1.0) {
		if (x != m) { o = m + (o - m) * (1.0 - m) / (x - m); } else { o = vec3f(1.0); }
	}
	return o;
}

fn sat(c: vec3f) -> f32 {
	return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
}

fn set_sat(c: vec3f, s: f32) -> vec3f {
	let n = min(c.r, min(c.g, c.b));
	let x = max(c.r, max(c.g, c.b));
	if (x <= n) { return vec3f(0.0); }
	return (c - n) * s / (x - n);
}

fn blend_rgb(m: u32, cb: vec3f, cs: vec3f) -> vec3f {
	if (m == BLEND_HUE) { return set_lum(set_sat(cs, sat(cb)), lum(cb)); }
	if (m == BLEND_SATURATION) { return set_lum(set_sat(cb, sat(cs)), lum(cb)); }
	if (m == BLEND_COLOR) { return set_lum(cs, lum(cb)); }
	if (m == BLEND_LUMINOSITY) { return set_lum(cb, lum(cs)); }
	return vec3f(blend_channel(m, cb.r, cs.r), blend_channel(m, cb.g, cs.g), blend_channel(m, cb.b, cs.b));
}

// Source s over backdrop b (premultiplied) with blend mode m (not normal).
fn blend_pixel(m: u32, s: vec4f, b: vec4f) -> vec4f {
	// mask-composite: subtract (source-out), intersect (source-in), exclude (xor).
	if (m == BLEND_MASK_SUBTRACT) {
		return s * (1.0 - b.a);
	}
	if (m == BLEND_MASK_INTERSECT) {
		return s * b.a;
	}
	if (m == BLEND_MASK_EXCLUDE) {
		return s * (1.0 - b.a) + b * (1.0 - s.a);
	}
	if (m == BLEND_PLUS_LIGHTER) {
		return min(s + b, vec4f(1.0));
	}
	if (s.a <= 0.0) {
		return b;
	}
	let cs = s.rgb / s.a;
	var cb = vec3f(0.0);
	if (b.a > 0.0) {
		cb = b.rgb / b.a;
	}
	let mixed = (1.0 - b.a) * cs + b.a * blend_rgb(m, cb, cs);
	return vec4f(s.a * mixed + (1.0 - s.a) * b.rgb, s.a + b.a * (1.0 - s.a));
}

// The group texture `layer` (or `backdrop`) at window px t, whose top-left
// texel is at window px o (a group's texture covers part of the window);
// transparent outside it.
fn load_layer(t: vec2i, o: vec2i) -> vec4f {
	let q = t - o;
	if (any(q < vec2i(0)) || any(q >= vec2i(textureDimensions(layer)))) {
		return vec4f(0.0);
	}
	return textureLoad(layer, q, 0);
}

fn load_backdrop(t: vec2i, o: vec2i) -> vec4f {
	let q = t - o;
	if (any(q < vec2i(0)) || any(q >= vec2i(textureDimensions(backdrop)))) {
		return vec4f(0.0);
	}
	return textureLoad(backdrop, q, 0);
}

// Texel x reflected back into lo..hi, as often as it takes.
fn mirror(x: i32, lo: i32, hi: i32) -> i32 {
	let n = hi - lo + 1;
	let m = ((x - lo) % (2 * n) + 2 * n) % (2 * n);
	return lo + select(m, 2 * n - 1 - m, m >= n);
}

// A filter pass's source (`layer` with its corner at o) at window px q:
// transparent outside the box (x0, y0, x1, y1), or with `mirror_edges` (a
// backdrop) reflected back into it.
fn filter_src(q: vec2i, o: vec2i, box: vec4f, mirror_edges: bool) -> vec4f {
	let lo = vec2i(box.xy);
	let hi = vec2i(box.zw) - vec2i(1);
	if (mirror_edges) {
		return load_layer(vec2i(mirror(q.x, lo.x, hi.x), mirror(q.y, lo.y, hi.y)), o);
	}
	if (any(q < lo) || any(q > hi)) {
		return vec4f(0.0);
	}
	return load_layer(q, o);
}

// Float number `i` of a polygon's edges (x0 y0 x1 y1 for each edge), stored as
// its four bytes in an RGBA8 texel of the image atlas, 512 texels (gpu.odin's
// POLYGON_ROW) to a row starting at `origin`.
fn edge_float(origin: vec2i, i: i32) -> f32 {
	let c = vec4u(round(textureLoad(images, origin + vec2i(i % POLYGON_ROW, i / POLYGON_ROW), 0) * 255.0));
	return bitcast<f32>(c.x | (c.y << 8u) | (c.z << 16u) | (c.w << 24u));
}

// A polygon's winding number at q (local units, relative to its origin),
// as raster.winding_at counts it.
fn polygon_winding(origin: vec2i, n: i32, q: vec2f) -> i32 {
	var winding = 0;
	for (var e = 0; e < n; e++) {
		let a = vec2f(edge_float(origin, 4 * e), edge_float(origin, 4 * e + 1));
		let b = vec2f(edge_float(origin, 4 * e + 2), edge_float(origin, 4 * e + 3));
		let ab = b - a;
		let cr = ab.x * (q.y - a.y) - ab.y * (q.x - a.x);
		if (a.y <= q.y) {
			if (b.y > q.y && cr > 0.0) {
				winding += 1;
			}
		} else if (b.y <= q.y && cr < 0.0) {
			winding -= 1;
		}
	}
	return winding;
}

fn polygon_inside(w: i32, evenodd: bool) -> bool {
	return select(w != 0, (w & 1) != 0, evenodd);
}

// The color at t of the `n` gradient stops at texel `at` of the data (their
// colors, then their positions four to a texel), as raster.gradient_color
// (t already wrapped): clamped at the ends, interpolated between.
fn gradient_color(at: u32, n: u32, t: f32) -> vec4f {
	var prev = bitcast<f32>(data_at(at + n).x);
	if (t < prev) {
		return bitcast<vec4f>(data_at(at));
	}
	for (var i = 1u; i < n; i++) {
		let pos = bitcast<f32>(data_at(at + n + i / 4u)[i % 4u]);
		if (t < pos) {
			let a = bitcast<vec4f>(data_at(at + i - 1u));
			return a + (bitcast<vec4f>(data_at(at + i)) - a) * ((t - prev) / (pos - prev));
		}
		prev = pos;
	}
	return bitcast<vec4f>(data_at(at + n - 1u));
}

// A color interpolated in color space `space` (gradient_color's) as
// premultiplied sRGB: unpremultiplied but for the hue, converted, clipped
// per channel, premultiplied again; as raster.gradient_srgb.
fn gradient_srgb(space: u32, c: vec4f) -> vec4f {
	if (space == SPACE_SRGB) {
		return c;
	}
	let a = c.a;
	if (a <= 0.0) {
		return vec4f(0.0);
	}
	var v = c.rgb / a;
	if (space == SPACE_LCH || space == SPACE_OKLCH) {
		v.z = c.z;
		let r = v.z * (3.14159265 / 180.0);
		v = vec3f(v.x, v.y * cos(r), v.y * sin(r));
	} else if (space == SPACE_HSL || space == SPACE_HWB) {
		v.x = c.x;
	}
	var rgb: vec3f;
	var linear = true;
	if (space == SPACE_SRGB_LINEAR) {
		rgb = v;
	} else if (space == SPACE_DISPLAY_P3) {
		let d = select(pow((max(v, vec3f(0.0)) + vec3f(0.055)) / 1.055, vec3f(2.4)), v / 12.92, v <= vec3f(0.04045));
		rgb = vec3f(dot(vec3f(1.22494018, -0.224940176, 0.0), d), dot(vec3f(-0.0420569547, 1.04205695, 0.0), d), dot(vec3f(-0.0196375546, -0.0786360456, 1.0982736), d));
	} else if (space == SPACE_XYZ_D65) {
		rgb = vec3f(dot(vec3f(3.24096994, -1.53738318, -0.49861076), v), dot(vec3f(-0.969243636, 1.8759675, 0.0415550574), v), dot(vec3f(0.0556300797, -0.203976959, 1.05697151), v));
	} else if (space == SPACE_XYZ_D50 || space == SPACE_LAB || space == SPACE_LCH) {
		var x = v;
		if (space != SPACE_XYZ_D50) {
			// Lab to XYZ (D50).
			let f1 = (v.x + 16.0) / 116.0;
			let f = vec3f(v.y / 500.0 + f1, f1, f1 - v.z / 200.0);
			let lin = (116.0 * f - vec3f(16.0)) * (27.0 / 24389.0);
			x = select(lin, f * f * f, f * f * f > vec3f(216.0 / 24389.0));
			x.y = select(v.x * (27.0 / 24389.0), f1 * f1 * f1, v.x > 8.0);
			x *= vec3f(0.964295676, 1.0, 0.825104603);
		}
		rgb = vec3f(dot(vec3f(3.13413585, -1.617386, -0.490662218), x), dot(vec3f(-0.978795477, 1.91625438, 0.0334428734), x), dot(vec3f(0.0719553926, -0.22897676, 1.40538604), x));
	} else if (space == SPACE_OKLAB || space == SPACE_OKLCH) {
		let l = vec3f(dot(vec3f(1.0, 0.396337777, 0.215803757), v), dot(vec3f(1.0, -0.105561346, -0.0638541728), v), dot(vec3f(1.0, -0.0894841775, -1.29148555), v));
		let lms = l * l * l;
		rgb = vec3f(dot(vec3f(4.07674164, -3.30771154, 0.230969903), lms), dot(vec3f(-1.26843797, 2.60975735, -0.341319376), lms), dot(vec3f(-0.00419607614, -0.703418618, 1.70761469), lms));
	} else {
		linear = false;
		if (space == SPACE_HSL) {
			rgb = hsl_rgb(v.x, v.y, v.z);
		} else if (v.y + v.z >= 1.0) {
			rgb = vec3f(v.y / (v.y + v.z));
		} else {
			rgb = hsl_rgb(v.x, 1.0, 0.5) * (1.0 - v.y - v.z) + vec3f(v.y);
		}
	}
	var x = clamp(rgb, vec3f(0.0), vec3f(1.0));
	if (linear) {
		x = select(1.055 * pow(x, vec3f(1.0 / 2.4)) - vec3f(0.055), 12.92 * x, x <= vec3f(0.0031308));
	}
	return vec4f(x * a, a);
}

// What a gradient's colors are moved by at window px p before they are rounded
// to 8 bits (raster.dither).
fn dither(p: vec2u) -> f32 {
	let v = p.x ^ p.y;
	let m = ((v & 1u) << 5u) | ((p.x & 1u) << 4u) | ((v & 2u) << 2u) | ((p.x & 2u) << 1u) | ((v & 4u) >> 1u) | ((p.x & 4u) >> 2u);
	return (f32(m) / 64.0 - 63.0 / 128.0) / 255.0;
}

// CSS Color 4's hsl to rgb, any hue (raster.hsl_rgb).
fn hsl_rgb(hue: f32, s: f32, l: f32) -> vec3f {
	let h = hue - 360.0 * floor(hue / 360.0);
	var k = vec3f(0.0, 8.0, 4.0) + vec3f(h / 30.0);
	k -= 12.0 * floor(k / 12.0);
	return vec3f(l) - s * min(l, 1.0 - l) * max(vec3f(-1.0), min(min(k - vec3f(3.0), vec3f(9.0) - k), vec3f(1.0)));
}

// How far past a repeating pattern's mask its tile box reaches on each
// axis, in local units (a window px across an edge, at least one unit;
// raster.tile_reach).
fn tile_reach(m: mat2x2f) -> vec2f {
	let t = transpose(m);
	return max(vec2f(1.0), vec2f(length(t[0]), length(t[1])));
}

// The box that clips a pattern of tiles in area: a tile's own edges, but past
// the area's where the pattern repeats (bits: REPEAT_X, REPEAT_Y) or the tile
// reaches them, for the area alone to cut (raster.pattern_box; edges closer
// than TILE_NEAR, 1/64, are one).
fn pattern_box(tile: vec4f, area: vec4f, bits: u32, m: mat2x2f) -> vec4f {
	let e = tile_reach(m);
	let repeats = (vec2u(bits) & vec2u(REPEAT_X, REPEAT_Y)) != vec2u(0u);
	let lo = select(tile.xy, area.xy - e, repeats | (tile.xy <= area.xy + 0.015625));
	let end = tile.xy + tile.zw;
	let area_end = area.xy + area.zw;
	let hi = select(end, area_end + e, repeats | (end >= area_end - 0.015625));
	return vec4f(lo, hi - lo);
}

// Where in its tile a pattern shows at local point p, one outside the area
// (an edge pixel's center) taken just inside it (raster.tile_point).
fn tile_point(p: vec2f, tile: vec4f, area: vec4f, bits: u32) -> vec2f {
	let inside = min(vec2f(0.015625), area.zw * 0.5);
	let q = clamp(p, area.xy + inside, area.xy + area.zw - inside) - tile.xy;
	let wrapped = q - floor(q / tile.zw) * tile.zw;
	return select(p - tile.xy, wrapped, (vec2u(bits) & vec2u(REPEAT_X, REPEAT_Y)) != vec2u(0u));
}

// The shaped clip's cover of window px p (a rounded or rotated scroll
// container), 1 without one: the product of its coverage and those of the
// shaped clips around it, from the frame's data (each: its inverse, its
// e, f and the next one's texel, its rect, its radii), in
// raster.clip_mask's order.
fn shaped_mask(f: Out, p: vec2f) -> f32 {
	if (f.clip_shape.z < 0.0) {
		return 1.0;
	}
	let cm = mat2x2f(f.clip_inv.xy, f.clip_inv.zw);
	var m = coverage(f.clip_shape, f.clip_radii, cm * p + f.inv_t.zw, cm);
	var at = f.info.x >> CLIP_LINK_SHIFT;
	loop {
		if (at == 0u || m <= 0.0) {
			break;
		}
		let inv = bitcast<vec4f>(data_at(at));
		let b = data_at(at + 1u);
		let om = mat2x2f(inv.xy, inv.zw);
		m *= coverage(bitcast<vec4f>(data_at(at + 2u)), data_at(at + 3u), om * p + bitcast<vec2f>(b.xy), om);
		at = b.w;
	}
	return m;
}

// A glyph (KIND_GLYPH) at window px p, local point lp: its color times its
// mask's texel (bilinear between texel centers when transformed).
fn glyph_paint(f: Out, p: vec2f, lp: vec2f) -> vec4f {
	var a: f32;
	if ((f.info.x & KIND_MOVED) == 0u) {
		let texel = vec2i(f.inner.xy + floor(p - f.rect.xy));
		a = glyph_contrast(f, textureLoad(atlas, texel, 0).r);
	} else {
		let uv = lp - f.rect.xy - vec2f(0.5);
		let t0 = vec2i(floor(uv));
		let fr = uv - floor(uv);
		let origin = vec2i(f.inner.xy);
		let size = vec2i(f.rect.zw);
		let top = mix(glyph_contrast(f, mask_at(origin, size, t0)), glyph_contrast(f, mask_at(origin, size, t0 + vec2i(1, 0))), fr.x);
		let bottom = mix(glyph_contrast(f, mask_at(origin, size, t0 + vec2i(0, 1))), glyph_contrast(f, mask_at(origin, size, t0 + vec2i(1, 1))), fr.x);
		a = mix(top, bottom, fr.y);
	}
	return f.fill * a;
}

// Mask value `a` (a texel's: n/255) through the text contrast of the
// glyph's color (stroke: raster.Text_Gamma, unless it is blurred), rounded
// to 8 bits as raster.text_table holds it; 76/64 is raster.TEXT_GAMMA.
fn glyph_contrast(f: Out, a: f32) -> f32 {
	if ((f.info.y & GLYPH_CONTRAST) == 0u) {
		return a;
	}
	let g = f.stroke;
	let srca = a + (1.0 - a) * g.w * a;
	let o = pow(g.y * srca + (1.0 - srca) * g.z, 64.0 / 76.0);
	let dst = 1.0 - g.x;
	return round(clamp((o - dst) / (g.x - dst), 0.0, 1.0) * 255.0) / 255.0;
}

// Mip level l of an image of `size` px (raster.mip_level): where its texels
// start in the image's slot (x, y) and its size (z, w). Level 0 is the image;
// the levels from 1 lie one under the other beside it, each the one before
// halved, rounding up.
fn mip_level(size: vec2f, l: u32) -> vec4f {
	if (l == 0u) {
		return vec4f(0.0, 0.0, size);
	}
	var s = size;
	var row = 0.0;
	for (var j = 1u; j <= l; j++) {
		if (j > 1u) {
			row += s.y;
		}
		s = floor((s + vec2f(1.0)) * 0.5);
	}
	return vec4f(size.x, row, s);
}

// Mip level l of an image (stroke: its slot's corner, its size) sampled at
// t, a point of its part `sub` (image px from its corner): bilinear at
// t / 2^l, staying half a texel inside the part (at its middle when it is
// thinner than a texel) and inside the level (raster.sample_level).
fn image_level(f: Out, t: vec2f, sub: vec4f, l: u32) -> vec4f {
	let lv = mip_level(f.stroke.zw, l);
	let s = 1.0 / f32(1u << l);
	let sz = sub.zw * s;
	let half = min(vec2f(0.5), sz * 0.5);
	let local = clamp(clamp(t * s, half, sz - half) + sub.xy * s, vec2f(0.5), lv.zw - vec2f(0.5));
	let uv = (f.stroke.xy + lv.xy + local) / vec2f(textureDimensions(images));
	return textureSampleLevel(images, image_sampler, uv, 0.0);
}

// An image (KIND_IMAGE) at local point lp: inner = mask box (radii),
// inner_radii = destination rect (one tile on axes repeated by has_border's
// REPEAT_X, REPEAT_Y), stroke = atlas x, y and image size, fill.x = its mip
// level (raster.image_lod: the two levels around it are mixed), fill.w =
// opacity. Bilinear between pixel centers, clamped to the image's own
// texels (like raster.draw_image).
fn image_paint(f: Out, lp: vec2f, m: mat2x2f) -> vec4f {
	let dest = bitcast<vec4f>(f.inner_radii);
	let db = pattern_box(dest, f.inner, f.info.y, m);
	let q = tile_point(lp, dest, f.inner, f.info.y);
	let cov = coverage(f.inner, f.radii, lp, m) * coverage(db, vec4u(0u), lp, m);
	let sub = bitcast<vec4f>(f.params); // the part of the image drawn, image px
	let t = q / dest.zw * sub.zw;
	let level = floor(f.fill.x);
	let mix_by = f.fill.x - level;
	var c = image_level(f, t, sub, u32(level));
	if (mix_by > 0.0) {
		c += (image_level(f, t, sub, u32(level) + 1u) - c) * mix_by;
	}
	return c * f.fill.a * cov;
}

// A box's coverage at local point lp: by its outer edge (x) and by its
// inner (padding) edge (y; the same without a border).
fn box_cover(f: Out, lp: vec2f, m: mat2x2f) -> vec2f {
	let cov_out = coverage(f.rect, f.radii, lp, m);
	var cov_in = cov_out;
	if (f.info.y == BOX_BORDER) {
		cov_in = 0.0;
		if (f.inner.z > 0.0 && f.inner.w > 0.0) {
			cov_in = min(coverage(f.inner, f.inner_radii, lp, m), cov_out);
		}
	}
	return vec2f(cov_out, cov_in);
}

// The center of the pixel drawn: window px (physical, origin top-left).
// Outside the clip nothing is drawn.
fn pixel(f: Out) -> vec2f {
	let p = f.pos.xy + globals.origin;
	if (p.x < f.clip.x || p.y < f.clip.y || p.x >= f.clip.z || p.y >= f.clip.w) {
		discard;
	}
	return p;
}

// The fragment shaders, one per kind of draw (gpu.odin Gpu_Shader): each is
// compiled when a frame first needs it, and a driver takes a while to compile
// them (a second for all of them in one, on a machine's first start).

// A group's texture on the one around it (KIND_LAYER), or a filtered backdrop
// into its group (KIND_MIX).
@fragment
fn fs_layer(f: Out) -> @location(0) vec4f {
	let p = pixel(f);
	let hb = f.info.y;
	if ((f.info.x & (KIND_MOVED - 1u)) == KIND_LAYER) {
		// A group's texture at this pixel (its corner at radii.xy), at fill.x
		// opacity; a blend mode (has_border) mixes it with the backdrop copy
		// (its corner at radii.zw) and writes the result.
		// A filtered group's result is also cut by the shaped clip it was
		// drawn in (clip_shape.z >= 0; raster.clip_region).
		let t = vec2i(floor(p));
		var s = load_layer(t, vec2i(f.radii.xy)) * f.fill.x;
		if (f.clip_shape.z >= 0.0) {
			s *= shaped_mask(f, p);
		}
		if (hb == BLEND_NORMAL) {
			return s;
		}
		return blend_pixel(hb, s, load_backdrop(t, vec2i(f.radii.zw)));
	}
	let mask = shaped_mask(f, p);
	let m = mat2x2f(f.inv.xy, f.inv.zw);
	let lp = m * p + f.inv_t.xy;
	// backdrop-filter: the filtered backdrop (its corner at
	// inner_radii.xy) inside the rounded box `inner`, drawn first into the
	// box's (clear) group.
	let t = vec2i(floor(p));
	return load_layer(t, vec2i(f.inner_radii.xy)) * coverage(f.inner, f.radii, lp, m) * mask;
}

// A filter pass (KIND_FILTER; gpu.odin Filter_Pass in has_border below
// FILTER_MIRROR: mirror at the box in params): a color matrix (rows in fill, stroke,
// inner; alpha factor in inner_radii), a Gaussian of sigma stroke.x
// along x or y (of the alpha moved by stroke.yz, along that axis, for a shadow, then
// colored fill), or the image over its shadow.
@fragment
fn fs_filter(f: Out) -> @location(0) vec4f {
	let p = pixel(f);
	let hb = f.info.y;
	let t = vec2i(floor(p));
	let so = vec2i(f.radii.xy); // where `layer` and `backdrop` have their corners
	let ao = vec2i(f.radii.zw);
	let which = hb & (FILTER_MIRROR - 1u);
	let box = bitcast<vec4f>(f.params);
	let clamp_edges = (hb & FILTER_MIRROR) != 0u;
	if (which == FILTER_COLOR) {
		let c = filter_src(t, so, box, clamp_edges);
		if (c.a <= 0.0) {
			return vec4f(0.0);
		}
		let u = c.rgb / c.a;
		let rgb = clamp(vec3f(dot(f.fill.xyz, u) + f.fill.w, dot(f.stroke.xyz, u) + f.stroke.w, dot(f.inner.xyz, u) + f.inner.w), vec3f(0.0), vec3f(1.0));
		let a = c.a * bitcast<vec4f>(f.inner_radii).x;
		return vec4f(rgb * a, a);
	}
	if (which == FILTER_LUMINANCE) {
		// luminanceToAlpha (mask-mode: luminance), premultiplied.
		let c = filter_src(t, so, box, clamp_edges);
		return vec4f(dot(c.rgb, vec3f(0.2125, 0.7154, 0.0721)));
	}
	if (which == FILTER_MASK) {
		// The image times the mask's alpha (binding 1).
		return load_layer(t, so) * load_backdrop(t, ao).a;
	}
	if (which == FILTER_OVER) {
		let s = load_layer(t, so);
		return s + load_backdrop(t, ao) * (1.0 - s.a);
	}
	// A large blur's pyramid (raster.blur_pyramid, gpu.odin blur_pyramid).
	if (which == FILTER_DOWN) {
		// A level from the one below: texel t over its texels 2t ..< 2t+4
		// on each axis, weighted 1 3 3 1 (/8): four bilinear samples, each
		// between two of them, placed by their weights. The levels cover
		// what the next one reads.
		let dims = vec2f(textureDimensions(layer));
		let b = vec2f(t * 2 - so);
		let s = textureSampleLevel(layer, image_sampler, (b + vec2f(1.25, 1.25)) / dims, 0.0)
			+ textureSampleLevel(layer, image_sampler, (b + vec2f(2.75, 1.25)) / dims, 0.0)
			+ textureSampleLevel(layer, image_sampler, (b + vec2f(1.25, 2.75)) / dims, 0.0)
			+ textureSampleLevel(layer, image_sampler, (b + vec2f(2.75, 2.75)) / dims, 0.0);
		return s * 0.25;
	}
	if (which == FILTER_DOWN_FIRST || which == FILTER_SHADOW_DOWN) {
		// Level 1 from the image: as FILTER_DOWN, from the window px
		// inner.xy on (past the box transparent, or mirrored; a
		// shadow's: the alpha, moved), reading the px one by one near
		// the box's edges.
		let a = vec2i(f.inner.xy) + t * 2;
		let dims = textureDimensions(layer);
		var s = vec4f(0.0);
		if (all(a >= max(vec2i(box.xy), so)) && all(a + vec2i(3) < min(vec2i(box.zw), so + vec2i(dims)))) {
			let b = vec2f(a - so);
			let d = vec2f(dims);
			s = (textureSampleLevel(layer, image_sampler, (b + vec2f(1.25, 1.25)) / d, 0.0)
				+ textureSampleLevel(layer, image_sampler, (b + vec2f(2.75, 1.25)) / d, 0.0)
				+ textureSampleLevel(layer, image_sampler, (b + vec2f(1.25, 2.75)) / d, 0.0)
				+ textureSampleLevel(layer, image_sampler, (b + vec2f(2.75, 2.75)) / d, 0.0)) * 0.25;
		} else {
			let w = vec4f(0.125, 0.375, 0.375, 0.125);
			for (var y = 0; y < 4; y++) {
				var row = vec4f(0.0);
				for (var x = 0; x < 4; x++) {
					row += filter_src(a + vec2i(x, y), so, box, clamp_edges) * w[x];
				}
				s += row * w[y];
			}
		}
		if (which == FILTER_SHADOW_DOWN) {
			return vec4f(0.0, 0.0, 0.0, s.a);
		}
		return s;
	}
	if (which == FILTER_UP || which == FILTER_SHADOW_UP) {
		// The top level back at window px t: bilinear, at
		// (px from the box + 0.5 + inner.w) / inner.z - 0.5 of its
		// texels; a shadow's colored.
		let u = (vec2f(t - vec2i(box.xy)) + vec2f(0.5) + vec2f(f.inner.w)) / f.inner.z - vec2f(0.5);
		let i = floor(u);
		let w = u - i;
		let q = vec2i(i) + so;
		let top = mix(load_layer(q, so), load_layer(q + vec2i(1, 0), so), w.x);
		let bottom = mix(load_layer(q + vec2i(0, 1), so), load_layer(q + vec2i(1, 1), so), w.x);
		let s = mix(top, bottom, w.y);
		if (which == FILTER_SHADOW_UP) {
			return f.fill * s.a;
		}
		return s;
	}
	let sigma = f.stroke.x;
	var dir = vec2i(0, 1);
	if (which == FILTER_BLUR_X || which == FILTER_SHADOW_X) {
		dir = vec2i(1, 0);
	}
	var shift = vec2i(0);
	if (which == FILTER_SHADOW_X || which == FILTER_SHADOW_Y) {
		shift = vec2i(f.stroke.yz);
	}
	var acc = vec4f(0.0);
	if (sigma < 0.01) {
		acc = filter_src(t - shift, so, box, clamp_edges);
	} else {
		let r = i32(ceil(3.0 * sigma));
		var sum = 0.0;
		// Taps that all land inside the box and the texture read it as
		// they are (what filter_src gives there), without its checks,
		// two at a time: a bilinear sample between two texels, placed
		// by their weights, is their weighted sum.
		let a = t - shift - dir * r - so;
		let b = t - shift + dir * r - so;
		let lo = vec2i(box.xy) - so;
		let hi = vec2i(box.zw) - so;
		let dims = textureDimensions(layer);
		if (all(a >= max(lo, vec2i(0))) && all(b < min(hi, vec2i(dims)))) {
			let first = vec2f(a) + vec2f(0.5);
			let d = vec2f(dir);
			var i = -r;
			for (; i < r; i += 2) {
				let w0 = exp(-f32(i * i) / (2.0 * sigma * sigma));
				let w1 = exp(-f32((i + 1) * (i + 1)) / (2.0 * sigma * sigma));
				let w = w0 + w1;
				sum += w;
				let at = first + d * (f32(i + r) + w1 / w);
				acc += textureSampleLevel(layer, image_sampler, at / vec2f(dims), 0.0) * w;
			}
			if (i == r) {
				let w = exp(-f32(i * i) / (2.0 * sigma * sigma));
				sum += w;
				acc += textureLoad(layer, b, 0) * w;
			}
		} else {
			for (var i = -r; i <= r; i++) {
				let w = exp(-f32(i * i) / (2.0 * sigma * sigma));
				sum += w;
				acc += filter_src(t - shift + dir * i, so, box, clamp_edges) * w;
			}
		}
		acc /= sum;
	}
	if (which == FILTER_SHADOW_X) {
		return vec4f(0.0, 0.0, 0.0, acc.a);
	}
	if (which == FILTER_SHADOW_Y) {
		return f.fill * acc.a;
	}
	return acc;
}

// A polygon (KIND_POLYGON): its edges are float bits in the image atlas, one float
// per texel from stroke.xy over rows of POLYGON_ROW, relative to its origin stroke.zw (so a
// scrolled shape keeps its atlas entry); has_border = count <<
// POLYGON_COUNT_SHIFT | POLYGON_EVENODD. As raster.polygon_coverage:
// winding, then a ramp across the nearest edge that separates the
// inside from the outside (its probes' windings differ in the rule).
@fragment
fn fs_polygon(f: Out) -> @location(0) vec4f {
	let p = pixel(f);
	let hb = f.info.y;
	let mask = shaped_mask(f, p);
	let m = mat2x2f(f.inv.xy, f.inv.zw);
	let lp = m * p + f.inv_t.xy;
	let n = i32(hb >> POLYGON_COUNT_SHIFT);
	let origin = vec2i(f.stroke.xy);
	let q = lp - f.stroke.zw;
	let evenodd = (hb & POLYGON_EVENODD) != 0u;
	// Distances in window px: the edges and q mapped by m's inverse.
	let mv = vec4f(m[0], m[1]);
	let det = mv.x * mv.w - mv.y * mv.z;
	if (det == 0.0) {
		return vec4f(0.0);
	}
	let a_px = mat2x2f(vec2f(mv.w, -mv.y) / det, vec2f(-mv.z, mv.x) / det);
	let qp = a_px * q;
	let inside = polygon_inside(polygon_winding(origin, n, q), evenodd);
	var dmin = 3.4e38; // squared
	for (var e = 0; e < n; e++) {
		let a = vec2f(edge_float(origin, 4 * e), edge_float(origin, 4 * e + 1));
		let b = vec2f(edge_float(origin, 4 * e + 2), edge_float(origin, 4 * e + 3));
		let pa = a_px * a;
		let pab = a_px * b - pa;
		let l = dot(pab, pab);
		var tt = 0.0;
		if (l > 0.0) {
			tt = clamp(dot(qp - pa, pab) / l, 0.0, 1.0);
		}
		let v = qp - (pa + pab * tt);
		let d2 = dot(v, v);
		if (d2 >= dmin || d2 >= 0.25 || l <= 0.0) {
			continue;
		}
		// The probes: the edge's point there (kept 1/POLYGON_PROBE_ALONG
		// px from its ends), 1/POLYGON_PROBE_ACROSS px to either side, in
		// local units.
		let k = sqrt(l);
		let s = min(1.0 / (f32(POLYGON_PROBE_ALONG) * k), 0.5);
		let x = a + (b - a) * clamp(tt, s, 1.0 - s);
		let nn = vec2f(-pab.y, pab.x) / (f32(POLYGON_PROBE_ACROSS) * k);
		let off = vec2f(mv.x * nn.x + mv.z * nn.y, mv.y * nn.x + mv.w * nn.y);
		if (polygon_inside(polygon_winding(origin, n, x - off), evenodd) == polygon_inside(polygon_winding(origin, n, x + off), evenodd)) {
			continue;
		}
		dmin = d2;
	}
	let d = sqrt(dmin);
	return f.fill * clamp(0.5 + select(-d, d, inside), 0.0, 1.0) * mask;
}

// The other primitives: what fs_simple draws, gradients, shadows and borders
// of several colors or styles.
@fragment
fn fs_paint(f: Out) -> @location(0) vec4f {
	let p = pixel(f);
	let kind = f.info.x & (KIND_MOVED - 1u);
	let hb = f.info.y;
	let mask = shaped_mask(f, p);
	let m = mat2x2f(f.inv.xy, f.inv.zw);
	let lp = m * p + f.inv_t.xy;
	if (kind == KIND_GLYPH) {
		return glyph_paint(f, p, lp) * mask;
	}
	if (kind == KIND_IMAGE) {
		return image_paint(f, lp, m) * mask;
	}
	if (kind >= KIND_LINEAR && kind <= KIND_CONIC) {
		// Gradient (see raster.fill_gradient): rect/radii = painting area,
		// inner = geometry, inner_radii = tile, fill.x = opacity, params =
		// where its stops are in the data and how many, the first stop's
		// position and the stops' span; has_border bits: REPEAT_X, REPEAT_Y,
		// REPEATING.
		let tile = bitcast<vec4f>(f.inner_radii);
		let tb = pattern_box(tile, f.rect, hb, m);
		let q = tile_point(lp, tile, f.rect, hb);
		let d = q - f.inner.xy;
		var t: f32;
		if (kind == KIND_LINEAR) {
			t = d.x * f.inner.z + d.y * f.inner.w + 0.5;
		} else if (kind == KIND_RADIAL) {
			t = length(d * f.inner.zw);
		} else {
			// Straight across, atan2 is not asked: Metal's is wrong for a
			// second argument of -0. At the center there is no angle: the
			// start's (raster.gradient_t).
			var turn = sign(d.x) * 0.25;
			if (d.y != 0.0) {
				turn = atan2(d.x, -d.y) / (2.0 * 3.14159265);
			}
			turn -= f.inner.z;
			t = turn - floor(turn);
		}
		if ((hb & REPEATING) != 0u) {
			let first = bitcast<f32>(f.params.z);
			let period = bitcast<f32>(f.params.w);
			t = first + (t - first) - floor((t - first) / period) * period;
		}
		let cov = coverage(f.rect, f.radii, lp, m) * coverage(tb, vec4u(0u), lp, m);
		let c = gradient_srgb(hb >> SPACE_SHIFT, gradient_color(f.params.x, f.params.y, t)) * f.fill.x;
		return vec4f(clamp(c.rgb + dither(vec2u(floor(p))), vec3f(0.0), vec3f(c.a)), c.a) * cov * mask;
	}
	if (kind == KIND_SHADOW) {
		// Shadow: inner = the shape (radii), inner_radii = the box's bits (its
		// radii in params), stroke.x = sigma; outer shadows are cut out under
		// the box, inset ones fill it.
		var a = blurred_box(f.inner, f.radii, f.stroke.x, lp, m);
		let in_box = coverage(bitcast<vec4f>(f.inner_radii), f.params, lp, m);
		if (hb == SHADOW_INSET) {
			a = (1.0 - a) * in_box;
		} else {
			a = a * (1.0 - in_box);
		}
		return f.fill * a * mask;
	}
	let c = box_cover(f, lp, m);
	if (kind == KIND_BORDER) {
		return (f.fill * c.y + border_at(f, lp, m, c.x, c.y)) * mask;
	}
	return (f.fill * c.y + f.stroke * (c.x - c.y)) * mask;
}

// The common primitives alone (KIND_BOX, KIND_GLYPH, KIND_IMAGE: boxes with a
// uniform border, glyphs, images), for draws that hold nothing else: what
// fs_paint does for them, in a smaller shader.
@fragment
fn fs_simple(f: Out) -> @location(0) vec4f {
	let p = pixel(f);
	let kind = f.info.x & (KIND_MOVED - 1u);
	let mask = shaped_mask(f, p);
	let m = mat2x2f(f.inv.xy, f.inv.zw);
	let lp = m * p + f.inv_t.xy;
	if (kind == KIND_GLYPH) {
		return glyph_paint(f, p, lp) * mask;
	}
	if (kind == KIND_IMAGE) {
		return image_paint(f, lp, m) * mask;
	}
	let c = box_cover(f, lp, m);
	return (f.fill * c.y + f.stroke * (c.x - c.y)) * mask;
}
