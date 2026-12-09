package skald_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import sk "../skald"

@(private = "file")
counter_ui :: proc(config: sk.Config) -> ^sk.UI {
	cfg := config
	cfg.quiet = true
	cfg.ignore_args = true
	ui := sk.create(cfg)
	sk.add_stylesheet(ui, "app.css", `#root { flex: 1; align-items: center }`)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("0", id = "count"),
		sk.button("+", Msg.Inc, id = "inc"),
		sk.button("-", Msg.Dec, id = "dec", disabled = true),
	}))
	return ui
}

// The app side of the counter: handles Inc by updating #count.
@(private = "file")
counter_loop :: proc(ui: ^sk.UI) -> int {
	count := sk.find(ui, "count")
	n := 0
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			msg := sk.action(ev, Msg) or_continue
			if msg == .Inc do n += 1
			sk.set_text(ui, count, fmt.tprint(n))
		}
	}
	return n
}

@(test)
commands_file_drives_the_app_and_writes_screenshots :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-screenshots-%d", posix.getpid())
	defer os.remove_all(dir)
	ui := counter_ui({size = {200, 100}, out_dir = dir, commands = `
# comment lines and blank lines are skipped
expect #count 0
click #inc
click "col > button:last-child"
expect #count 1
click 100 10
tree col > button
dump #count
pick 100 10
explain #inc
css
errors
size 220 120
screenshot after
screenshot buttons/inc #inc
`})
	defer sk.destroy(ui)
	n := counter_loop(ui)

	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, n, 1) // the second click hit the disabled #dec
	testing.expect(t, os.exists(fmt.tprintf("%s/after.png", dir)))
	layout, err := os.read_entire_file(fmt.tprintf("%s/after.json", dir), context.temp_allocator)
	testing.expect(t, err == nil)
	testing.expect(t, strings.contains(string(layout), `"size":[220,120]`))
	testing.expect(t, strings.contains(string(layout), `{"key":"#count","kind":"text","depth":2,`))
	testing.expect(t, strings.contains(string(layout), `"text":"1"`))
	testing.expect(t, os.exists(fmt.tprintf("%s/buttons/inc.png", dir)))
}

@(test)
commands_file_stops_at_the_first_failure :: proc(t: ^testing.T) {
	cases := []struct {
		commands: string,
		clicks:   int,
		failure:  string,
	} {
		{"click #inc\nexpect #count 5\nclick #inc\n", 1, `check.txt:2: expect #count 5: #count shows "1", expected "5"`},
		{"click #missing\n", 0, `check.txt:1: click #missing: no node matches '#missing'`},
		{"\nclick div\n", 0, `check.txt:2: click div: bad selector 'div': unknown element kind 'div' (kinds: window, col, row, text, button)`},
		{"frobnicate\n", 0, `check.txt:1: frobnicate: unknown command 'frobnicate' (send 'help' for the list)`},
		{"click \"#inc\n", 0, `check.txt:1: click "#inc: unclosed quote`},
	}
	for c in cases {
		ui := counter_ui({commands_name = "check.txt", commands = c.commands})
		n := counter_loop(ui)
		testing.expect_value(t, n, c.clicks)
		testing.expect_value(t, sk.run_failure(ui), c.failure)
		sk.destroy(ui)
	}
}

@(test)
click_reports_hidden_and_covered_nodes :: proc(t: ^testing.T) {
	ui := new_ui(`
#stack { flex-direction: row }
#under { width: 40px; height: 40px }
#over { width: 40px; height: 40px; margin-left: -40px }
#gone { display: none }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(id = "stack", children = {
		sk.button("a", Msg.Inc, id = "under"),
		sk.button("b", Msg.Dec, id = "over"),
		sk.button("c", Msg.Inc, id = "gone"),
	}))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "under")), sk.Click_Result.Covered)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "gone")), sk.Click_Result.Hidden)
	testing.expect_value(t, len(sk.poll(ui)), 0)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "over")), sk.Click_Result.Clicked)
	events := sk.poll(ui)
	testing.expect_value(t, len(events), 1)
	if len(events) == 1 {
		msg, ok := sk.action(events[0], Msg)
		testing.expect(t, ok && msg == .Dec)
	}
}
