package skald

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Every Skald app can be driven from the command line, with nothing else
// installed. `create` reads these options from os.args unless
// Config.ignore_args is set.

OPTIONS_HELP :: `Skald options (every Skald app accepts these):
  APP --headless [--size WxH] [--out DIR]
                         no window; read commands from stdin, one per line, and
                         print one JSON reply per line on stdout
  APP run FILE [--size WxH] [--out DIR]
                         run the commands in FILE without a window, then exit
                         (status 1 if one fails); screenshots go to DIR
                         (default screenshots/<file name>)
Send 'help' for the command list.
`

@(private)
Tool_Mode :: enum u8 {
	None,
	Headless,
	Run,
}

// Applies Skald's command-line options to `cfg`.
@(private)
apply_tool_args :: proc(cfg: ^Config) -> Tool_Mode {
	args := os.args[1:] if len(os.args) > 1 else nil
	if len(args) == 0 do return .None

	mode := Tool_Mode.None
	file := ""
	switch args[0] {
	case "--headless": mode = .Headless
	case "run":        mode = .Run
	case:              return .None
	}
	for i := 1; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "--out", "--size":
			if i + 1 >= len(args) do usage_exit(fmt.tprintf("%s needs a value", a))
			i += 1
			if a == "--out" {
				cfg.out_dir = args[i]
			} else {
				size, ok := parse_size(args[i])
				if !ok do usage_exit(fmt.tprintf("bad --size '%s' (expected WxH)", args[i]))
				cfg.size = size
			}
		case:
			if mode == .Run && file == "" && !strings.has_prefix(a, "-") {
				file = a
			} else {
				usage_exit(fmt.tprintf("unexpected argument '%s'", a))
			}
		}
	}

	if mode == .Headless {
		cfg.headless = true
		return .Headless
	}
	if file == "" do usage_exit("run needs a FILE of commands")
	data, err := os.read_entire_file(file, context.temp_allocator)
	if err != nil {
		fmt.eprintfln("skald: cannot read %s: %v", file, err)
		os.exit(1)
	}
	cfg.commands = string(data)
	cfg.commands_name = file
	if cfg.out_dir == "" do cfg.out_dir = fmt.tprintf("screenshots/%s", os.stem(file))
	return .Run
}

@(private)
usage_exit :: proc(msg: string) -> ! {
	fmt.eprintfln("skald: %s\n\n%s", msg, OPTIONS_HELP)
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
