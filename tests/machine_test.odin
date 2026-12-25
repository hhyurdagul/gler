package gler_tests

import "base:runtime"
import "core:log"
import "core:os"
import "core:testing"
import "../gler"

// Tests must not depend on the machine running them. Two things differ from
// machine to machine and are handled here (and by Config.no_system_fonts for
// text, see new_ui):
//
// - An exported GLER_A11Y would decide for every headless test UI whether
//   it joins the user's accessibility bus; it is unset, so test UIs stay off
//   unless a test names a bus itself (Config.a11y_bus, tests/dbus_test.odin).
// - Without a GPU adapter the GPU parity tests cannot run. That is a warning
//   in the log, not a silent pass, and a failure when GLER_REQUIRE_GPU=1
//   (set it where a GPU is expected, e.g. before trusting a green run as proof
//   the renderers agree).

@(init)
pin_machine_env :: proc "contextless" () {
	context = runtime.default_context()
	_ = os.unset_env("GLER_A11Y")
}

// Reports that the test cannot run its GPU half (no adapter; the caller
// returns). Fails the test when GLER_REQUIRE_GPU=1.
no_gpu :: proc(t: ^testing.T, test: string) {
	if os.get_env("GLER_REQUIRE_GPU", context.temp_allocator) == "1" {
		testing.expectf(t, false, "%s: no GPU adapter, and GLER_REQUIRE_GPU=1", test)
	} else {
		log.warnf("%s: no GPU adapter; the CPU/GPU comparison did NOT run (GLER_REQUIRE_GPU=1 makes this a failure)", test)
	}
}

// Characters Inter lacks measure the same on every machine with
// Config.no_system_fonts: the system fonts are not even listed, so each takes
// Inter's .notdef advance whatever fonts are installed.
@(test)
no_system_fonts_measures_missing_glyphs_with_inter :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
.max { display: grid; grid-template-columns: max-content }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(class = "max", children = {gler.text("日", id = "a")}),
		gler.col(class = "max", children = {gler.text("本", id = "b")}),
		gler.col(class = "max", children = {gler.text("日本", id = "ab")}),
	}))
	gler.update(ui)
	w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}
	testing.expect(t, w(ui, "a") > 0)
	testing.expect_value(t, w(ui, "a"), w(ui, "b"))
	testing.expect_value(t, w(ui, "ab"), 2 * w(ui, "a"))
	testing.expect_value(t, len(ui.fonts.system), 0)
}
