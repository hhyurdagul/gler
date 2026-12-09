// skald: command-line client for the agent socket of a running Skald app.
package main

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

USAGE :: `usage: skald [--socket PATH] <command> [args]

commands:
  ls                              list running apps
  hello                           app name, protocol version, frame, size
  snapshot                        print the UI tree
  click <#id>                     click a node, print the result and what changed
  pointer <move|down|up> <x> <y>  send a raw pointer event
  screenshot [file.png] [#id]     save a PNG of the window or one node (default: screenshot.png)
  explain <#id>                   show the rules, declarations and box behind a node
  stylesheet <name> <file|->      add or replace a stylesheet, print its errors
  errors                          print all stylesheet errors
  resize <w> <h>                  resize the window
  quit                            ask the app to exit
  raw '<json>'                    send a raw request line

The socket is --socket, else $SKALD_SOCKET, else the only app found by 'ls'.
`

main :: proc() {
	args := os.args[1:]
	socket := os.get_env("SKALD_SOCKET", context.allocator)
	if len(args) >= 2 && args[0] == "--socket" {
		socket = args[1]
		args = args[2:]
	}
	if len(args) == 0 || args[0] == "-h" || args[0] == "--help" || args[0] == "help" {
		fmt.print(USAGE)
		os.exit(0 if len(args) > 0 else 2)
	}

	cmd, rest := args[0], args[1:]
	if cmd == "ls" {
		for s in live_sockets() do fmt.println(s)
		return
	}

	req, ok := build_request(cmd, rest)
	if !ok {
		fmt.eprint(USAGE)
		os.exit(2)
	}

	if socket == "" {
		found := live_sockets()
		switch len(found) {
		case 0:
			fail("no running Skald app found (start one, or pass --socket)")
		case 1:
			socket = found[0]
		case:
			fail(fmt.tprintf("several apps are running, pick one with --socket:\n  %s", strings.join(found, "\n  ")))
		}
	}

	reply := request(socket, req)
	value, err := json.parse_string(reply, parse_integers = true)
	if err != nil do fail(fmt.tprintf("invalid reply: %s", reply))
	obj, is_obj := value.(json.Object)
	if !is_obj do fail(fmt.tprintf("invalid reply: %s", reply))
	if e, has_error := obj["error"]; has_error {
		fmt.eprintln("error:", e.(json.String) or_else reply)
		os.exit(1)
	}
	print_result(cmd, obj["ok"])
}

build_request :: proc(cmd: string, a: []string) -> (string, bool) {
	b := strings.builder_make()
	strings.write_string(&b, `{"id":1,"m":`)
	quote(&b, cmd)
	switch cmd {
	case "hello", "snapshot", "errors", "quit":
		if len(a) != 0 do return "", false
	case "click", "explain":
		if len(a) != 1 do return "", false
		strings.write_string(&b, `,"target":`)
		quote(&b, a[0])
	case "pointer":
		if len(a) != 3 do return "", false
		strings.write_string(&b, `,"action":`)
		quote(&b, a[0])
		fmt.sbprintf(&b, `,"x":%s,"y":%s`, a[1], a[2])
	case "screenshot":
		path := "screenshot.png"
		target := ""
		for x in a {
			if strings.has_prefix(x, "#") {
				target = x
			} else {
				path = x
			}
		}
		// The app may run in another directory: send an absolute path.
		abs := path
		if !strings.has_prefix(path, "/") {
			cwd, cwd_err := os.get_working_directory(context.allocator)
			if cwd_err != nil do fail(fmt.tprintf("cannot resolve %s: %v", path, cwd_err))
			abs = strings.concatenate({cwd, "/", path})
		}
		strings.write_string(&b, `,"path":`)
		quote(&b, abs)
		if target != "" {
			strings.write_string(&b, `,"target":`)
			quote(&b, target)
		}
	case "stylesheet":
		if len(a) != 2 do return "", false
		data: []byte
		err: os.Error
		if a[1] == "-" {
			data, err = os.read_entire_file(os.stdin, context.allocator)
		} else {
			data, err = os.read_entire_file(a[1], context.allocator)
		}
		if err != nil do fail(fmt.tprintf("cannot read %s: %v", a[1], err))
		strings.write_string(&b, `,"name":`)
		quote(&b, a[0])
		strings.write_string(&b, `,"css":`)
		quote(&b, string(data))
	case "resize":
		if len(a) != 2 do return "", false
		fmt.sbprintf(&b, `,"w":%s,"h":%s`, a[0], a[1])
	case "raw":
		if len(a) != 1 do return "", false
		return a[0], true
	case:
		return "", false
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b), true
}

print_result :: proc(cmd: string, ok: json.Value) {
	obj, is_obj := ok.(json.Object)
	switch {
	case cmd == "snapshot" && is_obj:
		fmt.print(obj["tree"].(json.String) or_else "")
	case cmd == "explain" && is_obj:
		fmt.print(obj["text"].(json.String) or_else "")
	case (cmd == "click" || cmd == "pointer") && is_obj:
		fmt.printfln("%s (frame %v)", obj["result"].(json.String) or_else "?", obj["frame"])
		if diff, has := obj["diff"].(json.Array); has {
			for d in diff do fmt.println(" ", d.(json.String) or_else "")
			if len(diff) == 0 do fmt.println("  no visible change")
		}
	case cmd == "screenshot" && is_obj:
		size := obj["size"].(json.Array) or_else nil
		if len(size) == 2 do fmt.printfln("%s %vx%v (frame %v)", obj["path"].(json.String) or_else "", size[0], size[1], obj["frame"])
	case (cmd == "errors" || cmd == "stylesheet") && is_obj:
		errs := obj["errors"].(json.Array) or_else nil
		for e in errs {
			eo := e.(json.Object) or_else nil
			fmt.printfln("%s:%v:%v: %s", eo["sheet"].(json.String) or_else "", eo["line"], eo["col"], eo["message"].(json.String) or_else "")
		}
		if len(errs) == 0 do fmt.println("no errors")
	case:
		data, _ := json.marshal(ok)
		fmt.println(string(data))
	}
}

// Sends one request line and returns the reply line.
request :: proc(path, line: string) -> string {
	fd, ok := dial(path)
	if !ok do fail(fmt.tprintf("cannot connect to %s: %s", path, posix.strerror()))
	defer posix.close(fd)
	out := strings.concatenate({line, "\n"})
	sent: int
	for sent < len(out) {
		remaining := out[sent:]
		n := posix.send(fd, raw_data(remaining), c.size_t(len(remaining)), {.NOSIGNAL})
		if n <= 0 do fail(fmt.tprintf("send failed: %s", posix.strerror()))
		sent += int(n)
	}
	reply := make([dynamic]u8)
	buf: [64 * 1024]u8
	for {
		n := posix.recv(fd, raw_data(buf[:]), len(buf), {})
		if n <= 0 do fail("connection closed before a reply")
		append(&reply, ..buf[:n])
		if reply[len(reply) - 1] == '\n' do break
	}
	return string(reply[:len(reply) - 1])
}

dial :: proc(path: string) -> (posix.FD, bool) {
	addr: posix.sockaddr_un
	if len(path) >= len(addr.sun_path) do return 0, false
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return 0, false
	if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK {
		posix.close(fd)
		return 0, false
	}
	return fd, true
}

// Sockets in the default directory that accept connections; stale ones are removed.
live_sockets :: proc() -> []string {
	dir := os.get_env("XDG_RUNTIME_DIR", context.allocator)
	if dir == "" do dir = strings.trim_right(os.get_env("TMPDIR", context.allocator), "/")
	if dir == "" do dir = "/tmp"
	dir = strings.concatenate({dir, "/skald"})
	entries, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil do return nil
	out := make([dynamic]string)
	for e in entries {
		if !strings.has_suffix(e.name, ".sock") do continue
		fd, ok := dial(e.fullpath)
		if ok {
			posix.close(fd)
			append(&out, e.fullpath)
		} else if posix.errno() == .ECONNREFUSED {
			posix.unlink(strings.clone_to_cstring(e.fullpath))
		}
	}
	return out[:]
}

quote :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for ch in transmute([]u8)s {
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, `\u%04x`, ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

fail :: proc(msg: string) -> ! {
	fmt.eprintln("skald:", msg)
	os.exit(1)
}
