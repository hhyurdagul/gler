package skald_tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import sk "../skald"

@(private = "file")
Msg_ :: enum {Home, Save, Save_As, Ignored, Export, Widget_Command, Swallowed}

@(private = "file")
Asker :: struct {
	path:     string,
	requests: []string,
	replies:  [dynamic]string,
}

@(private = "file")
run_asker :: proc(a: ^Asker) {
	conn: sk.Connection
	err := "not tried"
	for _ in 0 ..< 200 {
		if conn, err = sk.connect_control(a.path, 1000); err == "" do break
	}
	if err != "" do return
	defer sk.disconnect(&conn)
	for r in a.requests {
		reply, _ := sk.round_trip(&conn, r, 10_000)
		append(&a.replies, strings.clone(reply, runtime.heap_allocator()))
	}
	sk.round_trip(&conn, "quit", 10_000)
}

@(private = "file")
app_ui :: proc(path: string) -> ^sk.UI {
	ui := sk.create({title = "Agent", size = {400, 500}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = path})
	sk.add_stylesheet(ui, "a.css", ".gone { display: none }")
	swallow :: proc(ui: ^sk.UI, node: sk.Node, s: ^int, ev: sk.Event) -> bool {
		m, ok := sk.action(ev, Msg_)
		if ok && m == .Widget_Command do sk.reply_command(ui, fmt.tprintf("widget got %d", len(sk.command_args(ev))))
		return ok
	}
	widget: sk.Node
	box := sk.widget(sk.col(id = "box", children = {sk.button("Swallow", Msg_.Swallowed, id = "swallow")}), new(int, context.temp_allocator), swallow)
	box.ref = &widget
	sk.mount(ui, sk.col(id = "root", children = {
		sk.clickable(sk.row(id = "nav-home", class = "nav-item", children = {sk.col(class = "icon"), sk.text("Home")}), Msg_.Home),
		sk.row(id = "bar", children = {
			sk.button("Save", Msg_.Save, id = "save"),
			sk.button("Save as (copy)", Msg_.Save_As, class = "wide"),
			sk.button("Ignored", Msg_.Ignored, id = "ignored", disabled = false),
			sk.button("Save", Msg_.Save, id = "hidden-save", class = "gone"),
			sk.button("Off", Msg_.Save, id = "off", disabled = true),
		}),
		sk.input("secret", id = "pw", password = true, label = "Password"),
		sk.input("Ada", id = "name", placeholder = "Your name"),
		sk.checkbox("Agree", id = "agree", checked = true),
		sk.heading("Recent files", id = "title"),
		sk.text("", id = "status"),
		box,
	}))
	sk.add_command(ui, "export", "PATH [as FORMAT]: write the document", Msg_.Export)
	sk.add_command(ui, "poke", "WORD...: the widget's", Msg_.Widget_Command, owner = widget)
	return ui
}

// The replies to `requests`, sent one by one over the control socket.
@(private = "file")
ask :: proc(t: ^testing.T, name: string, requests: []string) -> []string {
	a := Asker{path = fmt.tprintf("/tmp/skald-agent-%s-%d.sock", name, posix.getpid()), requests = requests, replies = make([dynamic]string, runtime.heap_allocator())}
	ui := app_ui(a.path)
	th := thread.create_and_start_with_poly_data(&a, run_asker)
	status := sk.find(ui, "status")
	for sk.wait(ui) do for ev in sk.poll(ui) {
		msg := sk.action(ev, Msg_) or_continue
		#partial switch msg {
		case .Export:
			args := sk.command_args(ev)
			testing.expect(t, ev.node == {} && ev.source == .Command)
			if len(args) == 0 {
				sk.fail_command(ui, "usage: export PATH")
			} else {
				sk.set_text(ui, status, "Exported")
				sk.reply_command(ui, strings.join(args, "|", context.temp_allocator))
			}
		case .Swallowed, .Widget_Command:
			testing.fail_now(t, "the widget consumed it")
		case .Ignored:
		case:
			sk.set_text(ui, status, ev.action.name)
		}
	}
	sk.destroy(ui)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, len(a.replies), len(requests))
	return a.replies[:]
}

@(private = "file")
done :: proc(replies: []string) {
	for r in replies do delete(r, runtime.heap_allocator())
	delete(replies, runtime.heap_allocator())
}

@(private = "file")
holds :: proc(t: ^testing.T, request, reply: string, parts: ..string, loc := #caller_location) {
	for p in parts do testing.expectf(t, strings.contains(reply, p), "%s: no %q in %s", request, p, reply, loc = loc)
}

// `tree --controls` lists what can be operated, by name; `--depth` counts
// what it leaves out.
@(test)
agent_compact_tree :: proc(t: ^testing.T) {
	q := []string{"tree --controls", "tree --controls #bar", "tree --depth 1 #root", "tree --depth 0", "tree --depth x", "tree --all", "tree", "tree --depth 9 #bar"}
	r := ask(t, "tree", q)
	defer done(r)
	if len(r) != len(q) do return
	testing.expectf(t, strings.contains(r[0], `"tree":"row #nav-home \"Home\" action=Home\nbutton #save \"Save\" action=Save\nbutton #bar/button[1] \"Save as (copy)\" action=Save_As\nbutton #ignored \"Ignored\" action=Ignored\nbutton #off \"Off\" disabled action=Save\ninput #pw \"Password\" value=\"••••••\"\ninput #name \"Your name\" value=\"Ada\"\ncheckbox #agree \"Agree\" checked\nbutton #swallow \"Swallow\" action=Swallowed\n"`), "%s", r[0])
	holds(t, q[1], r[1], `"tree":"button #save`)
	testing.expect(t, !strings.contains(r[1], "#pw") && !strings.contains(r[1], "hidden-save"))
	holds(t, q[2], r[2], `row #bar [`, ` (+5)\n`, `text #status`)
	testing.expect(t, !strings.contains(r[2], "#save"))
	holds(t, q[3], r[3], `"tree":"window `, ` (+`)
	holds(t, q[4], r[4], `usage: tree [--controls] [--depth N] [SEL]`)
	holds(t, q[5], r[5], `usage: tree`)
	testing.expect(t, len(r[0]) * 2 < len(r[6]), "a small part of the tree")
	testing.expect(t, !strings.contains(r[7], "(+"))
}

@(test)
agent_targets_by_text_and_role :: proc(t: ^testing.T) {
	q := []string {
		"click :text(home)", // the clickable row, before the text in it
		`click "button:text(Save as (copy))"`,
		`click "#bar :contains(SAVE)"`, // the first of them
		`expect --count 2 "button:contains(save)"`, // not the hidden one
		`expect ":role(heading)" "Recent files"`,
		`expect "#root > :role(check-box):text(Agree)"`,
		`fill ":role(text-field):text(Your name)" Eve`,
		`expect "input:text(Eve)"`, // by what it shows
		`expect --count 0 "input:contains(secret)"`, // a password is not found by its value
		`click ":role(buton)"`,
		`click "button:text(Save"`,
		`click "button:text()"`,
		`click ":text(Save).wide"`,
		`click "nosuch:text(Save)"`,
		`tree "#bar :text(Off)"`,
		`expect --not ":text(Nothing here)"`,
	}
	r := ask(t, "target", q)
	defer done(r)
	if len(r) != len(q) do return
	holds(t, q[0], r[0], `#status text \"\" → \"Home\"`, `"#nav-home Action Home"`)
	holds(t, q[1], r[1], `→ \"Save_As\"`)
	holds(t, q[2], r[2], `→ \"Save\"`)
	for k in ([]int{3, 4, 5, 6, 7, 8, 15}) do holds(t, q[k], r[k], `"ok":true`)
	holds(t, q[9], r[9], `unknown role 'buton' (did you mean 'button'?)`)
	holds(t, q[10], r[10], `no closing ')'`)
	holds(t, q[11], r[11], `needs a value`)
	holds(t, q[12], r[12], `come last`)
	holds(t, q[13], r[13], `unknown element kind 'nosuch'`)
	holds(t, q[14], r[14], `"tree":"button #off`)
}

// With nothing changed, `events` tells what the app was told.
@(test)
agent_replies_list_events :: proc(t: ^testing.T) {
	q := []string{"click #ignored", "click #title", "click #swallow", "key f5", "fill #name x", "click #off"}
	r := ask(t, "events", q)
	defer done(r)
	if len(r) != len(q) do return
	holds(t, q[0], r[0], `"events":["`, `"#ignored Action Ignored"`)
	holds(t, q[1], r[1], `"events":["#ignored Blur"]`) // nothing listens there
	holds(t, q[2], r[2], `"#swallow Action Swallowed"`)
	holds(t, q[3], r[3], `"events":["#swallow Key f5"]`)
	holds(t, q[4], r[4], `"#name Change"`)
	testing.expectf(t, !strings.contains(r[5], "Action"), "%s", r[5])
}

@(test)
agent_app_commands :: proc(t: ^testing.T) {
	q := []string{`export "/tmp/a b.md" as md`, "export", "poke a b", "help", "exprt", "clik", "zzzzzz"}
	r := ask(t, "commands", q)
	defer done(r)
	if len(r) != len(q) do return
	holds(t, q[0], r[0], `"ok":true`, `"result":"done"`, `"reply":"/tmp/a b.md|as|md"`, `→ \"Exported\"`, `"events":["Action Export (command)"]`)
	holds(t, q[1], r[1], `{"ok":false,"error":"usage: export PATH"`)
	holds(t, q[2], r[2], `"reply":"widget got 2"`, `"#box Action Widget_Command (command)"`)
	holds(t, q[3], r[3], `this app's own commands:\n  export PATH [as FORMAT]: write the document\n  poke WORD...`)
	holds(t, q[4], r[4], `unknown command 'exprt' (did you mean 'export'?)`)
	holds(t, q[5], r[5], `did you mean 'click'?`)
	holds(t, q[6], r[6], `"error":"unknown command 'zzzzzz' (send 'help' for the list)"`)
}

@(test)
agent_no_match_suggests :: proc(t: ^testing.T) {
	q := []string{"click #sav", "click .nav-itm", "click #root/row[7]", `click "button:text(Safe)"`, "expect #nam", "click #completely-else", "wait --timeout 0.02 #stauts", "tree #bar .wid"}
	r := ask(t, "hints", q)
	defer done(r)
	if len(r) != len(q) do return
	holds(t, q[0], r[0], `no node matches '#sav' (did you mean '#save'?)`)
	holds(t, q[1], r[1], `(did you mean '.nav-item'?)`)
	holds(t, q[2], r[2], `"error":"no node matches '#root/row[7]'"`)
	holds(t, q[3], r[3], `(did you mean 'Save'?)`)
	holds(t, q[4], r[4], `(did you mean '#name'?)`)
	holds(t, q[5], r[5], `"error":"no node matches '#completely-else'"`)
	holds(t, q[6], r[6], `(did you mean '#status'?) (waited 0.02 s)`)
	holds(t, q[7], r[7], `(did you mean '.wide'?)`)
}

// A commands file runs the app's commands, stops at one that fails, and a
// widget's go with it. Every built-in name is a command `help` lists.
@(test)
agent_commands_in_a_file :: proc(t: ^testing.T) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, commands_name = "app.txt", commands = "go\npoke\ngo stop\ngo never\n"})
	defer sk.destroy(ui)
	seen := 0
	widget := sk.mount(ui, sk.widget(sk.col(), new(int, context.temp_allocator), proc(ui: ^sk.UI, node: sk.Node, s: ^int, ev: sk.Event) -> bool {return true}))
	sk.add_command(ui, "go", "", Msg_.Home)
	sk.add_command(ui, "poke", "", Msg_.Save, owner = widget)
	for sk.wait(ui) do for ev in sk.poll(ui) {
		if _, ok := sk.action(ev, Msg_); !ok do continue
		seen += 1
		if len(sk.command_args(ev)) > 0 do sk.fail_command(ui, "stopped")
	}
	testing.expect_value(t, sk.run_failure(ui), "app.txt:3: go stop: stopped")
	testing.expect_value(t, seen, 2)
	sk.remove(ui, widget)
	sk.add_command(ui, "poke", "again", Msg_.Save) // free again

	for n in sk.COMMAND_NAMES {
		testing.expectf(t, strings.contains(sk.COMMANDS_HELP, fmt.tprintf("\n  %s", n)), "%s is not in help", n)
		one := sk.create({quiet = true, ignore_args = true, no_window = true, commands = fmt.tprintf("%s ( ( ( ( ( ( (\n", n)})
		for sk.wait(one) {}
		testing.expectf(t, !strings.contains(sk.run_failure(one), "unknown command"), "%s: %s", n, sk.run_failure(one))
		sk.destroy(one)
	}
}
