package skald

import "base:runtime"
import "core:math"
import "core:unicode/utf8"
import "core:mem"
import "core:strings"
import raster "raster"
import stbtt "vendor:stb/truetype"

// Draw commands are in physical pixels: logical layout times the target's
// scale (1 for screenshots, the window's pixel density on screen).

Draw_Rect :: struct {
	rect:          Rect,
	radii:         raster.Radii,
	border:        [4]f32,
	fill:          Color,
	border_colors: [4]Color, // top, right, bottom, left
	border_styles: [4]raster.Line_Style,
	opacity:       f32,
}

// The same color on all four sides.
@(private)
all_sides :: proc(c: Color) -> [4]Color {
	return {c, c, c, c}
}

// One glyph's alpha mask placed at integer pixel coordinates.
Draw_Glyph :: struct {
	x, y:    i32,
	w, h:    i32,
	alpha:   []u8, // owned by the glyph cache; stable while the UI lives
	color:   Color,
	opacity: f32,
}

// Clips the commands after it until the next Draw_Clip: to `rect` (window
// bounds, whole physical px), and with `shaped` also to the rounded rect
// `shape` in the space `xf` maps to the window (a rounded or rotated scroll
// container). `on = false` ends clipping.
Draw_Clip :: struct {
	rect:   Rect,
	on:     bool,
	shaped: bool,
	shape:  Rect,
	radii:  raster.Radii,
	xf:     Affine,
}

// Maps the commands after it from local coordinates to window physical px
// (CSS transforms) until the next Draw_Transform.
Draw_Transform :: struct {
	m: Affine,
}

// An image stretched over `dest`, drawn inside the rounded box `mask`; on
// `repeat` axes `dest` is one tile of a pattern (background-repeat). With
// `src` (image px) only that part of the image is drawn, sampled within it.
Draw_Image :: struct {
	image:   ^raster.Image, // owned by the UI's image table; stable while it lives
	dest:    Rect,
	mask:    Rect,
	radii:   raster.Radii,
	opacity: f32,
	repeat:  [2]bool,
	src:     Rect, // zero: the whole image
}

// A box-shadow: `shape` blurred with `sigma` (0 = sharp) in `color`. An
// outer shadow is cut out under `box` (the border box); an inset one fills
// `box` (the padding box) outside the blurred shape.
Draw_Shadow :: struct {
	shape:     Rect,
	radii:     raster.Radii,
	sigma:     f32,
	color:     Color,
	opacity:   f32,
	inset:     bool,
	box:       Rect,
	box_radii: raster.Radii,
}

// Begins a group: what is drawn until the matching Draw_Group_End is
// composited as one image at `opacity`, run through `filters` (in the paint
// arena; nil: none) and blended with what is under it by `blend` (a stacking
// context with opacity, a filter, mix-blend-mode, or isolating a blending
// layer).
Draw_Group :: struct {
	opacity: f32,
	blend:   raster.Blend_Mode,
	filters: ^raster.Filters,
}

Draw_Group_End :: struct {}

// backdrop-filter, first in the box's group: what is painted under the group
// within the rounded box `rect` (local space), run through `filters`, drawn
// inside the box (the group's opacity then applies to it too).
Draw_Backdrop :: struct {
	rect:    Rect,
	radii:   raster.Radii,
	filters: ^raster.Filters,
}

// Switches the open group to its mask: what is drawn until the group ends
// is the mask its content is multiplied by (by alpha) before it composites
// (clip-path, mask).
Draw_Mask :: struct {}

// The region bounded by `edges` (x0, y0, x1, y1 each; closed contours, local
// space) filled with `color`, by the nonzero rule or even-odd; `edges` live
// in the paint arena.
Draw_Polygon :: struct {
	edges:   [][4]f32,
	evenodd: bool,
	color:   Color,
	opacity: f32,
}

Draw_Cmd :: union {
	Draw_Rect,
	Draw_Glyph,
	Draw_Clip,
	Draw_Image,
	Draw_Shadow,
	Draw_Transform,
	Draw_Gradient,
	Draw_Group,
	Draw_Group_End,
	Draw_Backdrop,
	Draw_Mask,
	Draw_Polygon,
}

// One clip in effect: the window bounds everything is cut to, and the
// innermost rounded or rotated clip (an outer one of those clips by its
// bounds only).
@(private)
Clip_State :: struct {
	rect:   Rect,
	shaped: bool,
	shape:  Rect,
	radii:  raster.Radii,
	xf:     Affine,
}

@(private)
Paint_State :: struct {
	clips: [dynamic]Clip_State,
	xf:    Affine, // local → window physical px for what paints now
}

// Builds the draw list for the laid-out tree at `scale` physical px per logical px.
@(private)
paint_tree :: proc(ui: ^UI, scale: f32, out: ^[dynamic]Draw_Cmd) {
	clear(out)
	// Data the new draw list points into (gradient stops).
	if ui.paint_arena.block_allocator.procedure == nil do mem.dynamic_arena_init(&ui.paint_arena, ui.allocator, ui.allocator)
	mem.dynamic_arena_reset(&ui.paint_arena)
	ps := Paint_State{clips = make([dynamic]Clip_State, context.temp_allocator), xf = raster.IDENTITY}
	ui.paint_ps, ui.paint_window = &ps, {0, 0, ui.size.x * scale, ui.size.y * scale}
	defer ui.paint_ps = nil
	paint_context(ui, ui.root, scale, out, &ps)
}

// Stacking context `c`: its box and flow with its negative z-index layers
// over its background, then its other layers; as one group when it
// composites as a whole (opacity, a blend mode, a mask, or a layer that
// blends: it blends with this context only).
@(private)
paint_context :: proc(ui: ^UI, c: u32, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	s := &ui.nodes[c].style
	if s.opacity <= 0 do return
	layers := scope_layers(ui, c)
	backdrop := s.backdrop_filter != 0 && s.visibility == .Visible
	masked := s.clip_path != 0 || has_mask(ui, s)
	group := s.opacity < 1 || s.blend != .Normal || s.filter != 0 || backdrop || masked
	if c != ui.root do for l in layers do group ||= ui.nodes[l].style.blend != .Normal
	at := len(out)
	if group do append(out, Draw_Group{opacity = s.opacity, blend = s.blend, filters = paint_filters(ui, style_filter(ui, s.filter), scale)})
	prev := ps.xf
	if backdrop {
		// The backdrop, filtered, under the box (under its transform).
		if is_transformed(ui, s) do set_xf(out, ps, raster.affine_mul(prev, node_matrix(ui, c, scale)))
		lr := ui.nodes[c].rect
		append(out, Draw_Backdrop{rect = snap(scaled(lr, scale)), radii = box_radii(ui, s, lr.w, lr.h) * scale, filters = paint_filters(ui, style_filter(ui, s.backdrop_filter), scale)})
		set_xf(out, ps, prev)
	}
	neg := negative_layers(ui, layers)
	paint_node(ui, c, 1, scale, out, ps, layers[:neg])
	for l in layers[neg:] do paint_layer(ui, l, scale, out, ps)
	if masked {
		// The mask the group's content is multiplied by (under the box's transform).
		append(out, Draw_Mask{})
		if is_transformed(ui, s) do set_xf(out, ps, raster.affine_mul(prev, node_matrix(ui, c, scale)))
		paint_mask(ui, c, s, scale, out)
		set_xf(out, ps, prev)
	}
	if group do end_group(out, at)
}

// Closes the group opened at out[at]. A single thing drawn in it takes the
// group's opacity itself (nothing in it can overlap); an empty one goes,
// unless it composites as a mask operator, which changes what is under it
// even when it draws nothing (a mask layer that is `none`, intersected or
// subtracted, leaves nothing of the mask). A plain box cut by a polygon
// (clip-path icons) becomes that polygon in the box's color: a group costs
// the GPU a layer, a mask pass and a composite.
@(private)
end_group :: proc(out: ^[dynamic]Draw_Cmd, at: int) {
	g := out[at].(Draw_Group)
	if g.filters == nil && g.blend == .Normal && len(out) == at + 4 {
		r, is_rect := out[at + 1].(Draw_Rect)
		_, is_mask := out[at + 2].(Draw_Mask)
		p, is_poly := out[at + 3].(Draw_Polygon)
		if is_rect && is_mask && is_poly && r.radii == {} && r.border == {} && p.opacity == 1 && p.color == {255, 255, 255, 255} {
			b := raster.edges_bounds(p.edges)
			EPS :: 0.01
			if b.x >= r.rect.x - EPS && b.y >= r.rect.y - EPS && b.x + b.w <= r.rect.x + r.rect.w + EPS && b.y + b.h <= r.rect.y + r.rect.h + EPS {
				p.color = r.fill
				p.opacity = r.opacity * g.opacity
				resize(out, at)
				append(out, p)
				return
			}
		}
	}
	drawn, only, nested := 0, -1, false
	for cmd, k in out[at + 1:] {
		#partial switch _ in cmd {
		case Draw_Clip, Draw_Transform, Draw_Group_End:
		case Draw_Group, Draw_Backdrop, Draw_Mask:
			nested = true // a backdrop or a mask needs its group
		case:
			drawn += 1
			only = at + 1 + k
		}
	}
	if !nested && !raster.is_mask_op(g.blend) {
		if g.filters == nil && (drawn == 0 || (drawn == 1 && g.blend == .Normal)) {
			if drawn == 1 do fade(&out[only], g.opacity)
			ordered_remove(out, at)
			return
		}
		if drawn == 0 {
			ordered_remove(out, at) // nothing to filter
			return
		}
	}
	append(out, Draw_Group_End{})
}

// Multiplies a drawing command's opacity by `o`.
@(private)
fade :: proc(cmd: ^Draw_Cmd, o: f32) {
	#partial switch &d in cmd {
	case Draw_Rect:     d.opacity *= o
	case Draw_Glyph:    d.opacity *= o
	case Draw_Image:    d.opacity *= o
	case Draw_Shadow:   d.opacity *= o
	case Draw_Gradient: d.opacity *= o
	case Draw_Polygon:  d.opacity *= o
	}
}

// A layer and its subtree in its own clip chain (window space, not the
// clips around where it paints), with its ancestors' transforms. The
// innermost rounded or rotated clipping ancestor cuts it by its shape, as
// it cuts its flow.
@(private)
paint_layer :: proc(ui: ^UI, l: u32, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	prev_xf, prev_clips := ps.xf, ps.clips
	ps.clips = make([dynamic]Clip_State, context.temp_allocator)
	set_xf(out, ps, raster.IDENTITY)
	push_clip(out, ps, scaled(layer_clip(ui, l), scale))
	if a := layer_clip_shape(ui, l); a != 0 do push_clip_shape(out, ps, ui, a, scale)
	if .Open in ui.nodes[l].flags {
		// An open dialog's ::backdrop covers everything under it.
		if bd, _ := pseudo_style(ui, l, .Backdrop); bd != nil do paint_backdrop(ui, bd, scale, out)
	}
	set_xf(out, ps, ancestor_xf(ui, l, scale))
	if creates_context(ui, l) {
		paint_context(ui, l, scale, out, ps)
	} else {
		paint_node(ui, l, 1, scale, out, ps)
	}
	set_xf(out, ps, prev_xf)
	ps.clips = prev_clips
	if len(ps.clips) > 0 {
		append(out, clip_cmd(ps.clips[len(ps.clips) - 1]))
	} else {
		append(out, Draw_Clip{on = false})
	}
}

@(private)
set_xf :: proc(out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, m: Affine) {
	if ps.xf == m do return
	ps.xf = m
	append(out, Draw_Transform{m})
}

// Clips to `r` (in the current local space, physical px) with corner
// `radii`, inside the clips around it.
@(private)
push_clip :: proc(out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, r: Rect, radii: raster.Radii = {}) {
	c := Clip_State{rect = snap(xf_bounds(ps.xf, r))}
	if len(ps.clips) > 0 {
		top := ps.clips[len(ps.clips) - 1]
		c.rect = intersect(c.rect, top.rect)
		c.shaped, c.shape, c.radii, c.xf = top.shaped, top.shape, top.radii, top.xf
	}
	if radii != {} || !raster.affine_axis_aligned(ps.xf) {
		c.shaped, c.shape, c.radii, c.xf = true, r, radii, ps.xf
	}
	append(&ps.clips, c)
	append(out, clip_cmd(c))
}

// Cuts the clip in effect to node `a`'s (rounded, maybe rotated) padding
// box, as the flow inside `a` is cut, for a layer that paints elsewhere than
// in `a`'s walk; the clip's bounds already hold it.
@(private)
push_clip_shape :: proc(out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, ui: ^UI, a: u32, scale: f32) {
	r := snap(scaled(ui.nodes[a].rect, scale))
	b := device_borders(ui.nodes[a].style.border_width, scale)
	c := ps.clips[len(ps.clips) - 1]
	c.shaped, c.radii, c.xf = true, padding_radii(ui, a, scale), full_xf(ui, a, scale)
	c.shape = Rect{r.x + b[3], r.y + b[0], r.w - b[1] - b[3], r.h - b[0] - b[2]}
	append(&ps.clips, c)
	append(out, clip_cmd(c))
}

@(private)
pop_clip :: proc(out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	pop(&ps.clips)
	if len(ps.clips) > 0 {
		append(out, clip_cmd(ps.clips[len(ps.clips) - 1]))
	} else {
		append(out, Draw_Clip{on = false})
	}
}

@(private)
clip_cmd :: proc(c: Clip_State) -> Draw_Clip {
	return Draw_Clip{rect = c.rect, on = true, shaped = c.shaped, shape = c.shape, radii = c.radii, xf = c.xf}
}

// Node `i` and its flow (layers paint on their own); a context's negative
// z-index layers go over its background.
@(private)
paint_node :: proc(ui: ^UI, i: u32, parent_opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, negatives: []u32 = nil) {
	if ui.nodes[i].style.display == .None do return
	// Nothing it or its flow paints can show: skip them.
	if outside_view(xf_bounds(ps.xf, scaled(ui.nodes[i].ink, scale)), paint_view(ui, ps, scale)) {
		for l in negatives do paint_layer(ui, l, scale, out, ps)
		return
	}
	// Nothing paints changes nodes: the style is read in place.
	s := &ui.nodes[i].style
	if is_span(ui.nodes[i].kind) {
		// Its boxes and text paint with its paragraph's lines (runs.odin);
		// its outline goes around each of its boxes, over the text.
		if s.visibility == .Visible && s.outline_width > 0 {
			for b in span_boxes(ui, ui.nodes[i].parent) do if b.node == i {
				r := snap(scaled(b.rect, scale))
				paint_outline(s, r, box_radii(ui, s, b.rect.w, b.rect.h) * scale, parent_opacity * s.opacity, scale, out)
			}
		}
		return
	}
	// A transform applies to the box and everything in it.
	parent_xf := ps.xf
	if is_transformed(ui, s) do set_xf(out, ps, raster.affine_mul(parent_xf, node_matrix(ui, i, scale)))
	defer set_xf(out, ps, parent_xf)
	// Opacity is the stacking context's (a group, or folded into what it draws).
	opacity := parent_opacity
	r := snap(scaled(ui.nodes[i].rect, scale))
	border := device_borders(s.border_width, scale)
	radii := box_radii(ui, s, ui.nodes[i].rect.w, ui.nodes[i].rect.h) * scale
	// visibility: hidden paints nothing of its own; its children may.
	seen := s.visibility == .Visible
	has_border := false
	for c, k in s.border_colors do has_border ||= border[k] > 0 && c[3] > 0
	styles: [4]raster.Line_Style
	for st, k in s.border_styles do styles[k] = line_style(st)
	// A border image draws instead of the border's styles.
	border_image := seen && border_image_ready(ui, s)
	if border_image do has_border = false
	if seen && s.shadows != 0 do paint_shadows(ui, s, r, radii, border, opacity, scale, out, false)
	// Background color, image layers, then the border over them (combined
	// with the fill when there are no images, the color fills the border box
	// and the border covers its whole ring, so they meet without a seam).
	images := seen && has_bg_images(ui, s)
	color_box := bg_color_box(ui, s)
	split := images || color_box != .Border_Box || (s.background[3] > 0 && has_border && !hides_fill(border, s.border_colors, styles))
	if seen && !split && (s.background[3] > 0 || has_border) {
		append(out, Draw_Rect{rect = r, radii = radii, border = border, fill = s.background, border_colors = s.border_colors, border_styles = styles, opacity = opacity})
	}
	if seen && split {
		if s.background[3] > 0 {
			cb, cr := paint_box(r, radii, border, s, scale, color_box)
			append(out, Draw_Rect{rect = cb, radii = cr, fill = s.background, opacity = opacity})
		}
		if images do paint_bg_images(ui, ui.nodes[i].rect, s, r, radii, border, opacity, scale, out)
	}
	if seen && s.shadows != 0 do paint_shadows(ui, s, r, radii, border, opacity, scale, out, true)
	if seen && split && has_border {
		append(out, Draw_Rect{rect = r, radii = radii, border = border, border_colors = s.border_colors, border_styles = styles, opacity = opacity})
	}
	if border_image do paint_border_image(ui, s, r, border, opacity, scale, out)

	// A clipping box clips its own text too (text-overflow: clip/ellipsis).
	own_clip := seen && clips(ui, i) && paints_text(ui.nodes[i].kind) && !is_field(ui.nodes[i].kind)
	if own_clip do push_clip(out, ps, Rect{r.x + border[3], r.y + border[0], r.w - border[1] - border[3], r.h - border[0] - border[2]}, padding_radii(ui, i, scale))
	// Vertical text paints in its logical frame; the rects it emits are
	// mapped to the window after (vertical.odin).
	frame, vertical := frame_of(ui, i, scale)
	if vertical do ui.vframe = &frame
	mark := len(out)
	if seen do switch ui.nodes[i].kind {
	case .Text, .Button, .Option, .Tab, .Tooltip:
		// With runs, paint_text puts the highlight over their boxes.
		if i == ui.selected && !has_runs(ui, i) do paint_text_selection(ui, i, s, opacity, scale, out)
		if shows_own_text(ui, i) do paint_text(ui, i, s, opacity, scale, out)
		if i == ui.selected do paint_selected_text(ui, i, s, opacity, scale, out, ps)
	case .Input:
		paint_input(ui, i, s, r, border, opacity, scale, out, ps)
	case .Textarea:
		paint_textarea(ui, i, s, opacity, scale, out, ps)
	case .Root, .Col, .Row, .Radio_Group, .Tabs, .Tab_List, .Tab_Panel, .Dialog, .List, .Span, .Link, .Popover, .Menu, .Separator:
	case .Menu_Item:
		if shows_own_text(ui, i) do paint_text(ui, i, s, opacity, scale, out)
		// An item that opens a submenu shows an arrow toward it.
		if submenu_of(ui, i) != 0 do paint_chevron(ui, i, s, opacity, scale, out, "\u25c0" if s.text_dir == .Rtl else "\u25b6", s.text_dir == .Rtl)
	case .Checkbox, .Toggle, .Radio:
		paint_indicator(ui, i, s, opacity, scale, out)
		if shows_own_text(ui, i) do paint_text(ui, i, s, opacity, scale, out)
	case .Dropdown:
		if shows_own_text(ui, i) do paint_text(ui, i, s, opacity, scale, out)
		if vertical {
			// The chevron is placed in the window.
			remap_cmds(&frame, out[mark:])
			ui.vframe, vertical = nil, false
		}
		paint_chevron(ui, i, s, opacity, scale, out)
	case .Image:
		paint_image(ui, i, s, opacity, scale, out)
	case .Slider:
		paint_slider(ui, i, s, opacity, scale, out)
	}
	if vertical {
		remap_cmds(&frame, out[mark:])
		ui.vframe = nil
	}
	if own_clip do pop_clip(out, ps)

	for l in negatives do paint_layer(ui, l, scale, out, ps)

	// A scroll container clips its children to its (rounded) padding box.
	clipping := clips(ui, i) && ui.nodes[i].first_child != 0
	if clipping do push_clip(out, ps, Rect{r.x + border[3], r.y + border[0], r.w - border[1] - border[3], r.h - border[0] - border[2]}, padding_radii(ui, i, scale))
	if ui.nodes[i].first_child != 0 do paint_flow(ui, i, opacity, scale, out, ps)
	if clipping do pop_clip(out, ps)
	if seen && (clips(ui, i) || ui.nodes[i].kind == .Textarea) do paint_scrollbars(ui, i, opacity, scale, out)
	if seen && resizable(ui, i) do paint_resizer(ui, i, opacity, scale, out)

	// The outline goes around the border box, over the node's content, and
	// follows its rounded corners.
	if seen do paint_outline(s, r, radii, opacity, scale, out)
}

// Style `s`'s outline around the box `r` with corners `radii` (physical px).
@(private = "file")
paint_outline :: proc(s: ^Style, r: Rect, radii: raster.Radii, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	if s.outline_width <= 0 || s.outline_color[3] == 0 do return
	w := max(1, math.floor(s.outline_width * scale))
	grow := s.outline_offset * scale + w
	ring := snap(Rect{r.x - grow, r.y - grow, r.w + 2 * grow, r.h + 2 * grow})
	ring_radii: raster.Radii
	for c, k in radii do for v, a in c do if v > 0 do ring_radii[k][a] = max(0, v + grow)
	ls := line_style(s.outline_style)
	append(out, Draw_Rect{rect = ring, radii = ring_radii, border = {w, w, w, w}, border_colors = all_sides(s.outline_color), border_styles = {ls, ls, ls, ls}, opacity = opacity})
}

// What paint culls against: the clip in effect, or the window.
@(private = "file")
paint_view :: #force_inline proc(ui: ^UI, ps: ^Paint_State, scale: f32) -> Rect {
	return ps.clips[len(ps.clips) - 1].rect if len(ps.clips) > 0 else Rect{0, 0, ui.size.x * scale, ui.size.y * scale}
}

// Whether `ink` lies wholly past an edge of `view`. (Stated so that an ink
// which overflowed to infinity or NaN is never culled.)
@(private = "file")
outside_view :: #force_inline proc(ink, view: Rect) -> bool {
	return ink.x >= view.x + view.w || ink.y >= view.y + view.h || ink.x + ink.w <= view.x || ink.y + ink.h <= view.y
}

// Node `i`'s children in its flow (layers paint on their own). A long run of
// them in order along an axis (`row_index`) paints only the ones that reach
// the view along it, found by bisection: paint_node would cull each of the
// others (wholly before or past the view along that axis) and draw nothing.
@(private = "file")
paint_flow :: proc(ui: ^UI, i: u32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	// Without a transform the scaled inks are what paint_node culls by.
	kids: []u32
	axis := 0
	state := Row_State.Unknown
	if ps.xf == raster.IDENTITY do kids, axis, state = row_index(ui, i, scale)
	if state != .Ordered {
		n := 0
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if !is_layer(ui, c) do paint_node(ui, c, opacity, scale, out, ps) // layers paint on their own
			n += 1
		}
		if state == .None && n >= ROW_INDEX_MIN && ui.nodes[i].kind != .Text do row_index_note(ui, i) // a paragraph's spans paint with it
		return
	}
	view := paint_view(ui, ps, scale)
	v0, vs := axis_span(view, axis)
	v1 := v0 + vs
	// The first kid not wholly before the view, then the first wholly past it.
	lo, hi := 0, len(kids)
	for lo < hi {
		mid := (lo + hi) / 2
		p, s := axis_span(xf_bounds(ps.xf, scaled(ui.nodes[kids[mid]].ink, scale)), axis)
		if p + s <= v0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	first := lo
	hi = len(kids)
	for lo < hi {
		mid := (lo + hi) / 2
		p, _ := axis_span(xf_bounds(ps.xf, scaled(ui.nodes[kids[mid]].ink, scale)), axis)
		if p >= v1 {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	when CHECKED {
		for c, k in kids do if k < first || k >= lo do assert(outside_view(xf_bounds(ps.xf, scaled(ui.nodes[c].ink, scale)), view), "skald: bisection skipped a child that paints")
	}
	for c in kids[first:lo] do paint_node(ui, c, opacity, scale, out, ps)
}

// Boxes with at least this many children have them indexed for culling.
@(private)
ROW_INDEX_MIN :: 32

// The most boxes indexed at once.
@(private)
ROW_INDEX_MAX :: 64

// A box's children that paint and hit in its flow (neither layers nor
// `display: none`), in tree order, for culling by bisection: built from the
// tree and the inks of `gen` and valid until they change.
@(private)
Row_Index :: struct {
	gen:    u64,
	built:  bool,
	kids:   [dynamic]u32,
	axis:   int,  // the axis their inks are in order along (both edges), -1 none
	scale:  f32,  // the paint scale `scaled` was found at, 0 = not yet
	scaled: bool, // they are in order there too, as paint scales them
}

@(private)
Row_Indexes :: struct {
	gen:   u64, // bumped whenever an ink, the tree or a node's stacking flags change
	nodes: [dynamic]u32, // the boxes indexed
	index: [dynamic]Row_Index,
}

@(private)
Row_State :: enum u8 {
	None,    // the box is not indexed
	Unknown, // indexed, but its children cannot be bisected now
	Ordered,
}

@(private)
rows_destroy :: proc(ui: ^UI) {
	for &e in ui.rows.index do delete(e.kids)
	delete(ui.rows.index)
	delete(ui.rows.nodes)
}

// Box `i`'s indexed children and the axis they are in order along, when
// bisecting them is exact: their inks' edges in order as hit testing reads
// them (`scale` 0), or as paint scales them.
@(private)
row_index :: proc(ui: ^UI, i: u32, scale: f32) -> (kids: []u32, axis: int, state: Row_State) {
	if len(ui.rows.nodes) == 0 do return
	k := -1
	for n, j in ui.rows.nodes {
		if n != i do continue
		k = j
		break
	}
	if k < 0 do return
	state = .Unknown
	// A tree changed since the last layout may hold removed nodes.
	if ui.dirty & {.Layout, .Layout_Nodes} != {} do return
	e := &ui.rows.index[k]
	if !e.built || e.gen != ui.rows.gen {
		e.built, e.gen, e.scale = true, ui.rows.gen, 0
		clear(&e.kids)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].flags & {.Layer, .Undisplayed} == {} do append(&e.kids, c)
		}
		if len(e.kids) < ROW_INDEX_MIN {
			delete(e.kids)
			unordered_remove(&ui.rows.index, k)
			unordered_remove(&ui.rows.nodes, k)
			return nil, 0, .None
		}
		e.axis = -1
		for a in ([2]int{1, 0}) {
			if !inks_in_order(ui, e.kids[:], a, 0) do continue
			e.axis = a
			break
		}
	}
	if e.axis < 0 do return
	if scale > 0 && e.scale != scale {
		e.scale = scale
		e.scaled = inks_in_order(ui, e.kids[:], e.axis, scale)
	}
	if scale > 0 && !e.scaled do return
	when CHECKED {
		n := 0
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].flags & {.Layer, .Undisplayed} != {} do continue
			assert(n < len(e.kids) && e.kids[n] == c, "skald: a box's indexed children differ from its flow")
			n += 1
		}
		assert(n == len(e.kids), "skald: a box's indexed children differ from its flow")
	}
	return e.kids[:], e.axis, .Ordered
}

// Box `i` has many children: the next paint or hit test indexes them.
@(private)
row_index_note :: proc(ui: ^UI, i: u32) {
	if len(ui.rows.nodes) >= ROW_INDEX_MAX {
		// Room from boxes that went.
		for k := len(ui.rows.nodes) - 1; k >= 0; k -= 1 {
			if .Alive in ui.nodes[ui.rows.nodes[k]].flags do continue
			delete(ui.rows.index[k].kids)
			unordered_remove(&ui.rows.index, k)
			unordered_remove(&ui.rows.nodes, k)
		}
		if len(ui.rows.nodes) >= ROW_INDEX_MAX do return
	}
	if ui.rows.nodes.allocator.procedure == nil {
		ui.rows.nodes = make([dynamic]u32, ui.allocator)
		ui.rows.index = make([dynamic]Row_Index, ui.allocator)
	}
	append(&ui.rows.nodes, i)
	append(&ui.rows.index, Row_Index{kids = make([dynamic]u32, ui.allocator)})
}

// Whether the inks of `kids` start and end in order along `axis` (neither
// edge goes back; a NaN is in no order), unscaled or at the paint `scale`,
// computed as the culling tests compute them.
@(private = "file")
inks_in_order :: proc(ui: ^UI, kids: []u32, axis: int, scale: f32) -> bool {
	p0, e0: f32
	for c, k in kids {
		r := ui.nodes[c].ink
		if scale > 0 do r = xf_bounds(raster.IDENTITY, scaled(r, scale))
		p, s := axis_span(r, axis)
		e := p + s
		if k > 0 && !(p0 <= p && e0 <= e) do return false
		p0, e0 = p, e
	}
	return true
}

// Whether node `i` has text to paint: its own, or generated runs (a
// ::before or ::after on a node with no text of its own).
@(private)
shows_own_text :: proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].text != "" || has_runs(ui, i)
}

// Whether a border covers its whole ring with opaque paint, so the box's
// fill (which extends under the border, background-clip: border-box) can
// stop at the ring's inner edge. Gaps (dashes, dots, the space between
// double lines) and translucent or transparent sides let it show.
@(private)
hides_fill :: proc(border: [4]f32, colors: [4]Color, styles: [4]raster.Line_Style) -> bool {
	for w, k in border {
		if w <= 0 do continue
		if colors[k][3] != 255 do return false
		#partial switch styles[k] {
		case .Dotted, .Dashed, .Double: return false
		}
	}
	return true
}

// The border radii of a box w × h (logical px) styled `s`: % of the width
// for x, of the height for y.
@(private)
box_radii :: proc(ui: ^UI, s: ^Style, w, h: f32) -> raster.Radii {
	if s.radius == 0 do return {}
	out: raster.Radii
	for c, k in style_radius(ui, s) {
		out[k].x, _ = resolve(c[0], w)
		out[k].y, _ = resolve(c[1], h)
	}
	return out
}

// The outer (`inset` false: under the background) or inset (over it, inside
// the padding box) shadows of a box whose border box is `r`, with `radii`
// and device borders `border`. CSS paints the first shadow on top, so they
// go last to first. Spread grows (outer) or shrinks (inset) the shape and
// its radii.
@(private)
paint_shadows :: proc(ui: ^UI, s: ^Style, r: Rect, radii: raster.Radii, border: [4]f32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, inset: bool) {
	pad := Rect{r.x + border[3], r.y + border[0], r.w - border[1] - border[3], r.h - border[0] - border[2]}
	pad_radii := raster.box_geometry(raster.Box{rect = raster.Rect{r.x, r.y, r.w, r.h}, radii = radii, border = border}).inner_radii
	shadows := style_shadows(ui, s.shadows)
	for k := len(shadows) - 1; k >= 0; k -= 1 {
		sh := shadows[k]
		if sh.inset != inset || sh.color[3] == 0 do continue
		off := sh.offset * scale
		spread := sh.spread * scale
		d := Draw_Shadow{sigma = sh.blur * scale / 2, color = sh.color, opacity = opacity, inset = inset}
		if inset {
			d.box, d.box_radii = pad, pad_radii
			d.shape = Rect{pad.x + off.x + spread, pad.y + off.y + spread, pad.w - 2 * spread, pad.h - 2 * spread}
			for c, j in pad_radii do for v, a in c do d.radii[j][a] = max(0, v - spread)
		} else {
			d.box, d.box_radii = r, radii
			d.shape = Rect{r.x + off.x - spread, r.y + off.y - spread, r.w + 2 * spread, r.h + 2 * spread}
			for c, j in radii do for v, a in c do d.radii[j][a] = max(0, v + spread) if v > 0 else 0
		}
		append(out, d)
	}
}

// An input: selection, value (or placeholder), IME composition underline and
// caret, clipped to the content box and scrolled to keep the caret in view.
@(private)
paint_input :: proc(ui: ^UI, i: u32, s: ^Style, r: Rect, border: [4]f32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	pad := s.padding * scale
	content := Rect {
		r.x + border[3] + pad[3],
		r.y + border[0] + pad[0],
		r.w - border[1] - border[3] - pad[1] - pad[3],
		r.h - border[0] - border[2] - pad[0] - pad[2],
	}
	if vertical_text(ui, i) do content.w, content.h = content.h, content.w // its logical frame
	face_index := style_face(ui, s)
	face := &ui.fonts.faces[face_index]
	size := s.font_size * scale
	font_scale := face.em_scale * size
	lh := node_line_height(ui, i) * scale
	top := content.y + (content.h - lh) / 2
	baseline := line_baseline(ui, face, ui.nodes[i].text_faces[:] if !vertical_text(ui, i) else nil, size, top, lh)

	text, caret := display_text(ui, i)
	focused := i == ui.focused
	x0 := content.x + (input_shift(ui, i, text) - ui.nodes[i].text_scroll.x) * scale
	x_at :: proc(ui: ^UI, i: u32, text: string, offset: int, x0, scale: f32) -> f32 {
		return x0 + input_text_x(ui, i, text, offset) * scale
	}

	push_clip(out, ps, vclip(ui, content))
	defer pop_clip(out, ps)

	anchor := shown_offset(ui, i, int(ui.nodes[i].anchor)) // a password's: in its mask
	selecting := focused && ui.preedit == "" && anchor != caret
	sel_bg, sel_fg, recolor := selection_colors(ui, i, s)
	spans: [][2]f32
	if selecting {
		spans = text_spans(ui, i, text, min(anchor, caret), max(anchor, caret))
		if sel_bg[3] > 0 do for sp in spans {
			append(out, Draw_Rect{rect = snap(Rect{x0 + sp[0] * scale, top, (sp[1] - sp[0]) * scale, lh}), fill = sel_bg, opacity = opacity})
		}
	}

	if text == "" {
		if ui.nodes[i].placeholder != "" do paint_placeholder(ui, i, s, x0, top, lh, opacity, scale, out)
	} else if s.color[3] > 0 || s.text_shadows != 0 {
		run := style_run(ui, face_index, s)
		decos := text_decorations(ui, i, s)
		x1 := x0 + line_width(ui, face, font_scale, text, run.opts)
		paint_text_shadows(ui, s, face_index, run, decos, text, x0, x1, baseline, scale, opacity, out)
		if len(decos) > 0 do paint_decorations(ui, face, s, decos, x0, x1, baseline, scale, opacity, false, out)
		paint_line(ui, face_index, size, text, x0, baseline, s.color, opacity, out, run)
		if len(decos) > 0 do paint_decorations(ui, face, s, decos, x0, x1, baseline, scale, opacity, true, out)
		if selecting && recolor {
			for sp in spans {
				push_clip(out, ps, vclip(ui, snap(Rect{x0 + sp[0] * scale, top, (sp[1] - sp[0]) * scale, lh})))
				paint_line(ui, face_index, size, text, x0, baseline, sel_fg, opacity, out, run)
				pop_clip(out, ps)
			}
		}
	}
	if !focused do return

	thin := max(1, math.floor(scale))
	if ui.preedit != "" {
		start := int(ui.nodes[i].caret)
		a := x_at(ui, i, text, start, x0, scale)
		b := x_at(ui, i, text, start + len(ui.preedit), x0, scale)
		// In right-to-left text the composition's start is its right end.
		append(out, Draw_Rect{rect = snap(Rect{min(a, b), baseline + thin, abs(b - a), thin}), fill = s.color, opacity = opacity})
	}
	if (anchor == caret || ui.preedit != "") && s.caret_color[3] > 0 && ui.caret_on && is_editable(ui, i) {
		cx := math.round(x_at(ui, i, text, caret, x0, scale))
		append(out, Draw_Rect{rect = Rect{cx, math.round(top), thin, math.round(lh)}, fill = s.caret_color, opacity = opacity})
	}
}

// A textarea: like an input, on wrapped lines that scroll vertically. As in
// browsers, scrolled text shows through the padding (clipped at the padding
// box, not the content box).
@(private)
paint_textarea :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	r, b := snap(scaled(ui.nodes[i].rect, scale)), device_borders(s.border_width, scale)
	push_clip(out, ps, Rect{r.x + b[3], r.y + b[0], r.w - b[1] - b[3], r.h - b[0] - b[2]}, padding_radii(ui, i, scale))
	defer pop_clip(out, ps)

	text, caret := display_text(ui, i)
	focused := i == ui.focused
	anchor := int(ui.nodes[i].anchor)
	selecting := focused && ui.preedit == "" && anchor != caret
	if selecting do paint_text_selection(ui, i, s, opacity, scale, out)
	lines, line_h := text_lines(ui, i)
	if text != "" {
		paint_text(ui, i, s, opacity, scale, out)
		if selecting do paint_selected_text(ui, i, s, opacity, scale, out, ps)
	} else if ui.nodes[i].placeholder != "" {
		paint_placeholder(ui, i, s, lines[0].x * scale, lines[0].y * scale, node_line_height(ui, i) * scale, opacity, scale, out)
	}
	if !focused do return

	thin := max(1, math.floor(scale))
	if ui.preedit != "" {
		// The composition underline, line by line.
		from, to := int(ui.nodes[i].caret), int(ui.nodes[i].caret) + len(ui.preedit)
		_, face, _, _ := text_face(ui, s)
		for l in lines {
			a, b := max(from, l.start), min(to, l.end)
			if a >= b do continue
			x0, x1 := line_x(ui, i, text, l, a), line_x(ui, i, text, l, b)
			y := baseline_of(ui, i, face, s, l.y, line_h, scale) + thin
			append(out, Draw_Rect{rect = snap(Rect{min(x0, x1) * scale, y, abs(x1 - x0) * scale, thin}), fill = s.color, opacity = opacity})
		}
	}
	if (anchor == caret || ui.preedit != "") && s.caret_color[3] > 0 && ui.caret_on && is_editable(ui, i) {
		l := lines[line_of(lines, caret)]
		cx := math.round(line_x(ui, i, text, l, caret) * scale)
		append(out, Draw_Rect{rect = Rect{cx, math.round(l.y * scale), thin, math.round(line_h * scale)}, fill = s.caret_color, opacity = opacity})
	}
}

// Physical-px baseline of a line of node `i`'s text whose top is `top`
// (logical px); `line_h` is the node's line height (text_lines).
@(private)
baseline_of :: proc(ui: ^UI, i: u32, face: ^Font_Face, s: ^Style, top, line_h, scale: f32) -> f32 {
	if has_runs(ui, i) {
		_, above := run_line_box(ui, i)
		return math.round(top * scale) + above * scale
	}
	// Vertical text centers on its primary font (CSS's central baseline,
	// as Chromium): fallback faces leave it be.
	extra := ui.nodes[i].text_faces[:] if !vertical_text(ui, i) else nil
	return line_baseline(ui, face, extra, s.font_size * scale, top * scale, line_h * scale)
}

// The baseline of a line `lh` tall whose top is `top` (physical px), as
// Chromium places it: the font's ascent and descent rounded to whole
// pixels (the largest of `face` and the fallback faces `extra` its text
// uses), the half-leading above them floored. `size` is the font size in
// physical px.
@(private)
line_baseline :: proc(ui: ^UI, face: ^Font_Face, extra: []u16, size, top, lh: f32) -> f32 {
	ascent := math.round(face.ascent * face.em_scale * size)
	descent := math.round(-face.descent * face.em_scale * size)
	for e in extra {
		if e == 0 do break
		f := &ui.fonts.faces[e - 1]
		ascent = max(ascent, math.round(f.ascent * f.em_scale * size))
		descent = max(descent, math.round(-f.descent * f.em_scale * size))
	}
	return math.round(top) + math.floor((lh - ascent - descent) / 2) + ascent
}

// Highlight under the selected part of a text node or textarea, line by line
// (a node with runs: paint_runs_selection).
@(private)
paint_text_selection :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	a, b := int(ui.nodes[i].anchor), int(ui.nodes[i].caret)
	lo, hi := min(a, b), max(a, b)
	bg, _, _ := selection_colors(ui, i, s)
	if lo == hi || bg[3] == 0 do return
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	for l in lines {
		from, to := max(lo, l.start), min(hi, l.end)
		if from >= to do continue
		for sp in text_spans(ui, i, text[l.start:l.end], from - l.start, to - l.start, l.justify, l.hyphen) {
			append(out, Draw_Rect{rect = snap(scaled(Rect{l.x + sp[0], l.y, sp[1] - sp[0], line_h}, scale)), fill = bg, opacity = opacity})
		}
	}
}

// The highlight under the selected part of line `l` of selected node `i`
// (displayed `text`) with `runs`: over the content's pieces (its own text,
// its spans), between their boxes and their text (paint_text).
@(private)
paint_runs_selection :: proc(ui: ^UI, i: u32, s: ^Style, text: string, l: Text_Line, runs: []Text_Run, line_h, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	shift := gen_shift(ui, i) // the selection is in the node's content
	a, b := int(ui.nodes[i].anchor) + shift, int(ui.nodes[i].caret) + shift
	from, to := max(min(a, b), l.start), min(max(a, b), l.end)
	bg, _, _ := selection_colors(ui, i, s)
	if from >= to || bg[3] == 0 do return
	pieces, _ := run_pieces(ui, i, text, l, runs)
	for p in content_pieces(pieces, runs) do for sp in text_spans(ui, runs[p.run].node, p.str, from - p.lo, to - p.lo, l.justify, tab_from = p.tab) {
		append(out, Draw_Rect{rect = snap(scaled(Rect{p.x + sp[0], l.y, sp[1] - sp[0], line_h}, scale)), fill = bg, opacity = opacity})
	}
}

// The selection's highlight (::selection's background-color, else
// accent-color) and, when ::selection sets `color`, the selected text's color.
@(private)
selection_colors :: proc(ui: ^UI, i: u32, s: ^Style) -> (bg: Color, fg: Color, recolor: bool) {
	bg = s.accent_color
	if st, set := pseudo_style(ui, i, .Selection); st != nil {
		if prop_has(set, .Background_Color) do bg = st.background
		if prop_has(set, .Color) do fg, recolor = st.color, true
	}
	return
}

// The selected text again in ::selection's color, clipped to the selection
// line by line (a text node or textarea).
@(private)
paint_selected_text :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	_, fg, recolor := selection_colors(ui, i, s)
	shift := gen_shift(ui, i)
	a, b := int(ui.nodes[i].anchor) + shift, int(ui.nodes[i].caret) + shift
	lo, hi := min(a, b), max(a, b)
	if !recolor || lo == hi do return
	face_index, face, _, _ := text_face(ui, s)
	run := style_run(ui, face_index, s)
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	runs := node_runs(ui, i)
	for l in lines {
		from, to := max(lo, l.start), min(hi, l.end)
		if from >= to do continue
		if runs != nil {
			// The selected parts of every piece, merged where they meet (a
			// selection across many spans is one stretch, or a few where
			// bidi reorders it), each repainting the line once under its
			// clip: not once per piece, which grows with the square of the
			// pieces on a line.
			pieces, _ := run_pieces(ui, i, text, l, runs)
			spans := make([dynamic][2]f32, context.temp_allocator)
			for p in content_pieces(pieces, runs) do for sp in text_spans(ui, runs[p.run].node, p.str, from - p.lo, to - p.lo, l.justify, tab_from = p.tab) {
				append(&spans, [2]f32{p.x + sp[0], p.x + sp[1]})
			}
			sort_by(spans[:], proc(a, b: [2]f32) -> bool {return a[0] < b[0]})
			merged := 0
			for sp in spans {
				if merged > 0 && sp[0] <= spans[merged - 1][1] + 0.01 {
					spans[merged - 1][1] = max(spans[merged - 1][1], sp[1])
				} else {
					spans[merged] = sp
					merged += 1
				}
			}
			for sp in spans[:merged] {
				push_clip(out, ps, vclip(ui, snap(scaled(Rect{sp[0], l.y, sp[1] - sp[0], line_h}, scale))))
				paint_runs_line(ui, i, l, pieces, runs, opacity, scale, out, fg)
				pop_clip(out, ps)
			}
			continue
		}
		line := shown_line(ui, i, text[l.start:l.end], l.hyphen)
		lrun := run
		lrun.opts = line_opts(ui, face, s, l.justify)
		for sp in text_spans(ui, i, text[l.start:l.end], from - l.start, to - l.start, l.justify, l.hyphen) {
			push_clip(out, ps, vclip(ui, snap(scaled(Rect{l.x + sp[0], l.y, sp[1] - sp[0], line_h}, scale))))
			paint_line(ui, face_index, s.font_size * scale, line, l.x * scale, baseline_of(ui, i, face, s, l.y, line_h, scale), fg, opacity, out, lrun)
			pop_clip(out, ps)
		}
	}
}

// A field's placeholder in its ::placeholder style (else the field's), on
// the line box at `top` of height `lh` (physical px).
@(private)
paint_placeholder :: proc(ui: ^UI, i: u32, s: ^Style, x, top, lh, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	ts, op := s, opacity
	if ph, _ := pseudo_style(ui, i, .Placeholder); ph != nil do ts, op = ph, opacity * ph.opacity
	if ts.color[3] == 0 && ts.text_shadows == 0 do return
	face_index := style_face(ui, ts)
	face := &ui.fonts.faces[face_index]
	size := ts.font_size * scale
	font_scale := face.em_scale * size
	baseline := line_baseline(ui, face, nil, size, top, lh)
	text := ui.nodes[i].placeholder
	run := style_run(ui, face_index, ts)
	decos := text_decorations(ui, i, ts)
	x1 := x + line_width(ui, face, font_scale, text, run.opts)
	paint_text_shadows(ui, ts, face_index, run, decos, text, x, x1, baseline, scale, op, out)
	if len(decos) > 0 do paint_decorations(ui, face, ts, decos, x, x1, baseline, scale, op, false, out)
	paint_line(ui, face_index, size, text, x, baseline, ts.color, op, out, run)
	if len(decos) > 0 do paint_decorations(ui, face, ts, decos, x, x1, baseline, scale, op, true, out)
}

// An open dialog's ::backdrop: its background over the whole window.
@(private)
paint_backdrop :: proc(ui: ^UI, bd: ^Style, scale: f32, out: ^[dynamic]Draw_Cmd) {
	win := Rect{0, 0, ui.size.x, ui.size.y}
	r := snap(scaled(win, scale))
	if bd.background[3] > 0 do append(out, Draw_Rect{rect = r, fill = bd.background, opacity = bd.opacity})
	if has_bg_images(ui, bd) do paint_bg_images(ui, win, bd, r, {}, {}, bd.opacity, scale, out)
}

// Text nodes with more lines than this paint only the lines that show.
@(private = "file")
CULL_LINES :: 64

// The node's laid-out lines (wrap.odin), in its text color. With
// `text-overflow: ellipsis` on a clipping box, a line wider than the content
// box ends in "…" instead, as does the last line line-clamp keeps.
@(private)
paint_text :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	if s.color[3] == 0 && s.text_shadows == 0 && !has_runs(ui, i) do return
	face_index, face, font_scale, _ := text_face(ui, s)
	run := style_run(ui, face_index, s)
	decos := text_decorations(ui, i, s)
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	cut := s.text_overflow == .Ellipsis && s.overflow[0] != .Visible
	clamped := ui.nodes[i].clamped
	c := input_content(ui, i)
	off := label_offset(ui, i)
	left, room := c.x + label_shift(ui, i), c.w - off
	runs := node_runs(ui, i)
	// Lines wholly above or below what shows paint nothing that shows (a
	// textarea's text scrolls inside its box; a long paragraph runs past the
	// window): they are left out, with room for glyphs taller than the line
	// box and for text shadows. Short paragraphs paint whole (whatever they
	// leave out a frame later paints when they scroll). Vertical text lays
	// its lines out in a frame of its own.
	view, shown := paint_visible(ui)
	cull := shown && (ui.nodes[i].kind == .Textarea || len(lines) > CULL_LINES) && !vertical_text(ui, i)
	reach := 2 * line_h + s.font_size
	for sh in style_shadows(ui, s.text_shadows) do reach = max(reach, 2 * line_h + s.font_size + abs(sh.offset.y) + 1.5 * sh.blur)
	culled :: #force_inline proc(cull: bool, l: Text_Line, reach, scale: f32, view: Rect) -> bool {
		return cull && ((l.y + reach) * scale < view.y || (l.y - reach) * scale > view.y + view.h)
	}
	// More text follows line-clamp's last line: it ends in "…" (after its
	// hanging spaces, as Chromium; within its room, placed as the line was).
	// With text-overflow, a line wider than its room does, from the room's
	// left.
	if runs != nil {
		// Generated runs and spans paint run by run (runs.odin), a line at a
		// time as browsers paint line boxes (CSS 2.1 appendix E): its boxes'
		// backgrounds and borders, a selection's highlight, its text's
		// shadows, its text (a line's box or shadow can cover an earlier
		// line's text).
		for l, k in lines {
			if culled(cull, l, reach, scale, view) do continue
			last := clamped && k == len(lines) - 1
			line_room := room - (text_indent_px(s, c.w) if k == 0 else 0)
			overflows := !last && cut && l.width > room + 0.5
			pieces, w := run_pieces(ui, i, text, l, runs, line_room if last else (room if overflows else -1))
			dx := (l.width - w) * l.align if last else (left - l.x if overflows else 0)
			for &p in pieces do p.x += dx
			if i == ui.selected {
				paint_runs_line(ui, i, l, pieces, runs, opacity, scale, out, parts = {.Boxes})
				paint_runs_selection(ui, i, s, text, l, runs, line_h, opacity, scale, out)
				paint_runs_line(ui, i, l, pieces, runs, opacity, scale, out, parts = {.Shadows, .Text})
			} else {
				paint_runs_line(ui, i, l, pieces, runs, opacity, scale, out)
			}
		}
		return
	}
	// All lines' shadows first: they paint under all of the text.
	for pass in (0 if s.text_shadows != 0 else 1) ..< 2 {
		for l, k in lines {
			if culled(cull, l, reach, scale, view) do continue
			last := clamped && k == len(lines) - 1
			line_room := room - (text_indent_px(s, c.w) if k == 0 else 0)
			overflows := !last && cut && l.width > room + 0.5
			line, x, w := shown_line(ui, i, text[l.start:l.end], l.hyphen), l.x, l.width
			lrun := run
			lrun.opts = line_opts(ui, face, s, l.justify)
			if last {
				// Cut unjustified: a justified line is justified with its
				// "…" (text_lines).
				line = ellipsize(ui, face, s.font_size, line, line_room, run.opts)
				w = line_width(ui, face, font_scale, line, lrun.opts)
				x = l.x + (l.width - w) * l.align
			} else if overflows {
				line, x = ellipsize(ui, face, s.font_size, line, room, lrun.opts), left
				w = line_width(ui, face, font_scale, line, lrun.opts)
			}
			baseline := baseline_of(ui, i, face, s, l.y, line_h, scale)
			if pass == 0 {
				paint_text_shadows(ui, s, face_index, lrun, decos, line, x * scale, (x + w) * scale, baseline, scale, opacity, out)
				continue
			}
			if len(decos) > 0 do paint_decorations(ui, face, s, decos, x * scale, (x + w) * scale, baseline, scale, opacity, false, out)
			paint_line(ui, face_index, s.font_size * scale, line, x * scale, baseline, s.color, opacity, out, lrun)
			if len(decos) > 0 do paint_decorations(ui, face, s, decos, x * scale, (x + w) * scale, baseline, scale, opacity, true, out)
		}
	}
}

// A line's text shadows, the last first (the first paints on top): its
// glyphs blurred (sigma = half the blur radius) and its decorations (sharp),
// offset and in the shadow's color. `x0`..`x1` and `baseline` are physical.
@(private)
paint_text_shadows :: proc(ui: ^UI, s: ^Style, face_index: int, run: Glyph_Run, decos: []Decoration, line: string, x0, x1, baseline, scale, opacity: f32, out: ^[dynamic]Draw_Cmd) {
	face := &ui.fonts.faces[face_index]
	tinted := make([]Decoration, len(decos), context.temp_allocator)
	shadows := style_shadows(ui, s.text_shadows)
	for k := len(shadows) - 1; k >= 0; k -= 1 {
		sh := shadows[k]
		if sh.color[3] == 0 do continue
		d := sh.offset * scale
		// The offset is the window's: vertical text paints at its place in
		// the frame, moved in the window (paint_line by f.shift, the
		// decorations by vshift_cmds), the band each line flips in staying
		// its own.
		f := ui.vframe
		at := d if f == nil else [2]f32{}
		for &t, j in tinted {
			t = decos[j]
			if t.color[3] > 0 do t.color = sh.color
		}
		mark := len(out)
		if len(tinted) > 0 do paint_decorations(ui, face, s, tinted, x0 + at.x, x1 + at.x, baseline + at.y, scale, opacity, false, out)
		if f != nil {
			vshift_cmds(f, out[mark:], d)
			f.shift = d
		}
		paint_line(ui, face_index, s.font_size * scale, line, x0 + at.x, baseline + at.y, sh.color, opacity, out, run, sh.blur * scale / 2, shadow = true)
		mark = len(out)
		if len(tinted) > 0 do paint_decorations(ui, face, s, tinted, x0 + at.x, x1 + at.x, baseline + at.y, scale, opacity, true, out)
		if f != nil {
			vshift_cmds(f, out[mark:], d)
			f.shift = {}
		}
	}
}

@(private)
ELLIPSIS :: "\u2026"

// `line` cut at the last grapheme boundary that leaves room for "…" within
// `room` px, with "…" after it (temp-allocated).
@(private)
ellipsize :: proc(ui: ^UI, face: ^Font_Face, font_size: f32, line: string, room: f32, opts: Shape_Opts) -> string {
	scale := face.em_scale * font_size
	tail := line_width(ui, face, scale, ELLIPSIS, opts)
	edges := shape(ui, face, line, opts).edges
	bounds := grapheme_bounds(ui, line)
	cut := 0
	for k in 1 ..= len(line) do if bounds[k] && edges[k] * scale + tail <= room do cut = k
	return strings.concatenate({line[:cut], ELLIPSIS}, context.temp_allocator)
}

// How a style's glyphs are shaped and drawn: its shaping options and the
// slant synthesized when it asks for italic or oblique but the face is
// upright (neither italic nor oblique: at an angle of 0).
@(private)
Glyph_Run :: struct {
	opts:  Shape_Opts,
	slant: i8, // degrees
}

@(private)
style_run :: proc(ui: ^UI, face_index: int, s: ^Style) -> Glyph_Run {
	face := &ui.fonts.faces[face_index]
	run := Glyph_Run{opts = shape_opts(ui, face, s)}
	if s.font_style != .Normal && !face.italic && face.slant == 0 do run.slant = i8(math.round(s.oblique_angle))
	return run
}

// What paint_line last drew a shaped line's glyphs with, kept with the line
// in two slots (Shaped.masks: a line drawn twice a frame, as its text shadow
// and itself or as one label in two places, keeps both; a third way takes
// the slot drawn least recently): drawn again at the same pen x, size, slant
// and blur, its
// glyphs fall on the same subpixel offsets, so they take the same masks,
// without a glyph cache lookup each. Horizontal text only. Valid while the
// glyph cache freed nothing since (`epoch`, Fonts.atlas_epoch); before it
// trims, the masks count as drawn when the line last was (line_masks_mark).
@(private)
Line_Masks :: struct {
	key:    Line_Masks_Key,
	drawn:  u64, // the frame that last drew the line
	glyphs: []Line_Mask, // one per glyph; nil until drawn
}

@(private)
Line_Masks_Key :: struct {
	x, size: f32, // physical px
	blur:    u32, // glyph_blur_step
	slant:   i8,
	shadow:  bool,
	epoch:   u64,
}

// How a glyph of a line was drawn: not at all (a control, no cache entry),
// from a mask without ink, from mask `alpha` placed at window x `x` and
// `y0` below its pen, or another way it takes again each time (a color
// glyph, a huge glyph's tiles). `sub` is the mask's subpixel offset.
@(private)
Line_Mask :: struct {
	alpha:      []u8,
	x, y0, w, h: i32,
	sub:        u8,
	kind:       enum u8 {
		Skip,
		Empty,
		Mask,
		Other,
	},
}

// Marks the masks the lines took from their Line_Masks as drawn when the
// lines were, as the glyph cache lookups they replaced would have (its trim
// frees the least recently drawn).
@(private)
line_masks_mark :: proc(ui: ^UI) {
	f := &ui.fonts
	for _, &s in f.shaped do for &m in s.masks {
		if m.glyphs == nil || m.key.epoch != f.atlas_epoch do continue
		size := glyph_size_key(m.key.size)
		for lm, k in m.glyphs {
			if lm.kind != .Mask && lm.kind != .Empty do continue
			g := s.glyphs[k]
			key := Glyph_Key{face = g.face, sub_x = lm.sub, slant = m.key.slant, glyph = i32(g.id), size = size, blur = m.key.blur}
			if e, ok := &f.glyphs[key]; ok do e.used = max(e.used, m.drawn)
		}
	}
}

// Shaped glyphs of one line starting at pen position `x` on `baseline`
// (physical px; `size` is the font size in physical px), blurred by a
// Gaussian of `blur` sigma (physical px) for text shadows. Color (emoji)
// glyphs draw as images, or as their silhouette in `color` for a shadow.
@(private)
paint_line :: proc(ui: ^UI, face_index: int, size: f32, line: string, x, baseline: f32, color: Color, opacity: f32, out: ^[dynamic]Draw_Cmd, run := Glyph_Run{}, blur: f32 = 0, shadow := false) {
	face := &ui.fonts.faces[face_index]
	font_scale := face.em_scale * size
	f := ui.vframe
	sh := shaped_entry(ui, face, line, run.opts, painted = true)
	// Horizontal text drawn as it was last time takes the masks it took
	// then; drawn otherwise, it keeps the ones it takes now.
	memo: ^Line_Masks
	reuse := false
	if f == nil && len(sh.glyphs) > 0 {
		key := Line_Masks_Key{x = x, size = size, blur = glyph_blur_step(blur), slant = run.slant, shadow = shadow, epoch = ui.fonts.atlas_epoch}
		for &m in sh.masks do if m.glyphs != nil && m.key == key {
			memo, reuse = &m, true
			break
		}
		if !reuse {
			// The slot drawn least recently (an empty one first).
			memo = &sh.masks[0] if sh.masks[0].glyphs == nil || (sh.masks[1].glyphs != nil && sh.masks[0].drawn <= sh.masks[1].drawn) else &sh.masks[1]
			if len(memo.glyphs) != len(sh.glyphs) {
				delete(memo.glyphs, ui.allocator)
				memo.glyphs = make([]Line_Mask, len(sh.glyphs), ui.allocator)
			}
			memo.key = key
		}
		memo.drawn = ui.frame
	}
	// Glyphs wholly left or right of what shows are left out (a long line in
	// a narrow view), with room for a glyph's ink past its pen and a blur.
	// One left out keeps the long way in the memo (kind Other), so a wider
	// view later draws it.
	vis := [2]f32{-max(f32), max(f32)}
	if f == nil {
		if view, shown := paint_visible(ui); shown {
			margin := 2 * size + 3 * blur + 4
			vis = {view.x - margin, view.x + view.w + margin}
		}
	}
	for g, gi in sh.glyphs {
		if reuse {
			m := &memo.glyphs[gi]
			switch m.kind {
			case .Skip, .Empty:
				continue
			case .Mask:
				if f32(m.x + m.w) < vis[0] || f32(m.x) > vis[1] do continue
				append(out, Draw_Glyph{x = m.x, y = i32(raster.px_round(baseline - g.offset.y * font_scale)) + m.y0, w = m.w, h = m.h, alpha = m.alpha, color = color, opacity = opacity})
				continue
			case .Other: // drawn the long way below
			}
		}
		kept: Line_Mask
		defer if memo != nil && !reuse do memo.glyphs[gi] = kept
		// Tabs and other controls, and soft hyphens, advance but show nothing.
		if line[g.cluster] < 0x20 || strings.has_prefix(line[g.cluster:], SOFT_HYPHEN) do continue
		kept.kind = .Other
		pen_x := x + (g.x + g.offset.x) * font_scale
		if f == nil && (pen_x < vis[0] || pen_x > vis[1]) do continue
		pen_y := baseline - g.offset.y * font_scale
		gf := &ui.fonts.faces[g.face]
		color_bitmap := !shadow && gf.kind == .Color_Bitmap
		turn: u8
		if f != nil {
			// Vertical text (vertical.odin): pen positions in the window.
			cp, _ := utf8.decode_rune_in_string(line[g.cluster:])
			turn = 0 if color_bitmap else glyph_turn(f, cp)
			if turn == 0 {
				// Upright: centered on the line's central baseline (half
				// way between the primary font's rounded ascent and
				// descent), its vertical advance running down from where
				// its advance starts.
				a, d := math.round(face.ascent * font_scale), math.round(-face.descent * font_scale)
				center := vmap(f, 0, (baseline - (a - d) / 2) / f.scale).x * f.scale + f.shift.x
				top := vmap(f, (x + g.x * font_scale) / f.scale, 0).y * f.scale + f.shift.y
				gs := gf.em_scale * size
				pen_x = center - glyph_h_advance(gf, u16(g.id), gs) / 2 + g.offset.x * font_scale
				pen_y = top + vertical_advance(gf, u16(g.id), gs) * gs * upright_baseline(gf) - g.offset.y * font_scale
			} else {
				p := vmap(f, pen_x / f.scale, pen_y / f.scale) * f.scale + f.shift
				pen_x, pen_y = p.x, p.y
			}
		}
		if color_bitmap {
			if cg, ok := color_glyph(ui, int(g.face), i32(g.id), size); ok {
				k := size / cg.strike.ppem
				dest := Rect{pen_x + f32(cg.strike.bearing_x) * k, pen_y - f32(cg.strike.bearing_y) * k, f32(cg.image.w), f32(cg.image.h)}
				append(out, Draw_Image{image = cg.image, dest = dest, mask = dest, opacity = opacity})
			}
			continue
		}
		gx, gy: i32
		glyph: Glyph
		sub: u8
		if turn == 0 {
			x_floor := math.floor(pen_x)
			sub = u8(math.round((pen_x - x_floor) * 4))
			if sub == 4 {
				x_floor += 1
				sub = 0
			}
			glyph = get_glyph(ui, int(g.face), i32(g.id), size, sub, run.slant, blur)
			gx, gy = i32(raster.px_floor(x_floor)), i32(raster.px_round(pen_y))
		} else {
			// Turned: the line runs along y, which carries the subpixel
			// offset (down for a clockwise turn, up for counterclockwise).
			y_px := math.floor(pen_y) if turn == 1 else math.ceil(pen_y)
			sub = u8(math.round(abs(pen_y - y_px) * 4))
			if sub == 4 {
				y_px += 1 if turn == 1 else -1
				sub = 0
			}
			glyph = get_glyph(ui, int(g.face), i32(g.id), size, sub, run.slant, blur, turn)
			gx, gy = i32(raster.px_round(pen_x)), i32(raster.px_floor(y_px))
		}
		if glyph.w > 0 && glyph.h > 0 {
			append(out, Draw_Glyph {
				x = gx + glyph.x0,
				y = gy + glyph.y0,
				w = glyph.w,
				h = glyph.h,
				alpha = glyph.alpha,
				color = color,
				opacity = opacity,
			})
			kept = Line_Mask{alpha = glyph.alpha, x = gx + glyph.x0, y0 = glyph.y0, w = glyph.w, h = glyph.h, sub = sub, kind = .Mask}
		} else if verts := huge_glyph_outline(gf, i32(g.id), gf.em_scale * size, run.slant); len(verts) > 0 {
			paint_glyph_tiles(ui, int(g.face), verts, i32(g.id), size, {gx, gy}, sub, run.slant, turn, blur, color, opacity, out)
		} else {
			kept = Line_Mask{sub = sub, kind = .Empty}
		}
	}
}

// A color glyph's bitmap at a font size (area-averaged down from its
// largest strike, decoded once) and that strike's metrics.
@(private)
Color_Glyph :: struct {
	image:  ^raster.Image,
	strike: Cbdt_Glyph,
	used:   u64, // the frame that last drew it (cache eviction)
}

@(private)
color_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32) -> (Color_Glyph, bool) {
	key := Glyph_Key{face = u16(face_index), glyph = g, size = glyph_size_key(size)}
	if cached, ok := color_glyph_cache_get(ui, key); ok do return cached, cached.image != nil
	cg: Color_Glyph
	if key.size == 0 {
		if strike, ok := cbdt_glyph(&ui.fonts.faces[face_index].cbdt, int(g), max(f32)); ok {
			if decoded, err := decode_image(strike.png, ui.allocator); err == "" do cg = Color_Glyph{image = new_clone(decoded, ui.allocator), strike = strike}
		}
	} else if full, ok := color_glyph(ui, face_index, g, 0); ok {
		k := size / full.strike.ppem
		w, h := max(raster.px_round(f32(full.image.w) * k), 1), max(raster.px_round(f32(full.image.h) * k), 1)
		if glyph_fits(w, h) do cg = Color_Glyph{image = new_clone(downscale_image(full.image, w, h, ui.allocator), ui.allocator), strike = full.strike}
	}
	// The GPU keeps images by their pixels' address and version: an evicted
	// glyph's address comes back for another one, which must not take the
	// old one's texture or atlas slot, so each gets a version of its own.
	if cg.image != nil do cg.image.version = next_image_version()
	cg = color_glyph_cache_put(ui, key, cg)
	return cg, cg.image != nil
}

// `src` (premultiplied) averaged down to w×h (each pixel the mean of the
// source area it covers).
@(private)
downscale_image :: proc(src: ^raster.Image, w, h: int, allocator := context.allocator) -> raster.Image {
	out := raster.Image{w = w, h = h, pixels = make([][4]u8, w * h, allocator)}
	sx, sy := f32(src.w) / f32(w), f32(src.h) / f32(h)
	for y in 0 ..< h do for x in 0 ..< w {
		u0, u1 := f32(x) * sx, f32(x + 1) * sx
		v0, v1 := f32(y) * sy, f32(y + 1) * sy
		sum: [4]f32
		area: f32
		for py in int(v0) ..< min(int(math.ceil(v1)), src.h) {
			wy := min(v1, f32(py + 1)) - max(v0, f32(py))
			for px in int(u0) ..< min(int(math.ceil(u1)), src.w) {
				wgt := (min(u1, f32(px + 1)) - max(u0, f32(px))) * wy
				p := src.pixels[py * src.w + px]
				sum += [4]f32{f32(p[0]), f32(p[1]), f32(p[2]), f32(p[3])} * wgt
				area += wgt
			}
		}
		if area > 0 do sum /= area
		out.pixels[y * w + x] = {u8(sum[0] + 0.5), u8(sum[1] + 0.5), u8(sum[2] + 0.5), u8(sum[3] + 0.5)}
	}
	return out
}

// A font size of `size` physical px as a Glyph_Key's `size` (1/64 px),
// limited to 2^31 (no glyph near that is drawn: a mask or tile that size
// does not fit anything), so a huge or NaN size never leaves the range of a
// u32 (converting out of it traps on the web).
@(private)
glyph_size_key :: proc(size: f32) -> u32 {
	if !(size > 0) do return 0
	return u32(min(size * 64 + 0.5, f32(1 << 31)))
}

// A glyph's alpha mask, slanted by `slant` degrees (synthesized oblique:
// each row shifts right by its height above the baseline times tan(slant),
// split between two pixels), then blurred by `blur` sigma. A color glyph's
// is its bitmap's alpha (text shadows).
@(private)
get_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32, sub: u8, slant: i8 = 0, blur: f32 = 0, turn: u8 = 0) -> Glyph {
	key := Glyph_Key{face = u16(face_index), sub_x = sub, slant = slant, turn = turn, glyph = g, size = glyph_size_key(size), blur = glyph_blur_step(blur)}
	if cached, ok := glyph_cache_get(ui, key); ok do return cached
	if key.blur > 0 {
		glyph := blur_glyph(get_glyph(ui, face_index, g, size, sub, slant, 0, turn), glyph_blur_sigma(key.blur), ui.allocator)
		return glyph_cache_put(ui, key, glyph)
	}
	if turn != 0 {
		// Vertical text: the upright mask, a quarter turn.
		glyph := turn_glyph(get_glyph(ui, face_index, g, size, sub, slant), turn, ui.allocator)
		return glyph_cache_put(ui, key, glyph)
	}

	face := &ui.fonts.faces[face_index]
	scale := face.em_scale * size
	shift := f32(sub) / 4
	glyph: Glyph
	switch face.kind {
	case .Glyf, .Variable:
		glyph = rasterize_shape(gvar_glyph_shape(&face.gvar, int(g), face.coords, context.temp_allocator), scale, shift, ui.allocator)
	case .Cff:
		glyph = rasterize_shape(cff2_glyph_shape(&face.cff, int(g), face.coords, context.temp_allocator), scale, shift, ui.allocator)
	case .Color_Bitmap:
		if cg, ok := color_glyph(ui, face_index, g, size); ok do glyph = color_glyph_mask(cg, size, ui.allocator)
	}
	if slant != 0 && glyph.w > 0 && glyph.h > 0 do glyph = slant_glyph(glyph, math.tan(f32(slant) * f32(math.PI) / 180), ui.allocator)
	return glyph_cache_put(ui, key, glyph)
}

// The bounds of an outline's points (font units, y up).
@(private)
shape_bounds :: proc(verts: []stbtt.vertex) -> (lo, hi: [2]f32) {
	lo, hi = {max(f32), max(f32)}, {min(f32), min(f32)}
	for v in verts {
		pts := [3][2]f32{{f32(v.x), f32(v.y)}, {f32(v.cx), f32(v.cy)}, {f32(v.cx1), f32(v.cy1)}}
		n := 1
		switch stbtt.vmove(v.type) {
		case .vcurve:      n = 2
		case .vcubic:      n = 3
		case .none, .vmove, .vline:
		}
		for p in pts[:n] do lo, hi = {min(lo.x, p.x), min(lo.y, p.y)}, {max(hi.x, p.x), max(hi.y, p.y)}
	}
	return
}

// The outline of glyph `g` (font units, y up) when its mask is too large
// for MAX_GLYPH_SIDE (and so empty: get_glyph leaves it out), else nil. The
// outline's points are 16-bit font units, so no glyph can pass the limit
// below a scale (px per unit) of MAX_GLYPH_SIDE / 65535 (the slant widens a
// mask, so it is always looked at): spaces and the like are not parsed
// again at ordinary sizes.
@(private)
huge_glyph_outline :: proc(face: ^Font_Face, g: i32, scale: f32, slant: i8) -> []stbtt.vertex {
	if slant == 0 && scale * 65535 <= MAX_GLYPH_SIDE do return nil
	verts: []stbtt.vertex
	switch face.kind {
	case .Glyf, .Variable: verts = gvar_glyph_shape(&face.gvar, int(g), face.coords, context.temp_allocator)
	case .Cff:             verts = cff2_glyph_shape(&face.cff, int(g), face.coords, context.temp_allocator)
	case .Color_Bitmap:
	}
	if len(verts) == 0 do return nil
	lo, hi := shape_bounds(verts)
	if raster.px_ceil(hi.x * scale) - raster.px_floor(lo.x * scale) <= 0 || raster.px_ceil(-lo.y * scale) - raster.px_floor(-hi.y * scale) <= 0 do return nil
	return verts
}

@(private)
glyph_slant_tan :: proc(slant: i8) -> f32 {
	return math.tan(f32(slant) * f32(math.PI) / 180) if slant != 0 else 0
}

// The part of the window that shows what paints now, in the space painting is
// in (the current transform's local space), in px: the innermost clip's
// bounds within the window. A transform that cannot be inverted (it draws
// nothing) shows nothing.
@(private)
paint_visible :: proc(ui: ^UI) -> (view: Rect, shown: bool) {
	ps := ui.paint_ps
	if ps == nil do return Rect{-1e9, -1e9, 2e9, 2e9}, true
	view = ui.paint_window
	if len(ps.clips) > 0 do view = intersect(view, ps.clips[len(ps.clips) - 1].rect)
	if view.w <= 0 || view.h <= 0 do return {}, false
	if ps.xf == raster.IDENTITY do return view, true
	inv, ok := raster.affine_invert(ps.xf)
	if !ok do return {}, false
	return xf_bounds(inv, view), true
}

// An outline (font units, y up) sheared by `t` (x moves right by y times t),
// for synthesized oblique at any size: the 16-bit points are scaled up by `k`
// (as far as they fit, at most 64) so that rounding them to whole units costs
// at most 1/(2k) of a font unit. `k` is 1 for t = 0, and `verts` is returned.
@(private)
shear_shape :: proc(verts: []stbtt.vertex, t: f32) -> (shape: []stbtt.vertex, k: f32) {
	if t == 0 do return verts, 1
	reach: f32 = 1
	for v in verts {
		for p in ([3][2]f32{{f32(v.x), f32(v.y)}, {f32(v.cx), f32(v.cy)}, {f32(v.cx1), f32(v.cy1)}}) {
			reach = max(reach, abs(p.x + p.y * t), abs(p.y))
		}
	}
	k = min(32000 / reach, 64)
	shape = make([]stbtt.vertex, len(verts), context.temp_allocator)
	conv :: proc(x, y, k, t: f32) -> (stbtt.vertex_type, stbtt.vertex_type) {
		return stbtt.vertex_type(clamp(math.round((x + y * t) * k), -32767, 32767)), stbtt.vertex_type(clamp(math.round(y * k), -32767, 32767))
	}
	for v, j in verts {
		shape[j] = v
		shape[j].x, shape[j].y = conv(f32(v.x), f32(v.y), k, t)
		shape[j].cx, shape[j].cy = conv(f32(v.cx), f32(v.cy), k, t)
		shape[j].cx1, shape[j].cy1 = conv(f32(v.cx1), f32(v.cy1), k, t)
	}
	return
}

// A huge glyph's outline as tiles of its mask drawn at `pen` (the glyph's
// origin in the current space, whole px), as one ordinary mask draw each. Only
// the tiles in view (paint_visible) are made, each rasterized by itself, so
// the cost follows the outline's size and the area shown, not the glyph's
// size; the glyph cache keeps them (the tile's index is in the key). A text
// shadow's tiles are rasterized with the blur's reach around them, blurred
// and cut back, so they join without a seam.
@(private)
paint_glyph_tiles :: proc(ui: ^UI, face_index: int, verts: []stbtt.vertex, g: i32, size: f32, pen: [2]i32, sub: u8, slant: i8, turn: u8, blur: f32, color: Color, opacity: f32, out: ^[dynamic]Draw_Cmd) {
	view, shown := paint_visible(ui)
	if !shown do return
	face := &ui.fonts.faces[face_index]
	shape, k := shear_shape(verts, glyph_slant_tan(slant))
	s := face.em_scale * size / k // px per point unit
	shift := f32(sub) / 4
	lo, hi := shape_bounds(shape)
	// The upright glyph's pixels (x0..x1, y0..y1 from its pen), then the
	// turned glyph's, as turn_glyph maps them.
	ux0, ux1 := math.floor(lo.x * s + shift), math.ceil(hi.x * s + shift)
	uy0, uy1 := math.floor(-hi.y * s), math.ceil(-lo.y * s)
	bx0, bx1, by0, by1 := ux0, ux1, uy0, uy1
	switch turn {
	case 1: bx0, bx1, by0, by1 = -uy1, -uy0, ux0, ux1
	case 3: bx0, bx1, by0, by1 = uy0, uy1, -ux1, -ux0
	}
	key := Glyph_Key{face = u16(face_index), sub_x = sub, slant = slant, turn = turn, glyph = g, size = glyph_size_key(size), blur = glyph_blur_step(blur), tiled = true}
	reach: int
	radii: [3]int
	if key.blur > 0 do radii, reach = box_blur_radii(glyph_blur_sigma(key.blur))
	pad := f32(reach)
	// What shows of the glyph (and its blur), relative to the pen, in tiles.
	x0, x1 := max(bx0 - pad, view.x - f32(pen.x)), min(bx1 + pad, view.x + view.w - f32(pen.x))
	y0, y1 := max(by0 - pad, view.y - f32(pen.y)), min(by1 + pad, view.y + view.h - f32(pen.y))
	if !(x1 > x0 && y1 > y0) do return
	T :: f32(GLYPH_TILE)
	// Limited like raster pixels, so that neither the conversion nor the
	// product below can wrap (an int is 32 bits on the web).
	tx0, tx1 := raster.px_floor(x0 / T), raster.px_ceil(x1 / T)
	ty0, ty1 := raster.px_floor(y0 / T), raster.px_ceil(y1 / T)
	if min(tx0, ty0) < -32768 || max(tx1, ty1) > 32767 || i64(tx1 - tx0) * i64(ty1 - ty0) > MAX_GLYPH_TILES do return
	for ty in ty0 ..< ty1 do for tx in tx0 ..< tx1 {
		key.tile = {i16(tx), i16(ty)}
		tile, cached := glyph_cache_get(ui, key)
		if !cached {
			// The tile's cell within the glyph's box (grown by the blur).
			cx0, cx1 := max(f32(tx) * T, bx0 - pad), min(f32(tx + 1) * T, bx1 + pad)
			cy0, cy1 := max(f32(ty) * T, by0 - pad), min(f32(ty + 1) * T, by1 + pad)
			if cx1 > cx0 && cy1 > cy0 do tile = rasterize_tile(shape, s, shift, turn, {i32(cx0), i32(cy0), i32(cx1), i32(cy1)}, radii, reach, ui.allocator)
			tile = glyph_cache_put(ui, key, tile)
		}
		if tile.w > 0 && tile.h > 0 {
			mask := tile.alpha
			if tile.solid {
				if ui.fonts.solid == nil {
					ui.fonts.solid = make([]u8, GLYPH_TILE * GLYPH_TILE, ui.allocator)
					mem.set(raw_data(ui.fonts.solid), 255, len(ui.fonts.solid))
				}
				mask = ui.fonts.solid
			}
			append(out, Draw_Glyph{x = pen.x + tile.x0, y = pen.y + tile.y0, w = tile.w, h = tile.h, alpha = mask, color = color, opacity = opacity})
		}
	}
}

// The pixels `rect` (x0, y0, x1, y1 from the pen, in the glyph as drawn) of an
// outline scaled by `s` px per point unit and shifted right by `shift`,
// turned by `turn` (as turn_glyph), blurred by boxes of `radii` (reach px
// in all: the outline is rasterized that far around the rect) and cut to the
// rect. Empty (no ink) when nothing of it shows.
@(private)
rasterize_tile :: proc(shape: []stbtt.vertex, s, shift: f32, turn: u8, rect: [4]i32, radii: [3]int, reach: int, allocator: runtime.Allocator) -> Glyph {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r := i32(reach)
	px0, py0, px1, py1 := rect[0] - r, rect[1] - r, rect[2] + r, rect[3] + r
	// The same pixels before the turn.
	ux0, uy0, ux1, uy1 := px0, py0, px1, py1
	switch turn {
	case 1: ux0, uy0, ux1, uy1 = py0, -px1, py1, -px0
	case 3: ux0, uy0, ux1, uy1 = -py1, px0, -py0, px1
	}
	w, h := ux1 - ux0, uy1 - uy0
	// stb_truetype lets edges start above a bitmap that does not begin at
	// y = 0 (it expects the rest of a glyph there) but not above one that
	// does: that one is made a row taller, from the row above.
	above := i32(1 if uy0 == 0 else 0)
	direct := turn == 0 && reach == 0 && above == 0
	alpha := make([]u8, int(w) * int(h + above), allocator if direct else context.temp_allocator)
	bm := stbtt._bitmap{w = w, h = h + above, stride = w, pixels = raw_data(alpha)}
	stbtt.Rasterize(&bm, 0.35, raw_data(shape), i32(len(shape)), s, s, shift, 0, ux0, uy0 - above, true, nil)
	alpha = alpha[int(above * w):]
	pixels := Glyph{alpha = alpha, w = w, h = h, x0 = ux0, y0 = uy0}
	if turn != 0 do pixels = turn_glyph(pixels, turn, context.temp_allocator)
	if reach > 0 {
		pixels.alpha = box_blur_alpha(pixels.alpha, int(pixels.w), int(pixels.h), radii)
		pixels = crop_glyph(pixels, rect[0], rect[1], rect[2], rect[3])
	}
	ink, full := false, true
	for v in pixels.alpha {
		ink ||= v != 0
		full &&= v == 255
	}
	if !ink {
		if direct do delete(alpha, allocator)
		return {}
	}
	if full && pixels.w == GLYPH_TILE && pixels.h == GLYPH_TILE {
		// Inside the glyph: no mask of its own, all of them are the same.
		if direct do delete(alpha, allocator)
		return Glyph{w = pixels.w, h = pixels.h, x0 = pixels.x0, y0 = pixels.y0, solid = true}
	}
	if !direct {
		owned := make([]u8, len(pixels.alpha), allocator)
		copy(owned, pixels.alpha)
		pixels.alpha = owned
	}
	return pixels
}

// The part of a mask within x0..x1, y0..y1 (a copy in the temp allocator).
@(private)
crop_glyph :: proc(g: Glyph, x0, y0, x1, y1: i32) -> Glyph {
	out := Glyph{w = x1 - x0, h = y1 - y0, x0 = x0, y0 = y0}
	out.alpha = make([]u8, int(out.w) * int(out.h), context.temp_allocator)
	for row in 0 ..< int(out.h) {
		src := (row + int(y0 - g.y0)) * int(g.w) + int(x0 - g.x0)
		copy(out.alpha[row * int(out.w):][:out.w], g.alpha[src:][:out.w])
	}
	return out
}

// The radii of three box blurs (widths 2r + 1) that together approximate a
// Gaussian of `sigma` (the widths that match its variance, as in "Fastest
// Gaussian blur" by Ivan Kutskir), and their reach: how far from a pixel the
// blur takes ink (at most 3 sigma). Unlike a Gaussian kernel, they cost the
// same at any sigma, which a tile of a huge glyph needs.
@(private)
box_blur_radii :: proc(sigma: f32) -> (radii: [3]int, reach: int) {
	v := 12 * sigma * sigma
	narrow := max(int(math.floor(math.sqrt(v / 3 + 1))), 1)
	if narrow % 2 == 0 do narrow -= 1
	n := f32(narrow)
	wide_count := math.round((v - 3 * n * n - 12 * n - 9) / (-4 * n - 4))
	for j in 0 ..< 3 {
		radii[j] = (narrow - 1) / 2 if f32(j) < wide_count else (narrow + 1) / 2
		reach += radii[j]
	}
	return
}

// A copy of the w×h mask `alpha` blurred by boxes of `radii` along x, then
// along y (outside the mask is empty), in the temp allocator.
@(private)
box_blur_alpha :: proc(alpha: []u8, w, h: int, radii: [3]int) -> []u8 {
	a, b := make([]f32, w * h, context.temp_allocator), make([]f32, w * h, context.temp_allocator)
	for v, j in alpha do a[j] = f32(v)
	// One line of n values `step` apart from `base`, summed over a window of
	// 2 rr + 1 that slides along it.
	line :: proc(src, dst: []f32, base, step, n, rr: int) {
		inv := 1 / f32(2 * rr + 1)
		sum: f32
		for i in 0 ..< min(rr + 1, n) do sum += src[base + i * step]
		for i in 0 ..< n {
			dst[base + i * step] = sum * inv
			if i + rr + 1 < n do sum += src[base + (i + rr + 1) * step]
			if i - rr >= 0 do sum -= src[base + (i - rr) * step]
		}
	}
	for rr in radii do if rr > 0 {
		for y in 0 ..< h do line(a, b, y * w, 1, w, rr)
		a, b = b, a
	}
	for rr in radii do if rr > 0 {
		for x in 0 ..< w do line(a, b, x, w, h, rr)
		a, b = b, a
	}
	out := make([]u8, w * h, context.temp_allocator)
	for v, j in a do out[j] = u8(clamp(math.round(v), 0, 255))
	return out
}

// An outline (font units, y up) rasterized at `scale` px per unit, shifted
// right by `shift` px, as stb_truetype does its own glyphs.
@(private)
rasterize_shape :: proc(verts: []stbtt.vertex, scale, shift: f32, allocator := context.allocator) -> Glyph {
	if len(verts) == 0 do return {}
	lo, hi := shape_bounds(verts)
	x0, x1 := i32(raster.px_floor(lo.x * scale + shift)), i32(raster.px_ceil(hi.x * scale + shift))
	y0, y1 := i32(raster.px_floor(-hi.y * scale)), i32(raster.px_ceil(-lo.y * scale))
	glyph := Glyph{w = x1 - x0, h = y1 - y0, x0 = x0, y0 = y0}
	if !glyph_fits(int(glyph.w), int(glyph.h)) do return {}
	glyph.alpha = make([]u8, int(glyph.w) * int(glyph.h), allocator)
	bm := stbtt._bitmap{w = glyph.w, h = glyph.h, stride = glyph.w, pixels = raw_data(glyph.alpha)}
	stbtt.Rasterize(&bm, 0.35, raw_data(verts), i32(len(verts)), scale, scale, shift, 0, x0, y0, true, nil)
	return glyph
}

// A color glyph's alpha (at its size) as a mask, for text shadows.
@(private)
color_glyph_mask :: proc(cg: Color_Glyph, size: f32, allocator := context.allocator) -> Glyph {
	k := size / cg.strike.ppem
	img := cg.image
	glyph := Glyph{w = i32(img.w), h = i32(img.h), x0 = i32(math.round(f32(cg.strike.bearing_x) * k)), y0 = -i32(math.round(f32(cg.strike.bearing_y) * k))}
	glyph.alpha = make([]u8, img.w * img.h, allocator)
	for p, j in img.pixels do glyph.alpha[j] = p[3]
	return glyph
}

// The widest and tallest a glyph's mask gets, in px: the GPU atlas's size.
// A glyph that would be bigger (text of about 2000px and up) is drawn as
// tiles of GLYPH_TILE px (paint_glyph_tiles), only those in view.
@(private)
MAX_GLYPH_SIDE :: ATLAS_SIZE

// The side of a tile of a huge glyph, in px. The tile grid is the glyph's own
// (counted from its pen), so scrolling does not move it and the cache keeps
// the tiles. Tiles with no ink are not drawn and tiles of nothing but ink
// share one mask, so what the GPU atlas holds is the glyph's edges: small
// tiles keep that little (a 2600px '@' over a 3000 × 2800 window fits one
// atlas), and 127 + the atlas's 1px gap makes 16 of them fit a row.
@(private)
GLYPH_TILE :: 127

// The most tiles one glyph is drawn with: a glyph of this many tiles in view
// (a window of about 16K × 16K px) is left out rather than allowed to stall a frame.
@(private)
MAX_GLYPH_TILES :: 16384

// The widest and tallest a blurred glyph's mask grows by blurring, in px:
// the blur is cut short (a glyph this large blurs by less) rather than the
// mask growing.
@(private)
MAX_BLUR_SIDE :: MAX_GLYPH_SIDE / 2

// The largest sigma of a text-shadow blur, in device px (a `blur radius` of
// 128px). Past the size of text a blurred glyph is nearly flat, and each
// glyph's mask grows by 3 sigma on every side.
MAX_TEXT_BLUR_SIGMA :: 64

@(private)
glyph_fits :: #force_inline proc(w, h: int) -> bool {
	return w > 0 && h > 0 && w <= MAX_GLYPH_SIDE && h <= MAX_GLYPH_SIDE
}

// Blur sigmas share cache entries: steps of 1/8 px up to 8 px, then of 6.25%,
// so a transition cannot fill the glyph cache with a mask per frame (about 100
// steps at most).
@(private)
GLYPH_BLUR_EXACT :: 8
@(private)
GLYPH_BLUR_RATIO :: 1.0625

// The cache step (0 = sharp) of a text-shadow `sigma`, limited to MAX_TEXT_BLUR_SIGMA.
@(private)
glyph_blur_step :: proc(sigma: f32) -> u32 {
	if !(sigma > 0) do return 0
	s := min(sigma, MAX_TEXT_BLUR_SIGMA)
	if s <= GLYPH_BLUR_EXACT do return u32(s * 8 + 0.5)
	return GLYPH_BLUR_EXACT * 8 + u32(math.ln(s / GLYPH_BLUR_EXACT) / math.ln(f32(GLYPH_BLUR_RATIO)) + 0.5)
}

// The sigma a cache step stands for.
@(private)
glyph_blur_sigma :: proc(step: u32) -> f32 {
	if step <= GLYPH_BLUR_EXACT * 8 do return f32(step) / 8
	return GLYPH_BLUR_EXACT * math.pow(f32(GLYPH_BLUR_RATIO), f32(step - GLYPH_BLUR_EXACT * 8))
}

// A copy of a glyph's mask blurred by a Gaussian of `sigma` px (at most
// MAX_TEXT_BLUR_SIGMA), grown by 3 sigma on each side, as far as
// MAX_BLUR_SIDE allows (separable: rows, then columns). A mask that cannot
// grow is still blurred, its edges spilling out of the mask.
@(private)
blur_glyph :: proc(g: Glyph, sigma: f32, allocator: runtime.Allocator) -> Glyph {
	if g.w <= 0 || g.h <= 0 do return {}
	gw, gh := int(g.w), int(g.h)
	reach := int(math.ceil(3 * sigma)) // the kernel's
	r := min(reach, max(MAX_BLUR_SIDE - max(gw, gh), 0) / 2) // what the mask grows by
	kernel := make([]f32, 2 * reach + 1, context.temp_allocator)
	sum: f32
	for &k, j in kernel {
		d := f32(j - reach)
		k = math.exp(-d * d / (2 * sigma * sigma))
		sum += k
	}
	for &k in kernel do k /= sum
	kw, kh := gw + 2 * reach, gh + 2 * reach
	rows := make([]f32, kw * gh, context.temp_allocator)
	for y in 0 ..< gh do for x in 0 ..< gw {
		v := f32(g.alpha[y * gw + x])
		if v == 0 do continue
		for k, j in kernel do rows[y * kw + x + j] += v * k
	}
	cols := make([]f32, kw * kh, context.temp_allocator)
	for y in 0 ..< gh do for x in 0 ..< kw {
		v := rows[y * kw + x]
		if v == 0 do continue
		for k, j in kernel do cols[(y + j) * kw + x] += v * k
	}
	w, h, trim := gw + 2 * r, gh + 2 * r, reach - r
	out := Glyph{w = i32(w), h = i32(h), x0 = g.x0 - i32(r), y0 = g.y0 - i32(r)}
	out.alpha = make([]u8, w * h, allocator)
	for y in 0 ..< h do for x in 0 ..< w do out.alpha[y * w + x] = u8(min(255, math.round(cols[(y + trim) * kw + x + trim])))
	return out
}

@(private)
slant_glyph :: proc(g: Glyph, t: f32, allocator: runtime.Allocator) -> Glyph {
	offset :: proc(y0: i32, row: int, t: f32) -> f32 {return -(f32(y0) + f32(row) + 0.5) * t}
	a, b := offset(g.y0, 0, t), offset(g.y0, int(g.h) - 1, t)
	left := math.floor(min(a, b))
	wide := f32(g.w) + (math.ceil(max(a, b)) - left) + 1
	if !(wide <= MAX_GLYPH_SIDE) { // also catches NaN: an extreme slant of a tall glyph
		delete(g.alpha, allocator)
		return {}
	}
	w := int(wide)
	acc := make([]f32, w * int(g.h), context.temp_allocator)
	for row in 0 ..< int(g.h) {
		s := offset(g.y0, row, t) - left
		si := int(math.floor(s))
		f := s - f32(si)
		for x in 0 ..< int(g.w) {
			v := f32(g.alpha[row * int(g.w) + x])
			acc[row * w + x + si] += v * (1 - f)
			acc[row * w + x + si + 1] += v * f
		}
	}
	out := Glyph{w = i32(w), h = g.h, x0 = g.x0 + i32(left), y0 = g.y0}
	out.alpha = make([]u8, len(acc), allocator)
	for v, k in acc do out.alpha[k] = u8(min(255, math.round(v)))
	delete(g.alpha, allocator)
	return out
}

@(private)
scaled :: proc(r: Rect, scale: f32) -> Rect {
	return Rect{r.x * scale, r.y * scale, r.w * scale, r.h * scale}
}

// Rounds a rect's edges to whole pixels so borders and fills stay crisp.
@(private)
snap :: proc(r: Rect) -> Rect {
	x0, y0 := math.round(r.x), math.round(r.y)
	x1, y1 := math.round(r.x + r.w), math.round(r.y + r.h)
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

// Border widths in whole device pixels, at least 1 when set (as browsers do).
@(private)
device_borders :: proc(b: [4]f32, scale: f32) -> [4]f32 {
	out: [4]f32
	for w, k in b do if w > 0 do out[k] = max(1, math.floor(w * scale))
	return out
}

// Rasterizes the current frame on the CPU at 1 physical px per logical px.
// With `labels`, buttons and inputs are outlined and tagged with their keys.
// The pixels are allocated with `allocator` (`context.allocator` by default:
// the caller frees them).
render :: proc(ui: ^UI, allocator := context.allocator, labels := false) -> raster.Canvas {
	update(ui)
	caret_tick(ui)
	draw := make([dynamic]Draw_Cmd, context.temp_allocator)
	paint_tree(ui, 1, &draw)
	if labels do paint_labels(ui, &draw)
	canvas := raster.make_canvas(int(math.ceil(ui.size.x)), int(math.ceil(ui.size.y)), {255, 255, 255, 255}, allocator)
	if canvas.w > 0 do raster_draw(&canvas, draw[:])
	return canvas
}

// Rasterizes the draw list `draw` (canvas px) onto `canvas` as the GPU draws
// it: `render`'s, and the browser's frames where it has no WebGPU (web.odin).
@(private)
raster_draw :: proc(canvas: ^raster.Canvas, draw: []Draw_Cmd) {
	w, h := canvas.w, canvas.h
	// Groups draw into transparent buffers (one per nesting depth, cleared
	// where composited), then composite onto what is under them; a group's
	// mask draws into the next depth's buffer (`under` is the content).
	Frame :: struct {
		under:   [][4]u8,
		bounds:  Rect,
		opacity: f32,
		blend:   raster.Blend_Mode,
		filters: ^raster.Filters,
		mask:    bool,
		clip:    raster.Canvas, // the clip (rect and shape) the group began in
	}
	frames := make([dynamic]Frame, context.temp_allocator)
	buffers := make([dynamic][][4]u8, context.temp_allocator)
	grow :: proc(frames: []Frame, r: Rect) {
		if len(frames) == 0 || r.w <= 0 || r.h <= 0 do return
		top := &frames[len(frames) - 1]
		top.bounds = r if top.bounds.w <= 0 else union_rect(top.bounds, r)
	}
	// The pixels of `b` (rounded out, within the canvas).
	pixels :: proc(b: Rect, w, h: int) -> (x0, y0, x1, y1: int) {
		x0, y0 = clamp(raster.px_floor(b.x), 0, w), clamp(raster.px_floor(b.y), 0, h)
		x1, y1 = clamp(raster.px_ceil(b.x + b.w), 0, w), clamp(raster.px_ceil(b.y + b.h), 0, h)
		return
	}
	for cmd in draw {
		if len(frames) > 0 {
			clip := Rect{0, 0, f32(w), f32(h)}
			if canvas.clipped do clip = intersect(clip, Rect{f32(canvas.clip[0]), f32(canvas.clip[1]), f32(canvas.clip[2] - canvas.clip[0]), f32(canvas.clip[3] - canvas.clip[1])})
			grow(frames[:], cmd_bounds(cmd, canvas.xf, clip))
		}
		switch d in cmd {
		case Draw_Rect:
			raster.fill_box(canvas, raster.Box {
				rect = raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = d.radii,
				border = d.border,
				fill = d.fill,
				border_colors = d.border_colors,
				border_styles = d.border_styles,
				opacity = d.opacity,
			})
		case Draw_Glyph:
			raster.blend_mask(canvas, int(d.x), int(d.y), int(d.w), int(d.h), d.alpha, d.color, d.opacity)
		case Draw_Image:
			raster.draw_image(canvas, d.image, raster.Rect{d.dest.x, d.dest.y, d.dest.w, d.dest.h}, raster.Rect{d.mask.x, d.mask.y, d.mask.w, d.mask.h}, d.radii, d.opacity, d.repeat, raster.Rect(d.src))
		case Draw_Gradient:
			raster.fill_gradient(canvas, raster.Gradient(d))
		case Draw_Clip:
			if d.on {
				raster.set_clip(canvas, raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h})
				if d.shaped {
					raster.set_clip_shape(canvas, raster.Rect{d.shape.x, d.shape.y, d.shape.w, d.shape.h}, d.radii, d.xf)
				} else {
					raster.clear_clip_shape(canvas)
				}
			} else {
				raster.clear_clip(canvas)
				raster.clear_clip_shape(canvas)
			}
		case Draw_Transform:
			raster.set_transform(canvas, d.m)
		case Draw_Shadow:
			raster.fill_shadow(canvas, raster.Shadow_Box {
				shape = raster.Rect{d.shape.x, d.shape.y, d.shape.w, d.shape.h},
				radii = d.radii,
				sigma = d.sigma,
				color = d.color,
				opacity = d.opacity,
				inset = d.inset,
				box = raster.Rect{d.box.x, d.box.y, d.box.w, d.box.h},
				box_radii = d.box_radii,
			})
		case Draw_Group, Draw_Mask:
			depth := len(frames)
			if depth == len(buffers) do append(&buffers, make([][4]u8, w * h, context.temp_allocator))
			if g, is_group := d.(Draw_Group); is_group {
				append(&frames, Frame{under = canvas.pixels, opacity = g.opacity, blend = g.blend, filters = g.filters, clip = canvas^})
			} else {
				append(&frames, Frame{under = canvas.pixels, mask = true})
			}
			canvas.pixels = buffers[depth]
		case Draw_Group_End:
			mask: [][4]u8
			mask_bounds: Rect
			if frames[len(frames) - 1].mask {
				m := pop(&frames)
				mask, mask_bounds = canvas.pixels, m.bounds
				canvas.pixels = m.under
			}
			f := pop(&frames)
			group := canvas.pixels
			canvas.pixels = f.under
			b := f.bounds
			if f.filters != nil && b.w > 0 {
				// The filters' reach: blurs and shadows go past what was drawn.
				r := raster.filter_reach(f.filters)
				b = Rect{b.x - r[0], b.y - r[1], b.w + r[0] + r[2], b.h + r[1] + r[3]}
			}
			if raster.is_mask_op(f.blend) && len(frames) > 0 {
				// It changes what is under it everywhere that was drawn.
				pb := frames[len(frames) - 1].bounds
				if pb.w > 0 do b = pb if b.w <= 0 else union_rect(b, pb)
			}
			x0, y0, x1, y1 := pixels(b, w, h)
			if x1 > x0 && y1 > y0 {
				if f.filters != nil {
					raster.filter_region(group, w, x0, y0, x1, y1, f.filters)
					// What the filters spread past the clip the group was
					// drawn in is cut by it, as that clip cut the content.
					raster.clip_region(group, w, x0, y0, x1, y1, &f.clip)
				}
				if mask != nil do raster.apply_mask(group, mask, w, x0, y0, x1, y1)
				raster.composite_group(canvas.pixels, group, w, x0, y0, x1, y1, f.opacity, f.blend)
				grow(frames[:], Rect{f32(x0), f32(y0), f32(x1 - x0), f32(y1 - y0)})
			}
			if mask != nil {
				// Leave the mask's buffer clear for the next group.
				mx0, my0, mx1, my1 := pixels(mask_bounds, w, h)
				for y in my0 ..< my1 do for x in mx0 ..< mx1 do mask[y * w + x] = {}
			}
		case Draw_Backdrop:
			raster.filter_backdrop(canvas, frames[len(frames) - 1].under, raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h}, d.radii, d.filters)
		case Draw_Polygon:
			raster.fill_polygon(canvas, d.edges, d.evenodd, d.color, d.opacity)
		}
	}
}

// The window pixels a drawing command can touch through transform `xf`,
// within `clip` (empty for state changes).
@(private)
cmd_bounds :: proc(cmd: Draw_Cmd, xf: Affine, clip: Rect) -> Rect {
	r: Rect
	switch d in cmd {
	case Draw_Rect:     r = d.rect
	case Draw_Glyph:    r = Rect{f32(d.x), f32(d.y), f32(d.w), f32(d.h)}
	case Draw_Image:    r = d.mask
	case Draw_Gradient: r = Rect(d.area)
	case Draw_Backdrop: r = d.rect
	case Draw_Polygon:
		b := raster.edges_bounds(d.edges)
		r = Rect{b.x - 1, b.y - 1, b.w + 2, b.h + 2}
	case Draw_Shadow:
		r = d.box
		if !d.inset {
			g := 3 * d.sigma + 1
			r = Rect{d.shape.x - g, d.shape.y - g, d.shape.w + 2 * g, d.shape.h + 2 * g}
		}
	case Draw_Clip, Draw_Transform, Draw_Group, Draw_Group_End, Draw_Mask:
		return {}
	}
	if xf != raster.IDENTITY {
		// A transformed primitive is drawn as its box grown by a pixel of
		// the transform's mean scale (1/sqrt|det| local units, ui.wgsl
		// vs_main), and its anti-aliasing ramp runs over half of that.
		// Under a lopsided scale that is several window px along the
		// stretched axis (scaleX(0.015): the quad reaches 8 px above and
		// below the box, the ramp 4), so the box grows before it is mapped;
		// a window px around the mapped box as well, as before.
		plain := xf_bounds(xf, r)
		plain = Rect{plain.x - 1, plain.y - 1, plain.w + 2, plain.h + 2}
		if k := raster.affine_scale(xf); k > 0 {
			m := 1 / k
			r = union_rect(plain, xf_bounds(xf, Rect{r.x - m, r.y - m, r.w + 2 * m, r.h + 2 * m}))
		} else {
			r = plain
		}
	}
	return intersect(r, clip)
}

// PNG of the whole window, or of `node`'s border box when `node` is valid;
// `labels` as in `render`. The bytes are allocated with `allocator`
// (`context.allocator` by default: the caller frees them).
screenshot_png :: proc(ui: ^UI, node := Node{}, allocator := context.allocator, labels := false) -> (data: []byte, ok: bool) {
	canvas := render(ui, context.temp_allocator, labels)
	if canvas.w == 0 && ui.size.x >= 1 && ui.size.y >= 1 do return nil, false // no memory for its pixels
	if valid(ui, node) {
		r := snap(ui.nodes[node.index].rect)
		canvas = raster.crop(&canvas, raster.Rect{r.x, r.y, r.w, r.h}, context.temp_allocator)
	}
	return raster.encode_png(&canvas, allocator)
}

// Writes a PNG of the whole window, or of `node` when valid, to `path`.
screenshot :: proc(ui: ^UI, path: string, node := Node{}) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, ok := screenshot_png(ui, node, context.temp_allocator)
	return ok && sys_write_file(path, data) == ""
}
