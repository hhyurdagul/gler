package skald

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Every Skald app can be driven from the command line, with nothing else
// installed. `create` reads these options from os.args unless
// Config.ignore_args is set.

OPTIONS_HELP :: `Skald options (every Skald app accepts these):
  APP --headless [--size WxH] [--out DIR] [--control PATH]
                         no window; driven through its control socket (APP ctl)
                         until 'quit'. Cannot be combined with --no-control.
  APP run [FILE] [--size WxH] [--out DIR]
                         run the commands in FILE, or piped on stdin, without a
                         window, then exit (status 1 if one fails); screenshots
                         go to DIR (default screenshots/<file name>)
  APP [--no-control | --control PATH] [--gpu low|high] [--titlebar skald|system|none]
                         run the app with its window; it accepts commands on
                         its control socket unless --no-control; --gpu picks
                         the GPU: low = integrated (default), high = discrete;
                         --titlebar: Skald's own bar (default), the system's
                         decorations, or none (tiling window managers)
  APP ctl [--pid N | --control PATH] [--json] COMMAND...
                         send one command to the running app and print the reply
  APP ctl [--pid N | --control PATH] --file FILE
                         send FILE's commands one by one, stop at the first failure
  APP ctl list           running instances of APP and their sockets
  APP ctl help           this text and the command list
  APP help, --help, -h   this text and the command list, without running the app
Each app listens on <runtime dir>/skald/APP-PID.sock, readable and writable
by your user only. ctl finds it: with one APP running no option is needed;
with several, pick one with --pid (ctl list shows them).
`

@(private)
Tool_Mode :: enum u8 {
	None,
	Headless, // --headless: no window, socket on
	Run,
	Control,  // --control PATH on a normal run
}

// Applies Skald's command-line options to `cfg`. `ctl` runs the client and
// exits the process.
@(private)
apply_tool_args :: proc(cfg: ^Config) -> Tool_Mode {
	args := os.args[1:] if len(os.args) > 1 else nil
	if len(args) == 0 do return .None

	mode := Tool_Mode.None
	switch args[0] {
	case "ctl":
		os.exit(run_ctl(args[1:]))
	case "help", "--help", "-h":
		print_help()
		os.exit(0)
	case "--headless": mode = .Headless
	case "run":        mode = .Run
	case:
		// A normal run (with the window); only --control PATH, --no-control,
		// --gpu and --titlebar are ours.
		for a, i in args {
			next := args[i + 1] if i + 1 < len(args) else ""
			switch a {
			case "--help", "-h":
				print_help()
				os.exit(0)
			case "--control":
				if next == "" || strings.has_prefix(next, "-") do usage_exit("--control needs a PATH (the socket is on by default; --no-control turns it off)")
				cfg.control = next
				mode = .Control
			case "--no-control":
				cfg.no_control = true
			case "--gpu":
				switch next {
				case "low":  cfg.gpu = .Low_Power
				case "high": cfg.gpu = .High_Performance
				case:        usage_exit(fmt.tprintf("--gpu needs 'low' or 'high', got '%s'", next))
				}
			case "--titlebar":
				switch next {
				case "skald":  cfg.titlebar = .Skald
				case "system": cfg.titlebar = .System
				case "none":   cfg.titlebar = .None
				case:          usage_exit(fmt.tprintf("--titlebar needs 'skald', 'system' or 'none', got '%s'", next))
				}
			}
		}
		return mode
	}

	file := ""
	for i := 1; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "--help", "-h":
			print_help()
			os.exit(0)
		case "--out", "--size", "--control":
			i += 1
			switch a {
			case "--out":     cfg.out_dir = args[i]
			case "--control":
				if mode == .Run do usage_exit("run reads commands from FILE or stdin; it has no control socket")
				cfg.control = args[i]
			case "--size":
				size, ok := parse_size(args[i])
				if !ok do usage_exit(fmt.tprintf("bad --size '%s' (expected WxH)", args[i]))
				cfg.size = size
			}
		case "--no-control":
			if mode == .Headless do usage_exit("--headless needs its control socket: it is the only way to drive a windowless app (use run FILE for commands without one)")
			usage_exit("run has no control socket; --no-control is not needed")
		case:
			if mode == .Run && file == "" && !strings.has_prefix(a, "-") {
				file = a
			} else {
				usage_exit(fmt.tprintf("unexpected argument '%s'", a))
			}
		}
	}

	#partial switch mode {
	case .Headless:
		cfg.headless = true
	case .Run:
		// FILE, or everything piped on stdin: `printf 'tree\nquit\n' | APP run`.
		data: []byte
		err: os.Error
		name := file
		if file != "" {
			data, err = os.read_entire_file(file, context.temp_allocator)
		} else {
			name = "stdin"
			data, err = os.read_entire_file(os.stdin, context.temp_allocator)
		}
		if err != nil {
			fmt.eprintfln("skald: cannot read %s: %v", name, err)
			os.exit(1)
		}
		cfg.commands = string(data)
		cfg.commands_name = name
		if cfg.out_dir == "" do cfg.out_dir = fmt.tprintf("screenshots/%s", os.stem(name))
	}
	return mode
}

@(private)
usage_exit :: proc(msg: string) -> ! {
	fmt.eprintfln("skald: %s\n\n%s", msg, options_help())
	os.exit(2)
}

// OPTIONS_HELP with this program's name for APP.
@(private)
options_help :: proc() -> string {
	program := os.stem(os.args[0]) if len(os.args) > 0 else "APP"
	text, _ := strings.replace_all(OPTIONS_HELP, "APP", program, context.temp_allocator)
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
	w, ok1 := strconv.parse_int(s[:x])
	h, ok2 := strconv.parse_int(s[x + 1:])
	if !ok1 || !ok2 || w <= 0 || h <= 0 do return {}, false
	return {w, h}, true
}

// `APP ctl ...`; returns the process exit status.
@(private)
run_ctl :: proc(args: []string) -> int {
	path := ""
	file := ""
	pid := 0
	raw := false
	rest := args
	flags: for len(rest) > 0 {
		switch rest[0] {
		case "--control", "--file", "--pid":
			if len(rest) < 2 do usage_exit(fmt.tprintf("%s needs a value", rest[0]))
			switch rest[0] {
			case "--control": path = rest[1]
			case "--file":    file = rest[1]
			case "--pid":
				n, ok := strconv.parse_int(rest[1])
				if !ok || n <= 0 do usage_exit(fmt.tprintf("bad --pid '%s'", rest[1]))
				pid = n
			}
			rest = rest[2:]
		case "--json":
			raw = true
			rest = rest[1:]
		case:
			break flags
		}
	}
	if file == "" && (len(rest) == 0 || rest[0] == "help" || rest[0] == "--help" || rest[0] == "-h") {
		print_help()
		return 0 if len(rest) > 0 else 2
	}
	if file == "" && rest[0] == "list" {
		instances := find_instances()
		for inst in instances do fmt.printfln("%d  %s", inst.pid, inst.path)
		if len(instances) == 0 do fmt.eprintfln("skald: no running %s with a control socket", program_name())
		return 0 if len(instances) > 0 else 1
	}
	if path == "" {
		p, msg := pick_instance(pid)
		if msg != "" {
			fmt.eprintfln("skald: %s", msg)
			return 1
		}
		path = p
	}
	conn, err := connect_control(path)
	if err != "" {
		fmt.eprintfln("skald: %s", err)
		return 1
	}
	defer disconnect(&conn)

	if file != "" {
		data, rerr := os.read_entire_file(file, context.temp_allocator)
		if rerr != nil {
			fmt.eprintfln("skald: cannot read %s: %v", file, rerr)
			return 1
		}
		for line in strings.split_lines(string(data), context.temp_allocator) {
			trimmed := strings.trim_space(line)
			if trimmed == "" || strings.has_prefix(trimmed, "#") do continue
			reply, terr := round_trip(&conn, trimmed)
			if terr != "" {
				fmt.eprintfln("skald: %s", terr)
				return 1
			}
			fmt.printfln("> %s", trimmed)
			fmt.println(reply if len(reply) <= 400 else strings.concatenate({reply[:400], "…"}, context.temp_allocator))
			if !strings.has_prefix(reply, `{"ok":true`) do return 1
		}
		return 0
	}

	reply, terr := round_trip(&conn, command_line(rest))
	if terr != "" {
		fmt.eprintfln("skald: %s", terr)
		return 1
	}
	return print_reply(reply, raw)
}

// The socket of the running instance to talk to: the one with `pid`, or the
// only one running.
@(private)
pick_instance :: proc(pid: int) -> (path: string, msg: string) {
	program := program_name()
	instances := find_instances()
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
	for inst in instances do fmt.sbprintf(&b, "\n  %d  %s", inst.pid, inst.path)
	return "", strings.to_string(b)
}

// Joins shell arguments into one command line, quoting arguments with spaces.
// tree, dump and explain take the rest of the line as a selector, unquoted.
@(private)
command_line :: proc(words: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, words[0])
	raw_rest := words[0] == "tree" || words[0] == "dump" || words[0] == "explain"
	for w, k in words[1:] {
		strings.write_byte(&b, ' ')
		arg := w
		// ctl may run in another directory than the app: send file paths absolute.
		if (words[0] == "css" && k == 1) || (words[0] == "record" && k == 0 && w != "stop") do arg = absolute(w)
		if raw_rest || (w != "" && strings.index_any(w, " \t\"") < 0) {
			strings.write_string(&b, arg)
			continue
		}
		strings.write_byte(&b, '"')
		for ch in transmute([]u8)arg {
			switch ch {
			case '"', '\\': strings.write_byte(&b, '\\')
			}
			strings.write_byte(&b, ch)
		}
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b)
}

// Prints a reply readably (or raw with --json); returns the exit status.
@(private)
print_reply :: proc(reply: string, raw: bool) -> int {
	value, err := json.parse_string(reply, parse_integers = true, allocator = context.temp_allocator)
	obj, is_obj := value.(json.Object)
	if err != nil || !is_obj {
		fmt.eprintfln("skald: invalid reply: %s", reply)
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
		diff := obj["diff"].(json.Array) or_else nil
		for d in diff do fmt.println(" ", d.(json.String) or_else "")
		if len(diff) == 0 do fmt.println("  no visible change")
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
