package skald

import "core:fmt"
import "core:strings"

// Playbooks: commands run in order inside `wait`, one per line (blank lines
// and lines starting with '#' are skipped). Each command runs after the
// previous one's reply; input commands wait until the app handled their
// events. The app stops when the playbook ends or a command fails.

Playbook :: struct {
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
	snaps:    int,
}

// "" when the playbook (if any) succeeded or is still running, else why it failed.
playbook_failure :: proc(ui: ^UI) -> string {
	return ui.playbook.message
}

@(private)
playbook_begin :: proc(ui: ^UI) {
	ui.playbook = Playbook {
		active = true,
		name   = ui.config.playbook_name if ui.config.playbook_name != "" else "playbook",
		source = ui.config.playbook,
	}
}

// Runs playbook commands until one must wait for the app. Returns true when
// the app has events to handle.
@(private)
playbook_step :: proc(ui: ^UI) -> bool {
	pb := &ui.playbook
	for pb.active && !pb.waiting && len(ui.pending) == 0 {
		line, ok := playbook_next_line(pb)
		if !ok {
			pb.active = false
			ui.quit = true
			if !ui.config.quiet {
				fmt.eprintfln("skald: %s: %d commands, %d snaps in %s", pb.name, pb.commands, pb.snaps, absolute(out_dir(ui)))
			}
			return false
		}
		pb.commands += 1
		reply, deferred := execute(ui, line, PLAYBOOK_ORIGIN)
		if deferred {
			pb.waiting = true
		} else {
			playbook_reply(ui, reply)
		}
		if len(ui.events) > 0 do return true
	}
	return false
}

@(private)
playbook_ready :: proc(ui: ^UI) -> bool {
	return ui.playbook.active && !ui.playbook.waiting
}

@(private)
playbook_reply :: proc(ui: ^UI, reply: Reply) {
	pb := &ui.playbook
	pb.waiting = false
	if reply.ok do return
	pb.failed = true
	pb.active = false
	pb.message = fmt.aprintf("%s:%d: %s: %s", pb.name, pb.line_no, pb.current, reply.message, allocator = ui.allocator)
	ui.quit = true
	if !ui.config.quiet do fmt.eprintfln("skald: %s", pb.message)
}

@(private)
playbook_next_line :: proc(pb: ^Playbook) -> (string, bool) {
	for pb.pos < len(pb.source) {
		rest := pb.source[pb.pos:]
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		pb.pos += len(line) + (0 if nl < 0 else 1)
		pb.line_no += 1
		trimmed := strings.trim_space(line)
		if trimmed == "" || strings.has_prefix(trimmed, "#") do continue
		pb.current = trimmed
		return trimmed, true
	}
	return "", false
}
