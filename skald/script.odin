package skald

import "core:fmt"
import "core:strings"

// Scripts: control commands played in order inside `wait`, one line each
// (blank lines and lines starting with '#' are skipped). Each command runs
// after the previous one's reply; input commands wait until the app handled
// their events. The app quits when the script ends or a command fails.

Script :: struct {
	active:   bool,
	waiting:  bool,
	failed:   bool,
	name:     string,
	source:   string,
	pos:      int,
	line_no:  int,
	current:  string,
	message:  string, // the failure, when failed
	commands: int,
	shots:    int,
}

// "" when the script (if any) succeeded or is still running, else why it failed.
script_failure :: proc(ui: ^UI) -> string {
	return ui.script.message
}

@(private)
script_begin :: proc(ui: ^UI) {
	ui.script = Script {
		active = true,
		name   = ui.config.script_name if ui.config.script_name != "" else "script",
		source = ui.config.script,
	}
}

// Runs script commands until one must wait for the app. Returns true when the
// app has events to handle.
@(private)
script_step :: proc(ui: ^UI) -> bool {
	s := &ui.script
	for s.active && !s.waiting && len(ui.pending) == 0 {
		line, ok := script_next_line(s)
		if !ok {
			s.active = false
			ui.quit = true
			if !ui.config.quiet {
				fmt.eprintfln("skald: %s: %d commands, %d shots in %s", s.name, s.commands, s.shots, absolute(out_dir(ui)))
			}
			return false
		}
		s.commands += 1
		reply, deferred := execute(ui, line, SCRIPT_ORIGIN)
		if deferred {
			s.waiting = true
		} else {
			script_reply(ui, reply)
		}
		if len(ui.events) > 0 do return true
	}
	return false
}

@(private)
script_ready :: proc(ui: ^UI) -> bool {
	return ui.script.active && !ui.script.waiting
}

@(private)
script_reply :: proc(ui: ^UI, reply: Reply) {
	s := &ui.script
	s.waiting = false
	if reply.ok do return
	s.failed = true
	s.active = false
	s.message = fmt.aprintf("%s:%d: %s: %s", s.name, s.line_no, s.current, reply.err, allocator = ui.allocator)
	ui.quit = true
	if !ui.config.quiet do fmt.eprintfln("skald: %s", s.message)
}

@(private)
script_next_line :: proc(s: ^Script) -> (string, bool) {
	for s.pos < len(s.source) {
		rest := s.source[s.pos:]
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		s.pos += len(line) + (0 if nl < 0 else 1)
		s.line_no += 1
		trimmed := strings.trim_space(line)
		if trimmed == "" || strings.has_prefix(trimmed, "#") do continue
		s.current = trimmed
		return trimmed, true
	}
	return "", false
}
