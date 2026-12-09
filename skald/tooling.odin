package skald

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Every Skald app binary drives itself: `APP headless`, `APP play PLAYBOOK`,
// `APP send COMMAND...` and `APP --listen PATH`. `create` reads these from
// os.args unless Config.ignore_args is set.

TOOL_USAGE :: `Skald options (every Skald app accepts these):
  APP --listen PATH               run the app and accept commands on the socket at PATH
  APP headless [--listen PATH] [--out DIR] [--size WxH]
                                  run without a window, accepting commands until 'stop'
  APP play PLAYBOOK [--out DIR] [--size WxH]
                                  run a playbook without a window; snaps go to DIR
                                  (default snaps/<playbook>)
  APP send [--to PATH] [--json] COMMAND...
                                  send one command to the running app and print the reply
  APP send [--to PATH] --playbook FILE
                                  send a playbook's commands one by one, stop at the first failure
  APP send help                   this text and the command list
PATH defaults to <runtime dir>/skald/APP.sock for headless and send.
`

@(private)
Tool_Mode :: enum u8 {
	None,
	Listen,   // --listen PATH on a normal run
	Headless,
	Play,
}

// Applies Skald's command-line options to `cfg`. `send` runs the client and
// exits the process; the other modes tell `create` how strict to be.
@(private)
apply_tool_args :: proc(cfg: ^Config) -> Tool_Mode {
	args := os.args[1:] if len(os.args) > 1 else nil
	if len(args) == 0 do return .None

	switch args[0] {
	case "send":
		os.exit(run_send(args[1:]))

	case "headless", "play":
		mode := args[0]
		playbook_path := ""
		for i := 1; i < len(args); i += 1 {
			a := args[i]
			switch a {
			case "--listen", "--out", "--size":
				if i + 1 >= len(args) do usage_exit(fmt.tprintf("%s needs a value", a))
				i += 1
				v := args[i]
				switch a {
				case "--listen": cfg.listen = v
				case "--out":    cfg.out_dir = v
				case "--size":
					size, ok := parse_size(v)
					if !ok do usage_exit(fmt.tprintf("bad --size '%s' (expected WxH)", v))
					cfg.size = size
				}
			case:
				if mode == "play" && playbook_path == "" && !strings.has_prefix(a, "-") {
					playbook_path = a
				} else {
					usage_exit(fmt.tprintf("unexpected argument '%s'", a))
				}
			}
		}
		if mode == "headless" {
			if cfg.listen == "" do cfg.listen = default_socket_path()
			return .Headless
		}
		if playbook_path == "" do usage_exit("play needs a PLAYBOOK file")
		data, err := os.read_entire_file(playbook_path, context.temp_allocator)
		if err != nil {
			fmt.eprintfln("skald: cannot read %s: %v", playbook_path, err)
			os.exit(1)
		}
		cfg.playbook = string(data)
		cfg.playbook_name = playbook_path
		if cfg.out_dir == "" do cfg.out_dir = fmt.tprintf("snaps/%s", os.stem(playbook_path))
		return .Play

	case:
		for i := 0; i + 1 < len(args); i += 1 {
			if args[i] == "--listen" {
				cfg.listen = args[i + 1]
				return .Listen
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

// `APP send ...`; returns the process exit status.
@(private)
run_send :: proc(args: []string) -> int {
	path := ""
	playbook := ""
	raw := false
	rest := args
	flags: for len(rest) > 0 {
		switch rest[0] {
		case "--to", "--playbook":
			if len(rest) < 2 do usage_exit(fmt.tprintf("%s needs a value", rest[0]))
			if rest[0] == "--to" {
				path = rest[1]
			} else {
				playbook = rest[1]
			}
			rest = rest[2:]
		case "--json":
			raw = true
			rest = rest[1:]
		case:
			break flags
		}
	}
	if playbook == "" && (len(rest) == 0 || rest[0] == "help" || rest[0] == "--help") {
		fmt.print(TOOL_USAGE)
		fmt.println()
		fmt.print(COMMANDS_HELP)
		return 0 if len(rest) > 0 else 2
	}
	if path == "" do path = default_socket_path()
	conn, err := connect_socket(path)
	if err != "" {
		fmt.eprintfln("skald: %s", err)
		return 1
	}
	defer disconnect(&conn)

	if playbook != "" {
		data, rerr := os.read_entire_file(playbook, context.temp_allocator)
		if rerr != nil {
			fmt.eprintfln("skald: cannot read %s: %v", playbook, rerr)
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
			if !strings.has_prefix(reply, `{"status":"ok"`) do return 1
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

// Joins shell arguments into one command line, quoting arguments with spaces.
// outline, layout and explain take the rest of the line as a selector, unquoted.
@(private)
command_line :: proc(words: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, words[0])
	raw_rest := words[0] == "outline" || words[0] == "layout" || words[0] == "explain"
	for w, k in words[1:] {
		strings.write_byte(&b, ' ')
		arg := w
		// `send` runs in another directory than the app: send stylesheet paths absolute.
		if words[0] == "style" && k == 1 do arg = absolute(w)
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
	if (obj["status"].(json.String) or_else "") != "ok" {
		fmt.eprintfln("error: %s", obj["message"].(json.String) or_else reply)
		return 1
	}
	if raw {
		fmt.println(reply)
		return 0
	}
	switch {
	case "outline" in obj:
		fmt.print(obj["outline"].(json.String) or_else "")
	case "text" in obj:
		fmt.print(obj["text"].(json.String) or_else "")
	case "help" in obj:
		fmt.print(obj["help"].(json.String) or_else "")
	case "outcome" in obj:
		fmt.printfln("%s (frame %v)", obj["outcome"].(json.String) or_else "?", obj["frame"])
		changes := obj["changes"].(json.Array) or_else nil
		for d in changes do fmt.println(" ", d.(json.String) or_else "")
		if len(changes) == 0 do fmt.println("  no visible change")
	case "image" in obj:
		fmt.printfln("%s\n%s", obj["image"].(json.String) or_else "", obj["layout"].(json.String) or_else "")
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
