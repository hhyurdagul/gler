package skald

import "base:intrinsics"
import "core:fmt"
import "core:strings"

// Commands an app (or a widget) adds to the built-in ones, for what a UI has
// no button for or takes many steps: export a file, load a fixture, read the
// app's state. One arrives as an Action event, as a click on a button would;
// its reply goes out once the app handled it, with what changed.
//
//	sk.add_command(ui, "export", "PATH: write the document to PATH", Msg.Export)
//	...
//	case .Export:
//		args := sk.command_args(ev)
//		if len(args) != 1 do sk.fail_command(ui, "usage: export PATH")
//		else do sk.reply_command(ui, fmt.tprintf("%d bytes", export(app, args[0])))
//
// A build without tooling (-define:SKALD_TOOLING=false) has none: the calls
// stay and do nothing.

@(private)
App_Command :: struct {
	name, help: string, // ui.allocator
	action:     Action,
	owner:      Node, // {}: the app's
}

// Every built-in command (execute).
COMMAND_NAMES := [?]string {
	"blur", "check", "choose", "click", "clipboard", "clock", "css", "down", "drag", "drop", "dump", "errors", "expect", "explain", "files", "fill", "focus", "help", "hover", "key", "matches", "media", "move", "perf",
	"pick", "popover", "quit", "record", "screenshot", "scroll", "select", "selection", "size", "slide", "tree", "type", "up", "wait", "wheel", "window", "windows", "zoom",
}

// Adds the command `name` (one word, not a built-in's), which `help` lists
// as `name help`. Running it reports `msg` as an Action event with `data`,
// about `owner` (a widget's own command, gone with it) or no node. One the main
// window has works in every window (`@NAME ...`): the event is that window's.
add_command :: proc(ui: ^UI, name, help: string, msg: $T, data := 0, owner := Node{}, loc := #caller_location) where intrinsics.type_is_enum(T) {
	when SKALD_TOOLING do add_app_command(ui, App_Command{name, help, make_action(msg, data), owner}, loc)
}

// The words after a command's name, quotes taken off, in temp memory. `ev`
// is the Action event it arrived as.
command_args :: proc(ev: Event) -> []string {
	when SKALD_TOOLING {
		if ev.source != .Command do return nil
		words, _ := split_words(ev.text) // (split once already: it holds no error)
		return words
	} else {
		return nil
	}
}

// Puts `text` in the reply to the command the app is handling (`reply` in
// the JSON), instead of what was there.
reply_command :: proc(ui: ^UI, text: string) {
	when SKALD_TOOLING do if p := app_command_pending(ui); p != nil do p.reply = clone(text, arena_of(p))
}

// Makes the command the app is handling fail with `error`.
fail_command :: proc(ui: ^UI, error: string) {
	when SKALD_TOOLING do if p := app_command_pending(ui); p != nil do p.error = clone(error if error != "" else "the command failed", arena_of(p))
}

@(private)
add_app_command :: proc(ui: ^UI, c: App_Command, loc := #caller_location) {
	words, err := split_words(c.name)
	if err != "" || len(words) != 1 || words[0] != c.name do fmt.panicf("skald: a command's name is one word, not %q", c.name, loc = loc)
	for n in COMMAND_NAMES do if n == c.name do fmt.panicf("skald: '%s' is a built-in command", c.name, loc = loc)
	if app_command(ui, c.name) != nil do fmt.panicf("skald: the app has a command '%s' already", c.name, loc = loc)
	if ui.commands == nil do ui.commands = make([dynamic]App_Command, ui.allocator)
	for k := len(ui.commands) - 1; k >= 0; k -= 1 do if o := ui.commands[k].owner; o != {} && !is_valid(ui, o) {
		free_app_command(ui, ui.commands[k])
		ordered_remove(&ui.commands, k)
	}
	append(&ui.commands, App_Command{clone(c.name, ui.allocator), clone(c.help, ui.allocator), c.action, c.owner})
}

@(private)
free_app_command :: proc(ui: ^UI, c: App_Command) {
	delete(c.name, ui.allocator)
	delete(c.help, ui.allocator)
}

// The app's command `name`, nil when it has none (or its owner is gone).
@(private)
app_command :: proc(ui: ^UI, name: string) -> ^App_Command {
	for &c in ui.commands do if c.name == name && (c.owner == {} || is_valid(ui, c.owner)) do return &c
	return nil
}

// The command `name` for the window `ui`: its own, else the main window's,
// which is the app's.
@(private)
app_command_for :: proc(ui: ^UI, name: string) -> ^App_Command {
	if c := app_command(ui, name); c != nil do return c
	c := app_command(ui.main, name)
	return c if c != nil && c.owner == {} else nil
}

@(private)
app_command_pending :: proc(ui: ^UI) -> ^Pending {
	if len(ui.pending) == 0 || !ui.pending[0].app do return nil
	return &ui.pending[0]
}

// `COMMANDS_HELP` and what the app added that works in this window.
@(private)
write_help :: proc(b: ^strings.Builder, ui: ^UI) {
	strings.write_string(b, COMMANDS_HELP)
	first := true
	for w, k in ([2]^UI{ui, ui.main}) do if k == 0 || w != ui do for &c in w.commands {
		if app_command_for(ui, c.name) != &c do continue // (gone, or a widget's of the main window)
		if first do strings.write_string(b, "this app's own commands:\n")
		first = false
		fmt.sbprintf(b, "  %s %s\n", c.name, c.help)
	}
}

@(private)
unknown_command :: proc(ui: ^UI, name: string) -> string {
	near := Nearest{to = name}
	for n in COMMAND_NAMES do nearest_try(&near, n)
	for w in ([2]^UI{ui, ui.main}) do for &c in w.commands do if app_command_for(ui, c.name) == &c do nearest_try(&near, c.name)
	return fmt.tprintf("unknown command '%s'%s (send 'help' for the list)", name, nearest_hint(near, ""))
}
