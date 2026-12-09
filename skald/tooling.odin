package skald

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Every Skald app binary is its own control client and headless runner:
// `APP serve`, `APP shot SCRIPT`, `APP ctl COMMAND...` and `APP --control EP`.
// `create` reads these from os.args unless Config.ignore_args is set.

TOOL_USAGE :: `Skald tooling (every Skald app accepts these):
  APP --control EP                run the app with a control endpoint at EP (socket path)
  APP serve [--control EP] [--out DIR] [--size WxH]
                                  run headless with a control endpoint until 'quit'
  APP shot SCRIPT [--out DIR] [--size WxH]
                                  play SCRIPT headless; shots go to DIR (default shots/<script>)
  APP ctl [--control EP] [--json] COMMAND...
                                  send one command to the running app and print the reply
  APP ctl [--control EP] --file SCRIPT
                                  send a script's commands one by one, stop at the first failure
  APP ctl help                    this text and the command list
EP defaults to <runtime dir>/skald/APP.sock for serve and ctl.
`

@(private)
Tool_Mode :: enum u8 {
	None,
	Control, // --control EP on a normal run
	Serve,
	Shot,
}

// Applies tooling arguments to `cfg`. `ctl` runs the client and exits the
// process; the other modes tell `create` how strict to be about failures.
@(private)
apply_tool_args :: proc(cfg: ^Config) -> Tool_Mode {
	args := os.args[1:] if len(os.args) > 1 else nil
	if len(args) == 0 do return .None

	switch args[0] {
	case "ctl":
		os.exit(run_ctl(args[1:]))

	case "serve", "shot":
		mode := args[0]
		script_path := ""
		for i := 1; i < len(args); i += 1 {
			a := args[i]
			switch a {
			case "--control", "--out", "--size":
				if i + 1 >= len(args) do usage_exit(fmt.tprintf("%s needs a value", a))
				i += 1
				v := args[i]
				switch a {
				case "--control": cfg.control = v
				case "--out":     cfg.out_dir = v
				case "--size":
					size, ok := parse_size(v)
					if !ok do usage_exit(fmt.tprintf("bad --size '%s' (expected WxH)", v))
					cfg.size = size
				}
			case:
				if mode == "shot" && script_path == "" && !strings.has_prefix(a, "-") {
					script_path = a
				} else {
					usage_exit(fmt.tprintf("unexpected argument '%s'", a))
				}
			}
		}
		if mode == "serve" {
			if cfg.control == "" do cfg.control = default_endpoint()
			return .Serve
		}
		if script_path == "" do usage_exit("shot needs a SCRIPT file")
		data, err := os.read_entire_file(script_path, context.temp_allocator)
		if err != nil {
			fmt.eprintfln("skald: cannot read %s: %v", script_path, err)
			os.exit(1)
		}
		cfg.script = string(data)
		cfg.script_name = script_path
		if cfg.out_dir == "" do cfg.out_dir = fmt.tprintf("shots/%s", os.stem(script_path))
		return .Shot

	case:
		for i := 0; i + 1 < len(args); i += 1 {
			if args[i] == "--control" {
				cfg.control = args[i + 1]
				return .Control
			}
		}
	}
	return .None
}

@(private)
usage_exit :: proc(msg: string) -> ! {
	fmt.eprintfln("skald: %s\n\n%s", msg, TOOL_USAGE)
	os.exit(2)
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
	endpoint := ""
	file := ""
	raw := false
	rest := args
	flags: for len(rest) > 0 {
		switch rest[0] {
		case "--control", "--file":
			if len(rest) < 2 do usage_exit(fmt.tprintf("%s needs a value", rest[0]))
			if rest[0] == "--control" {
				endpoint = rest[1]
			} else {
				file = rest[1]
			}
			rest = rest[2:]
		case "--json":
			raw = true
			rest = rest[1:]
		case:
			break flags
		}
	}
	if file == "" && (len(rest) == 0 || rest[0] == "help" || rest[0] == "--help") {
		fmt.print(TOOL_USAGE)
		fmt.println()
		fmt.print(COMMANDS_HELP)
		return 0 if len(rest) > 0 else 2
	}
	if endpoint == "" do endpoint = default_endpoint()
	conn, err := connect_endpoint(endpoint)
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
	return print_reply(rest[0], reply, raw)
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
		// ctl runs in another directory than the app: send css paths absolute.
		if words[0] == "css" && k == 1 do arg = absolute(w)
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
print_reply :: proc(cmd, reply: string, raw: bool) -> int {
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
