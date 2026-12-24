package skald

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import css "css"
import raster "raster"

// CSS transitions on the UI's clock. The cascade computes each node's new
// style; `transition_apply` compares it with the target the node had and,
// for a property whose `transition-*` lists give it a duration, starts a
// transition from the value on screen. While transitions run, `update`
// advances them whenever the clock moved (`transition_tick`: on the node's
// stored cascaded style, without a cascade), so a paused clock (headless,
// tests) moves them only with `clock step`. Children inherit the animated
// values, as in CSS. Nothing starts on a node first styled, or in a
// `display: none` subtree on either side of the change (no before-change style).
//
// Animated: colors (interpolated premultiplied, as CSS does), numbers and
// px lengths, and lengths whose units match (auto never animates). Other
// properties change at once.

// Index into `UI.anim_lists`, plus one; 0 = the initial value.
Anim_Ref :: distinct u32

// A set of properties (a transition-property item: the longhands one name
// covers). Words, as many as `Prop` needs: it outgrows a 128-bit bit_set, and
// Odin's array-backed bit_sets fail as constants.
@(private)
Prop_Set :: struct {
	bits: [(len(Prop) + 63) / 64]u64,
}

@(private)
prop_has :: #force_inline proc "contextless" (s: Prop_Set, p: Prop) -> bool {
	return s.bits[uint(p) >> 6] & (1 << (u64(p) & 63)) != 0
}

@(private)
prop_incl :: #force_inline proc "contextless" (s: ^Prop_Set, p: Prop) {
	s.bits[uint(p) >> 6] |= 1 << (u64(p) & 63)
}

@(private)
prop_excl :: #force_inline proc "contextless" (s: ^Prop_Set, p: Prop) {
	s.bits[uint(p) >> 6] &~= 1 << (u64(p) & 63)
}

// Every property.
@(private)
prop_all :: proc "contextless" () -> (s: Prop_Set) {
	for p in Prop do prop_incl(&s, p)
	return
}

// An easing function (transition-timing-function).
@(private)
Timing :: struct {
	kind:  Timing_Kind,
	p:     [4]f32, // cubic-bezier x1, y1, x2, y2
	steps: i32,
	jump:  Step_Jump,
}

@(private)
Timing_Kind :: enum u8 {
	Bezier,
	Steps,
}

@(private)
Step_Jump :: enum u8 {
	End,
	Start,
	None,
	Both,
}

@(private)
EASE :: Timing{kind = .Bezier, p = {0.25, 0.1, 0.25, 1}}

// One parsed transition-* or animation-* list; each longhand uses one of
// the slices.
@(private)
Anim_List :: struct {
	props:      []Prop_Set,
	times:      []i64, // ms
	timings:    []Timing,
	names:      []string, // "" = none
	counts:     []f32,    // INFINITE = infinite
	directions: []Anim_Direction,
	fills:      []Fill_Mode,
	states:     []Play_State,
}

@(private)
Running_Transition :: struct {
	node:     Node,
	prop:     Prop,
	kind:     Anim_Kind,
	vals:     []f32, // from, to and rasv, a third each: as many of an Anim_Vec's floats as hold something (at least 4), on ui.allocator
	start:    i64, // clock ms when it starts moving (after the delay)
	duration: i64,
	timing:   Timing,
	// CSS Transitions' reversing: a transition back to where it started runs
	// for the part of the duration it had covered. `rasv` is its
	// reversing-adjusted start value (what a reversal compares the new end
	// value with) and `rsf` its reversing shortening factor (the part of
	// the full duration it runs).
	rsf:      f32,
}

// The thirds of `Running_Transition.vals`.
@(private)
Transition_End_Value :: enum {
	From,
	To,
	Rasv,
}

// An animated value: colors (premultiplied), numbers and lengths use the
// first floats; box-shadow lists 8 per shadow; transform lists 6 per
// function (transform.odin); filter lists 8 per function;
// font-variation-settings lists 3 per axis.
@(private)
ANIM_FLOATS :: max(8 * MAX_SHADOWS, 6 * MAX_TRANSFORM_OPS, 8 * raster.MAX_FILTERS, 3 * MAX_VARIATIONS, 8 * ANIM_MAX_POINTS)
@(private)
Anim_Vec :: [ANIM_FLOATS]f32

// What must match for two values to interpolate: a length's unit, a shadow
// list's count and inset flags (or a pair's units), a transform list's
// functions.
@(private)
Anim_Kind :: struct {
	unit:  Length_Unit,
	shape: u16,
	ops:   u64,
}

// A running clock redraws transitions this often (ms) unless the window's
// display refreshes faster (frame_interval).
@(private)
FRAME_MS :: 16

// Ms between animation frames: the display's refresh interval when the
// window knows it (window_sync_size), else FRAME_MS.
@(private)
frame_interval :: proc(ui: ^UI) -> i64 {
	return ui.frame_ms if ui.frame_ms > 0 else FRAME_MS
}

// Number of transitions running on `node`.
transitions_running :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	return int(ui.nodes[index_of(ui, node, loc)].transitions)
}

// --- Parsing ---

// The value list `ref` holds for a longhand, or its initial value.
@(private)
anim_props :: proc(ui: ^UI, ref: Anim_Ref) -> []Prop_Set {
	return ui.anim_lists[ref - 1].props if ref != 0 else TRANSITION_ALL[:]
}

@(private)
anim_times :: proc(ui: ^UI, ref: Anim_Ref) -> []i64 {
	@(static) zero := [1]i64{0}
	return ui.anim_lists[ref - 1].times if ref != 0 else zero[:]
}

@(private)
anim_timings :: proc(ui: ^UI, ref: Anim_Ref) -> []Timing {
	@(static) ease := [1]Timing{EASE}
	return ui.anim_lists[ref - 1].timings if ref != 0 else ease[:]
}

@(private)
new_anim_list :: proc(ui: ^UI, list: Anim_List) -> Anim_Ref {
	// The initial value is 0 (each longhand fills one of the lists):
	// `transition: none` leaves a style's durations and delays at 0, which
	// transition_apply skips at once.
	if len(list.props) + len(list.times) + len(list.timings) + len(list.names) + len(list.counts) + len(list.directions) + len(list.fills) + len(list.states) == 1 {
		switch {
		case len(list.props) == 1:      if list.props[0] == prop_all() do return 0
		case len(list.times) == 1:      if list.times[0] == 0 do return 0
		case len(list.timings) == 1:    if list.timings[0] == EASE do return 0
		case len(list.names) == 1:      if list.names[0] == "" do return 0
		case len(list.counts) == 1:     if list.counts[0] == 1 do return 0
		case len(list.directions) == 1: if list.directions[0] == .Normal do return 0
		case len(list.fills) == 1:      if list.fills[0] == .None do return 0
		case len(list.states) == 1:     if list.states[0] == .Running do return 0
		}
	}
	if ui.anim_lists == nil do ui.anim_lists = make([dynamic]Anim_List, ui.allocator)
	// A value that uses var() is parsed again on every restyle: reuse an
	// equal list instead of growing the UI's storage each time.
	list := list
	h := content_hash(&list)
	same :: proc(l, list: Anim_List) -> bool {
		return(
			same_slice(l.props, list.props) && same_slice(l.times, list.times) && same_slice(l.timings, list.timings) &&
			same_slice(l.names, list.names) && same_slice(l.counts, list.counts) && same_slice(l.directions, list.directions) &&
			same_slice(l.fills, list.fills) && same_slice(l.states, list.states) \
		)
	}
	if k, found := list_find(&ui.pools.lists.anim, h, ui.anim_lists[:], list, same); found do return Anim_Ref(k + 1)
	l := Anim_List {
		props      = clone_slice(list.props, ui.allocator),
		times      = clone_slice(list.times, ui.allocator),
		timings    = clone_slice(list.timings, ui.allocator),
		names      = clone_slice(list.names, ui.allocator),
		counts     = clone_slice(list.counts, ui.allocator),
		directions = clone_slice(list.directions, ui.allocator),
		fills      = clone_slice(list.fills, ui.allocator),
		states     = clone_slice(list.states, ui.allocator),
	}
	for &n in l.names do n = clone(n, ui.allocator) // names outlive their sheet
	return Anim_Ref(list_put(&ui.pools.lists.anim, h, &ui.anim_lists, l, ui.allocator) + 1)
}

// Whether `a` and `b` hold equal items.
@(private)
same_slice :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) do return false
	for x, k in a do if x != b[k] do return false
	return true
}

@(private)
clone_slice :: proc(s: []$T, allocator := context.allocator) -> []T {
	if len(s) == 0 do return nil
	out := make([]T, len(s), allocator)
	copy(out, s)
	return out
}

@(private)
anim_list_free :: proc(ui: ^UI, l: ^Anim_List) {
	delete(l.props, ui.allocator)
	delete(l.times, ui.allocator)
	delete(l.timings, ui.allocator)
	for n in l.names do delete(n, ui.allocator)
	delete(l.names, ui.allocator)
	delete(l.counts, ui.allocator)
	delete(l.directions, ui.allocator)
	delete(l.fills, ui.allocator)
	delete(l.states, ui.allocator)
}

@(private)
anim_destroy :: proc(ui: ^UI) {
	for &l in ui.anim_lists do anim_list_free(ui, &l)
	delete(ui.anim_lists)
	for r in ui.transitions do delete(r.vals, ui.allocator)
	delete(ui.transitions)
	delete(ui.transition_at)
	delete(ui.animation_at)
	delete(ui.smooth)
	delete(ui.animations)
	for name in ui.animation_names do delete(name, ui.allocator)
	delete(ui.animation_names)
	delete(ui.anim_base)
}

// Comma-separated items of a value.
@(private)
comma_items :: proc(comps: []Component, name: string) -> ([][]Component, string) {
	items := make([dynamic][]Component, context.temp_allocator)
	start := 0
	for c, k in comps {
		if c.tok.kind != .Comma do continue
		if k == start do return nil, fmt.tprintf("empty item in '%s'", name)
		append(&items, comps[start:k])
		start = k + 1
	}
	if start >= len(comps) do return nil, fmt.tprintf("empty item in '%s'", name)
	append(&items, comps[start:])
	return items[:], ""
}

// `transition-property`, `-duration`, `-timing-function`, `-delay`, and the
// `transition` shorthand (into those four).
@(private)
parse_transition :: proc(ui: ^UI, name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	items, err := comma_items(comps, name)
	if err != "" do return err
	props := make([dynamic]Prop_Set, context.temp_allocator)
	durations := make([dynamic]i64, context.temp_allocator)
	delays := make([dynamic]i64, context.temp_allocator)
	timings := make([dynamic]Timing, context.temp_allocator)
	for item in items {
		switch name {
		case "transition-property":
			if len(item) != 1 do return fmt.tprintf("'%s' takes property names separated by commas", name)
			set, none, perr := parse_transition_property(item[0], name)
			if perr != "" do return perr
			if none && len(items) > 1 do return "'none' must be the only value of 'transition-property'"
			if !none do append(&props, set)
		case "transition-duration", "transition-delay":
			if len(item) != 1 do return fmt.tprintf("'%s' takes times separated by commas", name)
			ms, terr := parse_time(item[0], name, name == "transition-delay")
			if terr != "" do return terr
			append(&durations, ms)
		case "transition-timing-function":
			if len(item) != 1 do return fmt.tprintf("'%s' takes easing functions separated by commas", name)
			tf, ok, terr := parse_timing(item[0])
			if terr != "" do return terr
			if !ok do return fmt.tprintf("invalid value %s for '%s' (expected linear, ease, ease-in, ease-out, ease-in-out, step-start, step-end, cubic-bezier() or steps())", css.token_string(item[0].tok), name)
			append(&timings, tf)
		case "transition":
			// Any order: a property (or all/none), a duration then a delay, an easing.
			set := prop_all()
			duration, delay: i64
			timing := EASE
			have_prop, have_duration, have_delay, have_timing, none: bool
			for c in item {
				if c.tok.kind == .Dimension || c.tok.kind == .Number {
					ms, terr := parse_time(c, name, true)
					if terr != "" do return terr
					if !have_duration && ms >= 0 {
						duration, have_duration = ms, true
					} else if !have_delay { // a negative time is no duration
						delay, have_delay = ms, true
					} else {
						return "'transition' takes at most two times (duration, then delay)"
					}
					continue
				}
				if tf, ok, terr := parse_timing(c); terr != "" {
					return terr
				} else if ok {
					if have_timing do return "'transition' takes one easing function per item"
					timing, have_timing = tf, true
					continue
				}
				if have_prop do return fmt.tprintf("unexpected %s in 'transition'", css.token_string(c.tok))
				s, is_none, perr := parse_transition_property(c, name)
				if perr != "" do return perr
				set, none, have_prop = s, is_none, true
			}
			if none && len(items) > 1 do return "'none' must be the only item of 'transition'"
			if !none do append(&props, set)
			append(&durations, duration)
			append(&delays, delay)
			append(&timings, timing)
		}
	}
	switch name {
	case "transition-property":
		append(out, Prop_Value{.Transition_Property, new_anim_list(ui, {props = props[:]})})
	case "transition-duration":
		append(out, Prop_Value{.Transition_Duration, new_anim_list(ui, {times = durations[:]})})
	case "transition-delay":
		append(out, Prop_Value{.Transition_Delay, new_anim_list(ui, {times = durations[:]})})
	case "transition-timing-function":
		append(out, Prop_Value{.Transition_Timing_Function, new_anim_list(ui, {timings = timings[:]})})
	case "transition":
		append(out, Prop_Value{.Transition_Property, new_anim_list(ui, {props = props[:]})})
		append(out, Prop_Value{.Transition_Duration, new_anim_list(ui, {times = durations[:]})})
		append(out, Prop_Value{.Transition_Timing_Function, new_anim_list(ui, {timings = timings[:]})})
		append(out, Prop_Value{.Transition_Delay, new_anim_list(ui, {times = delays[:]})})
	}
	return ""
}

// A property name, `all` or `none`.
@(private)
parse_transition_property :: proc(c: Component, name: string) -> (set: Prop_Set, none: bool, err: string) {
	if c.tok.kind != .Ident do return {}, false, fmt.tprintf("invalid value %s for '%s' (expected a property name, all or none)", css.token_string(c.tok), name)
	switch c.tok.text {
	case "all":  return prop_all(), false, ""
	case "none": return {}, true, ""
	}
	longhands := longhands_of(c.tok.text)
	if longhands == nil do return {}, false, fmt.tprintf("%s in '%s'", unknown_property_message(c.tok.text), name)
	for p in longhands do prop_incl(&set, p)
	return set, false, ""
}

// A <time>: `200ms` or `0.2s`, in ms. Durations cannot be negative.
@(private)
parse_time :: proc(c: Component, name: string, negative_ok: bool) -> (i64, string) {
	if c.tok.kind != .Dimension do return 0, fmt.tprintf("'%s' takes times like 200ms or 0.2s, got %s", name, css.token_string(c.tok))
	ms: f64
	switch strings.to_lower(c.tok.unit, context.temp_allocator) {
	case "ms": ms = c.tok.num
	case "s":  ms = c.tok.num * 1000
	case:      return 0, fmt.tprintf("unsupported time unit '%s' in '%s' (use ms or s)", c.tok.unit, name)
	}
	if ms < 0 && !negative_ok do return 0, fmt.tprintf("'%s' cannot be negative", name)
	// Limited like lengths: i64(1e30) is not defined, and a time this long
	// would overflow the clock sums.
	return i64(math.round(clamp(ms, -MAX_LENGTH, MAX_LENGTH))), ""
}

// An easing function; ok = false when `c` is not one (an error is set only
// for a malformed function).
@(private)
parse_timing :: proc(c: Component) -> (t: Timing, ok: bool, err: string) {
	#partial switch c.tok.kind {
	case .Ident:
		switch c.tok.text {
		case "linear":      return {kind = .Bezier, p = {0, 0, 1, 1}}, true, ""
		case "ease":        return EASE, true, ""
		case "ease-in":     return {kind = .Bezier, p = {0.42, 0, 1, 1}}, true, ""
		case "ease-out":    return {kind = .Bezier, p = {0, 0, 0.58, 1}}, true, ""
		case "ease-in-out": return {kind = .Bezier, p = {0.42, 0, 0.58, 1}}, true, ""
		case "step-start":  return {kind = .Steps, steps = 1, jump = .Start}, true, ""
		case "step-end":    return {kind = .Steps, steps = 1, jump = .End}, true, ""
		}
		return {}, false, ""
	case .Function:
		// Arguments: values separated by single commas.
		args := make([dynamic]css.Token, context.temp_allocator)
		want_value := true
		for a in c.args {
			switch {
			case a.kind == .Whitespace:
			case a.kind == .Comma:
				if want_value do return {}, false, fmt.tprintf("unexpected ',' in %s()", c.tok.text)
				want_value = true
			case !want_value:
				return {}, false, fmt.tprintf("%s() takes values separated by commas", c.tok.text)
			case:
				append(&args, a)
				want_value = false
			}
		}
		if want_value && len(args) > 0 do return {}, false, fmt.tprintf("%s() ends with a comma", c.tok.text)
		switch c.tok.text {
		case "cubic-bezier":
			if len(args) != 4 do return {}, false, "cubic-bezier() takes four numbers"
			p: [4]f32
			for a, k in args {
				if a.kind != .Number do return {}, false, fmt.tprintf("unexpected %s in cubic-bezier()", css.token_string(a))
				p[k] = clamp_length(f32(a.num))
			}
			if p[0] < 0 || p[0] > 1 || p[2] < 0 || p[2] > 1 do return {}, false, "cubic-bezier() x values must be between 0 and 1"
			return {kind = .Bezier, p = p}, true, ""
		case "steps":
			if len(args) < 1 || len(args) > 2 || args[0].kind != .Number || args[0].num != math.floor(args[0].num) || args[0].num < 1 {
				return {}, false, "steps() takes a whole number of steps, then optionally jump-start, jump-end, jump-none, jump-both, start or end"
			}
			t = {kind = .Steps, steps = i32(min(args[0].num, MAX_LENGTH))}
			if len(args) == 2 {
				if args[1].kind != .Ident do return {}, false, fmt.tprintf("unexpected %s in steps()", css.token_string(args[1]))
				switch args[1].text {
				case "jump-start", "start": t.jump = .Start
				case "jump-end", "end":     t.jump = .End
				case "jump-none":           t.jump = .None
				case "jump-both":           t.jump = .Both
				case:                       return {}, false, fmt.tprintf("unexpected %s in steps()", css.token_string(args[1]))
				}
			}
			if t.jump == .None && t.steps < 2 do return {}, false, "steps() with jump-none needs at least 2 steps"
			return t, true, ""
		}
		return {}, false, fmt.tprintf("unsupported easing function '%s()'", c.tok.text)
	}
	return {}, false, ""
}

// --- Running ---

// Eased progress for linear progress `x` in 0..1. `before` (CSS Easing's
// before flag): the time is short of `x` or going away from it, so a step
// exactly there is not taken yet.
@(private)
ease :: proc(t: Timing, x: f32, before := false) -> f32 {
	switch t.kind {
	case .Steps:
		n := t.steps
		at := x * f32(n)
		step := i32(math.floor(at))
		if before && f32(step) == at do step -= 1
		if t.jump == .Start || t.jump == .Both do step += 1
		jumps := n
		switch t.jump {
		case .None:       jumps = n - 1
		case .Both:       jumps = n + 1
		case .Start, .End:
		}
		step = clamp(step, 0, jumps)
		return f32(step) / f32(jumps)
	case .Bezier:
		x1, y1, x2, y2 := t.p[0], t.p[1], t.p[2], t.p[3]
		if x1 == y1 && x2 == y2 do return x // linear
		bez :: proc(a, b, u: f32) -> f32 {
			// One coordinate of the curve from (0,0) to (1,1) at parameter u.
			return 3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u
		}
		// Solve bez(x1, x2, u) = x by bisection (monotonic for x in 0..1).
		lo, hi: f32 = 0, 1
		u := x
		for _ in 0 ..< 24 {
			v := bez(x1, x2, u)
			if abs(v - x) < 1e-5 do break
			if v < x {
				lo = u
			} else {
				hi = u
			}
			u = (lo + hi) / 2
		}
		return bez(y1, y2, u)
	}
	return x
}

// The value of a running transition at clock `now`.
@(private)
transition_value :: proc(r: ^Running_Transition, from, to: [$N]f32, now: i64) -> [N]f32 {
	if now < r.start do return from // (at the start an easing can be past 0: step-start)
	if r.duration <= 0 || now >= r.start + r.duration do return to
	e := ease(r.timing, f32(now - r.start) / f32(r.duration))
	return from + (to - from) * e
}

// One of a transition's values, the first `N` floats of it.
@(private)
transition_end_value :: proc(r: ^Running_Transition, which: Transition_End_Value, $N: int) -> (v: [N]f32) {
	n := len(r.vals) / 3
	copy(v[:], r.vals[int(which) * n:][:n])
	return
}

@(private)
transition_vals :: proc(ui: ^UI, p: Prop, from, to, rasv: ^Anim_Vec) -> []f32 {
	n := ANIM_FLOATS if anim_wide(p) else 4
	for n > 4 && from[n - 1] == 0 && to[n - 1] == 0 && rasv[n - 1] == 0 do n -= 1
	vals := make([]f32, 3 * n, ui.allocator)
	copy(vals, from[:n])
	copy(vals[n:], to[:n])
	copy(vals[2 * n:], rasv[:n])
	return vals
}

// A property's animatable value (one PROP_INFO marks .Animated). ok = false
// when it cannot interpolate (auto lengths).
@(private)
anim_get :: proc(ui: ^UI, s: ^Style, p: Prop) -> (v: Anim_Vec, kind: Anim_Kind, ok: bool) {
	pair :: proc(l: [2]Length) -> (v: Anim_Vec, kind: Anim_Kind, ok: bool) {
		v[0], v[1] = l[0].value, l[1].value
		kind.unit, kind.shape = .Px, u16(l[0].unit) | u16(l[1].unit) << 8
		return v, kind, l[0].unit != .Calc && l[1].unit != .Calc // an expression does not interpolate
	}
	if more, more_kind, more_ok, handled := anim_get_more(ui, s, p); handled do return more, more_kind, more_ok
	#partial switch p {
	case .Filter, .Backdrop_Filter:
		// Per function: its amount, offset, then its color premultiplied.
		// Lists interpolate when their functions match.
		f := style_filter(ui, s.filter if p == .Filter else s.backdrop_filter)
		kind.shape = u16(f.count)
		for op, k in f.ops[:f.count] {
			kind.ops |= u64(op.kind) << (4 * u64(k))
			a := f32(op.color[3]) / 255
			b := 8 * k
			v[b], v[b + 1], v[b + 2] = op.amount, op.offset.x, op.offset.y
			v[b + 3], v[b + 4], v[b + 5], v[b + 6] = f32(op.color[0]) / 255 * a, f32(op.color[1]) / 255 * a, f32(op.color[2]) / 255 * a, a
		}
		return v, kind, true
	case .Box_Shadow, .Text_Shadow:
		// Per shadow: x, y, blur, spread, then the color premultiplied.
		// Lists interpolate when their counts and inset flags match.
		list := style_shadows(ui, shadow_ref(s, p)^)
		kind.shape = u16(len(list))
		for sh, k in list {
			a := f32(sh.color[3]) / 255
			b := 8 * k
			v[b], v[b + 1], v[b + 2], v[b + 3] = sh.offset.x, sh.offset.y, sh.blur, sh.spread
			v[b + 4], v[b + 5], v[b + 6], v[b + 7] = f32(sh.color[0]) / 255 * a, f32(sh.color[1]) / 255 * a, f32(sh.color[2]) / 255 * a, a
			if sh.inset do kind.shape |= 1 << u16(8 + k)
		}
		return v, kind, true
	case .Transform:
		list := &style_transform(ui, s).list
		v, kind.ops = transform_anim(list)
		for op in list.ops[:list.count] do if op.units[0] == .Calc || op.units[1] == .Calc do return v, kind, false // an expression does not interpolate
		return v, kind, true
	case .Translate:
		return pair(style_transform(ui, s).translate)
	case .Transform_Origin:
		return pair(style_transform(ui, s).origin)
	case .Scale:
		sc := style_transform(ui, s).scale
		v[0], v[1] = sc.x, sc.y
		return v, {unit = .Px}, true
	case .Rotate:
		v[0] = style_transform(ui, s).rotate
		return v, {unit = .Px}, true
	case .Font_Variation_Settings:
		// Per axis: its tag as two 16-bit halves (equal in both lists, so they
		// interpolate to themselves), then its value. Lists interpolate when
		// their axes match.
		for set in variation_settings(ui, s.font_variations) {
			b := 3 * int(kind.shape)
			v[b], v[b + 1], v[b + 2] = f32(set.tag & 0xFFFF), f32(set.tag >> 16), set.value
			kind.ops = (kind.ops ~ u64(set.tag)) * 0x100000001b3
			kind.shape += 1
		}
		return v, kind, true
	}
	v4: [4]f32
	v4, kind.unit, ok = anim_get4(ui, s, p)
	v[0], v[1], v[2], v[3] = v4[0], v4[1], v4[2], v4[3]
	return
}

@(private)
anim_set :: proc(ui: ^UI, s: ^Style, p: Prop, v: Anim_Vec, kind: Anim_Kind) {
	unit :: proc(kind: Anim_Kind, axis: uint) -> Length_Unit {
		return Length_Unit((kind.shape >> (8 * axis)) & 0xff)
	}
	if anim_set_more(ui, s, p, v, kind) do return
	#partial switch p {
	case .Filter, .Backdrop_Filter:
		f := raster.Filters{count = u8(kind.shape)}
		for k in 0 ..< int(f.count) {
			b := 8 * k
			op := raster.Filter_Op{kind = raster.Filter_Kind((kind.ops >> (4 * u64(k))) & 15), offset = {v[b + 1], v[b + 2]}}
			op.amount = v[b] if op.kind == .Hue_Rotate else max(v[b], 0)
			if a := clamp(v[b + 6], 0, 1); a > 0 {
				for ch in 0 ..< 3 do op.color[ch] = u8(clamp(v[b + 3 + ch] / a, 0, 1) * 255 + 0.5)
				op.color[3] = u8(a * 255 + 0.5)
			}
			f.ops[k] = op
		}
		ref := intern_filters(ui, f)
		if p == .Filter do s.filter = ref
		else do s.backdrop_filter = ref
		return
	case .Box_Shadow, .Text_Shadow:
		ref := shadow_ref(s, p)
		list := ui.pools.shadows.items[ref^]
		list.count = u8(kind.shape & 0xff) // (a padded list is longer than the style's)
		for k in 0 ..< int(list.count) {
			b := 8 * k
			a := clamp(v[b + 7], 0, 1)
			c: Color
			if a > 0 {
				for ch in 0 ..< 3 do c[ch] = u8(clamp(v[b + ch + 4] / a, 0, 1) * 255 + 0.5)
				c[3] = u8(a * 255 + 0.5)
			}
			list.items[k] = Shadow{offset = {v[b], v[b + 1]}, blur = max(v[b + 2], 0), spread = v[b + 3], color = c, inset = kind.shape & (1 << u16(8 + k)) != 0}
		}
		ref^ = intern_shadows(ui, list)
		return
	case .Transform, .Translate, .Transform_Origin, .Scale, .Rotate:
		t := style_transform(ui, s)^
		#partial switch p {
		case .Transform:        t.list = transform_from_anim(v, kind.ops)
		case .Translate:        t.translate = {{v[0], unit(kind, 0)}, {v[1], unit(kind, 1)}}
		case .Transform_Origin: t.origin = {{v[0], unit(kind, 0)}, {v[1], unit(kind, 1)}}
		case .Scale:            t.scale = {v[0], v[1]}
		case:                   t.rotate = v[0]
		}
		s.transform = intern_transform(ui, t)
		return
	case .Font_Variation_Settings:
		list := Variation_List{count = u8(kind.shape)}
		for k in 0 ..< int(list.count) {
			b := 3 * k
			tag := u32(v[b]) | u32(v[b + 1]) << 16
			list.items[k] = {tag, math.round(v[b + 2] * VARIATION_STEP) / VARIATION_STEP}
		}
		s.font_variations = intern_variations(ui, list)
		return
	}
	anim_set4(ui, s, p, {v[0], v[1], v[2], v[3]}, kind.unit)
}

// The value of the properties that fit four floats: colors premultiplied
// 0..1, numbers and lengths in [0].
@(private)
anim_get4 :: proc(ui: ^UI, s: ^Style, p: Prop) -> (v: [4]f32, unit: Length_Unit, ok: bool) {
	color :: proc(c: Color) -> [4]f32 {
		a := f32(c[3]) / 255
		return {f32(c[0]) / 255 * a, f32(c[1]) / 255 * a, f32(c[2]) / 255 * a, a}
	}
	// A calc() expression that is one term, `px + pct%`, interpolates the
	// parts apart (with another such expression).
	length :: proc(ui: ^UI, l: Length) -> ([4]f32, Length_Unit, bool) {
		if l.unit == .Calc {
			px, pct, linear := calc_linear(ui, l)
			return {px, pct, 0, 0}, .Calc, linear
		}
		return {l.value, 0, 0, 0}, l.unit, l.unit != .Auto
	}
	num :: proc(x: f32) -> ([4]f32, Length_Unit, bool) {
		return {x, 0, 0, 0}, .Px, true
	}
	// A corner's radii, when both are in one unit (a zero length counts as px).
	corner :: proc(p: Length_Pair) -> ([4]f32, Length_Unit, bool) {
		ux := p[0].unit if p[0].unit != .Auto else .Px
		uy := p[1].unit if p[1].unit != .Auto else .Px
		return {p[0].value, p[1].value, 0, 0}, ux, ux == uy && ux != .Calc
	}
	#partial switch p {
	case .Background_Color:  return color(s.background), .Px, true
	case .Color:             return color(s.color), .Px, true
	case .Border_Top_Color:    return color(s.border_colors[0]), .Px, true
	case .Border_Right_Color:  return color(s.border_colors[1]), .Px, true
	case .Border_Bottom_Color: return color(s.border_colors[2]), .Px, true
	case .Border_Left_Color:   return color(s.border_colors[3]), .Px, true
	case .Caret_Color:       return color(s.caret_color), .Px, true
	case .Accent_Color:      return color(s.accent_color), .Px, true
	case .Outline_Color:     return color(s.outline_color), .Px, true
	case .Scrollbar_Thumb:   return color(s.scrollbar_thumb), .Px, true
	case .Scrollbar_Track:   return color(s.scrollbar_track), .Px, true
	case .Opacity:           return num(s.opacity)
	case .Flex_Grow:         return num(s.flex_grow)
	case .Flex_Shrink:       return num(s.flex_shrink)
	case .Font_Size:         return num(s.font_size)
	case .Font_Weight:       return num(f32(s.font_weight))
	case .Width:             return length(ui, s.width)
	case .Height:            return length(ui, s.height)
	case .Min_Width:         return length(ui, s.min_width)
	case .Min_Height:        return length(ui, s.min_height)
	case .Max_Width:         return length(ui, s.max_width)
	case .Max_Height:        return length(ui, s.max_height)
	case .Flex_Basis:        return length(ui, s.flex_basis)
	case .Line_Height:       return length(ui, s.line_height)
	case .Letter_Spacing:    return num(s.letter_spacing)
	case .Word_Spacing:      return num(s.word_spacing)
	case .Font_Stretch:      return num(s.font_stretch)
	case .Order:             return num(f32(s.order))
	case .Visibility:        return num(1 if s.visibility == .Visible else 0) // visible wins between (CSS)
	case .Z_Index:           return {f32(s.z_index), 0, 0, 0}, .Px, s.has_z // auto does not interpolate
	case .Text_Decoration_Color:     return color(s.decoration.color), .Px, true
	case .Text_Decoration_Thickness: return length(ui, s.decoration.thickness)
	case .Text_Indent:       return length(ui, s.text_indent)
	case .Tab_Size:          return {s.tab_size.value, 0, 0, 0}, s.tab_size.unit, true // a number of spaces (Auto) and a width do not mix
	// Computed paddings and margins: the px part and the percentage, which
	// interpolate apart (a mix of both, as calc() would).
	case .Padding_Top:       return {s.padding[0], s.padding_pct[0], 0, 0}, .Px, s.edge_calc[0] == 0
	case .Padding_Right:     return {s.padding[1], s.padding_pct[1], 0, 0}, .Px, s.edge_calc[1] == 0
	case .Padding_Bottom:    return {s.padding[2], s.padding_pct[2], 0, 0}, .Px, s.edge_calc[2] == 0
	case .Padding_Left:      return {s.padding[3], s.padding_pct[3], 0, 0}, .Px, s.edge_calc[3] == 0
	case .Margin_Top:        return {s.margin[0], s.margin_pct[0], 0, 0}, .Px, s.edge_calc[4] == 0 && !s.margin_auto[0]
	case .Margin_Right:      return {s.margin[1], s.margin_pct[1], 0, 0}, .Px, s.edge_calc[5] == 0 && !s.margin_auto[1]
	case .Margin_Bottom:     return {s.margin[2], s.margin_pct[2], 0, 0}, .Px, s.edge_calc[6] == 0 && !s.margin_auto[2]
	case .Margin_Left:       return {s.margin[3], s.margin_pct[3], 0, 0}, .Px, s.edge_calc[7] == 0 && !s.margin_auto[3]
	// A percentage gap (stored negated) interpolates only with another.
	// (A calc() gap interpolates when it is one `px + %` term, with another.)
	case .Row_Gap:           return gap_anim(ui, s, 0)
	case .Column_Gap:        return gap_anim(ui, s, 1)
	case .Border_Top_Width:  return num(s.border_width[0])
	case .Border_Right_Width: return num(s.border_width[1])
	case .Border_Bottom_Width: return num(s.border_width[2])
	case .Border_Left_Width: return num(s.border_width[3])
	case .Border_Top_Left_Radius:     return corner(style_radius(ui, s)[0])
	case .Border_Top_Right_Radius:    return corner(style_radius(ui, s)[1])
	case .Border_Bottom_Right_Radius: return corner(style_radius(ui, s)[2])
	case .Border_Bottom_Left_Radius:  return corner(style_radius(ui, s)[3])
	case .Outline_Width:     return num(s.outline_width)
	case .Outline_Offset:    return num(s.outline_offset)
	case .Top:               return length(ui, s.inset[0])
	case .Right:             return length(ui, s.inset[1])
	case .Bottom:            return length(ui, s.inset[2])
	case .Left:              return length(ui, s.inset[3])
	}
	when CHECKED do panic(fmt.tprintf("skald: '%s' is .Animated (PROP_INFO) but anim_get has no value for it", PROP_INFO[p].name))
	return {}, .Auto, false
}

// A gap's animatable value (`k`: 0 row, 1 column): its px, or its percentage
// (kind Percent), or the px and % parts of a one-term calc().
@(private)
gap_anim :: proc(ui: ^UI, s: ^Style, k: int) -> ([4]f32, Length_Unit, bool) {
	if c := s.edge_calc[8 + k]; c != 0 {
		px, pct, linear := calc_linear(ui, {f32(c), .Calc})
		return {px, pct, 0, 0}, .Calc, linear
	}
	g := s.gap[k]
	return {abs(g), 0, 0, 0}, .Percent if g < 0 else .Px, true
}

// Sets gap `k` to the animated value `v` (`nn`: its first float, not negative).
@(private)
set_gap :: proc(ui: ^UI, s: ^Style, k: int, v: [4]f32, nn: f32, unit: Length_Unit) {
	s.gap[k], s.edge_calc[8 + k] = -nn if unit == .Percent else nn, 0
	if unit != .Calc do return
	l := calc_from_linear(ui, v[0], v[1], true)
	switch l.unit {
	case .Percent: s.gap[k] = -l.value
	case .Calc:    s.gap[k], s.edge_calc[8 + k] = 0, u32(l.value)
	case .Px, .Auto, .Em, .Rem, .Vw, .Vh, .Vmin, .Vmax, .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax: s.gap[k] = l.value
	}
}

// The length an animated value `v` of `unit` makes: `x` of the unit, or a
// calc() expression of the interpolated `px + pct%`.
@(private)
anim_length :: proc(v: [4]f32, x: f32, unit: Length_Unit, nonneg: bool, ui: ^UI) -> Length {
	if unit == .Calc do return calc_from_linear(ui, v[0], v[1], nonneg)
	return {x, unit}
}

@(private)
anim_set4 :: proc(ui: ^UI, s: ^Style, p: Prop, v: [4]f32, unit: Length_Unit) {
	color :: proc(v: [4]f32) -> Color {
		a := clamp(v[3], 0, 1)
		if a <= 0 do return {}
		c: Color
		for k in 0 ..< 3 do c[k] = u8(clamp(v[k] / a, 0, 1) * 255 + 0.5)
		c[3] = u8(a * 255 + 0.5)
		return c
	}
	x := v[0]
	nn := max(x, 0) // an easing that overshoots must not take a size below zero
	#partial switch p {
	case .Background_Color:  s.background = color(v)
	case .Color:             s.color = color(v)
	case .Border_Top_Color:    s.border_colors[0] = color(v)
	case .Border_Right_Color:  s.border_colors[1] = color(v)
	case .Border_Bottom_Color: s.border_colors[2] = color(v)
	case .Border_Left_Color:   s.border_colors[3] = color(v)
	case .Caret_Color:       s.caret_color = color(v)
	case .Accent_Color:      s.accent_color = color(v)
	case .Outline_Color:     s.outline_color = color(v)
	case .Scrollbar_Thumb:   s.scrollbar_thumb = color(v)
	case .Scrollbar_Track:   s.scrollbar_track = color(v)
	case .Opacity:           s.opacity = clamp(x, 0, 1)
	case .Flex_Grow:         s.flex_grow = max(x, 0)
	case .Flex_Shrink:       s.flex_shrink = max(x, 0)
	case .Font_Size:         s.font_size = limit_font_size(x)
	case .Font_Weight:       s.font_weight = u16(clamp(math.round(x), 1, 1000))
	case .Width:             s.width = anim_length(v, nn, unit, true, ui)
	case .Height:            s.height = anim_length(v, nn, unit, true, ui)
	case .Min_Width:         s.min_width = anim_length(v, nn, unit, true, ui)
	case .Min_Height:        s.min_height = anim_length(v, nn, unit, true, ui)
	case .Max_Width:         s.max_width = anim_length(v, nn, unit, true, ui)
	case .Max_Height:        s.max_height = anim_length(v, nn, unit, true, ui)
	case .Flex_Basis:        s.flex_basis = anim_length(v, nn, unit, true, ui)
	case .Line_Height:       s.line_height = {nn, unit}
	case .Letter_Spacing:    s.letter_spacing = x
	case .Word_Spacing:      s.word_spacing = x
	case .Font_Stretch:      s.font_stretch = nn
	case .Visibility:        s.visibility = .Visible if x > 0 else .Hidden
	case .Order:             s.order = i32(math.floor(clamp(x, -1e6, 1e6) + 0.5)) // (a half rounds up, CSS Values)
	case .Z_Index:           s.z_index, s.has_z = i32(math.floor(f64(clamp(x, -2147483520, 2147483520)) + 0.5)), true
	case .Text_Decoration_Color:     s.decoration.color = color(v)
	case .Text_Decoration_Thickness: s.decoration.thickness = {nn, unit}
	case .Text_Indent:       s.text_indent = anim_length(v, x, unit, false, ui)
	case .Tab_Size:          s.tab_size = {nn, unit}
	case .Padding_Top:       s.padding[0], s.padding_pct[0], s.edge_calc[0] = nn, max(v[1], 0), 0
	case .Padding_Right:     s.padding[1], s.padding_pct[1], s.edge_calc[1] = nn, max(v[1], 0), 0
	case .Padding_Bottom:    s.padding[2], s.padding_pct[2], s.edge_calc[2] = nn, max(v[1], 0), 0
	case .Padding_Left:      s.padding[3], s.padding_pct[3], s.edge_calc[3] = nn, max(v[1], 0), 0
	case .Margin_Top:        s.margin[0], s.margin_pct[0], s.edge_calc[4] = x, v[1], 0
	case .Margin_Right:      s.margin[1], s.margin_pct[1], s.edge_calc[5] = x, v[1], 0
	case .Margin_Bottom:     s.margin[2], s.margin_pct[2], s.edge_calc[6] = x, v[1], 0
	case .Margin_Left:       s.margin[3], s.margin_pct[3], s.edge_calc[7] = x, v[1], 0
	case .Row_Gap:           set_gap(ui, s, 0, v, nn, unit)
	case .Column_Gap:        set_gap(ui, s, 1, v, nn, unit)
	case .Border_Top_Width:  s.border_width[0] = nn
	case .Border_Right_Width: s.border_width[1] = nn
	case .Border_Bottom_Width: s.border_width[2] = nn
	case .Border_Left_Width: s.border_width[3] = nn
	case .Border_Top_Left_Radius:     set_corner(ui, s, 0, {{max(x, 0), unit}, {max(v[1], 0), unit}})
	case .Border_Top_Right_Radius:    set_corner(ui, s, 1, {{max(x, 0), unit}, {max(v[1], 0), unit}})
	case .Border_Bottom_Right_Radius: set_corner(ui, s, 2, {{max(x, 0), unit}, {max(v[1], 0), unit}})
	case .Border_Bottom_Left_Radius:  set_corner(ui, s, 3, {{max(x, 0), unit}, {max(v[1], 0), unit}})
	case .Outline_Width:     s.outline_width = nn
	case .Outline_Offset:    s.outline_offset = x
	case .Top:               s.inset[0] = anim_length(v, x, unit, false, ui)
	case .Right:             s.inset[1] = anim_length(v, x, unit, false, ui)
	case .Bottom:            s.inset[2] = anim_length(v, x, unit, false, ui)
	case .Left:              s.inset[3] = anim_length(v, x, unit, false, ui)
	case:
		when CHECKED do panic(fmt.tprintf("skald: '%s' is .Animated (PROP_INFO) but anim_set cannot set it", PROP_INFO[p].name))
	}
}

// Duration, delay and easing `s` gives property `p`; ok = false when it does
// not transition (not listed, or no time at all).
@(private)
transition_for :: proc(ui: ^UI, s: ^Style, p: Prop) -> (duration, delay: i64, timing: Timing, ok: bool) {
	props := anim_props(ui, s.transition_property)
	k := -1
	logical := p // the logical property that sets `p` here, found when one is listed
	for set, idx in props {
		if prop_has(set, p) {
			k = idx // the last mention wins
			continue
		}
		if !lists_logical(set) do continue
		if logical == p do logical = physical_logical(p, s.writing_mode, s.text_dir)
		if logical != p && prop_has(set, logical) do k = idx
	}
	if k < 0 do return
	durations := anim_times(ui, s.transition_duration)
	delays := anim_times(ui, s.transition_delay)
	timings := anim_timings(ui, s.transition_timing)
	duration = durations[k % len(durations)]
	delay = delays[k % len(delays)]
	timing = timings[k % len(timings)]
	ok = duration + delay > 0 && duration >= 0
	return
}

// The properties that may transition as `s` lists them: every one
// `transition_for` has a time for, and maybe more.
@(private)
transition_props :: proc(ui: ^UI, s: ^Style) -> (listed: Prop_Set) {
	if s.transition_duration == 0 && s.transition_delay == 0 do return
	for set in anim_props(ui, s.transition_property) {
		if lists_logical(set) do return INTERPOLATES
		for bits, w in set.bits do listed.bits[w] |= bits & INTERPOLATES.bits[w]
	}
	return
}

@(private)
transition_key :: #force_inline proc(i: u32, p: Prop) -> u64 {
	return u64(i) << 16 | u64(p)
}

@(private)
find_transition :: proc(ui: ^UI, i: u32, p: Prop) -> int {
	if ui.nodes[i].transitions == 0 || !prop_has(node_ext(ui, i).transitioning, p) do return -1
	k, ok := ui.transition_at[transition_key(i, p)]
	return k if ok && ui.transitions[k].node.gen == ui.nodes[i].gen else -1
}

@(private)
add_transition :: proc(ui: ^UI, r: Running_Transition) {
	if ui.transitions == nil {
		ui.transitions = make([dynamic]Running_Transition, ui.allocator)
		ui.transition_at = make(map[u64]int, ui.allocator)
	}
	append(&ui.transitions, r)
	ui.transition_at[transition_key(r.node.index, r.prop)] = len(ui.transitions) - 1
	ui.nodes[r.node.index].transitions += 1
	prop_incl(&make_ext(ui, r.node.index).transitioning, r.prop)
}

// Ends transition `k` having run to its end: the app hears of it.
@(private)
end_transition :: proc(ui: ^UI, k: int) {
	r := ui.transitions[k]
	if is_valid(ui, r.node) do append(&ui.events, Event{kind = .Transition_End, node = r.node, prop = r.prop})
	drop_transition(ui, k)
}

@(private)
drop_transition :: proc(ui: ^UI, k: int) {
	r := &ui.transitions[k]
	if is_valid(ui, r.node) {
		ui.nodes[r.node.index].transitions -= 1
		prop_excl(&make_ext(ui, r.node.index).transitioning, r.prop)
	}
	// A removed node's slot, reused, can have one of its own under the key.
	key := transition_key(r.node.index, r.prop)
	if ui.transition_at[key] == k do delete_key(&ui.transition_at, key)
	delete(r.vals, ui.allocator)
	unordered_remove(&ui.transitions, k)
	if k == len(ui.transitions) do return
	moved := &ui.transitions[k]
	key = transition_key(moved.node.index, moved.prop)
	if ui.transition_at[key] == len(ui.transitions) do ui.transition_at[key] = k
}

// Starts, retargets, advances and ends the transitions of node `i`, whose
// freshly cascaded style is `s` (the target); `s` leaves with the values to
// show now. `hidden`: `display: none` hides the node (itself or an ancestor).
// `animating`: what its animations set in this pass. `tick`: only the clock
// moved, so only running ones change.
@(private)
transition_apply :: proc(ui: ^UI, i: u32, s: ^Style, hidden: Hidden_Above, animating: Prop_Set, tick: bool) {
	n := &ui.nodes[i]
	first := .Styled not_in n.marks
	n.marks += {.Styled}
	if n.transitions == 0 && (first || s.transition_duration == 0 && s.transition_delay == 0) do return
	if first || hidden.now || hidden.was {
		// No before-change style to start from (a node inside a display: none
		// subtree has no style, on the side that is hidden): nothing animates.
		if n.transitions > 0 do for p in ANIMATABLE do if k := find_transition(ui, i, p); k >= 0 do drop_transition(ui, k)
		return
	}
	old := n.style
	set := node_ext(ui, i).transitioning
	if !tick && !equal_styles(old, s) {
		listed := transition_props(ui, s)
		for bits, w in listed.bits do set.bits[w] |= bits
	}
	if set == {} do return
	now := clock_ms(ui)
	was_animated := node_ext(ui, i).animated
	color_moves := prop_has(animating, .Color) || prop_has(was_animated, .Color) || find_transition(ui, i, .Color) >= 0
	for word, w in set.bits do for bits := word; bits != 0; bits &= bits - 1 {
		p := Prop(64 * w + int(intrinsics.count_trailing_zeros(bits)))
		// An animation drives it (or did until this pass: what showed was the
		// animation's), or the size the user dragged the box to
		// (finish_style): no transition (it would fight them).
		if prop_has(animating, p) || prop_has(was_animated, p) || (n.resized != {} && resize_sets(ui, i, p)) {
			if k := find_transition(ui, i, p); k >= 0 do drop_transition(ui, k)
			continue
		}
		k := find_transition(ui, i, p)
		if k < 0 && holds_same(ui, p, old, s) do continue
		if k >= 0 && !anim_wide(p) {
			// The common case of the general one below, without its Anim_Vecs.
			r := &ui.transitions[k]
			to := transition_end_value(r, .To, 4)
			if v, unit, ok := anim_get4(ui, s, p); ok && unit == r.kind.unit && v == to {
				if now >= r.start + r.duration do end_transition(ui, k)
				else do anim_set4(ui, s, p, transition_value(r, transition_end_value(r, .From, 4), to, now), unit)
				continue
			}
		}
		target, kind, ok := anim_get(ui, s, p)
		prev: Anim_Vec
		prev_kind: Anim_Kind
		prev_ok: bool
		if k >= 0 {
			prev, prev_kind, prev_ok = transition_end_value(&ui.transitions[k], .To, ANIM_FLOATS), ui.transitions[k].kind, true
		} else if color_moves && follows_color(ui, p, old, s) {
			continue // what showed was the moving `color`, as what shows next will be
		} else {
			prev, prev_kind, prev_ok = anim_get(ui, old, p)
		}
		// A running transition over padded lists is compared with the target padded too.
		cmp, cmp_kind := target, kind
		prev_cmp, prev_cmp_kind := prev, prev_kind
		if ok && prev_ok && prev_kind != kind do pad_lists(p, &prev_cmp, &prev_cmp_kind, &cmp, &cmp_kind)
		if ok && prev_ok && anim_same(p, prev_cmp, prev_cmp_kind, cmp, cmp_kind) {
			if k < 0 do continue
			r := &ui.transitions[k]
			if now >= r.start + r.duration {
				end_transition(ui, k) // done: the target shows
			} else {
				anim_set(ui, s, p, transition_value(r, transition_end_value(r, .From, ANIM_FLOATS), prev, now), r.kind)
			}
			continue
		}
		// The target changed: from what shows now to the new target. (A
		// transition that ended in this very pass is done, not retargeted.)
		from, from_kind := prev, prev_kind
		running := k >= 0
		if k >= 0 {
			r := &ui.transitions[k]
			if now >= r.start + r.duration {
				append(&ui.events, Event{kind = .Transition_End, node = r.node, prop = p})
				running = false
			}
			from = transition_value(r, transition_end_value(r, .From, ANIM_FLOATS), prev, now)
		}
		// Back to what shows already (a change undone within its delay):
		// nothing to animate, nor a frame to wait for.
		if ok && prev_ok && anim_same(p, from, from_kind, target, kind) {
			if k >= 0 do drop_transition(ui, k)
			continue
		}
		duration, delay, timing, has := transition_for(ui, s, p)
		// Back to where the running transition started: it takes the part of
		// the duration it had covered (CSS Transitions, "reversing"), and its
		// delay (when negative) the same part.
		rasv, rsf := from, f32(1)
		if has && ok && prev_ok && running && from_kind == kind {
			old := &ui.transitions[k]
			if old.kind == kind && anim_same(p, transition_end_value(old, .Rasv, ANIM_FLOATS), old.kind, target, kind) {
				done := f32(1)
				if old.duration > 0 do done = clamp(f32(now - old.start) / f32(old.duration), 0, 1)
				rasv = prev
				rsf = clamp(abs(ease(old.timing, done) * old.rsf + (1 - old.rsf)), 0, 1)
				duration = i64(math.round(f32(duration) * rsf))
				if delay < 0 do delay = i64(math.round(f32(delay) * rsf))
			}
		}
		if has && ok && prev_ok && from_kind != kind {
			pad_lists(p, &from, &from_kind, &target, &kind)
			if from_kind == kind && anim_same(p, from, from_kind, target, kind) { // the padded lists show the same
				if k >= 0 do drop_transition(ui, k)
				continue
			}
		}
		if has && ok && prev_ok && from_kind != kind && p == .Transform {
			// Unlike transform lists interpolate in a common form.
			if a, b, ops, good := transform_unify(from, from_kind.ops, target, kind.ops); good {
				from, target = a, b
				from_kind.ops, kind.ops = ops, ops
			}
		}
		if !has || !ok || !prev_ok || from_kind != kind {
			if k >= 0 do drop_transition(ui, k)
			continue
		}
		r := Running_Transition{node = handle(ui, i), prop = p, kind = kind, vals = transition_vals(ui, p, &from, &target, &rasv), start = now + delay, duration = duration, timing = timing, rsf = rsf}
		if k >= 0 {
			delete(ui.transitions[k].vals, ui.allocator)
			ui.transitions[k] = r
		} else {
			add_transition(ui, r)
		}
		anim_set(ui, s, p, transition_value(&r, from, target, now), kind)
	}
	// A moving decoration color or thickness is in the decorations in effect.
	if s.decoration.lines != {} && n.transitions > 0 {
		parent: ^Style
		if n.parent != 0 do parent = ui.nodes[n.parent].style
		decorations_in_effect(ui, s, parent)
	}
}

// Whether property `p`'s animatable value takes more than `anim_get4` gives.
@(private)
anim_wide :: proc(p: Prop) -> bool {
	#partial switch p {
	case .Transform, .Translate, .Transform_Origin, .Scale, .Rotate, .Filter, .Backdrop_Filter, .Box_Shadow, .Text_Shadow,
	     .Font_Variation_Settings, .Object_Position, .Background_Position, .Background_Size, .Mask_Position, .Mask_Size,
	     .Clip_Path, .Aspect_Ratio, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset: return true
	}
	return false
}

// Whether property `p` has nothing to interpolate between two styles, as
// far as is cheap to tell: most of a style's properties (an Anim_Vec is half
// a KiB). False says nothing.
@(private)
holds_same :: proc(ui: ^UI, p: Prop, a, b: ^Style) -> bool {
	#partial switch p {
	case .Transform, .Translate, .Transform_Origin, .Scale, .Rotate: return a.transform == b.transform
	case .Filter:                  return a.filter == b.filter
	case .Backdrop_Filter:         return a.backdrop_filter == b.backdrop_filter
	case .Box_Shadow:              return a.shadows == b.shadows
	case .Text_Shadow:             return a.text_shadows == b.text_shadows
	case .Font_Variation_Settings: return a.font_variations == b.font_variations
	case .Object_Position:         return a.object_position == b.object_position
	case .Background_Position:     return a.bg_position == b.bg_position
	case .Background_Size:         return a.bg_size == b.bg_size
	case .Mask_Position:           return a.mask_position == b.mask_position
	case .Mask_Size:               return a.mask_size == b.mask_size
	case .Clip_Path:               return a.clip_path == b.clip_path
	case .Aspect_Ratio:            return a.aspect_ratio == b.aspect_ratio && a.aspect_auto == b.aspect_auto
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset: return a.border_image_sizes == b.border_image_sizes
	}
	va, ua, oka := anim_get4(ui, a, p)
	vb, ub, okb := anim_get4(ui, b, p)
	return !oka || !okb || (ua == ub && va == vb)
}

// Whether color property `p` is `currentcolor` in both styles, and so shows
// `color` alone.
@(private)
follows_color :: proc(ui: ^UI, p: Prop, a, b: ^Style) -> bool {
	both := a.current_colors & b.current_colors
	#partial switch p {
	case .Border_Top_Color:      return .Border_Top in both
	case .Border_Right_Color:    return .Border_Right in both
	case .Border_Bottom_Color:   return .Border_Bottom in both
	case .Border_Left_Color:     return .Border_Left in both
	case .Caret_Color:           return .Caret in both
	case .Outline_Color:         return .Outline in both
	case .Text_Decoration_Color: return .Decoration in both
	case .Text_Shadow:
		la, lb := ui.pools.shadows.items[a.text_shadows], ui.pools.shadows.items[b.text_shadows]
		for &sh, k in la.items do if sh.current && lb.items[k].current do sh.color = lb.items[k].color
		return la == lb
	}
	return false
}

// Whether the size the user resized node `i` to sets property `p`.
@(private)
resize_sets :: proc(ui: ^UI, i: u32, p: Prop) -> bool {
	r := ui.nodes[i].resized
	#partial switch p {
	case .Width:  return r.x > 0
	case .Height: return r.y > 0
	case .Flex_Basis, .Flex_Grow:
		parent := ui.nodes[i].parent
		if parent == 0 do return false
		ps := ui.nodes[parent].style
		return ps.display != .Grid && r[main_axis(ps)] > 0
	}
	return false
}

// Lists of different lengths interpolate (CSS): the shorter one is padded
// with neutral entries of the kinds the longer one has there (a transparent
// zero shadow with its `inset`; blur(0), brightness(1) ...), when the
// entries they share are alike (the same insets, the same filter functions);
// else they stay unlike. Pads `a` and `b` in place.
@(private)
pad_lists :: proc(p: Prop, a: ^Anim_Vec, ak: ^Anim_Kind, b: ^Anim_Vec, bk: ^Anim_Kind) {
	if anim_lists_prop(p) {
		repeat_lists(p, a, ak, b, bk)
		return
	}
	if p == .Clip_Path {
		unify_clip_units(ak, a, bk, b)
		return
	}
	shadows := p == .Box_Shadow || p == .Text_Shadow
	if !shadows && p != .Filter && p != .Backdrop_Filter do return
	na, nb := int(ak.shape & 0xff), int(bk.shape & 0xff)
	if na == nb do return
	short, long := min(na, nb), max(na, nb)
	if shadows {
		mask := u16(1 << u16(short)) - 1
		if (ak.shape >> 8) & mask != (bk.shape >> 8) & mask do return
	} else {
		mask := (u64(1) << u64(4 * short)) - 1
		if ak.ops & mask != bk.ops & mask do return
	}
	pad, pk, from := a, ak, bk
	if na > nb do pad, pk, from = b, bk, ak
	if !shadows {
		for k in short ..< long {
			kind := raster.Filter_Kind((from.ops >> (4 * u64(k))) & 15)
			#partial switch kind {
			case .Brightness, .Contrast, .Opacity, .Saturate: pad[8 * k] = 1
			}
		}
	}
	pk^ = from^
}

// Whether two animatable values show the same (so a running transition
// keeps going): equal, or for transforms equal in effect.
@(private)
anim_same :: proc(p: Prop, a: Anim_Vec, ak: Anim_Kind, b: Anim_Vec, bk: Anim_Kind) -> bool {
	if ak == bk do return a == b
	return p == .Transform && transform_same(a, ak.ops, b, bk.ops)
}

// Called by `update`: while transitions and animations run and the clock
// moved, the nodes whose values change get them advanced. The clock changes
// no selector match and no cascaded value, so such a node's style is its
// stored cascaded one (`ui.anim_base`) with its transitions and animations
// applied again (`tick_node`): no cascade, and its pseudo-elements and
// subtree keep their styles. Where that would not be what a restyle gives
// (`tick_restyles`) its subtree is restyled instead, as far as the clock
// reaches (`mark_restyle`), not the wider reach a class change gets. One
// still in its delay shows what it did, so it waits. Drops the ones of
// removed nodes.
@(private)
transition_tick :: proc(ui: ^UI) {
	if len(ui.transitions) == 0 && len(ui.animations) == 0 do return
	for k := len(ui.transitions) - 1; k >= 0; k -= 1 {
		if !is_valid(ui, ui.transitions[k].node) do drop_transition(ui, k)
	}
	for k := len(ui.animations) - 1; k >= 0; k -= 1 {
		if !is_valid(ui, ui.animations[k].node) do drop_animation(ui, k)
	}
	now := clock_ms(ui)
	if now == ui.anim_ms do return
	ui.anim_ms = now
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	// Per node: the properties its transitions and animations set, and
	// whether any of them moves now.
	Ticking :: struct {
		props: Prop_Set,
		moves: bool,
	}
	nodes := make(map[u32]Ticking, context.temp_allocator)
	order := make([dynamic]u32, context.temp_allocator) // as met: a map's order changes from run to run, and events follow it
	for &r in ui.transitions {
		_, t, new, _ := map_entry(&nodes, r.node.index)
		if new do append(&order, r.node.index)
		prop_incl(&t.props, r.prop)
		t.moves ||= r.start <= now
	}
	for &a in ui.animations {
		_, t, new, _ := map_entry(&nodes, a.node.index)
		if new do append(&order, a.node.index)
		if kf := find_keyframes(ui, a.name); kf != nil do for w in 0 ..< len(t.props.bits) do t.props.bits[w] |= kf.props.bits[w]
		t.moves ||= !a.settled && animation_wait_ms(ui, &a, now) == 0
	}
	// Every restyle is marked before any node takes the short way: one
	// inside a marked subtree is left to the restyle.
	fast := make([dynamic]u32, context.temp_allocator)
	for i in order {
		t := nodes[i]
		if !t.moves do continue
		if tick_restyles(ui, i, t.props, TICK_REACH) {
			mark_restyle(ui, i)
		} else {
			append(&fast, i)
		}
	}
	for i in fast do tick_node(ui, i)
}

// Whether a tick moving `props` (what node `i`'s transitions and
// animations set) must restyle its subtree rather than only advance its
// values (`tick_node`):
// - a whole-tree restyle is due (a sheet, vw units): the stored cascaded
//   style may be stale;
// - what moves reaches other nodes' styles (`reach`, TICK_REACH): its
//   pseudo-elements and children inherit it, or read it (PROP_INFO's
//   .Reaching: whether descendants are hidden (`display`), the text
//   decorations children continue (and `position`, which decides whether a
//   box continues its parent's), and what generated content counts and
//   shows);
// - a pseudo-element or child takes a non-inherited property from it with
//   `inherit` (recorded by the cascade, for any such property);
// - `display: none` hides it, where nothing runs (a restyle drops them).
@(private)
tick_restyles :: proc(ui: ^UI, i: u32, props, reach: Prop_Set) -> bool {
	if .Style in ui.dirty do return true
	for w in 0 ..< len(props.bits) do if props.bits[w] & reach.bits[w] != 0 do return true
	if .Pseudo_Inherits in ui.nodes[i].marks do return true
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if .Inherits in ui.nodes[c].marks do return true
	base, stored := ui.anim_base[i]
	if !stored || base.display == .None do return true
	for a := i; a != 0; a = ui.nodes[a].parent do if ui.nodes[a].style.display == .None do return true
	return false
}

// Advances the transitions and animations of node `i` at the clock on its
// stored cascaded style, as `style_subtree` would after cascading it; its
// parent's style is what it inherited. Nothing to do inside a subtree
// marked for restyling (it is restyled).
@(private)
tick_node :: proc(ui: ^UI, i: u32) {
	for a := i; a != 0; a = ui.nodes[a].parent do if .Restyle in ui.nodes[a].marks do return
	ps: ^Style
	if p := ui.nodes[i].parent; p != 0 do ps = ui.nodes[p].style
	finish_style(ui, i, &ui.anim_base[i], ps, {}, tick = true)
	ui.dirty += {.Paint}
}

// Real-time ms until the next frame transitions, animations and smooth
// scrolls need, -1 when none does or the clock is paused: one every refresh
// while something moves, and at its start for what is still in its delay
// (it shows what it did until then). Public for hosts with a loop of their
// own (`loop` and `wait` use it) and for tests of that scheduling.
// Internal: may change in any release.
anim_next_ms :: proc(ui: ^UI) -> i64 {
	if ui.main.clock.paused do return -1
	soonest :: proc(sooner, ms: i64) -> i64 {
		return ms if sooner < 0 || ms < sooner else sooner
	}
	now := clock_ms(ui)
	frame := frame_interval(ui)
	next: i64 = frame if len(ui.smooth) > 0 else -1
	if s := scroll_next_ms(ui, frame); s >= 0 do next = soonest(next, s)
	for c in ui.gpu_canvases do if gpu_canvas_runs(c) do next = soonest(next, frame)
	for &r in ui.transitions do if is_valid(ui, r.node) do next = soonest(next, r.start - now if r.start > now else frame)
	for &a in ui.animations {
		if a.settled || !is_valid(ui, a.node) do continue
		wait := animation_wait_ms(ui, &a, now)
		next = soonest(next, wait if wait > 0 else frame)
	}
	return next
}

// Clock ms until every running transition (and smooth scroll) has ended (0
// when none run).
@(private)
transitions_left_ms :: proc(ui: ^UI) -> i64 {
	now := clock_ms(ui)
	left := smooth_left_ms(ui)
	for &r in ui.transitions do if is_valid(ui, r.node) do left = max(left, r.start + r.duration - now)
	return left
}
