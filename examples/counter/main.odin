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

App :: struct {
	label: sk.Node,
	dec:   sk.Node,
	count: int,
}

main :: proc() {
	ui := sk.create({title = "Counter", size = {360, 220}})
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

	// ...then change it through handles (retained). `loop` runs on the
	// desktop and in the browser alike, and destroys the UI when it ends.
	app := App{label = sk.find(ui, "count"), dec = sk.find(ui, "dec")}
	sk.set_disabled(ui, app.dec, true)
	sk.loop(ui, app, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
		for ev in events {
			msg := sk.action(ev, Msg) or_continue
			switch msg {
			case .Decrement: app.count -= 1
			case .Increment: app.count += 1
			case .Reset:     app.count = 0
			}
			sk.set_text(ui, app.label, fmt.tprint(app.count))
			sk.set_disabled(ui, app.dec, app.count == 0)
		}
	})
}
