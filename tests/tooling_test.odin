package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

// The command line is parsed by pure procs, so these tests never touch
// os.args: a usage mistake is an error string, not a panic or an exit.

@(test)
tool_args_run_out_dir :: proc(t: ^testing.T) {
	cfg: sk.Config
	parsed, err := sk.parse_tool_args({"run", "examples/counter/smoke.txt", "--out", "/tmp/shots"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.action, sk.Tool_Action.Start)
	testing.expect_value(t, parsed.mode, sk.Tool_Mode.Run)
	testing.expect_value(t, parsed.file, "examples/counter/smoke.txt")
	testing.expect_value(t, cfg.out_dir, "/tmp/shots")
	testing.expect(t, !cfg.headless)
}

@(test)
tool_args_run_stdin_and_size :: proc(t: ^testing.T) {
	cfg: sk.Config
	parsed, err := sk.parse_tool_args({"run", "--size", "320x200"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, sk.Tool_Mode.Run)
	testing.expect_value(t, parsed.file, "")
	testing.expect_value(t, cfg.size, [2]int{320, 200})
}

@(test)
tool_args_headless :: proc(t: ^testing.T) {
	cfg: sk.Config
	parsed, err := sk.parse_tool_args({"--headless", "--size", "800x600", "--control", "/tmp/x.sock", "--out", "o"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, sk.Tool_Mode.Headless)
	testing.expect_value(t, cfg.size, [2]int{800, 600})
	testing.expect_value(t, cfg.control, "/tmp/x.sock")
	testing.expect_value(t, cfg.out_dir, "o")
	testing.expect(t, cfg.headless)
}

@(test)
tool_args_window_options :: proc(t: ^testing.T) {
	cfg: sk.Config
	parsed, err := sk.parse_tool_args({"--gpu", "high", "--titlebar", "none", "--control", "/tmp/y.sock"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, sk.Tool_Mode.Control)
	testing.expect_value(t, cfg.gpu, sk.Gpu_Preference.High_Performance)
	testing.expect_value(t, cfg.titlebar, sk.Titlebar.None)
	testing.expect_value(t, cfg.control, "/tmp/y.sock")

	cfg = {}
	parsed, err = sk.parse_tool_args({"--no-control", "--titlebar", "system", "--gpu", "low"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, sk.Tool_Mode.None)
	testing.expect(t, cfg.no_control)
	testing.expect_value(t, cfg.titlebar, sk.Titlebar.System)
	testing.expect_value(t, cfg.gpu, sk.Gpu_Preference.Low_Power)

	// An app's own arguments pass through.
	cfg = {}
	_, err = sk.parse_tool_args({"--theme", "dark"}, &cfg)
	testing.expect_value(t, err, "")
}

@(test)
tool_args_none_ctl_and_help :: proc(t: ^testing.T) {
	cfg: sk.Config
	parsed, err := sk.parse_tool_args(nil, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.mode, sk.Tool_Mode.None)

	parsed, err = sk.parse_tool_args({"ctl", "--pid", "5", "tree"}, &cfg)
	testing.expect_value(t, err, "")
	testing.expect_value(t, parsed.action, sk.Tool_Action.Ctl)
	testing.expect_value(t, len(parsed.rest), 3)

	for args in ([][]string{{"help"}, {"--help"}, {"-h"}, {"run", "-h"}, {"--headless", "--help"}, {"--gpu", "low", "-h"}}) {
		parsed, err = sk.parse_tool_args(args, &cfg)
		testing.expect_value(t, err, "")
		testing.expect_value(t, parsed.action, sk.Tool_Action.Help)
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
		cfg: sk.Config
		_, err := sk.parse_tool_args(args, &cfg)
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
		{"--titlebar", "Skald"},
	}
	for args in cases {
		cfg: sk.Config
		_, err := sk.parse_tool_args(args, &cfg)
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
	}
	for args in cases {
		cfg: sk.Config
		_, err := sk.parse_tool_args(args, &cfg)
		testing.expectf(t, err != "", "%v: expected a usage error", args)
	}
}

@(test)
ctl_args_happy_paths :: proc(t: ^testing.T) {
	ctl, err := sk.parse_ctl_args({"--pid", "42", "--json", "click", "#inc"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.pid, 42)
	testing.expect(t, ctl.raw)
	testing.expect_value(t, len(ctl.rest), 2)
	testing.expect_value(t, ctl.rest[0], "click")

	ctl, err = sk.parse_ctl_args({"--control", "/tmp/a.sock", "--file", "cmds.txt"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.path, "/tmp/a.sock")
	testing.expect_value(t, ctl.file, "cmds.txt")
	testing.expect_value(t, len(ctl.rest), 0)

	ctl, err = sk.parse_ctl_args({"list"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, ctl.rest[0], "list")

	// A command's own flags after the command are the command's.
	ctl, err = sk.parse_ctl_args({"screenshot", "shot", "--labels"})
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(ctl.rest), 3)

	ctl, err = sk.parse_ctl_args(nil)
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
		{"--pid", "5", "--control", "/tmp/a.sock", "tree"},
		{"--file", "cmds.txt", "tree"},
	}
	for args in cases {
		_, err := sk.parse_ctl_args(args)
		testing.expectf(t, err != "", "%v: expected a usage error", args)
	}
}
