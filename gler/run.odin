package gler

import "base:runtime"
import "core:fmt"
import "core:strings"

// Commands from a file or a pipe (`APP run [FILE]`, Config.commands). Lines
// run in order inside `wait`; blank lines, lines starting with '#' and a
// leading byte order mark are skipped. Each command runs after the previous
// one's reply; input commands wait until the app handled their events.

// What some editors write at the start of a UTF-8 file.
@(private)
BYTE_ORDER_MARK :: "\uFEFF"

@(private)
Run :: struct {
	active:      bool,
	waiting:     bool,
	failed:      bool,
	name:        string,
	source:      string,
	pos:         int,
	line_no:     int,
	current:     string,
	message:     string, // the failure, when failed
	commands:    int,
	screenshots: int,
}

// "" when the commands file (if any) succeeded or is still running, else why it failed.
run_failure :: proc(ui: ^UI) -> string {
	return ui.main.run.message
}

@(private)
run_begin :: proc(ui: ^UI) {
	ui.main.run = Run {
		active = true,
		name   = ui.config.commands_name if ui.config.commands_name != "" else "commands",
		source = strings.trim_prefix(ui.config.commands, BYTE_ORDER_MARK),
	}
}

// Runs file commands until one must wait for the app. Returns true when the
// app has events to handle. The app stops when the file ends, a command
// fails or `quit` runs: the lines after a `quit` never run.
@(private)
run_step :: proc(ui: ^UI) -> bool {
	r := &ui.main.run
	for r.active && !r.waiting && !any_pending(ui) && !ui.quit {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // a long file's replies are printed one by one, not kept
		line, ok := run_next_line(r)
		if !ok {
			run_finish(ui)
			return false
		}
		r.commands += 1
		reply, deferred := execute(ui, line, FROM_FILE)
		if deferred {
			r.waiting = true
		} else {
			run_reply(ui, reply)
		}
		if r.active && ui.quit && !r.waiting do run_finish(ui) // `quit`
		if any_events(ui) do return true
	}
	return false
}

// `Config.quiet` is for the app's own runs: who asked for `APP run` reads what
// it says.
@(private)
run_is_quiet :: proc(ui: ^UI) -> bool {
	return ui.config.quiet && !ui.main.exit_on_failure
}

// The commands are over (the file ended or `quit` ran): the app stops.
@(private)
run_finish :: proc(ui: ^UI) {
	r := &ui.main.run
	r.active = false
	ui.quit = true
	if !run_is_quiet(ui) {
		fmt.eprintfln("gler: %s: %d commands, %d screenshots in %s", r.name, r.commands, r.screenshots, absolute(out_dir(ui)))
	}
}

// The app ends. When it did so by itself with commands left, the run failed:
// what they were to do or check did not happen. (`window close` asks for the
// end as `quit` does.)
@(private)
run_ended :: proc(ui: ^UI) {
	r := &ui.main.run
	if !r.active || !ui.quit do return
	after := r.current
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	line, more := run_next_line(r)
	name, command := split_window(after)
	words, _ := split_words(command if name == "" || name == ui.config.name else "")
	if !more || (len(words) == 2 && words[0] == "window" && words[1] == "close") {
		run_finish(ui)
		return
	}
	at, left := r.line_no, 1
	for _ in run_next_line(r) do left += 1
	r.line_no, r.current = at, line
	run_reply(ui, Reply{error = fmt.tprintf("not run, nor the %d after it: the app quit after '%s'", left - 1, after) if left > 1 else fmt.tprintf("not run: the app quit after '%s'", after)})
}

@(private)
run_ready :: proc(ui: ^UI) -> bool {
	return ui.main.run.active && !ui.main.run.waiting
}

// Every reply goes to stdout as one JSON line (unless `run_is_quiet`), so a pipe
// reads them like a socket client does; the first failure stops the run.
@(private)
run_reply :: proc(ui: ^UI, reply: Reply) {
	r := &ui.main.run
	r.waiting = false
	if !run_is_quiet(ui) {
		sys_stdout(format_reply(reply))
		sys_stdout("\n")
	}
	if reply.ok do return
	r.failed = true
	r.active = false
	r.message = fmt.aprintf("%s:%d: %s: %s", r.name, r.line_no, r.current, reply.error, allocator = ui.allocator)
	ui.quit = true
	if !run_is_quiet(ui) do fmt.eprintfln("gler: %s", r.message)
}

@(private)
run_next_line :: proc(r: ^Run) -> (string, bool) {
	for r.pos < len(r.source) {
		rest := r.source[r.pos:]
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		r.pos += len(line) + (0 if nl < 0 else 1)
		r.line_no += 1
		trimmed := strings.trim_space(line)
		if trimmed == "" || strings.has_prefix(trimmed, "#") do continue
		r.current = trimmed
		return trimmed, true
	}
	return "", false
}

// Says on stderr why `wait` returns false with no window and nothing to run.
@(private)
nothing_to_do_notice :: proc() {
	when GLER_TOOLING {
		program := program_name()
		fmt.eprintfln("gler: nothing to do: no window, no control socket and no commands (try `%s --headless` or `%s run FILE`)", program, program)
	} else {
		fmt.eprintln("gler: nothing to do: no window")
	}
}
