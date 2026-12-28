#+build windows, darwin
package gler_tests

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// HTML that another program put on the system's clipboard: a script of the system does,
// and an app with a window, which is this program started again (as in a11y_macos_test.odin
// and uia_windows_test.odin), prints what Gler gives.

@(init, private = "file")
clip_app_start :: proc "contextless" () {
	context = runtime.default_context()
	if os.get_env("GLER_CLIP_TEST_APP", context.temp_allocator) == "" do return
	_ = os.set_env("SDL_VIDEO_DRIVER", "windows" when ODIN_OS == .Windows else "cocoa")
	if ui, err := gler.try_create({title = "clipboard", ignore_args = true, no_control = true, no_system_fonts = true, gpu = .Off, titlebar = .System}); ui == nil {
		fmt.println("no window:", err)
	} else {
		fmt.println(gler.clipboard_html(ui))
		gler.set_clipboard(ui, "text")
		fmt.printfln("then %q %q", gler.clipboard(ui), gler.clipboard_html(ui))
		gler.destroy(ui)
	}
	os.exit(0)
}

@(test)
clipboard_html_of_another_program :: proc(t: ^testing.T) {
	if os.get_env("CI", context.temp_allocator) == "" {
		log.warn("not in CI: the clipboard is the user's")
		return
	}
	when ODIN_OS == .Windows {
		script := []string{"powershell", "-NoProfile", "-Command", "Set-Clipboard -AsHtml '<b>One</b> <i>two</i>'"}
	} else {
		script := []string{"osascript", "-e", "set the clipboard to {string:\"One two\", \u00abclass HTML\u00bb:\u00abdata HTML3C623E4F6E653C2F623E203C693E74776F3C2F693E\u00bb}"}
	}
	state, said, wrong, err := os.process_exec({command = script}, context.temp_allocator)
	testing.expectf(t, err == nil && state.exit_code == 0, "%s%s", said, wrong)
	exe, _ := os.get_executable_path(context.temp_allocator)
	env, _ := os.environ(context.temp_allocator)
	all := make([]string, len(env) + 1, context.temp_allocator)
	copy(all, env)
	all[len(env)] = "GLER_CLIP_TEST_APP=1"
	state, said, wrong, err = os.process_exec({command = {exe}, env = all}, context.temp_allocator)
	testing.expect(t, err == nil && state.exit_code == 0)
	out := string(said)
	testing.expectf(t, strings.contains(out, "<b>One</b> <i>two</i>") && !strings.contains(out, "StartFragment:") && strings.contains(out, `then "text" ""`), "%s%s", said, wrong)
}
