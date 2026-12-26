package gler

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import css "css"

// CSS animations: `@keyframes` blocks and the `animation-*` properties.
// An animation starts when its name appears in a node's `animation-name`
// (matched by position and name) and ends when it leaves or when
// `display: none` hides the node or an ancestor (it starts over when shown).
// Each style pass works out its progress from the UI clock (delay,
// iterations, direction, fill mode, play state), then each property its
// keyframes name gets the value between the two keyframes around that
// progress, eased by the starting keyframe's `animation-timing-function`
// (else the animation's).
// Missing 0% and 100% keyframes use the property's underlying value.
// Properties that interpolate (see transition.odin) do so like transitions;
// the others flip half way. Later animations in the list win; a property an
// animation drives does not transition. The app hears of iterations and ends
// (Animation_Iteration, Animation_End).

Anim_Direction :: enum u8 {
	Normal,
	Reverse,
	Alternate,
	Alternate_Reverse,
}

Fill_Mode :: enum u8 {
	None,
	Forwards,
	Backwards,
	Both,
}

Play_State :: enum u8 {
	Running,
	Paused,
}

// animation-iteration-count: infinite.
@(private)
INFINITE :: max(f32)

@(private)
ANIM_DIRECTION_OPTIONS := []Keyword_Option{{"normal", u8(Anim_Direction.Normal)}, {"reverse", u8(Anim_Direction.Reverse)}, {"alternate", u8(Anim_Direction.Alternate)}, {"alternate-reverse", u8(Anim_Direction.Alternate_Reverse)}}
@(private)
FILL_OPTIONS := []Keyword_Option{{"none", u8(Fill_Mode.None)}, {"forwards", u8(Fill_Mode.Forwards)}, {"backwards", u8(Fill_Mode.Backwards)}, {"both", u8(Fill_Mode.Both)}}
@(private)
PLAY_OPTIONS := []Keyword_Option{{"running", u8(Play_State.Running)}, {"paused", u8(Play_State.Paused)}}

// A compiled `@keyframes` block: one frame per offset, sorted (stable, so
// a later keyframe at the same offset wins).
@(private)
Compiled_Keyframes :: struct {
	name:     string,
	tracks:   []Keyframe_Track, // per property its frames set, in property order
	props:    Prop_Set, // the properties its frames set
	inherits: bool,     // some frame takes a non-inherited property from the parent (`inherit`)
}

// The keyframes of one property, by offset from 0 to 1 (a missing end is
// the underlying value).
@(private)
Keyframe_Track :: struct {
	prop:   Prop,
	points: []Track_Point,
}

@(private)
Track_Point :: struct {
	offset:     f32,
	value:      ^Value, // nil: the underlying value
	timing:     Timing,
	has_timing: bool,   // else the animation's timing function
}

@(private)
Compiled_Frame :: struct {
	offset:     f32,
	values:     []Prop_Value,
	timing:     Timing,
	has_timing: bool,
}

@(private)
Running_Animation :: struct {
	node:         Node,
	slot:         int,    // its place in the node's animation-name list
	name:         string, // owned by the anim list the node's style holds (animation_apply keeps it so)
	start:        i64,    // clock ms it began
	paused_at:    i64,    // clock ms it was paused, -1 while running
	paused_total: i64,
	settled:      bool, // paused or past its end: no frames needed
	ended:        bool, // its Animation_End was raised (rearmed when it runs again)
	iteration:    int,  // the iteration its last Animation_Iteration told of (0: the first)
}

// --- Lists ---

@(private)
list_at :: #force_inline proc(s: []$T, k: int) -> T {
	return s[k % len(s)]
}

@(private)
anim_names :: proc(ui: ^UI, ref: Anim_Ref) -> []string {
	@(static) none := [1]string{""}
	return ui.anim_lists[ref - 1].names if ref != 0 else none[:]
}

@(private)
anim_counts :: proc(ui: ^UI, ref: Anim_Ref) -> []f32 {
	@(static) one := [1]f32{1}
	return ui.anim_lists[ref - 1].counts if ref != 0 else one[:]
}

@(private)
anim_directions :: proc(ui: ^UI, ref: Anim_Ref) -> []Anim_Direction {
	@(static) normal := [1]Anim_Direction{.Normal}
	return ui.anim_lists[ref - 1].directions if ref != 0 else normal[:]
}

@(private)
anim_fills :: proc(ui: ^UI, ref: Anim_Ref) -> []Fill_Mode {
	@(static) none := [1]Fill_Mode{.None}
	return ui.anim_lists[ref - 1].fills if ref != 0 else none[:]
}

@(private)
anim_states :: proc(ui: ^UI, ref: Anim_Ref) -> []Play_State {
	@(static) running := [1]Play_State{.Running}
	return ui.anim_lists[ref - 1].states if ref != 0 else running[:]
}

// --- Parsing ---

// The `animation-*` longhands and the `animation` shorthand, comma-separated.
@(private)
parse_animation :: proc(ui: ^UI, name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	items, err := comma_items(comps, name)
	if err != "" do return err
	names := make([dynamic]string, context.temp_allocator)
	durations := make([dynamic]i64, context.temp_allocator)
	delays := make([dynamic]i64, context.temp_allocator)
	timings := make([dynamic]Timing, context.temp_allocator)
	counts := make([dynamic]f32, context.temp_allocator)
	dirs := make([dynamic]Anim_Direction, context.temp_allocator)
	fills := make([dynamic]Fill_Mode, context.temp_allocator)
	states := make([dynamic]Play_State, context.temp_allocator)
	one :: proc(item: []Component, name: string) -> (Component, string) {
		if len(item) != 1 do return {}, fmt.tprintf("'%s' takes one value per comma-separated item", name)
		return item[0], ""
	}
	for item in items {
		switch name {
		case "animation-name":
			c, e := one(item, name)
			if e != "" do return e
			n, ok := animation_name_of(c)
			if !ok do return fmt.tprintf("invalid value %s for '%s' (expected none or a @keyframes name)", css.token_string(c.tok), name)
			append(&names, n)
		case "animation-duration", "animation-delay":
			c, e := one(item, name)
			if e != "" do return e
			ms, terr := parse_time(c, name, name == "animation-delay")
			if terr != "" do return terr
			append(&durations if name == "animation-duration" else &delays, ms)
		case "animation-timing-function":
			c, e := one(item, name)
			if e != "" do return e
			tf, ok, terr := parse_timing(c)
			if terr != "" do return terr
			if !ok do return fmt.tprintf("invalid value %s for '%s' (expected an easing function)", css.token_string(c.tok), name)
			append(&timings, tf)
		case "animation-iteration-count":
			c, e := one(item, name)
			if e != "" do return e
			n, cerr := iteration_count(c, name)
			if cerr != "" do return cerr
			append(&counts, n)
		case "animation-direction", "animation-fill-mode", "animation-play-state":
			c, e := one(item, name)
			if e != "" do return e
			opts := ANIM_DIRECTION_OPTIONS if name == "animation-direction" else (FILL_OPTIONS if name == "animation-fill-mode" else PLAY_OPTIONS)
			v, kerr := parse_keyword(c, name, opts)
			if kerr != "" do return kerr
			k := u8(v.(Keyword))
			switch name {
			case "animation-direction":  append(&dirs, Anim_Direction(k))
			case "animation-fill-mode":  append(&fills, Fill_Mode(k))
			case "animation-play-state": append(&states, Play_State(k))
			}
		case "animation":
			// Any order. Keywords of the other longhands win over names.
			a_name := ""
			duration, delay: i64
			timing := EASE
			count: f32 = 1
			dir := Anim_Direction.Normal
			fill := Fill_Mode.None
			state := Play_State.Running
			have: bit_set[enum {Name, Duration, Delay, Timing, Count, Dir, Fill, State}]
			for c in item {
				if c.tok.kind == .Dimension {
					ms, terr := parse_time(c, name, true)
					if terr != "" do return terr
					if .Duration not_in have && ms >= 0 {
						duration, have = ms, have + {.Duration}
					} else if .Delay not_in have { // a negative time is no duration
						delay, have = ms, have + {.Delay}
					} else {
						return "'animation' takes at most two times (duration, then delay)"
					}
					continue
				}
				if c.tok.kind == .Number || (c.tok.kind == .Ident && c.tok.text == "infinite") {
					if .Count in have do return "'animation' takes one iteration count per item"
					n, cerr := iteration_count(c, name)
					if cerr != "" do return cerr
					count, have = n, have + {.Count}
					continue
				}
				if tf, ok, terr := parse_timing(c); terr != "" {
					return terr
				} else if ok {
					if .Timing in have do return "'animation' takes one easing function per item"
					timing, have = tf, have + {.Timing}
					continue
				}
				if c.tok.kind == .Ident {
					if v, ok := keyword_in(ANIM_DIRECTION_OPTIONS, c.tok.text); ok && .Dir not_in have {
						dir, have = Anim_Direction(v), have + {.Dir}
						continue
					}
					if v, ok := keyword_in(FILL_OPTIONS, c.tok.text); ok && .Fill not_in have {
						fill, have = Fill_Mode(v), have + {.Fill}
						continue
					}
					if v, ok := keyword_in(PLAY_OPTIONS, c.tok.text); ok && .State not_in have {
						state, have = Play_State(v), have + {.State}
						continue
					}
				}
				n, ok := animation_name_of(c)
				if !ok || .Name in have do return fmt.tprintf("unexpected %s in 'animation'", css.token_string(c.tok))
				a_name, have = n, have + {.Name}
			}
			append(&names, a_name)
			append(&durations, duration)
			append(&delays, delay)
			append(&timings, timing)
			append(&counts, count)
			append(&dirs, dir)
			append(&fills, fill)
			append(&states, state)
		}
	}
	list := Anim_List{names = names[:], times = durations[:], timings = timings[:], counts = counts[:], directions = dirs[:], fills = fills[:], states = states[:]}
	switch name {
	case "animation-name":            append(out, Prop_Value{.Animation_Name, new_anim_list(ui, {names = names[:]})})
	case "animation-duration":        append(out, Prop_Value{.Animation_Duration, new_anim_list(ui, {times = durations[:]})})
	case "animation-delay":           append(out, Prop_Value{.Animation_Delay, new_anim_list(ui, {times = delays[:]})})
	case "animation-timing-function": append(out, Prop_Value{.Animation_Timing_Function, new_anim_list(ui, {timings = timings[:]})})
	case "animation-iteration-count": append(out, Prop_Value{.Animation_Iteration_Count, new_anim_list(ui, {counts = counts[:]})})
	case "animation-direction":       append(out, Prop_Value{.Animation_Direction, new_anim_list(ui, {directions = dirs[:]})})
	case "animation-fill-mode":       append(out, Prop_Value{.Animation_Fill_Mode, new_anim_list(ui, {fills = fills[:]})})
	case "animation-play-state":      append(out, Prop_Value{.Animation_Play_State, new_anim_list(ui, {states = states[:]})})
	case "animation":
		append(out, Prop_Value{.Animation_Name, new_anim_list(ui, {names = list.names})})
		append(out, Prop_Value{.Animation_Duration, new_anim_list(ui, {times = list.times})})
		append(out, Prop_Value{.Animation_Delay, new_anim_list(ui, {times = delays[:]})})
		append(out, Prop_Value{.Animation_Timing_Function, new_anim_list(ui, {timings = list.timings})})
		append(out, Prop_Value{.Animation_Iteration_Count, new_anim_list(ui, {counts = list.counts})})
		append(out, Prop_Value{.Animation_Direction, new_anim_list(ui, {directions = list.directions})})
		append(out, Prop_Value{.Animation_Fill_Mode, new_anim_list(ui, {fills = list.fills})})
		append(out, Prop_Value{.Animation_Play_State, new_anim_list(ui, {states = list.states})})
	}
	return ""
}

// `none` ("") or a @keyframes name (identifier or string).
@(private)
animation_name_of :: proc(c: Component) -> (string, bool) {
	#partial switch c.tok.kind {
	case .String:
		return c.tok.text, true
	case .Ident:
		switch c.tok.text {
		case "none":                                return "", true
		case "initial", "inherit", "unset", "default": return "", false
		}
		return c.tok.text, true
	}
	return "", false
}

@(private)
iteration_count :: proc(c: Component, name: string) -> (f32, string) {
	if c.tok.kind == .Ident && c.tok.text == "infinite" do return INFINITE, ""
	return parse_number(c, name, 0, max(f32))
}

// --- Keyframes ---

// Compiles a sheet's @keyframes blocks; errors go to `errors`.
@(private)
compile_keyframes :: proc(ui: ^UI, sheet: ^Sheet, errors: ^[dynamic]Style_Error, alloc := context.allocator) -> []Compiled_Keyframes {
	out := make([dynamic]Compiled_Keyframes, context.temp_allocator)
	for &k in sheet.parsed.keyframes {
		frames := make([dynamic]Compiled_Frame, context.temp_allocator)
		for &f in k.frames {
			values := make([dynamic]Prop_Value, context.temp_allocator)
			timing := EASE
			has_timing := false
			for &d in f.decls {
				fail :: proc(errors: ^[dynamic]Style_Error, sheet: ^Sheet, d: ^css.Declaration, msg: string, alloc: runtime.Allocator) {
					append(errors, Style_Error{sheet.name, d.line, d.col, strings.clone(msg, alloc)})
				}
				if d.important do continue // CSS ignores !important in keyframes
				switch {
				case strings.has_prefix(d.name, "--"):
					fail(errors, sheet, &d, "custom properties cannot be set in @keyframes", alloc)
				case contains_var(d.value):
					fail(errors, sheet, &d, "var() is not supported in @keyframes", alloc)
				case has_light_dark(d.value):
					fail(errors, sheet, &d, "light-dark() is not supported in @keyframes", alloc)
				case d.name == "color-scheme":
					fail(errors, sheet, &d, "'color-scheme' is not supported in @keyframes", alloc)
				case d.name == "animation-timing-function":
					comps, cerr := descriptor_components(ui, d.value)
					tf: Timing
					ok := false
					if cerr == "" && len(comps) == 1 do tf, ok, _ = parse_timing(comps[0])
					if !ok {
						fail(errors, sheet, &d, "invalid 'animation-timing-function' in @keyframes (expected one easing function)", alloc)
					} else {
						timing, has_timing = tf, true
					}
				case strings.has_prefix(d.name, "animation") || strings.has_prefix(d.name, "transition"):
					fail(errors, sheet, &d, fmt.tprintf("'%s' has no effect in @keyframes", d.name), alloc)
				case:
					if err := parse_declaration(ui, d.name, d.value, &values); err != "" do fail(errors, sheet, &d, err, alloc)
				}
			}
			kept := clone_values(values[:], alloc)
			for off in f.offsets do append(&frames, Compiled_Frame{offset = off, values = kept, timing = timing, has_timing = has_timing})
		}
		sort_by(frames[:], proc(a, b: Compiled_Frame) -> bool { return a.offset < b.offset })
		ck := Compiled_Keyframes{name = k.name}
		for f in frames do for pv in f.values {
			prop_incl(&ck.props, pv.prop)
			if g, is_global := pv.value.(Global); is_global && g == .Inherit && .Inherited not_in PROP_INFO[pv.prop].flags do ck.inherits = true
		}
		tracks := make([dynamic]Keyframe_Track, context.temp_allocator)
		for p in Prop {
			if !prop_has(ck.props, p) do continue
			pts := make([dynamic]Track_Point, context.temp_allocator)
			for &f in frames {
				v: ^Value
				for &pv in f.values do if pv.prop == p do v = &pv.value
				if v == nil do continue
				pt := Track_Point{f.offset, v, f.timing, f.has_timing}
				if len(pts) > 0 && pts[len(pts) - 1].offset == f.offset {
					pts[len(pts) - 1] = pt // the later frame wins
				} else {
					append(&pts, pt)
				}
			}
			if pts[0].offset > 0 do inject_at(&pts, 0, Track_Point{offset = 0})
			if pts[len(pts) - 1].offset < 1 do append(&pts, Track_Point{offset = 1})
			append(&tracks, Keyframe_Track{p, slice.clone(pts[:], alloc)})
		}
		ck.tracks = slice.clone(tracks[:], alloc)
		append(&out, ck)
	}
	return slice.clone(out[:], alloc)
}

// The @keyframes block named `name`: the last one defined wins.
@(private)
find_keyframes :: proc(ui: ^UI, name: string) -> ^Compiled_Keyframes {
	#reverse for &sheet in ui.sheets {
		#reverse for &k in sheet.keyframes do if k.name == name do return &k
	}
	return nil
}

// --- Running ---

@(private)
find_animation :: proc(ui: ^UI, i: u32, slot: int) -> int {
	if ui.nodes[i].animations == 0 do return -1
	k, ok := ui.animation_at[{i, u32(slot)}]
	return k if ok && ui.animations[k].node.gen == ui.nodes[i].gen else -1
}

@(private)
drop_animation :: proc(ui: ^UI, k: int) {
	a := &ui.animations[k]
	if is_valid(ui, a.node) {
		n := &ui.nodes[a.node.index]
		n.animations -= 1
		if !a.settled do n.animating -= 1
	}
	// A removed node's slot, reused, can have one of its own under the key.
	key := [2]u32{a.node.index, u32(a.slot)}
	if ui.animation_at[key] == k do delete_key(&ui.animation_at, key)
	unordered_remove(&ui.animations, k)
	if k == len(ui.animations) do return
	key = {ui.animations[k].node.index, u32(ui.animations[k].slot)}
	if ui.animation_at[key] == len(ui.animations) do ui.animation_at[key] = k
}

// An event's copy of animation name `name`: the list that holds it can be
// swept before the app reads the event, which promises it while the UI is.
@(private = "file")
animation_event_name :: proc(ui: ^UI, name: string) -> string {
	if ui.animation_names == nil do ui.animation_names = make(map[string]bool, ui.allocator)
	kept, _, new, _ := map_entry(&ui.animation_names, name)
	if new do kept^ = clone(name, ui.allocator)
	return kept^
}

// Progress (0..1, direction applied) at `t` ms after the delay; active =
// false when the animation has no effect (no fill outside its run); ended
// once past its active duration; `before` as `ease` takes it: held at its
// first keyframe before it runs forwards, or at the last one of a reversed
// iteration. In f64: an endless animation that runs for
// weeks (2e9 ms) keeps its phase to the millisecond (f32 holds that many ms
// to the next 256).
@(private)
animation_progress :: proc(t: f64, duration: f32, count: f32, dir: Anim_Direction, fill: Fill_Mode) -> (progress: f32, active, ended, before: bool) {
	directed :: proc(local: f32, iter: f64, dir: Anim_Direction) -> f32 {
		odd := math.mod(iter, 2) == 1
		switch dir {
		case .Normal:            return local
		case .Reverse:           return 1 - local
		case .Alternate:         return 1 - local if odd else local
		case .Alternate_Reverse: return local if odd else 1 - local
		}
		return local
	}
	if t < 0 {
		if fill == .Backwards || fill == .Both do return directed(0, 0, dir), true, false, directed(0, 0, dir) == 0
		return 0, false, false, false
	}
	total := f64(INFINITE) if count == INFINITE else f64(duration) * f64(count)
	if t >= total {
		if fill != .Forwards && fill != .Both do return 0, false, true, false
		// Where the last iteration stopped.
		iter := math.floor(count)
		local := count - iter
		if local == 0 && count > 0 {
			iter -= 1
			local = 1
		}
		return directed(local, f64(iter), dir), true, true, directed(1, f64(iter), dir) == 0
	}
	d := f64(duration)
	iter := math.floor(t / d)
	local := f32((t - iter * d) / d)
	return directed(local, iter, dir), true, false, false
}

// Notes the properties node `i`'s animations set (Node_Ext.animated): a
// node without a Node_Ext gets one only when they set some.
@(private = "file")
set_animated :: proc(ui: ^UI, i: u32, set: Prop_Set) {
	if set == {} && ui.nodes[i].ext == 0 do return
	make_ext(ui, i).animated = set
}

// An animation with an effect now.
@(private)
Active_Animation :: struct {
	kf:       ^Compiled_Keyframes,
	progress: f32,
	before:   bool, // as `ease` takes it
	timing:   Timing,
}

// Advances node `i`'s animations (its cascaded style is `s`) at the clock:
// the ones with an effect, on the temp allocator, and the properties they
// set. `hidden`: `display: none` hides the node (itself or an ancestor),
// which ends every animation; they start over when it is shown.
@(private)
animations_advance :: proc(ui: ^UI, i: u32, s: ^Style, hidden: bool) -> (active: []Active_Animation, animated: Prop_Set) {
	if s.animation_name == 0 && ui.nodes[i].animations == 0 do return
	names := anim_names(ui, s.animation_name)
	for slot, left := 0, ui.nodes[i].animations; left > 0; slot += 1 {
		k := find_animation(ui, i, slot)
		if k < 0 do continue
		left -= 1
		// A hidden node ends every animation; a renamed slot ends its own.
		if hidden || slot >= len(names) || names[slot] != ui.animations[k].name do drop_animation(ui, k)
	}
	if hidden do return
	now := clock_ms(ui)
	list := make([dynamic]Active_Animation, 0, len(names), context.temp_allocator)
	for name, slot in names {
		if name == "" do continue
		kf := find_keyframes(ui, name)
		if kf == nil {
			// Its keyframes went (their sheet was removed or reloaded
			// without them): the animation ends, as an unknown name never
			// starts one, and starts over if they come back.
			if k := find_animation(ui, i, slot); k >= 0 do drop_animation(ui, k)
			continue
		}
		if kf.inherits do ui.nodes[i].marks += {.Inherits}
		k := find_animation(ui, i, slot)
		if k < 0 {
			if ui.animations == nil {
				ui.animations = make([dynamic]Running_Animation, ui.allocator)
				ui.animation_at = make(map[[2]u32]int, ui.allocator)
			}
			append(&ui.animations, Running_Animation{node = handle(ui, i), slot = slot, name = name, start = now, paused_at = -1})
			ui.nodes[i].animations += 1
			ui.nodes[i].animating += 1
			k = len(ui.animations) - 1
			ui.animation_at[{i, u32(slot)}] = k
		}
		a := &ui.animations[k]
		a.name = name // the list it was in may be swept (lists_sweep) while one with this name stays
		paused := list_at(anim_states(ui, s.animation_state), slot) == .Paused
		if paused && a.paused_at < 0 do a.paused_at = now
		if !paused && a.paused_at >= 0 {
			a.paused_total += now - a.paused_at
			a.paused_at = -1
		}
		elapsed := (a.paused_at if a.paused_at >= 0 else now) - a.start - a.paused_total
		duration := f32(list_at(anim_times(ui, s.animation_duration), slot))
		delay := f32(list_at(anim_times(ui, s.animation_delay), slot))
		count := list_at(anim_counts(ui, s.animation_count), slot)
		if duration <= 0 && count == INFINITE do count = 1 // an endless zero-length animation is over at once, at its end state
		progress, has_effect, ended, before := animation_progress(f64(elapsed) - f64(delay), max(duration, 0), count, list_at(anim_directions(ui, s.animation_direction), slot), list_at(anim_fills(ui, s.animation_fill), slot))
		// The app hears of each iteration after the first, and of the end.
		if !paused && !ended && elapsed >= i64(delay) && duration > 0 {
			if iter := int((f64(elapsed) - f64(delay)) / f64(duration)); iter > a.iteration {
				a.iteration = iter
				append(&ui.events, Event{kind = .Animation_Iteration, node = a.node, text = animation_event_name(ui, a.name), index = iter})
			}
		}
		if ended && !a.ended && !paused {
			a.ended = true
			append(&ui.events, Event{kind = .Animation_End, node = a.node, text = animation_event_name(ui, a.name)})
		} else if !ended {
			a.ended = false
		}
		settled := paused || ended
		if settled != a.settled {
			a.settled = settled
			if settled do ui.nodes[i].animating -= 1
			else do ui.nodes[i].animating += 1
		}
		if !has_effect do continue
		append(&list, Active_Animation{kf, progress, before, list_at(anim_timings(ui, s.animation_timing), slot)})
		for bits, word in kf.props.bits do animated.bits[word] |= bits
	}
	return list[:], animated
}

// Writes the values of node `i`'s animations (`animations_advance`) into
// `s`, its style with transitions applied; `parent` resolves `inherit`.
@(private)
animation_apply :: proc(ui: ^UI, i: u32, s: ^Style, parent: ^Style, active: []Active_Animation, animated: Prop_Set) {
	set_animated(ui, i, animated)
	for &a in active do apply_keyframes(ui, i, s, parent, &a)
	for p in ([]Prop{.Text_Decoration_Line, .Text_Decoration_Style, .Text_Decoration_Color, .Text_Decoration_Thickness}) do if prop_has(animated, p) {
		decorations_in_effect(ui, s, parent)
		break
	}
}

// Each property the keyframes of `active` name, at its progress, into `s`.
@(private)
apply_keyframes :: proc(ui: ^UI, i: u32, s: ^Style, parent: ^Style, active: ^Active_Animation) {
	interpolates := INTERPOLATES
	// Copies of the style each keyframe value is computed in, one for each
	// end: what one property leaves there, no other reads but for `color`
	// and `font-size`, put back below.
	sa, sb := s^, s^
	color, font_size := s.color, s.font_size
	initial := initial_style(ui.nodes[i].kind)
	// Keyframe values compute as the element's own: container units find
	// their containers from its parent up.
	cq_begin(ui, ui.nodes[i].parent)
	ui.units.cq_vertical = is_vertical(s.writing_mode)
	progress := active.progress
	for &tr in active.kf.tracks {
		p, pts := tr.prop, tr.points
		j := 0
		for j < len(pts) - 2 && pts[j + 1].offset <= progress do j += 1
		a, b := pts[j], pts[j + 1]
		local: f32 = 1
		if b.offset > a.offset do local = clamp((progress - a.offset) / (b.offset - a.offset), 0, 1)
		eased := ease(a.timing if a.has_timing else active.timing, local, active.before)
		if a.value != nil do apply_specified(ui, &sa, p, a.value, parent, &initial)
		if b.value != nil do apply_specified(ui, &sb, p, b.value, parent, &initial)
		defer {
			sa.color, sb.color = color, color
			sa.font_size, sb.font_size = font_size, font_size
		}
		if prop_has(interpolates, p) {
			va, ka, oka := anim_get(ui, &sa, p)
			vb, kb, okb := anim_get(ui, &sb, p)
			if oka && okb && ka != kb && p == .Transform {
				if x, y, ops, good := transform_unify(va, ka.ops, vb, kb.ops); good {
					va, vb = x, y
					ka.ops, kb.ops = ops, ops
				}
			}
			if oka && okb && ka != kb do pad_lists(p, &va, &ka, &vb, &kb)
			if oka && okb && ka == kb {
				copy_prop(ui, s, &sa, p) // shapes (shadow counts, insets) come along
				anim_set(ui, s, p, va + (vb - va) * eased, ka)
				continue
			}
		}
		from_b := eased >= 0.5
		// `none` shows only at its own end (CSS Display 4): a box that fades
		// out to it is there until then.
		if p == .Display && (sa.display == .None) != (sb.display == .None) do from_b = eased >= 1 if sb.display == .None else eased > 0
		copy_prop(ui, s, &sb if from_b else &sa, p)
	}
}

// Number of animations running (not paused or finished) on `node`.
animations_running :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	return int(ui.nodes[index_of(ui, node, loc)].animating)
}

// Clock ms until running animation `a` first changes what its node shows
// after `now`: the rest of its delay (it holds its first keyframe or has no
// effect until then), 0 once it moves.
@(private)
animation_wait_ms :: proc(ui: ^UI, a: ^Running_Animation, now: i64) -> i64 {
	delay := list_at(anim_times(ui, ui.nodes[a.node.index].style.animation_delay), a.slot)
	return max(delay - (now - a.start - a.paused_total), 0)
}

// Clock ms until every finite running animation has ended (0 when none).
// Endless ones do not count, so settling the clock always finishes.
@(private)
animations_left_ms :: proc(ui: ^UI) -> i64 {
	now := clock_ms(ui)
	left: i64
	for &a in ui.animations {
		if a.settled || !is_valid(ui, a.node) do continue
		s := ui.nodes[a.node.index].style
		count := list_at(anim_counts(ui, s.animation_count), a.slot)
		if count == INFINITE do continue
		end := a.start + a.paused_total + list_at(anim_times(ui, s.animation_delay), a.slot) + i64(math.ceil(f32(list_at(anim_times(ui, s.animation_duration), a.slot)) * count))
		left = max(left, end - now)
	}
	return left
}
