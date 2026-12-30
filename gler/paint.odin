package gler

import "core:math"
import "core:mem"
import raster "raster"

// One clip in effect: the window bounds everything is cut to, the
// innermost rounded or rotated clip, and the rounded or rotated clips
// around it that do not hold it (`outer`, innermost first, in the paint
// arena): what is drawn is cut by all of them.
@(private)
Clip_State :: struct {
	rect:   Rect,
	shaped: bool,
	shape:  Rect,
	radii:  raster.Radii,
	xf:     Affine,
	outer:  []raster.Round_Clip,
}

@(private)
Paint_State :: struct {
	clips: [dynamic]Clip_State,
	xf:    Affine, // local → window physical px for what paints now
	arena: mem.Allocator, // the paint arena: what the draw list points into
}

// Builds the draw list for the laid-out tree at `scale` physical px per logical px.
@(private)
paint_tree :: proc(ui: ^UI, scale: f32, out: ^[dynamic]Draw_Cmd) {
	clear(out)
	ui.paints += 1
	ui.paint_scale = scale
	gpu_canvases_paint(ui)
	// Data the new draw list points into (gradient stops).
	if ui.paint_arena.block_allocator.procedure == nil do mem.dynamic_arena_init(&ui.paint_arena, ui.allocator, ui.allocator)
	mem.dynamic_arena_reset(&ui.paint_arena)
	ps := Paint_State{clips = make([dynamic]Clip_State, context.temp_allocator), xf = raster.IDENTITY, arena = mem.dynamic_arena_allocator(&ui.paint_arena)}
	ui.paint_ps, ui.paint_window = &ps, {0, 0, ui.size.x * scale, ui.size.y * scale}
	defer ui.paint_ps = nil
	paint_context(ui, ui.root, scale, out, &ps)
	paint_leaving(ui, 0, scale, out, &ps)
	gpu_canvases_painted(ui)
}

// Stacking context `c`: its box and flow with its negative z-index layers
// over its background, then its other layers; as one group when it
// composites as a whole (opacity, a blend mode, a mask, or a layer that
// blends: it blends with this context only).
@(private)
paint_context :: proc(ui: ^UI, c: u32, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	s := ui.nodes[c].style
	if s.opacity <= 0 do return
	layers := scope_layers(ui, c)
	backdrop := s.backdrop_filter != 0 && s.visibility == .Visible
	masked := s.clip_path != 0 || has_mask(ui, s)
	blends := false
	if c != ui.root do for l in layers do blends ||= ui.nodes[l].style.blend != .Normal
	group := s.opacity < 1 || s.blend != .Normal || s.filter != 0 || backdrop || masked || blends
	at := len(out)
	prev := ps.xf
	own := raster.affine_mul(prev, node_matrix(ui, c, scale)) if is_transformed(ui, s) else prev
	if group do append(out, Draw_Group{opacity = s.opacity, blend = s.blend, filters = paint_filters(ui, style_filter(ui, s.filter), scale, own)})
	if backdrop {
		// The backdrop, filtered, under the box (under its transform).
		set_xf(out, ps, own)
		lr := ui.nodes[c].rect
		append(out, Draw_Backdrop{rect = snap(scaled(lr, scale)), radii = box_radii(ui, s, lr.w, lr.h) * scale, filters = paint_filters(ui, style_filter(ui, s.backdrop_filter), scale, own)})
		set_xf(out, ps, prev)
	}
	// (What blends inside does so with the content, not the filtered backdrop.)
	content := len(out)
	if backdrop && blends do append(out, Draw_Group{opacity = 1})
	neg := negative_layers(ui, layers)
	paint_node(ui, c, 1, scale, out, ps, layers[:neg])
	for l in layers[neg:] do paint_layer(ui, l, scale, out, ps)
	if backdrop && blends do end_group(out, content)
	if masked {
		// The mask the group's content is multiplied by (under the box's transform).
		append(out, Draw_Mask{})
		// (What is in it past the clip it is in, a popover, is the mask's to cut, too.)
		past := .Out_Below in ui.nodes[c].bits && len(ps.clips) > 0
		if past do append(out, Draw_Clip{on = false})
		set_xf(out, ps, own)
		paint_mask(ui, c, s, scale, out)
		set_xf(out, ps, prev)
		if past do append(out, clip_cmd(ps.clips[len(ps.clips) - 1]))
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
	for &cmd, k in out[at + 1:] {
		// Enough to know it stays: groups in groups each look at theirs.
		if nested || drawn > 1 do break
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
// clips around where it paints), with its ancestors' transforms. Its
// rounded or rotated clipping ancestors cut it by their shapes, as they cut
// their flow.
@(private)
paint_layer :: proc(ui: ^UI, l: u32, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	if ui.picturing && is_popover(ui.nodes[l].kind) do return // it has a picture of its own, or stays
	prev_xf, prev_clips := ps.xf, ps.clips
	ps.clips = make([dynamic]Clip_State, context.temp_allocator)
	set_xf(out, ps, raster.IDENTITY)
	push_clip(out, ps, scaled(layer_clip(ui, l), scale))
	shaped := make([dynamic]u32, context.temp_allocator)
	for a := layer_clip_shape(ui, l); a != 0; a = layer_clip_shape(ui, a) do append(&shaped, a)
	#reverse for a in shaped do push_clip_shape(out, ps, ui, a, scale) // outermost first
	if .Open in ui.nodes[l].flags {
		// An open dialog's ::backdrop covers everything under it.
		paint_dialog_backdrop(ui, l, scale, out)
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

// Node `i` as it shows, alone (a picture of it, leave.odin): `clip` is what
// cuts it, and the first `fixed` commands are its ::backdrop.
@(private)
paint_alone :: proc(ui: ^UI, i: u32, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) -> (clip: Draw_Clip, fixed: int) {
	push_clip(out, ps, scaled(layer_clip(ui, i), scale))
	shaped := make([dynamic]u32, context.temp_allocator)
	for a := layer_clip_shape(ui, i); a != 0; a = layer_clip_shape(ui, a) do append(&shaped, a)
	#reverse for a in shaped do push_clip_shape(out, ps, ui, a, scale)
	clip = clip_cmd(ps.clips[len(ps.clips) - 1])
	clear(out)
	if .Open in ui.nodes[i].flags {
		paint_dialog_backdrop(ui, i, scale, out)
	}
	fixed = len(out)
	set_xf(out, ps, ancestor_xf(ui, i, scale))
	if creates_context(ui, i) {
		paint_context(ui, i, scale, out, ps)
		return
	}
	paint_node(ui, i, 1, scale, out, ps)
	for l in collect_layers(ui, i, context.temp_allocator) do paint_layer(ui, l, scale, out, ps)
	return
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
		c.shaped, c.shape, c.radii, c.xf, c.outer = top.shaped, top.shape, top.radii, top.xf, top.outer
	}
	if radii != {} || !raster.affine_axis_aligned(ps.xf) do add_clip_shape(ps, &c, r, radii, ps.xf)
	append(&ps.clips, c)
	append(out, clip_cmd(c))
}

// Cuts clip `c` to the rounded rect `r` (radii `radii`) in the space `xf`
// maps to the window too: it becomes the innermost shape, and the shapes `c`
// had stay in its chain unless they hold it (raster.clip_holds), as most
// do (a rounded list inside a card with smaller radii): what is drawn is
// cut by their intersection.
@(private)
add_clip_shape :: proc(ps: ^Paint_State, c: ^Clip_State, r: Rect, radii: raster.Radii, xf: Affine) {
	inner := raster.Round_Clip{raster.Rect(r), radii, xf}
	outer: []raster.Round_Clip
	if c.shaped {
		keep := make([dynamic]raster.Round_Clip, 0, 1 + len(c.outer), context.temp_allocator)
		first := raster.Round_Clip{raster.Rect(c.shape), c.radii, c.xf}
		if !raster.clip_holds(first, inner) do append(&keep, first)
		for o in c.outer do if !raster.clip_holds(o, inner) do append(&keep, o)
		if len(keep) > 0 do outer = clone_slice(keep[:], ps.arena)
	}
	c.shaped, c.shape, c.radii, c.xf, c.outer = true, r, radii, xf, outer
}

// Cuts the clip in effect to node `a`'s (rounded, maybe rotated) padding
// box, as the flow inside `a` is cut, for a layer that paints elsewhere than
// in `a`'s walk; the clip's bounds already hold it.
@(private)
push_clip_shape :: proc(out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, ui: ^UI, a: u32, scale: f32) {
	r := snap(scaled(ui.nodes[a].rect, scale))
	b := device_borders(ui.nodes[a].style.border_width, scale)
	c := ps.clips[len(ps.clips) - 1]
	add_clip_shape(ps, &c, Rect{r.x + b[3], r.y + b[0], r.w - b[1] - b[3], r.h - b[0] - b[2]}, padding_radii(ui, a, scale), full_xf(ui, a, scale))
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
	return Draw_Clip{rect = c.rect, on = true, shaped = c.shaped, shape = c.shape, radii = c.radii, xf = c.xf, outer = c.outer}
}

// Node `i` and its flow (layers paint on their own); a context's negative
// z-index layers go over its background.
@(private)
paint_node :: proc(ui: ^UI, i: u32, parent_opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, negatives: []u32 = nil) {
	if ui.nodes[i].style.display == .None do return
	// Nothing it or its flow paints can show: skip them.
	if outside_view(xf_bounds(ps.xf, scaled(shown_ink(ui, i), scale)), paint_view(ui, ps, scale)) {
		for l in negatives do paint_layer(ui, l, scale, out, ps)
		if len(ui.leaving) > 0 do paint_leaving(ui, i, scale, out, ps, culled = true)
		return
	}
	// A frame shows it: what goes then leaves a picture (leave.odin).
	ui.nodes[i].bits += {.Painted}
	// Nothing else that paints changes nodes: the style is read in place.
	s := ui.nodes[i].style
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
	// with the fill when there are none, the color fills the border box
	// and the border covers its whole ring, so they meet without a seam).
	images := seen && has_bg_images(ui, s)
	color_box := bg_color_box(ui, s)
	split := images || border_image || color_box != .Border_Box || (s.background[3] > 0 && has_border && !hides_fill(border, s.border_colors, styles))
	if seen && !split && (s.background[3] > 0 || has_border) {
		append(out, Draw_Rect{rect = r, radii = radii, border = border, fill = s.background, border_colors = s.border_colors, border_styles = styles, opacity = opacity})
	}
	if seen && split {
		if s.background[3] > 0 {
			cb, cr := paint_box(r, radii, border, ui.nodes[i].edges[PADDING], scale, color_box)
			append(out, Draw_Rect{rect = cb, radii = cr, fill = s.background, opacity = opacity})
		}
		if images do paint_bg_images(ui, ui.nodes[i].rect, s, ui.nodes[i].edges, r, radii, border, opacity, scale, out)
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
	// (A picture of what goes shows no text that changed since the last
	// layout: its lines are of the text it had.)
	if seen && !(ui.picturing && paints_text(ui.nodes[i].kind) && .Self in lay_flags(ui, i)) do switch ui.nodes[i].kind {
	case .Text, .Button, .Option, .Tab, .Tooltip:
		// With runs, paint_text puts the highlight over their boxes.
		selected := text_selection_shown(ui, i)
		if !has_runs(ui, i) do paint_highlight_backgrounds(ui, i, opacity, scale, out)
		if selected && !has_runs(ui, i) do paint_text_selection(ui, i, s, opacity, scale, out)
		if shows_own_text(ui, i) do paint_text(ui, i, s, opacity, scale, out)
		if selected do paint_selected_text(ui, i, s, opacity, scale, out, ps)
		if ui.nodes[i].kind != .Text do break
		if .Selected in ui.nodes[i].bits && is_rich(ui, i) && is_blank(ui, i) {
			paint_blank_selection(ui, i, s, opacity, scale, out)
		} else if node_ext(ui, i).placeholder != "" && is_blank(ui, i) && (ui.preedit == "" || i != live(ui, ui.focused)) {
			l := text_lines(ui, i)[0]
			paint_placeholder(ui, i, s, l.x * scale, l.y * scale, l.h * scale, opacity, scale, out)
		}
		if i == live(ui, ui.focused) do paint_rich_caret(ui, i, s, opacity, scale, out)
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
	// The pictures of children that went, over the ones that stay.
	if len(ui.leaving) > 0 do paint_leaving(ui, i, scale, out, ps)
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
	// (A negative offset leaves both lines, twice the width, on each axis.)
	grow := [2]f32{max(s.outline_offset * scale + w, w - r.w / 2), max(s.outline_offset * scale + w, w - r.h / 2)}
	ring := snap(Rect{r.x - grow.x, r.y - grow.y, r.w + 2 * grow.x, r.h + 2 * grow.y})
	ring_radii: raster.Radii
	for c, k in radii do for v, a in c do if v > 0 do ring_radii[k][a] = max(0, v + grow[a])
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
		p, s := axis_span(xf_bounds(ps.xf, scaled(shown_ink(ui, kids[mid]), scale)), axis)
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
		p, _ := axis_span(xf_bounds(ps.xf, scaled(shown_ink(ui, kids[mid]), scale)), axis)
		if p >= v1 {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	when CHECKED {
		for c, k in kids do if k < first || k >= lo do assert(outside_view(xf_bounds(ps.xf, scaled(shown_ink(ui, c), scale)), view), "gler: bisection skipped a child that paints")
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
			assert(n < len(e.kids) && e.kids[n] == c, "gler: a box's indexed children differ from its flow")
			n += 1
		}
		assert(n == len(e.kids), "gler: a box's indexed children differ from its flow")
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
		r := shown_ink(ui, c)
		if scale > 0 do r = xf_bounds(raster.IDENTITY, scaled(r, scale))
		p, s := axis_span(r, axis)
		e := p + s
		if k > 0 && !(p0 <= p && e0 <= e) do return false
		p0, e0 = p, e
	}
	return true
}

// Whether node `i` has text to paint: its own, or generated runs (a
// ::before or ::after on a node with no text of its own), or the composition
// of an empty editable paragraph.
@(private)
shows_own_text :: proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].text != "" || dropdown_hint(ui, i) != "" || has_runs(ui, i) || ui.preedit != "" && i == live(ui, ui.focused)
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
// for x, of the height for y, scaled down where corners would overlap. (Here
// only: the radii of a box inside it can be longer than its sides, their
// ellipses cut by the side across.)
@(private)
box_radii :: proc(ui: ^UI, s: ^Style, w, h: f32) -> raster.Radii {
	if s.radius == 0 do return {}
	out: raster.Radii
	for c, k in style_radius(ui, s) {
		out[k].x, _ = resolve(ui, c[0], w)
		out[k].y, _ = resolve(ui, c[1], h)
	}
	return raster.clamp_radii(out, w, h)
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
			d.radii = raster.outset_radii(pad_radii, -spread)
		} else {
			d.box, d.box_radii = r, radii
			d.shape = Rect{r.x + off.x - spread, r.y + off.y - spread, r.w + 2 * spread, r.h + 2 * spread}
			d.radii = raster.outset_radii(radii, spread)
		}
		append(out, d)
	}
}

// The ::backdrop of open dialog `i`. While an animation fades the dialog in, it comes
// with it, as its picture goes with the dialog's (leave.odin).
@(private = "file")
paint_dialog_backdrop :: proc(ui: ^UI, i: u32, scale: f32, out: ^[dynamic]Draw_Cmd) {
	bd, _ := pseudo_style(ui, i, .Backdrop)
	if bd == nil do return
	at := len(out)
	paint_backdrop(ui, bd, scale, out)
	if prop_has(node_ext(ui, i).animated, .Opacity) do for &cmd in out[at:] do fade(&cmd, ui.nodes[i].style.opacity)
}

// An open dialog's ::backdrop: its background over the whole window.
@(private = "file")
paint_backdrop :: proc(ui: ^UI, bd: ^Style, scale: f32, out: ^[dynamic]Draw_Cmd) {
	win := Rect{0, 0, ui.size.x, ui.size.y}
	r := snap(scaled(win, scale))
	if bd.background[3] > 0 do append(out, Draw_Rect{rect = r, fill = bd.background, opacity = bd.opacity})
	if has_bg_images(ui, bd) do paint_bg_images(ui, win, bd, {bd.padding, bd.margin}, r, {}, {}, bd.opacity, scale, out)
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
