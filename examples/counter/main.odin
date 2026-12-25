package counter

import "core:fmt"
import "../../gler"

// Odin has no closures, so a button carries an enum value, not a callback.
// A click from the mouse or from a `click` command arrives as the same event.
Msg :: enum {
	Decrement,
	Increment,
	Reset,
}

STYLE :: #load("counter.css", string)

App :: struct {
	label: gler.Node,
	dec:   gler.Node,
	count: int,
}

main :: proc() {
	ui := gler.create({title = "Counter", size = {360, 220}})
	gler.add_stylesheet(ui, "counter.css", STYLE)

	// Build the tree once (declarative)...
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text(id = "count", text = "0"),
		gler.row(id = "buttons", children = {
			gler.button(id = "dec", text = "−", on_click = Msg.Decrement),
			gler.button(id = "inc", text = "+", on_click = Msg.Increment),
		}),
		gler.button(id = "reset", text = "Reset", class = "ghost", on_click = Msg.Reset),
	}))

	// ...then change it through handles (retained). `loop` runs on the
	// desktop and in the browser alike, and destroys the UI when it ends.
	app := App{label = gler.find(ui, "count"), dec = gler.find(ui, "dec")}
	gler.set_disabled(ui, app.dec, true)
	gler.loop(ui, app, proc(ui: ^gler.UI, app: ^App, events: []gler.Event) {
		for ev in events {
			msg := gler.action(ev, Msg) or_continue
			switch msg {
			case .Decrement: app.count -= 1
			case .Increment: app.count += 1
			case .Reset:     app.count = 0
			}
			gler.set_text(ui, app.label, fmt.tprint(app.count))
			gler.set_disabled(ui, app.dec, app.count == 0)
		}
	})
}
