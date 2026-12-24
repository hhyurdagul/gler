#+build windows
package skald_tests

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import sk "../skald"

// What the test starts itself again as (uia_windows_test.odin): an app that
// puts an image on Windows' clipboard, whose images are bitmaps, and prints
// how it comes back.
clipboard_app :: proc() {
	ui, err := sk.try_create({title = "clipboard", ignore_args = true, no_control = true, no_system_fonts = true, gpu = .Off, titlebar = .System})
	if ui == nil {
		fmt.println("no UI:", err)
		return
	}
	defer sk.destroy(ui)
	_ = sk.add_rgba_image(ui, "a", 3, 2, CLIP_PIXELS[:])
	if why := sk.set_clipboard_image(ui, "a"); why != "" do fmt.println("not set:", why)
	if png, why := sk.clipboard_image(ui); why != "" {
		fmt.println("not read:", why)
	} else {
		if why = sk.add_image(ui, "b", png); why != "" do fmt.println("not a PNG:", why)
		a, _ := sk.find_canvas(ui, "a")
		b, _ := sk.find_canvas(ui, "b")
		was, _, _ := sk.canvas_pixels(a)
		now, w, h := sk.canvas_pixels(b)
		if w != 3 || h != 2 do fmt.println("size", w, h)
		else do for p, k in was do for c in 0 ..< 4 do if abs(int(now[k][c]) - int(p[c])) > 2 {
			fmt.println("pixel", k, now[k], "not", p)
			break
		}
	}
	sk.set_clipboard(ui, "text")
	_, why := sk.clipboard_image(ui)
	fmt.println(sk.clipboard(ui), why)
}

@(test)
clipboard_image_through_windows :: proc(t: ^testing.T) {
	if os.get_env("CI", context.temp_allocator) == "" {
		log.warn("not in CI: the clipboard is the user's")
		return
	}
	exe, _ := os.get_executable_path(context.temp_allocator)
	env, _ := os.environ(context.temp_allocator)
	state, out, _, err := os.process_exec({command = {exe}, env = with_var(env, "SKALD_TEST_APP=clipboard")}, context.temp_allocator)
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
