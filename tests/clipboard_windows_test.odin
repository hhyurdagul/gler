#+build windows
package gler_tests

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// What the test starts itself again as (uia_windows_test.odin): an app that
// puts an image on Windows' clipboard, whose images are bitmaps, and prints
// how it comes back.
clipboard_app :: proc() {
	ui, err := gler.try_create({title = "clipboard", ignore_args = true, no_control = true, no_system_fonts = true, gpu = .Off, titlebar = .System})
	if ui == nil {
		fmt.println("no UI:", err)
		return
	}
	defer gler.destroy(ui)
	_ = gler.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:])
	if why := gler.set_clipboard_image(ui, "a"); why != "" do fmt.println("not set:", why)
	if png, why := gler.clipboard_image(ui); why != "" {
		fmt.println("not read:", why)
	} else {
		if why = gler.add_image(ui, "b", png); why != "" do fmt.println("not a PNG:", why)
		a, _ := gler.find_canvas(ui, "a")
		b, _ := gler.find_canvas(ui, "b")
		was, _, _ := gler.canvas_pixels(a)
		now, w, h := gler.canvas_pixels(b)
		if w != 3 || h != 2 do fmt.println("size", w, h)
		else do for p, k in was do for c in 0 ..< 4 do if abs(int(now[k][c]) - int(p[c])) > 2 {
			fmt.println("pixel", k, now[k], "not", p)
			break
		}
	}
	gler.set_clipboard(ui, "text")
	_, why := gler.clipboard_image(ui)
	fmt.println(gler.clipboard(ui), why)
}

@(test)
clipboard_image_through_windows :: proc(t: ^testing.T) {
	if os.get_env("CI", context.temp_allocator) == "" {
		log.warn("not in CI: the clipboard is the user's")
		return
	}
	exe, _ := os.get_executable_path(context.temp_allocator)
	env, _ := os.environ(context.temp_allocator)
	state, out, _, err := os.process_exec({command = {exe}, env = with_var(env, "GLER_TEST_APP=clipboard")}, context.temp_allocator)
	testing.expect(t, err == nil && state.exit_code == 0)
	testing.expect_value(t, strings.trim_space(string(out)), "text no image on the clipboard")
}

@(private = "file")
with_var :: proc(env: []string, v: string) -> []string {
	out := make([]string, len(env) + 1, context.temp_allocator)
	copy(out, env)
	out[len(env)] = v
	return out
}
