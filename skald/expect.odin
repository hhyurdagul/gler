package skald

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:time"

// The `expect` and `wait` commands: the same conditions, asserted now or
// waited for (docs/DRIVING.md).

@(private)
WAIT_TIMEOUT :: 5 * time.Second // `wait` without --timeout
@(private)
WAIT_TIMEOUT_MAX_S :: 3600

@(private)
Expectation :: struct {
	negate:  bool,              // --not
	count:   int,               // --count, -1 without
	state:   Maybe(Snap_State), // --state
	sel:     string,
	text:    Maybe(string),
	timeout: time.Duration,     // `wait` only
}

// The arguments of `expect`, or of `wait` (which also takes --timeout).
@(private)
parse_expectation :: proc(args: []string, waits: bool) -> (e: Expectation, err: string) {
	usage := "usage: wait [--timeout SECONDS] [--not] [--count N] [--state STATE] SEL [TEXT]" if waits else "usage: expect [--not] [--count N] [--state STATE] SEL [TEXT]"
	e = Expectation{count = -1, timeout = WAIT_TIMEOUT}
	rest := args
	for len(rest) > 0 && strings.has_prefix(rest[0], "--") {
		switch rest[0] {
		case "--not":
			e.negate, rest = true, rest[1:]
		case "--count":
			n: int
			ok: bool
			if len(rest) >= 2 do n, ok = strconv.parse_int(rest[1])
			if !ok || n < 0 do return e, fmt.tprintf("--count takes a number of nodes, 0 or more; %s", usage)
			e.count, rest = n, rest[2:]
		case "--state":
			if len(rest) < 2 do return e, usage
			s, ok := parse_state(rest[1])
			if !ok do return e, fmt.tprintf("unknown state '%s' (%s; also focused, hovered)", rest[1], states_text(~Snap_States{}))
			e.state, rest = s, rest[2:]
		case:
			if !waits || rest[0] != "--timeout" do return e, fmt.tprintf("unknown flag '%s'; %s", rest[0], usage)
			seconds: f64
			ok: bool
			if len(rest) >= 2 do seconds, ok = parse_finite(rest[1])
			if !ok || seconds <= 0 || seconds > WAIT_TIMEOUT_MAX_S do return e, fmt.tprintf("--timeout takes seconds, above 0 and at most %d; %s", WAIT_TIMEOUT_MAX_S, usage)
			e.timeout, rest = time.Duration(seconds * f64(time.Second)), rest[2:]
		}
	}
	if len(rest) < 1 || len(rest) > 2 do return e, usage
	e.sel = rest[0]
	if len(rest) == 2 do e.text = rest[1]
	if e.count >= 0 && (e.text != nil || e.state != nil) do return e, fmt.tprintf("--count takes the selector alone; %s", usage)
	return e, ""
}

// Whether `e` holds now: "" when it does, with the reply's fields written to
// `b`, else what was found instead (with `hint`, what a selector that
// matches nothing may have meant). `bad`: its selector is not one, so it
// never will.
@(private)
check_expectation :: proc(ui: ^UI, e: Expectation, b: ^strings.Builder, hint: bool) -> (unmet: string, bad: bool) {
	if e.count >= 0 {
		got, err := count_matches(ui, e.sel)
		if err != "" do return err, true
		if (got == e.count) == e.negate {
			if e.negate do return fmt.tprintf("'%s' matches %d node%s, expected anything else", e.sel, got, "" if got == 1 else "s"), false
			return fmt.tprintf("'%s' matches %d node%s, expected %d", e.sel, got, "" if got == 1 else "s", e.count), false
		}
		fmt.sbprintf(b, `,"frame":%d,"count":%d`, ui.frame, got)
		return "", false
	}
	node, found, err := find_match(ui, e.sel)
	if err != "" do return err, true
	if !found {
		if !e.negate do return no_match(ui, e.sel) if hint else "no match", false
		fmt.sbprintf(b, `,"frame":%d`, ui.frame)
		return "", false
	}
	i := node.index
	// The assertion is every condition given; --not turns it around.
	key := node_key(ui, i)
	failing := make([dynamic]string, context.temp_allocator) // conditions that do not hold
	passing := make([dynamic]string, context.temp_allocator) // conditions that do
	if st, has := e.state.?; has {
		states := node_states(ui, i, hidden(ui, i) && ui.nodes[i].style.visibility != .Hidden)
		if st in states {
			append(&passing, fmt.tprintf("%s is %s", key, SNAP_STATE_NAMES[st]))
		} else {
			append(&failing, fmt.tprintf("%s is not %s (states: %s)", key, SNAP_STATE_NAMES[st], states_text(states)))
		}
	}
	if want, has := e.text.?; has {
		got := ui.nodes[i].text
		if field_opts(ui, i).password do got = masked(ui, got) // what it shows
		if has_spans(ui, i) || is_rich(ui, i) do got = content_text(ui, i) // a paragraph's: its spans' too
		if i == ui.root do got = ui.config.title
		if got == want {
			append(&passing, fmt.tprintf("%s shows %q", key, got))
		} else {
			append(&failing, fmt.tprintf("%s shows %q, expected %q", key, got, want))
		}
	}
	holds := len(failing) == 0
	if e.negate && holds {
		if len(passing) == 0 do return fmt.tprintf("%s matches '%s', expected no match", key, e.sel), false
		return fmt.tprintf("expected not: %s", strings.join(passing[:], " and ", context.temp_allocator)), false
	}
	if !e.negate && !holds do return strings.join(failing[:], " and ", context.temp_allocator), false
	fmt.sbprintf(b, `,"frame":%d,"node":`, ui.frame)
	write_json_string(b, node_line(ui, i))
	return "", false
}

// A `wait` command whose condition does not hold yet. Unlike `Pending`
// replies it holds back only the commands of its own origin: another client
// can make happen what this one waits for.
@(private)
Waiting :: struct {
	ui:     ^UI, // the window it looks at
	origin: Origin,
	expect: Expectation, // its strings in `arena`
	before: []Snap_Node, // the tree when it began, for the reply's diff
	since:  time.Tick,
	arena:  ^mem.Dynamic_Arena,
}

@(private)
begin_waiting :: proc(ui: ^UI, origin: Origin, e: Expectation) {
	arena := new(mem.Dynamic_Arena, ui.allocator)
	mem.dynamic_arena_init(arena, ui.allocator, ui.allocator)
	keep := mem.dynamic_arena_allocator(arena)
	w := Waiting{ui = ui, origin = origin, expect = e, since = time.tick_now(), arena = arena}
	w.expect.sel = clone(e.sel, keep)
	if text, has := e.text.?; has do w.expect.text = clone(text, keep)
	w.before = snapshot_in(ui, keep)
	append(&ui.main.waiting, w)
}

@(private)
free_waiting :: proc(ui: ^UI, w: ^Waiting) {
	mem.dynamic_arena_destroy(w.arena)
	free(w.arena, ui.allocator)
}

// Whether `origin`'s next commands are held back by its `wait`.
@(private)
is_waiting :: proc(ui: ^UI, origin: Origin) -> bool {
	for w in ui.main.waiting do if w.origin == origin do return true
	return false
}

// Fails the `wait` commands that look at `ui`, a window that closes.
@(private)
waits_drop :: proc(ui: ^UI) {
	for k := len(ui.main.waiting) - 1; k >= 0; k -= 1 {
		w := ui.main.waiting[k]
		if w.ui != ui do continue
		ordered_remove(&ui.main.waiting, k)
		deliver(ui, w.origin, failed("the window '%s' closed", ui.config.name))
		free_waiting(ui, &w)
	}
}

// Replies to the `wait` commands whose condition holds now, whose time is up,
// or that the app's end cuts short.
@(private)
finish_waiting :: proc(main: ^UI) {
	for k := 0; k < len(main.waiting); {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		w := main.waiting[k]
		ui := w.ui
		b := strings.builder_make(context.temp_allocator)
		over := main.quit || time.tick_since(w.since) >= w.expect.timeout
		unmet, _ := check_expectation(ui, w.expect, &b, hint = over)
		if unmet != "" && !over {
			k += 1
			continue
		}
		reply := Reply{ok = unmet == ""}
		if reply.ok {
			strings.write_string(&b, `,"result":"met"`)
		} else {
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
			if main.quit {
				reply.error = fmt.tprintf("%s (the app quit)", unmet)
			} else {
				hint := "; the clock is paused: `clock step MS` fires timers and moves transitions" if ui.main.clock.paused && (len(ui.timers) > 0 || len(ui.transitions) > 0 || len(ui.animations) > 0) else ""
				reply.error = fmt.tprintf("%s (waited %v s%s)", unmet, time.duration_seconds(w.expect.timeout), hint)
			}
		}
		write_diff(ui, &b, w.before, snapshot_in(ui, context.temp_allocator))
		if reply.ok do reply.body = strings.to_string(b)
		else do reply.extra = strings.to_string(b)
		ordered_remove(&main.waiting, k)
		deliver(ui, w.origin, reply)
		free_waiting(ui, &w)
	}
}

// Real-time ms until the first `wait` runs out of time, -1 for none.
@(private)
waiting_next_ms :: proc(ui: ^UI) -> i64 {
	next: i64 = -1
	for w in ui.main.waiting {
		left := max(w.expect.timeout - time.tick_since(w.since), 0)
		ms := i64((left + time.Millisecond - 1) / time.Millisecond)
		if next < 0 || ms < next do next = ms
	}
	return next
}

// How long `ctl` gives the app to answer the command `line`: `timeout_ms`,
// and for a `wait` the time that command itself may take on top.
// Internal: may change in any release.
reply_timeout_ms :: proc(line: string, timeout_ms: int) -> int {
	_, command := split_window(line)
	words, werr := split_words(command)
	if werr != "" || len(words) == 0 || words[0] != "wait" do return timeout_ms
	e, err := parse_expectation(words[1:], true)
	if err != "" do return timeout_ms
	return timeout_ms + int(e.timeout / time.Millisecond)
}
