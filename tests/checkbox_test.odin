package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(test)
checkbox_and_toggle_flip :: proc(t: ^testing.T) {
	commands := `
click #agree
expect #agree:checked
key space
key tab
key space
expect #dark:checked
key enter
expect #dark:checked
click #locked
`
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "boxes.txt", commands = commands})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.checkbox("I agree", id = "agree"),
		gler.toggle("Dark mode", id = "dark"),
		gler.checkbox("Locked", id = "locked", disabled = true),
	}))
	changes := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, changes, 3) // click, space, space: enter and the disabled box change nothing
	testing.expect(t, gler.is_checked(ui, gler.find(ui, "dark")))
	testing.expect(t, !gler.is_checked(ui, gler.find(ui, "agree")))
	testing.expect(t, !gler.is_checked(ui, gler.find(ui, "locked")))

	// The app sets it without a Change event; the tree shows the state.
	gler.set_checked(ui, gler.find(ui, "agree"), true)
	testing.expect_value(t, len(gler.poll(ui)), 0)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `checkbox #agree "I agree" checked`), "tree:\n%s", tree)
}

@(test)
checkbox_draws_its_indicator :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 10px; gap: 10px }
`, {300, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.checkbox("Label", id = "off"),
		gler.checkbox("Label", checked = true, id = "on"),
		gler.toggle("Label", on = true, id = "switch"),
	}))
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	r_off := gler.rect(ui, gler.find(ui, "off"))
	r_on := gler.rect(ui, gler.find(ui, "on"))
	r_sw := gler.rect(ui, gler.find(ui, "switch"))
	// Checked: filled with the accent color near its corner; unchecked: empty inside.
	center := r_on.y + r_on.h / 2
	testing.expect_value(t, raster.pixel(&canvas, int(r_on.x + 4), int(center - 4)), [4]u8{47, 111, 237, 255})
	testing.expect_value(t, raster.pixel(&canvas, int(r_off.x + 4), int(r_off.y + r_off.h / 2)), [4]u8{255, 255, 255, 255})
	// The toggle's track is accent-colored at its left end; its knob (white) is at the right.
	testing.expect_value(t, raster.pixel(&canvas, int(r_sw.x + 4), int(r_sw.y + r_sw.h / 2)), [4]u8{47, 111, 237, 255})
	// The label starts after the indicator.
	testing.expect(t, r_on.w > 16 + 8 + 20)
}

// In right-to-left text a checkbox's and a toggle's indicator come first
// in reading order: at the right edge, the label at the left; a toggle
// that is on has its knob at the left.
@(test)
indicators_mirror_in_right_to_left_text :: proc(t: ^testing.T) {
	for rtl in ([]bool{false, true}) {
		ui := new_ui(`:root { background: #ffffff } checkbox, toggle { width: 200px; accent-color: #ff0000; color: #000000 } .rtl { direction: rtl }`)
		cls := "rtl" if rtl else ""
		cb := gler.mount(ui, gler.col(children = {gler.checkbox("Label", true, id = "cb", class = cls), gler.toggle("Switch", true, id = "tg", class = cls)}))
		_ = cb
		canvas := gler.render(ui)
		for id in ([]string{"cb", "tg"}) {
			r := gler.rect(ui, gler.find(ui, id))
			min_red, max_red: f64 = 1e9, -1e9
			for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
				p := canvas.pixels[y * canvas.w + x]
				if p.r > 200 && p.g < 60 && p.b < 60 {
					min_red, max_red = min(min_red, f64(x)), max(max_red, f64(x))
				}
			}
			if rtl {
				testing.expectf(t, min_red > f64(r.x + r.w - 60), "rtl #%s: the indicator spans %v-%v in %v", id, min_red, max_red, r)
			} else {
				testing.expectf(t, max_red < f64(r.x + 60), "ltr #%s: the indicator spans %v-%v in %v", id, min_red, max_red, r)
			}
		}
		raster.destroy_canvas(&canvas)
		gler.destroy(ui)
	}
}

// A checkbox may be neither checked nor not: CSS, the tree and assistive
// technology say so, and a click checks it.
@(test)
checkbox_indeterminate :: proc(t: ^testing.T) {
	ui := new_ui("checkbox:indeterminate { opacity: 0.5 }", {200, 100})
	defer gler.destroy(ui)
	all := gler.mount(ui, gler.checkbox("All", true))
	gler.set_indeterminate(ui, all, true)
	gler.update(ui)
	testing.expect(t, gler.is_indeterminate(ui, all) && !gler.is_checked(ui, all))
	testing.expect_value(t, gler.computed_style(ui, all).opacity, 0.5)
	testing.expect(t, strings.contains(gler.snapshot_text(ui, context.temp_allocator), `"All" indeterminate`))
	testing.expect(t, .Indeterminate in gler.a11y_tree(ui)[1].states && .Checked not_in gler.a11y_tree(ui)[1].states)
	clear(&ui.events)
	gler.click(ui, all)
	testing.expect(t, gler.is_checked(ui, all) && !gler.is_indeterminate(ui, all))
	gler.set_indeterminate(ui, all, true)
	gler.set_checked(ui, all, false)
	testing.expect(t, !gler.is_checked(ui, all) && !gler.is_indeterminate(ui, all))
}
