package gler_tests

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:thread"
import "core:unicode/utf8"
import "core:testing"
import "../gler"

// The command line is parsed by pure procs, so these tests never touch
// os.args: a usage mistake is an error string, not a panic or an exit.

@(test)
tool_args_run_out_dir :: proc(t: ^testing.T) {
	cfg: gler.Config
	parsed, err := gler.parse_tool_args({"run", "examples/counter/smoke.txt", "--out", "/tmp/shots"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.action, gler.Tool_Action.Start)
	testing.expect_value(t, parsed.mode, gler.Tool_Mode.Run)
	testing.expect_value(t, parsed.file, "examples/counter/smoke.txt")
	testing.expect_value(t, cfg.out_dir, "/tmp/shots")
	testing.expect(t, !cfg.headless)
}

@(test)
tool_args_run_stdin_and_size :: proc(t: ^testing.T) {
	cfg: gler.Config
	parsed, err := gler.parse_tool_args({"run", "--size", "320x200"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, gler.Tool_Mode.Run)
	testing.expect_value(t, parsed.file, "")
	testing.expect_value(t, cfg.size, [2]f32{320, 200})
}

@(test)
tool_args_headless :: proc(t: ^testing.T) {
	cfg: gler.Config
	parsed, err := gler.parse_tool_args({"--headless", "--size", "800x600", "--control", "/tmp/x.sock", "--out", "o"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, gler.Tool_Mode.Headless)
	testing.expect_value(t, cfg.size, [2]f32{800, 600})
	testing.expect_value(t, cfg.control, "/tmp/x.sock")
	testing.expect_value(t, cfg.out_dir, "o")
	testing.expect(t, cfg.headless)
}

@(test)
tool_args_window_options :: proc(t: ^testing.T) {
	cfg: gler.Config
	parsed, err := gler.parse_tool_args({"--gpu", "high", "--titlebar", "none", "--control", "/tmp/y.sock"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, gler.Tool_Mode.Control)
	testing.expect_value(t, cfg.gpu, gler.Gpu_Preference.High_Performance)
	testing.expect_value(t, cfg.titlebar, gler.Titlebar.None)
	testing.expect_value(t, cfg.control, "/tmp/y.sock")

	cfg = {}
	parsed, err = gler.parse_tool_args({"--no-control", "--titlebar", "system", "--gpu", "low"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, gler.Tool_Mode.None)
	testing.expect(t, cfg.no_control)
	testing.expect_value(t, cfg.titlebar, gler.Titlebar.System)
	testing.expect_value(t, cfg.gpu, gler.Gpu_Preference.Low_Power)

}

// The app gets what is not Gler's, in order, and everything after `--`; a
// commands file or a headless run takes the app's arguments only there, so a
// mistyped option is still an error.
@(test)
tool_args_leave_the_apps_own :: proc(t: ^testing.T) {
	cases := []struct {args: []string, own: string, mode: gler.Tool_Mode} {
		{{"--theme", "dark", "~/notes"}, "--theme dark ~/notes", .None},
		{{"a", "--gpu", "high", "b", "--no-control", "c"}, "a b c", .None},
		{{"--control", "/tmp/s", "notes"}, "notes", .Control},
		{{"--", "run", "--help"}, "run --help", .None},
		{{"tests", "run"}, "tests run", .None},
		{{"--gpu", "off", "--", "run", "--size", "3"}, "run --size 3", .None},
		{{"x", "--", "--gpu", "--", "y"}, "x --gpu -- y", .None},
		{{"run", "f.txt", "--", "notes"}, "notes", .Run},
		{{"run", "--", "notes"}, "notes", .Run},
		{{"--headless", "--size", "8x8", "--", "notes"}, "notes", .Headless},
		{{"--"}, "", .None},
	}
	for c in cases {
		cfg: gler.Config
		parsed, err := gler.parse_tool_args(c.args, &cfg)
		testing.expectf(t, err == "", "%v: %s", c.args, err)
		testing.expectf(t, strings.join(parsed.app, " ", context.temp_allocator) == c.own && parsed.mode == c.mode, "%v: %v, %v", c.args, parsed.app, parsed.mode)
		testing.expect(t, c.args[0] != "run" || (parsed.file == "f.txt") == (c.args[1] == "f.txt"))
	}
	cfg: gler.Config
	parsed, _ := gler.parse_tool_args({"ctl", "type", "--", "x"}, &cfg)
	testing.expect_value(t, len(parsed.rest), 3) // `ctl` sends what it is given

	ui := gler.create({ignore_args = true, no_window = true, quiet = true})
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.app_args(ui)), len(os.args) - 1)
}

@(test)
tool_args_none_ctl_and_help :: proc(t: ^testing.T) {
	cfg: gler.Config
	parsed, err := gler.parse_tool_args(nil, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, gler.Tool_Mode.None)

	parsed, err = gler.parse_tool_args({"ctl", "--pid", "5", "tree"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.action, gler.Tool_Action.Ctl)
	testing.expect_value(t, len(parsed.rest), 3)

	for args in ([][]string{{"help"}, {"--help"}, {"-h"}, {"run", "-h"}, {"--headless", "--help"}, {"--gpu", "low", "-h"}}) {
		parsed, err = gler.parse_tool_args(args, &cfg)
		testing.expect_value(t, err, "")
		testing.expect_value(t, parsed.action, gler.Tool_Action.Help)
	}
}

@(test)
tool_args_missing_values :: proc(t: ^testing.T) {
	cases := [][]string{
		{"run", "--out"},
		{"run", "--size"},
		{"run", "f.txt", "--out"},
		{"--headless", "--size"},
		{"--headless", "--out"},
		{"--headless", "--control"},
		{"--control"},
		{"--gpu"},
		{"--titlebar"},
		{"--headless", "--out", "--size", "1x1"}, // an option is not a value
		{"run", "--out", ""},
		{"--control", "--no-control"},
	}
	for args in cases {
		cfg: gler.Config
		_, err := gler.parse_tool_args(args, &cfg)
		testing.expectf(t, err != "", "%v: expected a usage error", args)
		testing.expectf(t, strings.contains(err, args[len(args) - 1]) || strings.contains(err, "needs"), "%v: unhelpful error '%s'", args, err)
	}
}

@(test)
tool_args_malformed_values :: proc(t: ^testing.T) {
	cases := [][]string{
		{"run", "--size", "800"},
		{"run", "--size", "800x"},
		{"run", "--size", "x600"},
		{"run", "--size", "0x600"},
		{"--headless", "--size", "ax600"},
		{"--headless", "--size", "800x600x1"},
		{"--headless", "--size", "0x10x5"},
		{"--gpu", "medium"},
		{"--titlebar", "fancy"},
		{"--titlebar", "Gler"},
	}
	for args in cases {
		cfg: gler.Config
		_, err := gler.parse_tool_args(args, &cfg)
		testing.expectf(t, err != "", "%v: expected a usage error", args)
	}
}

@(test)
tool_args_unknown_and_conflicting :: proc(t: ^testing.T) {
	cases := [][]string{
		{"run", "--bogus"},
		{"run", "a.txt", "b.txt"},
		{"--headless", "extra"},
		{"--headless", "--no-control"},
		{"run", "--no-control"},
		{"run", "--control", "/tmp/z.sock"},
		{"--control", "/tmp/z.sock", "--no-control"}, // opened anyway before: the two options contradict
		{"--no-control", "--control", "/tmp/z.sock"},
		// What comes first or not at all: the window would open.
		{"--gpu", "off", "run", "a.txt"},
		{"--size", "800x600", "run", "a.txt"},
		{"--no-control", "--headless"},
		{"notes", "--headless"},
		{"--out", "shots"},
	}
	for args in cases {
		cfg: gler.Config
		_, err := gler.parse_tool_args(args, &cfg)
		testing.expectf(t, err != "", "%v: expected a usage error", args)
	}
}

@(test)
ctl_args_happy_paths :: proc(t: ^testing.T) {
	ctl, err := gler.parse_ctl_args({"--pid", "42", "--json", "click", "#inc"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.pid, 42)
	testing.expect(t, ctl.raw)
	testing.expect_value(t, len(ctl.rest), 2)
	testing.expect_value(t, ctl.rest[0], "click")

	ctl, err = gler.parse_ctl_args({"--control", "/tmp/a.sock", "--file", "cmds.txt"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.path, "/tmp/a.sock")
	testing.expect_value(t, ctl.file, "cmds.txt")
	testing.expect_value(t, len(ctl.rest), 0)

	ctl, err = gler.parse_ctl_args({"--timeout", "5", "tree"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.timeout, 5)

	ctl, err = gler.parse_ctl_args({"list"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.rest[0], "list")

	// A command's own flags after the command are the command's.
	ctl, err = gler.parse_ctl_args({"screenshot", "shot", "--labels"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(ctl.rest), 3)

	ctl, err = gler.parse_ctl_args(nil)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(ctl.rest), 0)
}

@(test)
ctl_args_errors :: proc(t: ^testing.T) {
	cases := [][]string{
		{"--pid"},
		{"--control"},
		{"--file"},
		{"--pid", "abc", "tree"},
		{"--pid", "0", "tree"},
		{"--pid", "-3", "tree"},
		{"--control", "--json", "tree"},
		{"--timeout"},
		{"--timeout", "0", "tree"},
		{"--timeout", "soon", "tree"},
		{"--pid", "5", "--control", "/tmp/a.sock", "tree"},
		{"--file", "cmds.txt", "tree"},
	}
	for args in cases {
		_, err := gler.parse_ctl_args(args)
		testing.expectf(t, err != "", "%v: expected a usage error", args)
	}
}

@(test)
instance_discovery_probes_only_what_it_must :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl6a")
	defer os.remove_all(dir)
	live_path := fmt.tprintf("%s/app-11.sock", dir)
	stale_path := fmt.tprintf("%s/app-12.sock", dir)
	file_path := fmt.tprintf("%s/app-13.sock", dir)
	other_path := fmt.tprintf("%s/other-14.sock", dir)
	live := bind_socket(live_path, 4)
	defer gler.socket_close(live)
	gler.socket_close(bind_socket(stale_path, -1))
	testing.expect_value(t, os.write_entire_file(file_path, "not a socket"), nil)
	gler.socket_close(bind_socket(other_path, -1)) // another program's, never touched

	// With a pid, only that entry is looked at: the stale one stays.
	found := gler.scan_instances(dir, "app", 11, 200)
	testing.expect_value(t, len(found), 1)
	testing.expect(t, os.exists(stale_path))

	// A full scan lists the live app, reaps the stale socket, and leaves
	// anything that is not a socket (or not this program's) alone.
	found = gler.scan_instances(dir, "app", 0, 200)
	testing.expect_value(t, len(found), 1)
	if len(found) == 1 {
		testing.expect_value(t, found[0].pid, 11)
		testing.expect(t, !found[0].busy)
	}
	testing.expect(t, !os.exists(stale_path))
	data, _ := os.read_entire_file(file_path, context.temp_allocator)
	testing.expect_value(t, string(data), "not a socket")
	testing.expect(t, os.exists(other_path))
}

// Files that come and go in the socket directory (another app that ends)
// must not hide the apps that run.
@(test)
running_apps_are_found_while_other_files_go :: proc(t: ^testing.T) {
	Churn :: struct {
		dir:  string,
		done: bool,
	}
	churn :: proc(c: ^Churn) {
		for !intrinsics.atomic_load(&c.done) {
			for i in 0 ..< 60 do _ = os.write_entire_file(fmt.tprintf("%s/x%d", c.dir, i), "")
			for i in 0 ..< 60 do _ = os.remove(fmt.tprintf("%s/x%d", c.dir, i))
			free_all(context.temp_allocator)
		}
	}
	dir := socket_test_dir("ctl6c")
	defer os.remove_all(dir)
	srv := bind_socket(fmt.tprintf("%s/app-31.sock", dir), 128)
	defer gler.socket_close(srv)
	c := Churn{dir = dir}
	th := thread.create_and_start_with_poly_data(&c, churn)
	missed := 0
	// (Fewer than the backlog, as nobody accepts: macOS refuses more.)
	for _ in 0 ..< 100 do if len(gler.scan_instances(dir, "app", 0, 200)) != 1 do missed += 1
	intrinsics.atomic_store(&c.done, true)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, missed, 0)
}

@(test)
unresponsive_apps_time_out_and_are_not_taken_for_stale :: proc(t: ^testing.T) {
	if ODIN_OS == .Darwin do return // a backlog of 0 takes more connects there than the test makes
	dir := socket_test_dir("ctl6b")
	defer os.remove_all(dir)

	// An app that never accepts: its backlog fills, further connects wait.
	jammed := fmt.tprintf("%s/app-21.sock", dir)
	srv := bind_socket(jammed, 0)
	defer gler.socket_close(srv)
	holders: [16]gler.Socket
	filled := 0
	for ; filled < len(holders); filled += 1 {
		conn, res, _ := gler.dial(jammed, 50)
		if res != .Connected do break
		holders[filled] = conn
	}
	defer for i in 0 ..< filled do gler.socket_close(holders[i])
	testing.expect(t, filled < len(holders), "the backlog never filled")

	found := gler.scan_instances(dir, "app", 0, 100)
	testing.expect_value(t, len(found), 1)
	if len(found) == 1 do testing.expect(t, found[0].busy)
	testing.expect(t, os.exists(jammed)) // busy is not stale

	_, err := gler.connect_control(jammed, 100)
	testing.expect(t, strings.contains(err, "timed out"), err)

	// A socket nobody listens on is called stale, not a timeout.
	stale := fmt.tprintf("%s/app-22.sock", dir)
	gler.socket_close(bind_socket(stale, -1))
	_, err = gler.connect_control(stale, 100)
	testing.expect(t, strings.contains(err, "stale"), err)

	// An app that accepts but never answers: the reply wait ends.
	silent := fmt.tprintf("%s/app-23.sock", dir)
	srv2 := bind_socket(silent, 4)
	defer gler.socket_close(srv2)
	conn, cerr := gler.connect_control(silent, 1000)
	testing.expect_value(t, cerr, "")
	defer gler.disconnect(&conn)
	_, rerr := gler.round_trip(&conn, "tree", 150)
	testing.expect(t, strings.contains(rerr, "no reply within"), rerr)
}

// One command is one line, whatever the arguments hold: a line break in an
// argument must not start a second command on the socket.
@(test)
ctl_command_line_is_one_line :: proc(t: ^testing.T) {
	testing.expect_value(t, gler.command_line({"click", "#inc"}), "click #inc")
	testing.expect_value(t, gler.command_line({"click", "#a b"}), `click "#a b"`)
	testing.expect_value(t, gler.command_line({"type", "line one\nquit"}), `type "line one\nquit"`)
	testing.expect_value(t, gler.command_line({"type", `say "hi"`}), `type "say \"hi\""`)
	testing.expect_value(t, gler.command_line({"type", ""}), `type ""`)
	testing.expect_value(t, gler.command_line({"tr\nee"}), `"tr\nee"`)
	// The commands that take the rest of the line as one text: no quotes.
	testing.expect_value(t, gler.command_line({"tree", "col > button"}), "tree col > button")
	testing.expect_value(t, gler.command_line({"tree", "col\nbutton"}), "tree col button")
	testing.expect_value(t, gler.command_line({"matches", "(min-width: 100px)"}), "matches (min-width: 100px)")
	// A path that grew spaces by becoming absolute is quoted as one.
	line := gler.command_line({"css", "main", "with space.css"})
	testing.expectf(t, strings.has_prefix(line, `css main "`) && strings.has_suffix(line, `with space.css"`), "got %s", line)
}

@(test)
ctl_file_replies_are_cut_between_characters :: proc(t: ^testing.T) {
	short := "ok é"
	testing.expect_value(t, gler.shorten_reply(short, 400), short)
	long := strings.repeat("é", 300, context.temp_allocator) // 600 bytes of two-byte characters
	for limit in ([]int{399, 400, 401}) {
		cut := gler.shorten_reply(long, limit)
		testing.expect(t, utf8.valid_string(cut), "cut inside a character")
		testing.expect(t, strings.has_suffix(cut, "…"))
		testing.expect(t, len(cut) <= limit + len("…"))
	}
}

// `APP run` with nothing to run (an empty file or stdin) has no window to
// open: it ends at once.
@(test)
run_with_nothing_to_run_opens_no_window :: proc(t: ^testing.T) {
	dir := socket_test_dir("emptyrun")
	defer os.remove_all(dir)
	file := fmt.tprintf("%s/empty.txt", dir)
	testing.expect_value(t, os.write_entire_file(file, ""), nil)
	saved := os.args
	os.args = []string{saved[0], "run", file, "--out", dir}
	ui := gler.create({quiet = true})
	os.args = saved
	defer gler.destroy(ui)
	testing.expect(t, !gler.is_window_open(ui))
	for gler.wait(ui) {}
	testing.expect_value(t, gler.run_failure(ui), "")
}
