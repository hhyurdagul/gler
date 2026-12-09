package skald

import "core:fmt"
import "core:os"
import "core:strings"

// Commands from a file (`APP run FILE`, Config.commands) or from stdin
// (`APP --headless`). File lines run in order inside `wait`; blank lines and
// lines starting with '#' are skipped. Each command runs after the previous
// one's reply; input commands wait until the app handled their events.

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
	return ui.run.message
}

@(private)
run_begin :: proc(ui: ^UI) {
	ui.run = Run {
		active = true,
		name   = ui.config.commands_name if ui.config.commands_name != "" else "commands",
		source = ui.config.commands,
	}
}

// Runs file commands until one must wait for the app. Returns true when the
// app has events to handle. The app stops when the file ends or a command fails.
@(private)
run_step :: proc(ui: ^UI) -> bool {
	r := &ui.run
	for r.active && !r.waiting && len(ui.pending) == 0 {
		line, ok := run_next_line(r)
		if !ok {
			r.active = false
			ui.quit = true
			if !ui.config.quiet {
				fmt.eprintfln("skald: %s: %d commands, %d screenshots in %s", r.name, r.commands, r.screenshots, absolute(out_dir(ui)))
			}
			return false
		}
		r.commands += 1
		reply, deferred := execute(ui, line, FROM_FILE)
		if deferred {
			r.waiting = true
		} else {
			run_reply(ui, reply)
		}
		if len(ui.events) > 0 do return true
	}
	return false
}

@(private)
run_ready :: proc(ui: ^UI) -> bool {
	return ui.run.active && !ui.run.waiting
}

@(private)
run_reply :: proc(ui: ^UI, reply: Reply) {
	r := &ui.run
	r.waiting = false
	if reply.ok do return
	r.failed = true
	r.active = false
	r.message = fmt.aprintf("%s:%d: %s: %s", r.name, r.line_no, r.current, reply.error, allocator = ui.allocator)
	ui.quit = true
	if !ui.config.quiet do fmt.eprintfln("skald: %s", r.message)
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

// Reads one command line from stdin (blocking) and runs it. Returns true when
// the app has events to handle. End of input stops the app.
@(private)
stdin_step :: proc(ui: ^UI) -> bool {
	for {
		if nl := strings.index_byte(string(ui.stdin_buf[:]), '\n'); nl >= 0 {
			line := strings.clone(string(ui.stdin_buf[:nl]), context.temp_allocator)
			remove_range(&ui.stdin_buf, 0, nl + 1)
			if strings.trim_space(line) == "" do continue
			reply, deferred := execute(ui, line, FROM_STDIN)
			if !deferred do stdin_reply(reply)
			return len(ui.events) > 0
		}
		buf: [4096]u8
		n, err := os.read(os.stdin, buf[:])
		if n <= 0 || err != nil {
			ui.quit = true
			return false
		}
		append(&ui.stdin_buf, ..buf[:n])
	}
}

@(private)
stdin_reply :: proc(reply: Reply) {
	os.write_string(os.stdout, format_reply(reply))
	os.write_string(os.stdout, "\n")
}
