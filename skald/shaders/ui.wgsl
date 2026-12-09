// Skald UI shader: one instanced quad per box or glyph, in paint order.
// Coverage math matches skald/raster (pixel-center samples, 1px ramp), and
// colors are premultiplied, blended with (One, OneMinusSrcAlpha).

struct Globals {
	viewport: vec2f, // target size in physical px
	pad: vec2f,
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(0) @binding(1) var atlas: texture_2d<f32>;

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
};

@vertex
fn vs_main(v: In) -> Out {
	var corners = array<vec2f, 6>(
		vec2f(0.0, 0.0), vec2f(1.0, 0.0), vec2f(0.0, 1.0),
		vec2f(0.0, 1.0), vec2f(1.0, 0.0), vec2f(1.0, 1.0),
	);
	let p = v.rect.xy + corners[v.vi] * v.rect.zw;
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
	return o;
}

// Coverage of a rounded box at sample point p: signed distance mapped to a
// 1px anti-aliasing ramp. Radii are (top-left, top-right, bottom-right, bottom-left).
fn coverage(r: vec4f, radii: vec4f, p: vec2f) -> f32 {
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
	return clamp(0.5 - d, 0.0, 1.0);
}

@fragment
fn fs_main(f: Out) -> @location(0) vec4f {
	let p = f.pos.xy; // pixel center, physical px, origin top-left
	if (p.x < f.clip.x || p.y < f.clip.y || p.x >= f.clip.z || p.y >= f.clip.w) {
		discard;
	}
	if (f.kind == 1u) {
		let texel = vec2i(f.inner.xy + floor(p - f.rect.xy));
		let a = textureLoad(atlas, texel, 0).r;
		return f.fill * a;
	}
	let cov_out = coverage(f.rect, f.radii, p);
	var cov_in = cov_out;
	if (f.has_border == 1u) {
		cov_in = 0.0;
		if (f.inner.z > 0.0 && f.inner.w > 0.0) {
			cov_in = min(coverage(f.inner, f.inner_radii, p), cov_out);
		}
	}
	return f.fill * cov_in + f.stroke * (cov_out - cov_in);
}
