struct Camera { turn: mat4x4f }
@group(0) @binding(0) var<uniform> camera: Camera;

struct Out {
	@builtin(position) at: vec4f,
	@location(0) color: vec3f,
	@location(1) normal: vec3f,
}

@vertex
fn vs(@builtin(vertex_index) i: u32) -> Out {
	// Six faces of two triangles, made here: no vertex buffer.
	let face = i / 6u;
	let corner = array(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(1.0, 1.0), vec2f(-1.0, -1.0), vec2f(1.0, 1.0), vec2f(-1.0, 1.0))[i % 6u];
	let side = select(-1.0, 1.0, face % 2u == 0u);
	var p = vec3f(corner, side);
	var n = vec3f(0.0, 0.0, side);
	if (face / 2u == 1u) { p = p.zxy; n = n.zxy; }
	if (face / 2u == 2u) { p = p.yzx; n = n.yzx; }
	let colors = array(vec3f(0.29, 0.56, 0.89), vec3f(0.95, 0.61, 0.07), vec3f(0.18, 0.70, 0.44), vec3f(0.91, 0.30, 0.24), vec3f(0.61, 0.35, 0.71), vec3f(0.95, 0.77, 0.06));
	var out: Out;
	out.at = camera.turn * vec4f(p * 0.62, 1.0);
	out.normal = (camera.turn * vec4f(n, 0.0)).xyz;
	out.color = colors[face];
	return out;
}

@fragment
fn fs(f: Out) -> @location(0) vec4f {
	let light = 0.6 + 0.4 * max(dot(normalize(f.normal), normalize(vec3f(0.4, 0.6, -0.9))), 0.0);
	return vec4f(f.color * light, 1.0);
}
