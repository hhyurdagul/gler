// A long document for the benchmark (`make bench`, tools/doc/bench.txt),
// shaped like an editor: a sidebar of pages, a title field, a page of
// DOC_BLOCKS blocks (headings, paragraphs, lists, quotes, code) in a
// scrolling column, and a textarea holding a long draft. Clicking a page in
// the sidebar marks one block as selected. Not an example: it only measures.
package doc

import "core:fmt"
import "core:strings"
import "../../gler"

DOC_BLOCKS :: #config(DOC_BLOCKS, 1500)
DOC_PAGES :: 200

Msg :: enum {
	Select,
}

STYLE :: `
#root { height: 100%; background-color: #fbfbfa; color: #37352f; font-size: 15px; }
#side { width: 240px; flex-shrink: 0; overflow: auto; background-color: #f7f6f3; padding: 8px 6px; gap: 1px; }
.page { padding: 4px 10px; border-radius: 4px; font-size: 14px; color: #5f5e5b; }
.page:hover { background-color: #ebeae6; }
#main { flex: 1; gap: 10px; padding: 24px 48px; }
#title { font-size: 30px; font-weight: 700; border-width: 0; background-color: transparent; padding: 0; }
#body { flex: 1; overflow: auto; gap: 6px; padding-right: 12px; }
.h { font-size: 22px; font-weight: 600; margin-top: 14px; }
.p { line-height: 1.6; }
.li { padding-left: 22px; line-height: 1.5; }
.quote { border-left: 3px solid #37352f; padding-left: 14px; font-style: italic; }
.code { background-color: #f1f1ef; padding: 10px 14px; border-radius: 4px; font-size: 13px; white-space: pre; }
.block:hover { background-color: #f1f1ef; }
.block.selected { background-color: #e3efff; }
#draft { height: 180px; flex-shrink: 0; line-height: 1.5; }
`

WORDS := []string{
	"the", "framework", "draws", "every", "pixel", "itself", "layout", "runs", "once", "per", "frame", "and",
	"text", "wraps", "at", "word", "boundaries", "while", "styles", "cascade", "from", "rules", "to", "nodes",
	"a", "retained", "tree", "keeps", "state", "between", "updates", "so", "only", "what", "changed", "is",
	"painted", "again", "editors", "hold", "long", "documents", "with", "headings", "lists", "quotes", "code",
}

// A deterministic sentence of `n` words, from `seed`.
sentence :: proc(seed: ^u32, n: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for k in 0 ..< n {
		seed^ = seed^ * 1664525 + 1013904223
		w := WORDS[int(seed^ >> 16) % len(WORDS)]
		if k > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, w)
	}
	strings.write_byte(&b, '.')
	return strings.to_string(b)
}

main :: proc() {
	ui := gler.create({title = "Doc", size = {1280, 900}})
	gler.add_stylesheet(ui, "doc.css", STYLE)
	seed: u32 = 7
	pages := make([]gler.Desc, DOC_PAGES, context.temp_allocator)
	for &p, k in pages do p = gler.clickable(gler.row(id = fmt.tprintf("pg%d", k), class = "page", children = {gler.text(fmt.tprintf("Page %d: %s", k, sentence(&seed, 2)))}), Msg.Select, data = k)
	blocks := make([]gler.Desc, DOC_BLOCKS, context.temp_allocator)
	for &b, k in blocks {
		id := fmt.tprintf("blk%d", k)
		switch k % 10 {
		case 0:    b = gler.text(sentence(&seed, 5), id = id, class = "block h")
		case 3, 4: b = gler.text(sentence(&seed, 12), id = id, class = "block li")
		case 6:    b = gler.text(sentence(&seed, 30), id = id, class = "block quote")
		case 8:    b = gler.text(fmt.tprintf("for k in 0 ..< %d {{\n\tvalue += k * %d\n}}", k, k % 7), id = id, class = "block code")
		case:      b = gler.text(fmt.tprintf("%s %s %s", sentence(&seed, 25), sentence(&seed, 18), sentence(&seed, 22)), id = id, class = "block p")
		}
	}
	draft := strings.builder_make(context.temp_allocator)
	for k in 0 ..< 300 {
		strings.write_string(&draft, sentence(&seed, 20))
		strings.write_string(&draft, "\n" if k % 4 == 3 else " ")
	}
	gler.mount(ui, gler.row(id = "root", children = {
		gler.col(id = "side", children = pages),
		gler.col(id = "main", children = {
			gler.input("A long document", id = "title"),
			gler.col(id = "body", children = blocks),
			gler.textarea(strings.to_string(draft), id = "draft"),
		}),
	}))
	selected := new(gler.Node)
	gler.loop(ui, selected, proc(ui: ^gler.UI, selected: ^^gler.Node, events: []gler.Event) {
		for ev in events {
			_ = gler.action(ev, Msg) or_continue
			if gler.is_valid(ui, selected^^) do gler.set_class(ui, selected^^, "selected", false)
			selected^^ = gler.find(ui, fmt.tprintf("blk%d", ev.action.data * 7 % DOC_BLOCKS))
			gler.set_class(ui, selected^^, "selected", true)
		}
	})
}
