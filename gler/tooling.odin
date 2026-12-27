#+build !js
package gler

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// Every Gler app can be driven from the command line, with nothing else
// installed. `create` reads these options from os.args unless
// Config.ignore_args is set.

@(private)
OPTIONS_HELP :: "Gler " + VERSION + ` options (every Gler app accepts these):
  APP --headless [--size WxH] [--out DIR] [--control PATH]
                         no window; driven through its control socket (APP ctl)
                         until 'quit'. Cannot be combined with --no-control.
  APP run [FILE] [--size WxH] [--out DIR]
                         run the commands in FILE, or piped on stdin, without a
                         window, then exit (status 1 if one fails); screenshots
                         go to DIR (default screenshots/<file name>)
  APP [--no-control | --control PATH] [--gpu low|high|off] [--titlebar gler|system|none]
                         run the app with its window; it accepts commands on
                         its control socket unless --no-control; --gpu picks
                         the GPU: low = integrated (default), high = discrete,
                         off = none, draw on the CPU;
                         --titlebar: Gler's own bar (default), the system's
                         decorations, or none (tiling window managers)
  APP ctl [--pid N | --control PATH] [--timeout SECONDS] [--json] COMMAND...
                         send one command to the running app and print the reply;
                         gives up when the app takes longer than SECONDS (30)
  APP ctl [--pid N | --control PATH] [--timeout SECONDS] --file FILE
                         send FILE's commands one by one, stop at the first failure
  APP ctl list           running instances of APP and their sockets
  APP ctl help           this text and the command list
  APP help, --help, -h   this text and the command list, without running the app
Arguments after -- are the app's own, with every one of these; so are those
of a normal run that are not listed here. run and --headless come first.
Each app listens on <runtime dir>/gler/APP-PID.sock (without a runtime dir:
<tmp dir>/gler-UID/), readable and writable by your user only. ctl finds it: with one APP running no option is needed;
with several, pick one with --pid (ctl list shows them).
`

// The command line is parsed by pure procs that return a usage mistake as an
// error string. They are public for apps that read their own command line
// (`Config.ignore_args`) and for tests, which cannot set os.args.

// What the command line asks for, besides the Config fields it sets.
Tool_Action :: enum u8 {
	Start, // start the app: `mode` says how
	Ctl,   // `APP ctl ...`: `rest` holds the arguments after `ctl`
	Help,  // print the help and exit
}

@(private)
Tool_Parse :: struct {
	action: Tool_Action,
	mode:   Tool_Mode,
	file:   string,   // run: the commands file; "" = stdin
	app:    []string, // what is the app's own (app_args)
	rest:   []string, // ctl: its arguments
}

// Applies Gler's command-line options to `cfg`. `ctl` runs the client and
// exits the process, so does a usage error (status 2). Returns the app's own
// arguments too.
@(private)
apply_tool_args :: proc(cfg: ^Config) -> (Tool_Mode, []string) {
	args := os.args[1:] if len(os.args) > 1 else nil
	parsed, err := parse_tool_args(args, cfg)
	if err != "" do usage_exit(err)
	switch parsed.action {
	case .Ctl:
		os.exit(run_ctl(parsed.rest))
	case .Help:
		print_help()
		os.exit(0)
	case .Start:
	}

	#partial switch parsed.mode {
	case .Run:
		// FILE, or everything piped on stdin: `printf 'tree\nquit\n' | APP run`.
		data: []byte
		rerr: os.Error
		name := parsed.file
		if name != "" {
			data, rerr = os.read_entire_file(name, context.temp_allocator)
		} else {
			name = "stdin"
			data, rerr = os.read_entire_file(os.stdin, context.temp_allocator)
		}
		if rerr != nil {
			fmt.eprintfln("gler: cannot read %s: %v", name, rerr)
			os.exit(1)
		}
		cfg.commands = string(data)
		cfg.commands_name = name
		if cfg.out_dir == "" do cfg.out_dir = fmt.tprintf("screenshots/%s", os.stem(name))
	}
	return parsed.mode, parsed.app
}

// The value after the option at args[i]: it must exist and not look like
// another option. `what` names it in the error ("needs DIR").
@(private)
option_value :: proc(args: []string, i: int, what: string) -> (value: string, err: string) {
	if i + 1 >= len(args) || args[i + 1] == "" || strings.has_prefix(args[i + 1], "-") {
		return "", fmt.tprintf("%s needs %s", args[i], what)
	}
	return args[i + 1], ""
}

// Parses `args` (os.args without the program name), setting the options
// they carry in `cfg`. A user mistake comes back as `err`, never a panic.
// `parsed.app` is temp-allocated.
parse_tool_args :: proc(args: []string, cfg: ^Config) -> (parsed: Tool_Parse, err: string) {
	if len(args) == 0 do return {}, ""
	if args[0] == "ctl" do return {action = .Ctl, rest = args[1:]}, ""
	ours := args
	after: []string
	for a, k in args do if a == "--" {
		ours, after = args[:k], args[k + 1:]
		break
	}
	own := make([dynamic]string, context.temp_allocator)
	parsed, err = parse_gler_args(ours, cfg, &own)
	append(&own, ..after)
	parsed.app = own[:]
	return
}

// The arguments before `--`; those that are not Gler's go to `own`.
@(private)
parse_gler_args :: proc(args: []string, cfg: ^Config, own: ^[dynamic]string) -> (parsed: Tool_Parse, err: string) {
	if len(args) == 0 do return {}, ""

	switch args[0] {
	case "help", "--help", "-h":
		return {action = .Help}, ""
	case "--headless": parsed.mode = .Headless
	case "run":        parsed.mode = .Run
	case:
		// A normal run (with the window); only --control PATH, --no-control,
		// --gpu and --titlebar are ours. The options of the other ways to run
		// are a mistake here: the window would open.
		value: string
		saw_control, saw_no_control := false, false
		for i := 0; i < len(args); i += 1 {
			switch args[i] {
			case "--help", "-h":
				return {action = .Help}, ""
			case "--control":
				value, err = option_value(args, i, "a PATH (the socket is on by default; --no-control turns it off)")
				if err != "" do return {}, err
				cfg.control = value
				parsed.mode = .Control
				saw_control = true
				i += 1
			case "--no-control":
				cfg.no_control = true
				saw_no_control = true
			case "--gpu":
				next := args[i + 1] if i + 1 < len(args) else ""
				switch next {
				case "low":  cfg.gpu = .Low_Power
				case "high": cfg.gpu = .High_Performance
				case "off":  cfg.gpu = .Off
				case:        return {}, fmt.tprintf("--gpu needs 'low', 'high' or 'off', got '%s'", next)
				}
				i += 1
			case "--titlebar":
				next := args[i + 1] if i + 1 < len(args) else ""
				switch next {
				case "gler":  cfg.titlebar = .Gler
				case "system": cfg.titlebar = .System
				case "none":   cfg.titlebar = .None
				case:          return {}, fmt.tprintf("--titlebar needs 'gler', 'system' or 'none', got '%s'", next)
				}
				i += 1
			case "--headless":
				return {}, "--headless comes before every other argument (the app's own go after --)"
			case "--size", "--out":
				return {}, fmt.tprintf("%s goes with run or --headless, which come first (the app's own go after --)", args[i])
			case:
				if args[i] == "run" && len(own) == 0 do return {}, "run comes before every other argument (the app's own go after --)"
				append(own, args[i])
			}
		}
		if saw_control && saw_no_control do return {}, "--control PATH opens a control socket and --no-control turns it off: use one"
		return parsed, ""
	}

	value: string
	for i := 1; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "--help", "-h":
			return {action = .Help}, ""
		case "--out":
			value, err = option_value(args, i, "a DIR")
			if err != "" do return {}, err
			cfg.out_dir = value
			i += 1
		case "--control":
			if parsed.mode == .Run do return {}, "run reads commands from FILE or stdin; it has no control socket"
			value, err = option_value(args, i, "a PATH")
			if err != "" do return {}, err
			cfg.control = value
			i += 1
		case "--size":
			value, err = option_value(args, i, "WxH")
			if err != "" do return {}, err
			size, ok := parse_size(value)
			if !ok do return {}, fmt.tprintf("bad --size '%s' (expected WxH)", value)
			cfg.size = {f32(size.x), f32(size.y)}
			i += 1
		case "--no-control":
			if parsed.mode == .Headless do return {}, "--headless needs its control socket: it is the only way to drive a windowless app (use run FILE for commands without one)"
			return {}, "run has no control socket; --no-control is not needed"
		case:
			if parsed.mode == .Run && parsed.file == "" && !strings.has_prefix(a, "-") {
				parsed.file = a
			} else {
				return {}, fmt.tprintf("unexpected argument '%s' (the app's own go after --)", a)
			}
		}
	}
	if parsed.mode == .Headless do cfg.headless = true
	return parsed, ""
}

@(private)
usage_exit :: proc(msg: string) -> ! {
	fmt.eprintfln("gler: %s\n\n%s", msg, options_help())
	os.exit(2)
}

// OPTIONS_HELP with this program's name for APP.
@(private)
options_help :: proc() -> string {
	text, _ := strings.replace_all(OPTIONS_HELP, "APP", program_name(), context.temp_allocator)
	return text
}

@(private)
print_help :: proc() {
	fmt.print(options_help())
	fmt.print("\n", COMMANDS_HELP, sep = "")
}

@(private)
parse_size :: proc(s: string) -> ([2]int, bool) {
	x := strings.index_byte(s, 'x')
	if x < 0 do return {}, false
	w, ok1 := strconv.parse_int(s[:x], 10)
	h, ok2 := strconv.parse_int(s[x + 1:], 10)
	if !ok1 || !ok2 || w <= 0 || h <= 0 do return {}, false
	return {w, h}, true
}

// How long `ctl` waits for the app to accept a connection and to answer one
// command (--timeout).
@(private)
CTL_TIMEOUT_S :: 30

// What `APP ctl ...` asks for.
@(private)
Ctl_Args :: struct {
	path: string, // --control
	file: string, // --file
	pid:  int,    // --pid
	timeout: int, // --timeout: seconds per connect, send and reply; 0 = CTL_TIMEOUT_S
	raw:  bool,   // --json
	rest: []string, // COMMAND... (or list, help)
}

// Parses the arguments after `ctl`; a user mistake comes back as `err`.
// Internal: may change in any release.
parse_ctl_args :: proc(args: []string) -> (ctl: Ctl_Args, err: string) {
	value: string
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--control":
			value, err = option_value(args, i, "a PATH")
			if err != "" do return {}, err
			ctl.path = value
			i += 1
		case "--file":
			value, err = option_value(args, i, "a FILE")
			if err != "" do return {}, err
			ctl.file = value
			i += 1
		case "--pid":
			value, err = option_value(args, i, "a process id")
			if err != "" do return {}, err
			n, ok := strconv.parse_int(value, 10)
			if !ok || n <= 0 do return {}, fmt.tprintf("bad --pid '%s'", value)
			ctl.pid = n
			i += 1
		case "--timeout":
			value, err = option_value(args, i, "a number of seconds")
			if err != "" do return {}, err
			n, ok := strconv.parse_int(value, 10)
			if !ok || n <= 0 || n > 86400 do return {}, fmt.tprintf("bad --timeout '%s' (seconds, at least 1)", value)
			ctl.timeout = n
			i += 1
		case "--json":
			ctl.raw = true
		case:
			ctl.rest = args[i:]
			return finish_ctl_args(ctl)
		}
	}
	return finish_ctl_args(ctl)
}

@(private)
finish_ctl_args :: proc(ctl: Ctl_Args) -> (Ctl_Args, string) {
	if ctl.path != "" && ctl.pid != 0 do return {}, "--pid and --control both pick the app; use one"
	if ctl.file != "" && len(ctl.rest) > 0 do return {}, fmt.tprintf("--file sends FILE's commands; unexpected argument '%s'", ctl.rest[0])
	return ctl, ""
}

// `APP ctl ...`; returns the process exit status.
@(private)
run_ctl :: proc(args: []string) -> int {
	ctl, perr := parse_ctl_args(args)
	if perr != "" do usage_exit(perr)
	path, file, pid, raw, rest := ctl.path, ctl.file, ctl.pid, ctl.raw, ctl.rest
	timeout_ms := (ctl.timeout if ctl.timeout > 0 else CTL_TIMEOUT_S) * 1000
	if file == "" && (len(rest) == 0 || rest[0] == "help" || rest[0] == "--help" || rest[0] == "-h") {
		// A running app also knows the commands it added itself.
		if len(rest) > 0 && rest[0] == "help" {
			if p, _ := pick_instance(pid); path != "" || p != "" {
				if conn, err := connect_control(path if path != "" else p, timeout_ms); err == "" {
					defer disconnect(&conn)
					if reply, terr := round_trip(&conn, "help", timeout_ms); terr == "" {
						if !raw do fmt.print(options_help(), "\n", sep = "")
						return print_reply(reply, raw)
					}
				}
			}
		}
		print_help()
		return 0 if len(rest) > 0 else 2
	}
	if file == "" && rest[0] == "list" {
		instances, derr := find_instances()
		for inst in instances do fmt.printfln("%d  %s%s", inst.pid, inst.path, "  (not answering)" if inst.busy else "")
		if derr != "" do fmt.eprintfln("gler: %s", derr)
		if len(instances) == 0 do fmt.eprintfln("gler: no running %s with a control socket", program_name())
		return 0 if len(instances) > 0 else 1
	}
	if path == "" {
		p, msg := pick_instance(pid)
		if msg != "" {
			fmt.eprintfln("gler: %s", msg)
			return 1
		}
		path = p
	}
	conn, err := connect_control(path, timeout_ms)
	if err != "" {
		fmt.eprintfln("gler: %s", err)
		return 1
	}
	defer disconnect(&conn)

	if file != "" {
		data, rerr := os.read_entire_file(file, context.temp_allocator)
		if rerr != nil {
			fmt.eprintfln("gler: cannot read %s: %v", file, rerr)
			return 1
		}
		for line in strings.split_lines(strings.trim_prefix(string(data), BYTE_ORDER_MARK), context.temp_allocator) {
			trimmed := strings.trim_space(line)
			if trimmed == "" || strings.has_prefix(trimmed, "#") do continue
			reply, terr := round_trip(&conn, trimmed, reply_timeout_ms(trimmed, timeout_ms))
			if terr != "" {
				fmt.eprintfln("gler: %s", terr)
				return 1
			}
			if raw {
				fmt.println(reply) // --json: the replies alone, one per line
			} else {
				fmt.printfln("> %s", trimmed)
				fmt.println(shorten_reply(reply, 400))
			}
			if !strings.has_prefix(reply, `{"ok":true`) do return 1
		}
		return 0
	}

	line := command_line(rest)
	reply, terr := round_trip(&conn, line, reply_timeout_ms(line, timeout_ms))
	if terr != "" {
		fmt.eprintfln("gler: %s", terr)
		return 1
	}
	return print_reply(reply, raw)
}

// The socket of the running instance to talk to: the one with `pid`, or the
// only one running.
@(private)
pick_instance :: proc(pid: int) -> (path: string, msg: string) {
	program := program_name()
	instances, err := find_instances(pid) // with a pid, only that entry is probed
	if err != "" do return "", err
	if pid != 0 {
		for inst in instances do if inst.pid == pid do return inst.path, ""
		return "", fmt.tprintf("no running %s with pid %d has a control socket (ctl list shows them)", program, pid)
	}
	switch len(instances) {
	case 0:
		return "", fmt.tprintf("no running %s with a control socket (started with --no-control?)", program)
	case 1:
		return instances[0].path, ""
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%d instances of %s are running; pick one with --pid:", len(instances), program)
	for inst in instances do fmt.sbprintf(&b, "\n  %d  %s%s", inst.pid, inst.path, "  (not answering)" if inst.busy else "")
	return "", strings.to_string(b)
}

// `reply` cut to at most `max_bytes` bytes, never inside a character, with an
// ellipsis when something was cut.
// Internal: may change in any release.
shorten_reply :: proc(reply: string, max_bytes: int) -> string {
	if len(reply) <= max_bytes do return reply
	n := max_bytes
	for n > 0 && !utf8.rune_start(reply[n]) do n -= 1
	return strings.concatenate({reply[:n], "…"}, context.temp_allocator)
}

@(private = "file")
is_file :: proc(path: string) -> bool {
	_, _, ok := sys_stat(path)
	return ok
}

// Joins shell arguments into one command line, quoting arguments with spaces
// (`quote_arg`). tree, dump, explain and matches take the rest of the line as
// one text (a selector, a media query), unquoted. A command is one line: a
// line break in an argument is written as the escape `\n` (in quotes), or,
// in the text commands, as a space.
// Internal: may change in any release.
command_line :: proc(words: []string) -> string {
	write_word :: proc(b: ^strings.Builder, arg: string) {
		plain := arg != "" && strings.index_any(arg, " \t\"\n\r") < 0
		strings.write_string(b, arg if plain else quote_arg(arg))
	}
	b := strings.builder_make(context.temp_allocator)
	words := words
	if len(words) > 1 && strings.has_prefix(words[0], "@") { // the window it is for
		strings.write_string(&b, words[0])
		strings.write_byte(&b, ' ')
		words = words[1:]
	}
	write_word(&b, words[0])
	raw_rest := words[0] == "tree" || words[0] == "dump" || words[0] == "explain" || words[0] == "matches"
	for w, k in words[1:] {
		strings.write_byte(&b, ' ')
		arg := w
		// ctl may run in another directory than the app: send file paths absolute.
		if (words[0] == "css" && k == 1) || (words[0] == "clipboard" && k == 1 && words[1] == "image" && is_file(w)) || (words[0] == "record" && k == 0 && w != "stop") || (words[0] == "files" && w != "--cancel") do arg = absolute(w)
		if raw_rest {
			for ch in transmute([]u8)arg do strings.write_byte(&b, ' ' if ch == '\n' || ch == '\r' else ch)
		} else {
			write_word(&b, arg)
		}
	}
	return strings.to_string(b)
}

// Prints a reply readably (or raw with --json); returns the exit status.
@(private)
print_reply :: proc(reply: string, raw: bool) -> int {
	value, err := json.parse_string(reply, parse_integers = true, allocator = context.temp_allocator)
	obj, is_obj := value.(json.Object)
	if err != nil || !is_obj {
		fmt.eprintfln("gler: invalid reply: %s", reply)
		return 1
	}
	if !(obj["ok"].(json.Boolean) or_else false) {
		fmt.eprintfln("error: %s", obj["error"].(json.String) or_else reply)
		return 1
	}
	if raw {
		fmt.println(reply)
		return 0
	}
	switch {
	case "tree" in obj:
		fmt.print(obj["tree"].(json.String) or_else "")
	case "text" in obj:
		fmt.print(obj["text"].(json.String) or_else "")
	case "help" in obj:
		fmt.print(obj["help"].(json.String) or_else "")
	case "result" in obj:
		fmt.printfln("%s (frame %v)", obj["result"].(json.String) or_else "?", obj["frame"])
		if text, has := obj["reply"].(json.String); has do fmt.println(text)
		diff := obj["diff"].(json.Array) or_else nil
		for d in diff do fmt.println(" ", d.(json.String) or_else "")
		moved := obj["windows"].(json.Array) or_else nil
		for w in moved {
			name := w.(json.String) or_else ""
			fmt.printfln("  window @%s %s", name[1:], "opened" if name[:1] == "+" else "closed")
		}
		if len(diff) == 0 && len(moved) == 0 {
			// What the app was told and showed nothing for, if anything.
			fmt.println("  no visible change")
			events := obj["events"].(json.Array) or_else nil
			for e in events do fmt.println("  event:", e.(json.String) or_else "")
		}
	case "diff" in obj:
		for d in obj["diff"].(json.Array) or_else nil do fmt.println(d.(json.String) or_else "")
	case "node" in obj:
		fmt.println(obj["node"].(json.String) or_else "")
		if c, ok := obj["cursor"].(json.String); ok do fmt.printfln("cursor: %s", c)
	case "recording" in obj:
		path := obj["recording"].(json.String) or_else ""
		if obj["active"].(json.Boolean) or_else false {
			fmt.printfln("recording to %s (%v commands)", path, obj["commands"])
		} else {
			fmt.printfln("recorded %v commands to %s", obj["commands"], path)
		}
	case "clock" in obj:
		fmt.printfln("clock %v ms (%s)", obj["clock"], "paused" if obj["paused"].(json.Boolean) or_else false else "running")
	case "windows" in obj:
		for w in obj["windows"].(json.Array) or_else nil {
			wo := w.(json.Object) or_else nil
			size := wo["size"].(json.Array) or_else nil
			if len(size) == 2 do fmt.printfln("@%s \"%s\" %vx%v", wo["name"].(json.String) or_else "", wo["title"].(json.String) or_else "", size[0], size[1])
		}
	case "issues" in obj:
		fmt.println("no usability problems")
	case "png" in obj:
		fmt.printfln("%s\n%s", obj["png"].(json.String) or_else "", obj["layout"].(json.String) or_else "")
	case "errors" in obj:
		errs := obj["errors"].(json.Array) or_else nil
		for e in errs {
			eo := e.(json.Object) or_else nil
			fmt.printfln("%s:%v:%v: %s", eo["sheet"].(json.String) or_else "", eo["line"], eo["col"], eo["message"].(json.String) or_else "")
		}
		if len(errs) == 0 do fmt.println("no errors")
	case:
		fmt.println(reply)
	}
	return 0
}
