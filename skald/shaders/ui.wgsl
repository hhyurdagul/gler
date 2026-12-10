// Skald UI shader: one instanced quad per box, glyph or image, in paint order.
// Coverage math matches skald/raster (pixel-center samples, 1px ramp), and
// colors are premultiplied, blended with (One, OneMinusSrcAlpha). Shapes are
// in local coordinates: an instance's affine maps them to the window (CSS
// transforms), and the fragment stage maps each pixel back.

struct Globals {
	viewport: vec2f, // target size in physical px
	pad: vec2f,
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(0) @binding(1) var atlas: texture_2d<f32>;
@group(0) @binding(2) var images: texture_2d<f32>; // premultiplied RGBA
@group(0) @binding(3) var image_sampler: sampler;

struct In {
	@builtin(vertex_index) vi: u32,
	@location(0) rect: vec4f,
	@location(1) radii: vec4f,
	@location(2) inner: vec4f,
	@location(3) inner_radii: vec4f,
	@location(4) fill: vec4f,
	@location(5) stroke: vec4f,
	@location(6) kind: u32,
	@location(7) has_border: u32,
	@location(8) clip: vec4f, // x0, y0, x1, y1
	@location(9) params: vec4f, // shadow: sigma
	@location(10) xf: vec4f, // local → window: a, b, c, d
	@location(11) clip_xf: vec4f, // shaped clip space → window: a, b, c, d
	@location(12) xlate: vec4f, // e, f of xf, then of clip_xf
	@location(13) clip_shape: vec4f, // w < 0: no shaped clip
	@location(14) clip_radii: vec4f,
};

struct Out {
	@builtin(position) pos: vec4f,
	@location(0) @interpolate(flat) rect: vec4f,
	@location(1) @interpolate(flat) radii: vec4f,
	@location(2) @interpolate(flat) inner: vec4f,
	@location(3) @interpolate(flat) inner_radii: vec4f,
	@location(4) @interpolate(flat) fill: vec4f,
	@location(5) @interpolate(flat) stroke: vec4f,
	@location(6) @interpolate(flat) kind: u32,
	@location(7) @interpolate(flat) has_border: u32,
	@location(8) @interpolate(flat) clip: vec4f,
	@location(9) @interpolate(flat) params: vec4f,
	@location(10) @interpolate(flat) inv: vec4f, // window → local: 2x2
	@location(11) @interpolate(flat) clip_inv: vec4f, // window → shaped clip space: 2x2
	@location(12) @interpolate(flat) inv_t: vec4f, // their translations
	@location(13) @interpolate(flat) clip_shape: vec4f,
	@location(14) @interpolate(flat) clip_radii: vec4f,
};

// The inverse of the affine (2x2 m, translation t), packed like the input.
fn invert(m: mat2x2f, t: vec2f) -> array<vec2f, 3> {
	let det = determinant(m);
	if (det == 0.0) {
		return array<vec2f, 3>(vec2f(0.0), vec2f(0.0), vec2f(-1e9));
	}
	let inv = mat2x2f(vec2f(m[1][1], -m[0][1]), vec2f(-m[1][0], m[0][0])) * (1.0 / det);
	return array<vec2f, 3>(inv[0], inv[1], -(inv * t));
}

@vertex
fn vs_main(v: In) -> Out {
	var corners = array<vec2f, 6>(
		vec2f(0.0, 0.0), vec2f(1.0, 0.0), vec2f(0.0, 1.0),
		vec2f(0.0, 1.0), vec2f(1.0, 0.0), vec2f(1.0, 1.0),
	);
	let m = mat2x2f(v.xf.xy, v.xf.zw);
	let moved = any(v.xf != vec4f(1.0, 0.0, 0.0, 1.0)) || any(v.xlate.xy != vec2f(0.0));
	// A transformed quad grows by a pixel for its edges' anti-aliasing ramp.
	var margin = 0.0;
	let k = sqrt(abs(determinant(m)));
	if (moved && k > 0.0) {
		margin = 1.0 / k;
	}
	let local = v.rect.xy - vec2f(margin) + corners[v.vi] * (v.rect.zw + vec2f(2.0 * margin));
	let p = m * local + v.xlate.xy;
	var o: Out;
	o.pos = vec4f(p.x / globals.viewport.x * 2.0 - 1.0, 1.0 - p.y / globals.viewport.y * 2.0, 0.0, 1.0);
	o.rect = v.rect;
	o.radii = v.radii;
	o.inner = v.inner;
	o.inner_radii = v.inner_radii;
	o.fill = v.fill;
	o.stroke = v.stroke;
	o.kind = v.kind;
	o.has_border = v.has_border;
	o.clip = v.clip;
	o.params = v.params;
	let inv = invert(m, v.xlate.xy);
	let cinv = invert(mat2x2f(v.clip_xf.xy, v.clip_xf.zw), v.xlate.zw);
	o.inv = vec4f(inv[0], inv[1]);
	o.clip_inv = vec4f(cinv[0], cinv[1]);
	o.inv_t = vec4f(inv[2], cinv[2]);
	o.clip_shape = v.clip_shape;
	o.clip_radii = v.clip_radii;
	return o;
}

// Coverage of a rounded box at sample point p: signed distance mapped to a
// 1px anti-aliasing ramp, where one local unit spans k pixels. Radii are
// (top-left, top-right, bottom-right, bottom-left).
fn coverage(r: vec4f, radii: vec4f, p: vec2f, k: f32) -> f32 {
	let half = r.zw * 0.5;
	let q = p - (r.xy + half);
	var rad: f32;
	if (q.x < 0.0) {
		rad = select(radii.w, radii.x, q.y < 0.0);
	} else {
		rad = select(radii.z, radii.y, q.y < 0.0);
	}
	let d2 = abs(q) - half + vec2f(rad, rad);
	let outside = length(max(d2, vec2f(0.0, 0.0)));
	let d = min(max(d2.x, d2.y), 0.0) + outside - rad;
	return clamp(0.5 - d * k, 0.0, 1.0);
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

fn shadow_x(x: f32, y: f32, sigma: f32, corner: f32, half: vec2f) -> f32 {
	let delta = min(half.y - corner - abs(y), 0.0);
	let curved = half.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
	let k = sqrt(0.5) / sigma;
	return 0.5 * (erf((x + curved) * k) - erf((x - curved) * k));
}

// Coverage of rounded box r blurred by a Gaussian of sigma: exact along x,
// 4 samples within 3 sigma along y, the corner radius of the point's
// quadrant (as raster.blurred_box).
fn blurred_box(r: vec4f, radii: vec4f, sigma: f32, p: vec2f, k: f32) -> f32 {
	if (r.z <= 0.0 || r.w <= 0.0) {
		return 0.0;
	}
	if (sigma < 0.01) {
		return coverage(r, radii, p, k);
	}
	let half = r.zw * 0.5;
	let q = p - (r.xy + half);
	var corner: f32;
	if (q.x < 0.0) {
		corner = select(radii.w, radii.x, q.y < 0.0);
	} else {
		corner = select(radii.z, radii.y, q.y < 0.0);
	}
	corner = min(corner, min(half.x, half.y));
	let lo = clamp(-3.0 * sigma, q.y - half.y, q.y + half.y);
	let hi = clamp(3.0 * sigma, q.y - half.y, q.y + half.y);
	let step = (hi - lo) / 4.0;
	var y = lo + step * 0.5;
	var value = 0.0;
	for (var i = 0; i < 4; i++) {
		value += shadow_x(q.x, q.y - y, sigma, corner, half) * gaussian(y, sigma) * step;
		y += step;
	}
	return clamp(value, 0.0, 1.0);
}

// A glyph mask texel, 0 outside the glyph.
fn mask_at(origin: vec2i, size: vec2i, t: vec2i) -> f32 {
	if (t.x < 0 || t.y < 0 || t.x >= size.x || t.y >= size.y) {
		return 0.0;
	}
	return textureLoad(atlas, origin + t, 0).r;
}

@fragment
fn fs_main(f: Out) -> @location(0) vec4f {
	let p = f.pos.xy; // pixel center, physical px, origin top-left
	if (p.x < f.clip.x || p.y < f.clip.y || p.x >= f.clip.z || p.y >= f.clip.w) {
		discard;
	}
	// The shaped clip (a rounded or rotated scroll container).
	var mask = 1.0;
	if (f.clip_shape.z >= 0.0) {
		let cm = mat2x2f(f.clip_inv.xy, f.clip_inv.zw);
		let cdet = abs(determinant(cm));
		mask = coverage(f.clip_shape, f.clip_radii, cm * p + f.inv_t.zw, select(0.0, inverseSqrt(cdet), cdet > 0.0));
	}
	let m = mat2x2f(f.inv.xy, f.inv.zw);
	let moved = any(f.inv != vec4f(1.0, 0.0, 0.0, 1.0)) || any(f.inv_t.xy != vec2f(0.0));
	let lp = m * p + f.inv_t.xy;
	let det = abs(determinant(m));
	let k = select(0.0, inverseSqrt(det), det > 0.0);
	if (f.kind == 1u) {
		var a: f32;
		if (!moved) {
			let texel = vec2i(f.inner.xy + floor(p - f.rect.xy));
			a = textureLoad(atlas, texel, 0).r;
		} else {
			// Bilinear between the mask's texel centers.
			let uv = lp - f.rect.xy - vec2f(0.5);
			let t0 = vec2i(floor(uv));
			let fr = uv - floor(uv);
			let origin = vec2i(f.inner.xy);
			let size = vec2i(f.rect.zw);
			let top = mix(mask_at(origin, size, t0), mask_at(origin, size, t0 + vec2i(1, 0)), fr.x);
			let bottom = mix(mask_at(origin, size, t0 + vec2i(0, 1)), mask_at(origin, size, t0 + vec2i(1, 1)), fr.x);
			a = mix(top, bottom, fr.y);
		}
		return f.fill * a * mask;
	}
	if (f.kind == 2u) {
		// Image: inner = mask box (radii), inner_radii = destination rect (one
		// tile on axes repeated by has_border bits 1, 2), stroke = atlas x, y
		// and image size. Bilinear between pixel centers, clamped to the
		// image's own texels (like raster.draw_image).
		var db = f.inner_radii;
		var q = lp - f.inner_radii.xy;
		if ((f.has_border & 1u) != 0u) {
			db.x = f.inner.x - 1.0;
			db.z = f.inner.z + 2.0;
			q.x = q.x - floor(q.x / f.inner_radii.z) * f.inner_radii.z;
		}
		if ((f.has_border & 2u) != 0u) {
			db.y = f.inner.y - 1.0;
			db.w = f.inner.w + 2.0;
			q.y = q.y - floor(q.y / f.inner_radii.w) * f.inner_radii.w;
		}
		let cov = coverage(f.inner, f.radii, lp, k) * coverage(db, vec4f(0.0), lp, k);
		let size = f.stroke.zw;
		let local = clamp(q / f.inner_radii.zw * size, vec2f(0.5), size - vec2f(0.5));
		let uv = (f.stroke.xy + local) / vec2f(textureDimensions(images));
		return textureSampleLevel(images, image_sampler, uv, 0.0) * f.fill.a * cov * mask;
	}
	if (f.kind >= 4u && f.kind <= 6u) {
		// Gradient band (see raster.fill_gradient): rect/radii = painting
		// area, inner = geometry, inner_radii = tile, fill and stroke = the
		// band's two stop colors, params = their positions, then the first
		// stop and the stops' span; has_border bits: repeat x, repeat y,
		// repeating, reach below, reach above.
		let tile = f.inner_radii;
		var tb = tile;
		var q = lp - tile.xy;
		if ((f.has_border & 1u) != 0u) {
			tb.x = f.rect.x - 1.0;
			tb.z = f.rect.z + 2.0;
			q.x = q.x - floor(q.x / tile.z) * tile.z;
		}
		if ((f.has_border & 2u) != 0u) {
			tb.y = f.rect.y - 1.0;
			tb.w = f.rect.w + 2.0;
			q.y = q.y - floor(q.y / tile.w) * tile.w;
		}
		let d = q - f.inner.xy;
		var t: f32;
		if (f.kind == 4u) {
			t = d.x * f.inner.z + d.y * f.inner.w + 0.5;
		} else if (f.kind == 5u) {
			t = length(d * f.inner.zw);
		} else {
			let turn = atan2(d.x, -d.y) / (2.0 * 3.14159265) - f.inner.z;
			t = turn - floor(turn);
		}
		if ((f.has_border & 4u) != 0u) {
			let first = f.params.z;
			let period = f.params.w;
			t = first + (t - first) - floor((t - first) / period) * period;
		}
		let below = (f.has_border & 8u) != 0u;
		let above = (f.has_border & 16u) != 0u;
		if ((!below && t < f.params.x) || (!above && t >= f.params.y)) {
			discard;
		}
		var c: vec4f;
		if (f.params.y > f.params.x) {
			c = mix(f.fill, f.stroke, clamp((t - f.params.x) / (f.params.y - f.params.x), 0.0, 1.0));
		} else {
			c = select(f.stroke, f.fill, t < f.params.x);
		}
		let cov = coverage(f.rect, f.radii, lp, k) * coverage(tb, vec4f(0.0), lp, k);
		return c * cov * mask;
	}
	if (f.kind == 3u) {
		// Shadow: inner = the shape (radii), inner_radii = the box (radii in
		// stroke); outer shadows are cut out under the box, inset ones fill it.
		var a = blurred_box(f.inner, f.radii, f.params.x, lp, k);
		let in_box = coverage(f.inner_radii, f.stroke, lp, k);
		if (f.has_border == 1u) {
			a = (1.0 - a) * in_box;
		} else {
			a = a * (1.0 - in_box);
		}
		return f.fill * a * mask;
	}
	let cov_out = coverage(f.rect, f.radii, lp, k);
	var cov_in = cov_out;
	if (f.has_border == 1u) {
		cov_in = 0.0;
		if (f.inner.z > 0.0 && f.inner.w > 0.0) {
			cov_in = min(coverage(f.inner, f.inner_radii, lp, k), cov_out);
		}
	}
	return (f.fill * cov_in + f.stroke * (cov_out - cov_in)) * mask;
}
