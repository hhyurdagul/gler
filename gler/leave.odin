package gler

import "base:runtime"
import "core:math"
import "core:mem"
import raster "raster"

// What closes, hides or is removed can animate away (CSS `leave-animation`).
// The node itself is gone at once: focus, input, `find` and screen readers see
// the tree as it is. What is left is a picture of it, the draw commands that
// showed it last, which the keyframes fade and move until the animation ends:
// where its parent paints its children, or over the window when it was a
// layer of its own (a popover, a dialog, a positioned box).

// A picture of a node that went.
@(private)
Leaving :: struct {
	node:   Node, // the one that went; when it shows again its picture goes
	under:  Node, // its parent, which paints the picture over its children; none: over the window
	drawn:  u64, // the paint that drew it last (`UI.paints`)
	cmds:   []Draw_Cmd, // px at `scale`; what they point to is in `arena`
	fixed:  int, // so many of them only fade (a dialog's backdrop)
	clip:   Draw_Clip, // what cuts the picture stays where it was
	arena:  mem.Dynamic_Arena,
	scale:  f32,
	frames: [LEAVE_STEPS + 1]Leave_Frame,
	start:  i64, // clock ms; -1 until the first update after it went
	ms:     i64,
}

// The animation sampled at even steps of its time (between them it moves
// evenly), its easing in it.
@(private)
LEAVE_STEPS :: 16

@(private)
Leave_Frame :: struct {
	opacity: f32,
	m:       Affine, // physical px
}

// The most that fade at once: pictures (the oldest goes for the next), and of
// one update the nodes that go and the new ones that come (animate_changes.odin).
// Where an update has more, none of them fades: some that do beside others
// that do not look like a fault.
@(private)
FADES_MAX :: 100

// The most commands in a picture: what is larger goes at once.
@(private = "file")
LEAVE_CMDS_MAX :: 20_000

// `leave-animation`: `none`, or a @keyframes name, a time and an easing in any order.
@(private)
parse_leave_animation :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	NAME :: "leave-animation"
	names: [1]string
	times: [1]i64
	timings := [1]Timing{EASE}
	have_name, have_time, have_timing: bool
	for c in comps {
		if c.tok.kind == .Comma do return "'leave-animation' takes one animation"
		if c.tok.kind == .Dimension || c.tok.kind == .Number {
			if have_time do return "'leave-animation' takes one time"
			ms, err := parse_time(c, NAME, false)
			if err != "" do return err
			times[0], have_time = ms, true
			continue
		}
		if tf, ok, err := parse_timing(c); err != "" {
			return err
		} else if ok {
			if have_timing do return "'leave-animation' takes one easing function"
			timings[0], have_timing = tf, true
			continue
		}
		name, ok := animation_name_of(c)
		if !ok || have_name do return "'leave-animation' takes none, or a @keyframes name, a time and an easing"
		names[0], have_name = name, true
	}
	if !have_name do return "'leave-animation' needs a @keyframes name"
	if names[0] == "" || times[0] == 0 {
		append(out, Prop_Value{.Leave_Animation, Anim_Ref(0)})
		return ""
	}
	append(out, Prop_Value{.Leave_Animation, new_anim_list(ui, {names = names[:], times = times[:], timings = timings[:]})})
	return ""
}

// Called before node `i` closes, hides or is removed: keeps its picture when
// it has a `leave-animation`, or `fade` ms when it has none. Not of what no
// frame showed (`.Painted`), nor when the user asked the system for less motion.
@(private)
leave_keep :: proc(ui: ^UI, i: u32, fade: i64 = 0) {
	n := &ui.nodes[i]
	s := n.style
	if ui.leave_full || ui.drawing || .Painted not_in n.bits || n.parent == 0 || is_span(n.kind) do return
	if s.leave_animation == 0 && fade <= 0 do return
	if s.display == .None || s.opacity <= 0 || !(n.rect.w > 0 && n.rect.h > 0) || media_prefs(ui).reduced_motion do return
	// (Shown again, a popover has what is in it to show again, too: up to a layer
	// what a frame drew it drew with its parents.)
	flow := true
	for a := i; a != 0; a = ui.nodes[a].parent {
		if ui.nodes[a].style.display == .None || flow && .Painted not_in ui.nodes[a].bits do return
		flow &&= .Layer not_in ui.nodes[a].flags
	}
	// Under an open dialog nothing leaves a picture (it could be over the dialog
	// that covers it), a dialog under it neither; what is opened over it does.
	over := is_popover(n.kind) || n.kind == .Tooltip || .Popup in n.flags
	if m := top_modal(ui); m != 0 && !over && !is_ancestor_or_self(ui, m, i) do return

	kf: ^Compiled_Keyframes
	timing := EASE
	ms := fade
	if s.leave_animation != 0 {
		l := &ui.anim_lists[s.leave_animation - 1]
		ms, timing = l.times[0], l.timings[0]
		if kf = find_keyframes(ui, l.names[0]); kf == nil do return
	}

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	scale := ui.paint_scale
	l := new(Leaving, ui.allocator)
	mem.dynamic_arena_init(&l.arena, ui.allocator, ui.allocator)
	out := make([dynamic]Draw_Cmd, context.temp_allocator)
	{
		// (What painting makes goes in the paint arena: here, the picture's.)
		ui.paint_arena, l.arena = l.arena, ui.paint_arena
		defer ui.paint_arena, l.arena = l.arena, ui.paint_arena
		ps := Paint_State{clips = make([dynamic]Clip_State, context.temp_allocator), xf = raster.IDENTITY, arena = mem.dynamic_arena_allocator(&ui.paint_arena)}
		was, window := ui.paint_ps, ui.paint_window
		ui.paint_ps, ui.paint_window, ui.picturing = &ps, {0, 0, ui.size.x * scale, ui.size.y * scale}, true
		defer ui.paint_ps, ui.paint_window, ui.picturing = was, window, false
		l.clip, l.fixed = paint_alone(ui, i, scale, &out, &ps)
	}
	draws := false
	for cmd in out do #partial switch _ in cmd {
	case Draw_Clip, Draw_Transform, Draw_Group, Draw_Group_End, Draw_Mask:
	case: draws = true
	}
	if !draws || len(out) > LEAVE_CMDS_MAX {
		mem.dynamic_arena_destroy(&l.arena)
		free(l, ui.allocator)
		return
	}
	if len(ui.leaving) >= FADES_MAX {
		fresh := 0
		for p in ui.leaving do fresh += int(p.start < 0)
		if fresh >= FADES_MAX {
			// More went since the last update than fade at once: none of them does.
			#reverse for p, k in ui.leaving do if p.start < 0 do leave_drop(ui, k)
			ui.leave_full = true
			mem.dynamic_arena_destroy(&l.arena)
			free(l, ui.allocator)
			return
		}
		leave_drop(ui, 0)
	}
	l.cmds = clone_slice(out[:], ui.allocator)
	l.node, l.scale, l.start, l.ms = handle(ui, i), scale, -1, ms
	// (A layer was over the flow of its stacking context, wherever in it: its picture is over the window.)
	if .Layer not_in n.flags do l.under = handle(ui, n.parent)

	// Where the animation takes it, from how it shows now.
	parent := ui.nodes[n.parent].style
	above := ancestor_xf(ui, i, scale)
	now := raster.affine_mul(above, style_matrix(ui, s, n.rect, scale))
	back, flat := raster.affine_invert(now)
	for &f, k in l.frames {
		at := f32(k) / LEAVE_STEPS
		f = {1, raster.IDENTITY}
		if kf == nil {
			f.opacity = 1 - ease(timing, at)
			continue
		}
		to := s^
		apply_keyframes(ui, i, &to, parent, &Active_Animation{kf = kf, progress = at, timing = timing})
		f.opacity = clamp(to.opacity / s.opacity, 0, 1)
		if flat && to.transform != s.transform do f.m = raster.affine_mul(raster.affine_mul(above, style_matrix(ui, &to, n.rect, scale)), back)
	}
	leave_forget(ui, l.node)
	if ui.leaving == nil do ui.leaving = make([dynamic]^Leaving, ui.allocator)
	append(&ui.leaving, l)
	ui.dirty += {.Paint}
}

@(private)
leave_drop :: proc(ui: ^UI, k: int) {
	l := ui.leaving[k]
	ordered_remove(&ui.leaving, k)
	delete(l.cmds, ui.allocator)
	mem.dynamic_arena_destroy(&l.arena)
	free(l, ui.allocator)
	ui.dirty += {.Paint}
}

// Every picture goes: the window has another size or scale.
@(private)
leave_clear :: proc(ui: ^UI) {
	for len(ui.leaving) > 0 do leave_drop(ui, len(ui.leaving) - 1)
}

// Node `node` shows (again): its picture goes.
@(private)
leave_forget :: proc(ui: ^UI, node: Node) {
	#reverse for l, k in ui.leaving do if l.node == node do leave_drop(ui, k)
}

// Image `p` changes or goes: so do the pictures that draw it.
@(private)
leave_forget_image :: proc(ui: ^UI, p: ^raster.Image) {
	#reverse for l, k in ui.leaving do for cmd in l.cmds do if d, ok := cmd.(Draw_Image); ok && d.image == p {
		leave_drop(ui, k)
		break
	}
}

// Called by `update`: moves the pictures on when the clock did. With less
// motion asked for meanwhile they go.
@(private)
leave_tick :: proc(ui: ^UI) {
	ui.leave_full = false
	if len(ui.leaving) > 0 && media_prefs(ui).reduced_motion do leave_clear(ui)
	now := clock_ms(ui)
	#reverse for l, k in ui.leaving {
		if l.start < 0 do l.start = now
		else if now >= l.start + l.ms do leave_drop(ui, k)
	}
	if len(ui.leaving) > 0 && now != ui.leave_ms do ui.dirty += {.Paint}
	ui.leave_ms = now
}

// Clock ms until the last picture went, 0 for none.
@(private)
leave_left_ms :: proc(ui: ^UI) -> (left: i64) {
	now := clock_ms(ui)
	for l in ui.leaving do left = max(left, l.ms if l.start < 0 else l.start + l.ms - now)
	return
}

// Draws the pictures that node `under` paints over its children, as far as each
// has gone; with 0, after the tree, those that no node drew in this paint: the
// ones over the window, and the ones whose parent went or does not show.
// `culled`: `under` is out of view with all in it (nothing is left in it,
// say): it paints the pictures of that, too.
@(private)
paint_leaving :: proc(ui: ^UI, under: u32, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State, culled := false) {
	if ui.picturing do return
	now := clock_ms(ui)
	drew := false
	for l in ui.leaving {
		if l.scale != scale do continue // (a screenshot at another scale)
		if l.drawn == ui.paints do continue
		if u := live(ui, l.under); under != 0 && u != under && !(culled && u != 0 && is_ancestor_or_self(ui, under, u)) do continue
		l.drawn = ui.paints
		at := clamp(f32(now - l.start) / f32(l.ms), 0, 1) * LEAVE_STEPS if l.start >= 0 else 0
		k := min(int(at), LEAVE_STEPS - 1)
		a, b, t := l.frames[k], l.frames[k + 1], at - f32(k)
		opacity := a.opacity + (b.opacity - a.opacity) * t
		m := transmute(Affine)(transmute([6]f32)a.m * (1 - t) + transmute([6]f32)b.m * t)
		// Text that only moves stays sharp: whole px.
		if m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1 do m.e, m.f = math.round(m.e), math.round(m.f)
		if opacity <= 0 do continue
		drew = true
		for part in 0 ..< 2 {
			cmds := l.cmds[:l.fixed] if part == 0 else l.cmds[l.fixed:]
			if len(cmds) == 0 do continue
			append(out, Draw_Transform{raster.IDENTITY}, Draw_Clip{on = false})
			group := len(out)
			append(out, Draw_Group{opacity = opacity})
			moves := part == 1 && m != raster.IDENTITY
			if part == 1 do append(out, leave_cmd(l.clip, l, m, false, ps.arena))
			if moves do append(out, Draw_Transform{m})
			for cmd in cmds do append(out, leave_cmd(cmd, l, m, moves, ps.arena))
			end_group(out, group)
		}
	}
	// What paints next is in the transform and the clip it was in.
	if drew do append(out, Draw_Transform{ps.xf}, clip_cmd(ps.clips[len(ps.clips) - 1]) if len(ps.clips) > 0 else Draw_Clip{on = false})
}

// A picture's command moved by `m`; what it points to is the paint arena's (the
// last frame's list is compared with after the picture went).
@(private = "file")
leave_cmd :: proc(cmd: Draw_Cmd, l: ^Leaving, m: Affine, moves: bool, arena: mem.Allocator) -> Draw_Cmd {
	keep :: proc(f: ^raster.Filters, arena: mem.Allocator) -> ^raster.Filters {
		return new_clone(f^, arena) if f != nil else nil
	}
	cmd := cmd
	#partial switch &d in cmd {
	case Draw_Clip:
		d.outer = clone_slice(d.outer, arena)
		if !moves || !d.on || same_clip(d, l.clip) do break
		d.rect = intersect(xf_bounds(m, d.rect), l.clip.rect)
		if d.shaped do d.xf = raster.affine_mul(m, d.xf)
		for &o in d.outer do o.xf = raster.affine_mul(m, o.xf)
	case Draw_Transform:
		if moves do d.m = raster.affine_mul(m, d.m)
	case Draw_Glyph:
		// (Rasterized through a transform already, its mask stays as it is and
		// goes where the picture takes its corner.)
		if moves && d.device {
			to := raster.affine_apply(m, f32(d.x), f32(d.y))
			d.x, d.y = i32(math.round(to.x)), i32(math.round(to.y))
		}
	case Draw_Gradient:
		d.stops = clone_slice(d.stops, arena)
	case Draw_Polygon:
		d.edges = clone_slice(d.edges, arena)
	case Draw_Group:
		d.filters = keep(d.filters, arena)
	case Draw_Backdrop:
		d.filters = keep(d.filters, arena)
	}
	return cmd
}
