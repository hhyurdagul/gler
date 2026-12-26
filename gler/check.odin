package gler

import "base:runtime"
import "core:fmt"
import "core:math"
import raster "raster"

// Usability checks: problems a person would hit that a screenshot hides from
// an agent. Disabled controls are exempt, as in WCAG.

Issue_Kind :: enum u8 {
	Covered,      // another node is on top of an interactive node's center
	Small_Target, // a button or input smaller than the minimum target size
	Cut_Off,      // text does not fit its box
	Off_Window,   // a node sticks out of the window and nothing can scroll it into view
	Low_Contrast, // text contrast below the minimum ratio
	Too_Deep,     // nested deeper than Gler goes (200 boxes): it sits beside its parent
}

@(private)
ISSUE_NAMES := [Issue_Kind]string {
	.Covered      = "covered",
	.Small_Target = "small-target",
	.Cut_Off      = "cut-off",
	.Off_Window   = "off-window",
	.Low_Contrast = "low-contrast",
	.Too_Deep     = "too-deep",
}

Issue :: struct {
	node:    Node,
	kind:    Issue_Kind,
	message: string,
}

Check_Options :: struct {
	min_target:   f32, // px per side; 0 = 24 (WCAG 2.5.8)
	min_contrast: f32, // ratio for normal text; 0 = 4.5 (WCAG AA); large text needs 3:1 at the default
}

// Runs every check on `node` and its subtree (the whole window when invalid).
// The issues and their messages are allocated with `allocator`
// (`context.allocator` by default: the caller frees them).
check_usability :: proc(ui: ^UI, node := Node{}, options := Check_Options{}, allocator := context.allocator) -> []Issue {
	update(ui)
	opts := options
	if opts.min_target <= 0 do opts.min_target = 24
	if opts.min_contrast <= 0 do opts.min_contrast = 4.5
	out := make([dynamic]Issue, allocator)
	start := node.index if is_valid(ui, node) else ui.root
	// Inside a `display: none` subtree nothing shows (the whole-window walk
	// never goes there): a scoped check finds nothing either.
	for a := ui.nodes[start].parent; a != 0; a = ui.nodes[a].parent do if ui.nodes[a].style.display == .None do return out[:]
	w := Check_Walk {
		opts      = &opts,
		out       = &out,
		allocator = allocator,
		modal     = top_modal(ui),
		memo      = tree_memo(ui),
		xf        = make([]Affine, len(ui.nodes), context.temp_allocator),
		clip      = make([][4]f32, len(ui.nodes), context.temp_allocator),
		scroller  = make([]bool, len(ui.nodes), context.temp_allocator),
	}
	defer tree_memo_free(&w.memo)

	// What the walk carries down, for the ancestors of a scoped check's top.
	path := make([dynamic]u32, context.temp_allocator)
	for a := ui.nodes[start].parent; a != 0; a = ui.nodes[a].parent do append(&path, a)
	above := raster.IDENTITY
	#reverse for a in path {
		check_carry(ui, &w, a, above)
		above = w.xf[a]
	}
	if w.modal != 0 {
		w.leads_to_modal = make([]bool, len(ui.nodes), context.temp_allocator)
		for a := w.modal; a != 0; a = ui.nodes[a].parent do w.leads_to_modal[a] = true
	}
	check_node(ui, &w, start, above, reachable(ui, start))
	if d := live(ui, ui.too_deep); d != 0 && is_ancestor_or_self(ui, start, d) {
		append(&out, Issue{handle(ui, d), .Too_Deep, fmt.aprintf("nested deeper than %d boxes: it sits beside its parent, not in it", MAX_DEPTH, allocator = allocator)})
	}
	return out[:]
}

// One walk over the tree: what each node's checks need of its ancestors
// is kept by node index as the walk passes them (each visited node's
// ancestors are visited first), so no check walks up the tree.
@(private = "file")
Check_Walk :: struct {
	opts:           ^Check_Options,
	out:            ^[dynamic]Issue,
	allocator:      runtime.Allocator,
	modal:          u32,      // the open dialog on top (top_modal), 0 for none
	leads_to_modal: []bool,   // the modal and its ancestors (while one is open)
	xf:             []Affine, // a node's box to window coordinates (full_xf)
	clip:           [][4]f32, // what a node and its clipping ancestors cut its clip children to (left, top, right, bottom; layout space)
	scroller:       []bool,   // the node or one of its clipping ancestors clips (what its clip children go by)
	memo:           Tree_Memo, // the boxes of the paragraph looked at
}

@(private = "file")
NO_CLIP :: [4]f32{-max(f32), -max(f32), max(f32), max(f32)}

// Keeps what node `i` (whose ancestors' transforms are `above`) passes down.
@(private = "file")
check_carry :: proc(ui: ^UI, w: ^Check_Walk, i: u32, above: Affine) {
	w.xf[i] = raster.affine_mul(above, node_matrix(ui, i, 1))
	cut, scroller := NO_CLIP, false
	if p := clip_parent(ui, i); p != 0 do cut, scroller = w.clip[p], w.scroller[p]
	if clips(ui, i) {
		b := padding_box(ui, i)
		cut = {max(cut[0], b.x), max(cut[1], b.y), min(cut[2], b.x + b.w), min(cut[3], b.y + b.h)}
		scroller = true
	}
	w.clip[i], w.scroller[i] = cut, scroller
}

// Rect `r` of node `i` cut by its clipping ancestors (clip_by_ancestors).
@(private = "file")
check_clip :: proc(ui: ^UI, w: ^Check_Walk, i: u32, r: Rect) -> Rect {
	p := clip_parent(ui, i)
	if p == 0 do return r
	c := w.clip[p]
	if c == NO_CLIP do return r
	return intersect(r, Rect{c[0], c[1], c[2] - c[0], c[3] - c[1]})
}

// Where a click on node `i` lands and whether it is in the window, as
// aim_point has it, with the walk's transform and clip.
@(private = "file")
check_aim :: proc(ui: ^UI, w: ^Check_Walk, i: u32) -> (center: [2]f32, ok: bool) {
	window := Rect{0, 0, ui.size.x, ui.size.y}
	v: Rect
	if !is_span(ui.nodes[i].kind) {
		v = check_clip(ui, w, i, ui.nodes[i].rect)
	} else {
		for k := memo_first(ui, &w.memo, i); k >= 0; k = w.memo.boxes[k].next {
			v = check_clip(ui, w, i, w.memo.boxes[k].rect)
			if v.w > 0 && v.h > 0 do break
			v = {}
		}
	}
	m := w.xf[i]
	if m == raster.IDENTITY do v = intersect(v, window)
	if v.w <= 0 || v.h <= 0 do return
	center = {v.x + v.w / 2, v.y + v.h / 2}
	if m != raster.IDENTITY do center = raster.affine_apply(m, center.x, center.y)
	return center, center.x >= 0 && center.x < window.w && center.y >= 0 && center.y < window.h
}

// Checks node `i` (whose ancestors' transforms are `above`;
// `parent_reach`: its parent can be reached while a dialog is open, as
// `reachable` has it) and its subtree.
@(private = "file")
check_node :: proc(ui: ^UI, w: ^Check_Walk, i: u32, above: Affine, parent_reach: bool) {
	s := ui.nodes[i].style
	if s.display == .None do return
	// While a dialog is open everything outside it is inert: a person cannot
	// reach it, so it is neither covered nor a target. Its ancestors stay on
	// the way to the dialog.
	reach := parent_reach || i == w.modal || i == live(ui, ui.titlebar)
	if w.modal != 0 && !reach && !w.leads_to_modal[i] do return
	check_carry(ui, w, i, above)
	opts, out, allocator := w.opts, w.out, w.allocator
	kind := ui.nodes[i].kind
	disabled := .Disabled in ui.nodes[i].flags
	issue :: proc(out: ^[dynamic]Issue, ui: ^UI, i: u32, kind: Issue_Kind, allocator: runtime.Allocator, format: string, args: ..any) {
		append(out, Issue{handle(ui, i), kind, fmt.aprintf(format, ..args, allocator = allocator)})
	}

	// `visibility: hidden` is not seen, hit or read: none of the checks is
	// about it (its children may be visible, and are checked below).
	if s.visibility != .Hidden {
		// Where it is in the window: its box through its own and its
		// ancestors' transforms (a translate can take it out of the window,
		// a scale shrinks the target).
		r := ui.nodes[i].rect
		if m := w.xf[i]; m != raster.IDENTITY do r = xf_bounds(m, r)
		// Seen where a click finds it (a wrapped link: its first box), through
		// the transforms.
		center, visible := check_aim(ui, w, i)
		interactive := is_operable(ui, i) && !disabled

		if interactive && visible {
			// Nothing at all (0) is under a point outside the window: that is
			// an Off_Window, not a cover.
			if top := hit_test(ui, center); top != 0 {
				if !is_ancestor_or_self(ui, i, top) {
					issue(out, ui, i, .Covered, allocator, "%s is covered by %s at its center", node_key(ui, i), node_key(ui, top))
				} else if bar, _, _, on_bar := scrollbar_at(ui, center); on_bar {
					// A press there takes the scrollbar, not the node.
					issue(out, ui, i, .Covered, allocator, "%s is covered by the scrollbar of %s at its center", node_key(ui, i), node_key(ui, bar))
				}
			}
		}
		// A link in a sentence is as tall as its text (WCAG's inline exception).
		// A splitter is as long as what it divides: its thin side is not held to it.
		splitter := a11y_role(ui, i) == .Splitter && max(r.w, r.h) >= opts.min_target
		if interactive && kind != .Link && !splitter && (r.w < opts.min_target || r.h < opts.min_target) {
			issue(out, ui, i, .Small_Target, allocator, "%s is %vx%v, smaller than %vx%v", node_key(ui, i), math.round(r.w), math.round(r.h), opts.min_target, opts.min_target)
		}
		ellipsized := s.text_overflow == .Ellipsis && s.overflow[0] != .Visible // cut on purpose
		labelled := kind == .Checkbox || kind == .Toggle || kind == .Radio || kind == .Dropdown
		if (kind == .Text || kind == .Button || kind == .Option || kind == .Tab || kind == .Menu_Item || labelled) && (ui.nodes[i].text != "" || dropdown_hint(ui, i) != "" || has_spans(ui, i)) && !ellipsized {
			c := input_content(ui, i)
			c.w -= label_offset(ui, i) // a checkbox's, toggle's or radio's label sits after its indicator
			need := frame_text_size(ui, i)
			// Text that scrolls (`overflow: auto` or `scroll` on that axis)
			// is not cut off: it can be scrolled to.
			scrolls :: proc(o: Overflow) -> bool {return o == .Auto || o == .Scroll}
			x_cut := need.x > c.w + 0.5 && !scrolls(s.overflow[0])
			y_cut := need.y > c.h + 0.5 && !scrolls(s.overflow[1])
			if x_cut || y_cut {
				issue(out, ui, i, .Cut_Off, allocator, "%s text needs %vx%v but its box has %vx%v", node_key(ui, i), math.ceil(need.x), math.ceil(need.y), math.floor(max(c.w, 0)), math.floor(max(c.h, 0)))
			}
		}
		// Inside a scroll container (or any box that clips it) being out of
		// its view is normal. The boxes that clip a node are the ones it is
		// drawn in (`clip_parent`): a fixed or absolute box escapes its
		// parent's clip.
		p := clip_parent(ui, i)
		if i != ui.root && r.w > 0 && r.h > 0 && !(p != 0 && w.scroller[p]) {
			if r.x < -0.5 || r.y < -0.5 || r.x + r.w > ui.size.x + 0.5 || r.y + r.h > ui.size.y + 0.5 {
				issue(out, ui, i, .Off_Window, allocator, "%s [%v,%v %vx%v] sticks out of the %vx%v window", node_key(ui, i), math.round(r.x), math.round(r.y), math.round(r.w), math.round(r.h), ui.size.x, ui.size.y)
			}
		}
		// The text shown: a field's value, else its placeholder (in its
		// ::placeholder style), else a node's own text.
		ts := s
		extra_opacity: f32 = 1
		has_text := paints_text(kind) && (ui.nodes[i].text != "" || dropdown_hint(ui, i) != "")
		if !has_text && is_field(kind) && node_ext(ui, i).placeholder != "" {
			has_text = true
			if ph, _ := pseudo_style(ui, i, .Placeholder); ph != nil do ts, extra_opacity = ph, ph.opacity
		}
		if has_text && !disabled && visible {
			fg, bg := effective_colors(ui, i, ts.color, extra_opacity)
			ratio := contrast_ratio(fg, bg)
			large := ts.font_size >= 24 || (ts.font_size >= 18.66 && ts.font_weight >= 700)
			need := opts.min_contrast * (3.0 / 4.5) if large else opts.min_contrast
			if ratio < need - 0.005 {
				issue(out, ui, i, .Low_Contrast, allocator, "%s text contrast is %.2f:1 (%s on %s), needs %.1f:1", node_key(ui, i), ratio, color_hex(fg), color_hex(bg), need)
			}
		}
	}

	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do check_node(ui, w, c, w.xf[i], reach)
}

// The color of a node's text (`color`, shown at `text_opacity` besides the
// node's own opacity) and the background it is drawn on, both opaque. Each
// box is a group of its background and what is on it, composited at its
// opacity onto its parent's background, as the renderers draw it: two
// samples (with the text, and without) go up the chain together, so a
// group's opacity applies once to the text and the background it holds.
@(private)
effective_colors :: proc(ui: ^UI, i: u32, color: Color, text_opacity: f32) -> (fg, bg: Color) {
	// Premultiplied RGBA.
	pm :: proc(c: Color, opacity: f32) -> [4]f32 {
		a := f32(c[3]) / 255 * opacity
		return {f32(c[0]) / 255 * a, f32(c[1]) / 255 * a, f32(c[2]) / 255 * a, a}
	}
	over :: proc(s, d: [4]f32) -> [4]f32 {
		return s + d * (1 - s[3])
	}
	own := pm(ui.nodes[i].style.background, 1)
	front := over(pm(color, text_opacity), own)
	back := own
	for n := i; n != 0; n = ui.nodes[n].parent {
		o := clamp(ui.nodes[n].style.opacity, 0, 1)
		under := [4]f32{1, 1, 1, 1} // the canvas is white
		if p := ui.nodes[n].parent; p != 0 do under = pm(ui.nodes[p].style.background, 1)
		front, back = over(front * o, under), over(back * o, under)
	}
	to_color :: proc(c: [4]f32) -> Color {
		return Color{u8(clamp(c[0], 0, 1) * 255 + 0.5), u8(clamp(c[1], 0, 1) * 255 + 0.5), u8(clamp(c[2], 0, 1) * 255 + 0.5), 255}
	}
	return to_color(front), to_color(back)
}

// WCAG 2 contrast ratio of two opaque sRGB colors (1 to 21).
contrast_ratio :: proc(a, b: Color) -> f32 {
	luminance :: proc(c: Color) -> f32 {
		channel :: proc(v: u8) -> f32 {
			x := f32(v) / 255
			return x / 12.92 if x <= 0.04045 else math.pow((x + 0.055) / 1.055, 2.4)
		}
		return 0.2126 * channel(c[0]) + 0.7152 * channel(c[1]) + 0.0722 * channel(c[2])
	}
	la, lb := luminance(a), luminance(b)
	return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}
