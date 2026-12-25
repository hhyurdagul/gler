#+build windows, darwin
package gler_tests

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
@(require) import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import SDL "vendor:sdl3"
import "../gler"

// Dragging out of a real window (gler/drag_windows.odin, drag_darwin.odin): an
// app in a process of its own, whose mouse a thread moves as a hand would
// (`hand`, drag_hand_*_test.odin), drags onto itself and clicks after. In CI
// only: the mouse is the user's.

// Held by a test whose app's window must be the one on the screen where it is (a
// point looked up, the mouse pressed there).
@(private)
screen_lock: sync.Mutex

@(private)
Hand :: enum {Move, Down, Drag, Up}

@(init, private = "file")
start :: proc "contextless" () {
	context = runtime.default_context()
	if os.get_env("GLER_DRAG_TEST_APP", context.temp_allocator) == "" do return
	_ = os.set_env("SDL_VIDEO_DRIVER", "windows" when ODIN_OS == .Windows else "cocoa")
	drag_app()
	os.exit(0)
}

@(private = "file")
Dm :: enum {Ready, Click, Give_Up}

@(private = "file")
stage: string = "before its window"

// Ends the app at once: a usual exit can wait for what its first thread is stuck in.
@(private = "file")
leave :: proc(code: int) {
	when ODIN_OS == .Darwin do posix._exit(i32(code))
	else do os.exit(code)
}

// What the hand does and the app hears, and when (ms).
@(private = "file")
began: time.Tick
@(private = "file")
note :: proc(what: ..any) {
	fmt.printf("[%d] ", int(time.duration_milliseconds(time.tick_since(began))))
	fmt.println(..what)
}
@(private = "file")
hear :: proc "c" (data: rawptr, e: ^SDL.Event) -> bool {
	context = runtime.default_context()
	#partial switch e.type {
	case .MOUSE_BUTTON_DOWN: note("SDL: down")
	case .MOUSE_BUTTON_UP:   note("SDL: up")
	}
	return true
}

@(private = "file")
drag_app :: proc() {
	began = time.tick_now()
	thread.run(proc() {
		time.sleep(40 * time.Second)
		fmt.println("stuck", stage)
		leave(3)
	})
	ui, err := gler.try_create({title = "Drags", size = {300, 200}, quiet = true, ignore_args = true, no_system_fonts = true, no_control = true, gpu = .Off, titlebar = .System})
	if ui == nil {
		fmt.println("no window:", err)
		return
	}
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#a, #in, #ok { width: 300px; height: 60px; }")
	gler.mount(ui, gler.col(id = "a", children = {gler.text("Drag me")}))
	gler.mount(ui, gler.input(id = "in"))
	gler.mount(ui, gler.button("OK", Dm.Click, id = "ok"))
	_ = SDL.AddEventWatch(hear, nil)
	gler.set_draggable(ui, gler.find(ui, "a"), true)
	stage = "before it was on screen"
	gler.after(ui, 500, Dm.Ready) // (a window that opens in peace has nothing to tell)
	ready: for gler.wait(ui) do for ev in gler.poll(ui) do if msg, ok := gler.action(ev, Dm); ok && msg == .Ready do break ready
	stage = "in a drag"
	x, y: i32
	_ = SDL.GetWindowPosition(ui.window.os.handle, &x, &y)
	at := [2]f32{f32(x), f32(y)}
	thread.run_with_poly_data(at, proc(at: [2]f32) {
		time.sleep(1500 * time.Millisecond)
		drag :: proc(from, to: [2]f32) {
			hand(.Move, from)
			time.sleep(200 * time.Millisecond)
			note("hand down")
			hand(.Down, from)
			for k in 1 ..= 20 {
				time.sleep(40 * time.Millisecond)
				hand(.Drag, from + (to - from) * f32(k) / 20)
			}
			time.sleep(500 * time.Millisecond)
			note("hand up")
			hand(.Up, to)
			time.sleep(1200 * time.Millisecond)
		}
		// (The first click into a window that is not the active one only makes it so, on macOS.)
		hand(.Move, at + {150, 190})
		hand(.Down, at + {150, 190})
		time.sleep(100 * time.Millisecond)
		hand(.Up, at + {150, 190})
		time.sleep(time.Second)
		drag(at + {50, 30}, at + {120, 90}) // text into the field
		drag(at + {50, 30}, at + {120, 30}) // a file onto itself
		hand(.Move, at + {100, 150})
		time.sleep(200 * time.Millisecond)
		hand(.Down, at + {100, 150})
		time.sleep(100 * time.Millisecond)
		hand(.Up, at + {100, 150})
		// A release that got lost leaves the system's drag going, and the app in it.
		time.sleep(5 * time.Second)
		fmt.println("stuck", stage)
		leave(3)
	})
	gler.after(ui, 20_000, Dm.Give_Up)
	exe, _ := os.get_executable_path(context.temp_allocator)
	exe = strings.clone(exe)
	n := 0
	for gler.wait(ui) do for ev in gler.poll(ui) {
		#partial switch ev.kind {
		case .Drag_Start:
			n += 1
			note("to start")
			fmt.println("start", gler.start_drag(ui, "héllo") if n == 1 else gler.start_drag(ui, files = {exe}))
			wx, wy: i32
			_ = SDL.GetWindowPosition(ui.window.os.handle, &wx, &wy)
			fmt.println("(at", ev.pos, "of the window at", wx, wy, "and once at", at, ")")
		case .Drag_End:
			note("over")
			fmt.println("end", ev.dropped)
		case .Drop:     fmt.println("drop", len(ev.files) == 1 && strings.equal_fold(ev.files[0].name, exe), ev.pos, ev.text)
		case .Change:   fmt.println("text", gler.get_text(ui, ev.node))
		case .Action:
			msg, _ := gler.action(ev, Dm)
			fmt.println("click" if msg == .Click else "gave up")
			gler.quit(ui)
		}
	}
}

@(test)
dragging_out_of_a_real_window :: proc(t: ^testing.T) {
	if os.get_env("CI", context.temp_allocator) == "" {
		log.warn("not in CI: the mouse is the user's")
		return
	}
	exe, _ := os.get_executable_path(context.temp_allocator)
	env, _ := os.environ(context.temp_allocator)
	whole := make([]string, len(env) + 1, context.temp_allocator)
	copy(whole, env)
	whole[len(env)] = "GLER_DRAG_TEST_APP=1"
	sync.guard(&screen_lock)
	// (What a drop did and that the drag ended may come in either order.)
	whats_missing :: proc(s: string) -> string {
		for want in ([]string{"start \n", "text héllo", "drop true", "click"}) do if !strings.contains(s, want) do return want
		return "" if strings.count(s, "end true") == 2 else "end true, twice"
	}
	// A busy machine moves the mouse late, and other tests' windows come under it:
	// up to three tries, and a note on GitHub's page of the run for each that failed.
	said: string
	for try in 1 ..= 3 {
		state, out, errors, err := os.process_exec({command = {exe}, env = whole}, context.temp_allocator)
		hand(.Up, {1, 1})
		hand(.Move, {1, 1}) // out of the way: the next window would open under it, a tooltip showing
		missing := whats_missing(string(out))
		if err == nil && state.exit_code == 0 && missing == "" do return
		said = fmt.tprintf("try %d: exit %d, %v, no %q in: %s %s", try, state.exit_code, err, missing, string(out), string(errors))
		one_line, _ := strings.replace_all(said, "\n", "; ", context.temp_allocator)
		fmt.printfln("\n::warning title=dragging_out_of_a_real_window::%s", one_line)
	}
	testing.expectf(t, false, "%s", said)
}
