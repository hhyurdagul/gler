package counter

import "core:fmt"
import sk "../../skald"

// Odin has no closures, so a button carries an enum value, not a callback.
// A click from the mouse or from a `click` command arrives as the same event.
Msg :: enum {
	Decrement,
	Increment,
	Reset,
}

STYLE :: #load("counter.css", string)

main :: proc() {
	ui := sk.create({title = "Counter", size = {360, 220}})
	defer sk.destroy(ui)

	sk.add_stylesheet(ui, "counter.css", STYLE)

	// Build the tree once (declarative)...
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text(id = "count", text = "0"),
		sk.row(id = "buttons", children = {
			sk.button(id = "dec", text = "−", on_click = Msg.Decrement),
			sk.button(id = "inc", text = "+", on_click = Msg.Increment),
		}),
		sk.button(id = "reset", text = "Reset", class = "ghost", on_click = Msg.Reset),
	}))

	// ...then change it through handles (retained).
	label := sk.find(ui, "count")
	dec := sk.find(ui, "dec")
	sk.set_disabled(ui, dec, true)

	count := 0
	for sk.wait(ui) {
		defer free_all(context.temp_allocator)

		for ev in sk.poll(ui) {
			msg := sk.action(ev, Msg) or_continue
			switch msg {
			case .Decrement: count -= 1
			case .Increment: count += 1
			case .Reset:     count = 0
			}
			sk.set_text(ui, label, fmt.tprint(count))
			sk.set_disabled(ui, dec, count == 0)
		}
	}
}
