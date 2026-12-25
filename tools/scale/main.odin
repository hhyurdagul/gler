// A large tree for the benchmark (`make bench`, tools/scale/bench.txt):
// SCALE_ITEMS rows of a wrapping grid (four nodes each), a spinner animating
// above them. Each `+` counts its row up. Not an example: it only measures.
package scale

import "core:fmt"
import "../../gler"

// 2,500 items: about 10,000 nodes.
SCALE_ITEMS :: #config(SCALE_ITEMS, 2500)

Msg :: enum {
	Bump,
}

STYLE :: `
#root { padding: 12px; gap: 8px; background-color: #101418; color: #e6e6e6; height: 100%; }
#head { gap: 12px; align-items: center; }
#spin { width: 24px; height: 24px; background-color: #4aa3ff; border-radius: 6px; animation: spin 1s linear infinite; }
@keyframes spin { from { transform: rotate(0deg); } to { transform: rotate(360deg); } }
#grid { flex-wrap: wrap; gap: 6px; overflow: auto; flex: 1; align-content: flex-start; }
.item { width: 180px; padding: 6px 8px; gap: 8px; align-items: center; background-color: #1b222b; border-radius: 6px; border: 1px solid #2a3440; }
.item:nth-child(odd) { background-color: #1e2630; }
.item:hover { background-color: #2a3644; border-color: #4aa3ff; }
.item .name { flex: 1; font-size: 13px; }
.item .n { font-size: 12px; color: #8fa3b8; }
.item button { padding: 2px 8px; font-size: 12px; }
`

App :: struct {
	counts: []int,
	labels: []gler.Node,
}

main :: proc() {
	ui := gler.create({title = "Scale", size = {1200, 900}})
	gler.add_stylesheet(ui, "scale.css", STYLE)
	items := make([]gler.Desc, SCALE_ITEMS, context.temp_allocator)
	for &it, k in items {
		it = gler.row(id = fmt.tprintf("i%d", k), class = "item", children = {
			gler.text(fmt.tprintf("Item number %d", k), class = "name"),
			gler.text("0", id = fmt.tprintf("n%d", k), class = "n"),
			gler.button("+", Msg.Bump, data = k, id = fmt.tprintf("b%d", k)),
		})
	}
	gler.mount(ui, gler.col(id = "root", children = {
		gler.row(id = "head", children = {gler.col(id = "spin"), gler.text(fmt.tprintf("%d items", SCALE_ITEMS), id = "title")}),
		gler.row(id = "grid", children = items),
	}))
	app := App{counts = make([]int, SCALE_ITEMS), labels = make([]gler.Node, SCALE_ITEMS)}
	for k in 0 ..< SCALE_ITEMS do app.labels[k] = gler.find(ui, fmt.tprintf("n%d", k))
	gler.loop(ui, app, proc(ui: ^gler.UI, app: ^App, events: []gler.Event) {
		for ev in events {
			_ = gler.action(ev, Msg) or_continue
			k := ev.action.data
			app.counts[k] += 1
			gler.set_text(ui, app.labels[k], fmt.tprint(app.counts[k]))
		}
	})
}
