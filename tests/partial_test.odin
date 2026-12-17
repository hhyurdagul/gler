package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// A window draws again only the part of its frame that changed, over the
// frame before. Each scene goes through changes; after each one the frame is
// drawn so on a GPU session that keeps its frames (each over the one before,
// so that what a partial frame leaves wrong stays wrong), and whole on
// another GPU, and the two must be the same to the bit: a damage found too
// small leaves pixels of the frame before. Skipped without a GPU adapter.

@(private = "file")
Expect :: enum {
	Any,
	Partial, // some of the frame, not all
	Full,
	None, // nothing drawn
}

@(private = "file")
Step :: struct {
	change: proc(ui: ^sk.UI),
	expect: Expect,
}

@(private = "file")
Scene :: struct {
	name:  string,
	css:   string,
	size:  [2]int,
	build: proc(ui: ^sk.UI),
	steps: []Step,
}

@(private = "file")
tick :: proc(ui: ^sk.UI) {
	sk.step_clock(ui, 16)
}

@(private = "file")
toggle :: proc(ui: ^sk.UI, id, class: string) {
	n := sk.find(ui, id)
	sk.set_class(ui, n, class, !sk.has_class(ui, n, class))
}

@(private = "file")
solid_png :: proc(w, h: int, color: [4]u8) -> []byte {
	c := raster.make_canvas(w, h, color, context.temp_allocator)
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

@(private = "file")
move_to :: proc(ui: ^sk.UI, id: string) {
	r := sk.rect(ui, sk.find(ui, id))
	sk.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
}

@(private = "file")
wheel :: proc(ui: ^sk.UI, id: string, dy: f32) {
	r := sk.rect(ui, sk.find(ui, id))
	sk.pointer_wheel(ui, {r.x + 20, r.y + 20}, {0, dy})
}

@(private = "file")
SCENES := []Scene {
	{
		// Over CULL_LINES lines: only those that show paint.
		name = "long paragraph scrolled",
		css = `:root { background: #fff } #s { height: 120px; overflow: auto; padding: 4px } #p { text-shadow: 1px 1px 2px #888 } #p.red { color: #c00 }`,
		size = {200, 140},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "s", children = {sk.text(strings.repeat("Lines of a very long paragraph that wraps a lot. ", 120, context.temp_allocator), id = "p")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {wheel(ui, "s", 40)}, .Any},
			{proc(ui: ^sk.UI) {wheel(ui, "s", 333)}, .Any},
			{proc(ui: ^sk.UI) {wheel(ui, "s", -97)}, .Any},
			{proc(ui: ^sk.UI) {toggle(ui, "p", "red")}, .Any},
			{proc(ui: ^sk.UI) {wheel(ui, "s", 2000)}, .Any},
		},
	},
	{
		name = "opacity and scale animation",
		css = `
:root { background: #fff }
#root { padding: 20px; align-items: flex-start }
#pulse { width: 60px; height: 40px; background: #36c; border: 2px solid #000; animation: pulse 300ms linear infinite alternate }
#pulse > .in { width: 20px; height: 10px; background: #fc0 }
#still { width: 50px; height: 20px; background: #c33; margin-top: 12px }
@keyframes pulse { from { opacity: 1; scale: 1 } to { opacity: 0.4; scale: 1.3 } }
`,
		size = {240, 160},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "pulse", children = {sk.col(class = "in")}), sk.col(id = "still")}))
		},
		steps = {{tick, .Partial}, {tick, .Partial}, {tick, .Partial}, {tick, .Partial}, {tick, .Partial}, {proc(ui: ^sk.UI) {}, .None}},
	},
	{
		name = "caret blink",
		css = `:root { background: #fff } #root { padding: 10px } #f { width: 140px }`,
		size = {240, 100},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.input(value = "some text", id = "f"), sk.text("below")}))
			sk.focus(ui, sk.find(ui, "f"))
		},
		steps = {
			{proc(ui: ^sk.UI) {sk.step_clock(ui, 500)}, .Partial},
			{proc(ui: ^sk.UI) {sk.step_clock(ui, 500)}, .Partial},
			{proc(ui: ^sk.UI) {sk.step_clock(ui, 500)}, .Partial},
		},
	},
	{
		name = "hover on rows",
		css = `
:root { background: #fff }
#root { padding: 8px; gap: 2px }
.row { height: 20px; background: #eee; padding: 2px 6px; border-radius: 4px }
.row:hover { background: #9cf; color: #003 }
`,
		size = {200, 140},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {
				sk.col(id = "r0", class = "row", children = {sk.text("first")}),
				sk.col(id = "r1", class = "row", children = {sk.text("second")}),
				sk.col(id = "r2", class = "row", children = {sk.text("third")}),
				sk.col(id = "r3", class = "row", children = {sk.text("fourth")}),
			}))
		},
		steps = {
			{proc(ui: ^sk.UI) {move_to(ui, "r0")}, .Partial},
			{proc(ui: ^sk.UI) {move_to(ui, "r2")}, .Partial},
			{proc(ui: ^sk.UI) {move_to(ui, "r3")}, .Partial},
			{proc(ui: ^sk.UI) {sk.pointer_move(ui, {-1, -1})}, .Partial},
		},
	},
	{
		name = "text changing length",
		css = `:root { background: #fff } #root { padding: 10px; gap: 4px } #n { font-size: 18px } #after { background: #ddd }`,
		size = {220, 100},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.text("7", id = "n"), sk.row(children = {sk.text("track 7 of 128", id = "t"), sk.text(" next", id = "after")})}))
		},
		steps = {
			{proc(ui: ^sk.UI) {sk.set_text(ui, sk.find(ui, "n"), "7 of 128")}, .Partial},
			{proc(ui: ^sk.UI) {sk.set_text(ui, sk.find(ui, "t"), "track 12")}, .Partial},
			{proc(ui: ^sk.UI) {sk.set_text(ui, sk.find(ui, "n"), "x")}, .Partial},
		},
	},
	{
		name = "nodes moving",
		css = `
:root { background: #fff }
#root { padding: 10px; gap: 6px; align-items: flex-start }
#line { gap: 4px }
.b { width: 30px; height: 30px; background: #0a0; border-radius: 6px }
#a.wide { width: 70px }
#m.right { margin-left: 60px }
`,
		size = {240, 120},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {
				sk.row(id = "line", children = {sk.col(id = "a", class = "b"), sk.col(class = "b"), sk.col(class = "b")}),
				sk.col(id = "m", class = "b"),
				sk.text("static text"),
			}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "a", "wide")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "m", "right")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "a", "wide")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "m", "right")}, .Partial},
		},
	},
	{
		name = "scrolling a list",
		css = `
:root { background: #fff }
#root { padding: 10px }
#list { height: 100px; overflow: auto; border: 1px solid #888; border-radius: 6px }
.item { height: 18px; flex-shrink: 0; padding: 0 4px }
.item:nth-child(odd) { background: #eef }
`,
		size = {200, 260},
		build = proc(ui: ^sk.UI) {
			items := make([]sk.Desc, 20, context.temp_allocator)
			for &it, k in items do it = sk.col(class = "item", children = {sk.text(fmt.tprintf("item %d", k))})
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "list", children = items), sk.text("below the list")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {wheel(ui, "list", 30)}, .Partial},
			{proc(ui: ^sk.UI) {wheel(ui, "list", 7.5)}, .Partial},
			{proc(ui: ^sk.UI) {wheel(ui, "list", -21)}, .Partial},
		},
	},
	{
		name = "blurred group moving by static content",
		css = `
:root { background: #fff }
#root { padding: 20px; flex-direction: row; align-items: flex-start }
#blur { filter: blur(3px); width: 40px; height: 30px; background: #e33; border: 3px solid #333; animation: slide 200ms linear infinite alternate }
#blur.more { filter: blur(6px) drop-shadow(4px 6px 2px #000) }
#blur.faint { opacity: 0.5 }
#static { width: 40px; height: 30px; background: #33e }
@keyframes slide { from { translate: 0 0 } to { translate: 30px 6px } }
`,
		size = {200, 100},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "blur"), sk.col(id = "static")}))
		},
		steps = {
			{tick, .Partial},
			{tick, .Partial},
			{tick, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "blur", "more")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "blur", "faint")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "blur", "more")}, .Partial},
		},
	},
	{
		name = "backdrop-filter over changing content",
		css = `
:root { background: #fff }
#stage { position: relative; width: 220px; height: 120px }
#under { position: absolute; left: 10px; top: 30px; width: 50px; height: 40px; background: #e33; animation: pass 200ms linear infinite alternate }
#other { position: absolute; left: 160px; top: 90px; width: 20px; height: 20px; background: #393 }
#other.on { background: #939 }
#glass { position: absolute; left: 60px; top: 20px; width: 80px; height: 60px; backdrop-filter: blur(4px); background: rgba(255, 255, 255, 0.3); border-radius: 8px }
@keyframes pass { from { translate: 0 0 } to { translate: 120px 0 } }
`,
		size = {220, 120},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "stage", children = {sk.col(id = "under"), sk.col(id = "other"), sk.col(id = "glass")}))
		},
		steps = {{tick, .Partial}, {tick, .Partial}, {tick, .Partial}, {proc(ui: ^sk.UI) {toggle(ui, "other", "on")}, .Any}},
	},
	{
		// The backdrop's box is redrawn when what is under it changes, and
		// so is the blur around it that the box's own filter spreads.
		name = "backdrop-filter in a blurred group",
		css = `
:root { background: #fff }
#stage { position: relative; width: 240px; height: 140px }
#under { position: absolute; left: 80px; top: 50px; width: 30px; height: 30px; background: #e33 }
#under.b { background: #33e }
#under.c { left: 100px }
#glass { position: absolute; left: 70px; top: 40px; width: 80px; height: 60px; backdrop-filter: blur(3px) saturate(2); filter: blur(5px); background: rgba(255, 255, 255, 0.2) }
`,
		size = {240, 140},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "stage", children = {sk.col(id = "under"), sk.col(id = "glass")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "under", "b")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "under", "c")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "under", "b")}, .Partial},
		},
	},
	{
		name = "masked and clip-path icons",
		css = `
:root { background: #fff }
#root { position: relative; padding: 10px; flex-direction: row; gap: 8px; align-items: flex-start }
.icon { width: 32px; height: 32px; background: #c3c; border-radius: 4px; clip-path: circle(8px); mask-image: linear-gradient(to right, #000, transparent) }
.icon.hot { background: #3cc }
.icon.shape { clip-path: polygon(50% 0, 100% 100%, 0 100%) }
.plain { width: 24px; height: 24px; background: #f80; clip-path: polygon(50% 0, 100% 100%, 0 100%) }
.plain.flip { clip-path: polygon(0 0, 100% 0, 50% 100%) }
.plain.hot { background: #08f }
.plain.m { margin-left: 10px }
#card { width: 50px; height: 40px; opacity: 0.8; background: #36c; border: 2px solid #000 }
#card > .in { width: 20px; height: 20px; background: #fc0 }
#card.cut { clip-path: circle(16px) }
#dot { position: absolute; left: 11px; top: 11px; width: 5px; height: 5px; background: rgba(0, 0, 0, 0.3) }
#dot.on { background: rgba(0, 255, 0, 0.3) }
`,
		size = {220, 70},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "i", class = "icon"), sk.col(id = "p", class = "plain"), sk.col(id = "card", children = {sk.col(class = "in")}), sk.text("label"), sk.col(id = "dot")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "dot", "on")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "i", "hot")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "i", "shape")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "p", "flip")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "p", "hot")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "p", "m")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "card", "cut")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "card", "cut")}, .Partial},
		},
	},
	{
		name = "image replaced",
		css = `:root { background: #fff } #root { padding: 10px; flex-direction: row; gap: 4px; align-items: flex-start } image { width: 40px; height: 20px }`,
		size = {160, 60},
		build = proc(ui: ^sk.UI) {
			assert(sk.add_image(ui, "art", solid_png(20, 10, {255, 0, 0, 255})) == "")
			assert(sk.add_image(ui, "other", solid_png(20, 10, {0, 0, 255, 255})) == "")
			sk.mount(ui, sk.col(id = "root", children = {sk.image("art"), sk.image("other"), sk.text("x")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {assert(sk.add_image(ui, "art", solid_png(20, 10, {0, 255, 0, 255})) == "")}, .Partial},
			{proc(ui: ^sk.UI) {assert(sk.add_image(ui, "art", solid_png(20, 10, {0, 0, 0, 128})) == "")}, .Partial},
		},
	},
	{
		name = "box shadow growing",
		css = `
:root { background: #fff }
#root { padding: 30px; flex-direction: row; gap: 30px; align-items: flex-start }
.b { width: 50px; height: 30px; background: #fd8; border-radius: 6px }
#s { box-shadow: 0 2px 4px rgba(0, 0, 0, 0.5) }
#s.s1 { box-shadow: 0 4px 12px 4px rgba(0, 0, 0, 0.5) }
#s.s2 { box-shadow: 6px 10px 20px 10px rgba(0, 0, 0, 0.6), inset 0 0 8px #000 }
`,
		size = {320, 200},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "s", class = "b"), sk.col(class = "b")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "s", "s1")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "s", "s2")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "s", "s2")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "s", "s1")}, .Partial},
		},
	},
	{
		name = "z-index: the change under a static node",
		css = `
:root { background: #fff }
#stage { position: relative; width: 220px; height: 120px }
#low { position: absolute; left: 20px; top: 20px; width: 80px; height: 60px; z-index: 1; background: #e33 }
#low.b { background: #3e3 }
#low.c { left: 40px; top: 30px }
#high { position: absolute; left: 50px; top: 40px; width: 80px; height: 60px; z-index: 2; background: rgba(0, 0, 255, 0.5) }
#blend { position: absolute; left: 120px; top: 10px; width: 60px; height: 60px; z-index: 3; background: #888; mix-blend-mode: multiply }
`,
		size = {220, 120},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "stage", children = {sk.col(id = "low"), sk.col(id = "high"), sk.col(id = "blend")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "low", "b")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "low", "c")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "low", "b")}, .Partial},
		},
	},
	{
		name = "rotation",
		css = `
:root { background: #fff }
#root { padding: 40px; flex-direction: row; gap: 10px; align-items: flex-start }
#rot { width: 60px; height: 30px; background: #36c; color: #fff; border-radius: 5px; animation: spin 1s linear infinite }
#near { width: 30px; height: 30px; background: #c63 }
@keyframes spin { to { rotate: 360deg } }
`,
		size = {200, 120},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "rot", children = {sk.text("spin")}), sk.col(id = "near")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {sk.step_clock(ui, 37)}, .Partial},
			{proc(ui: ^sk.UI) {sk.step_clock(ui, 37)}, .Partial},
			{proc(ui: ^sk.UI) {sk.step_clock(ui, 111)}, .Partial},
		},
	},
	{
		// A lopsided scale stretches the anti-aliasing ramp of the squeezed
		// box's long edges over several px: they are damage too.
		name = "lopsided scale",
		css = `
:root { background: #fff }
#root { padding: 20px; gap: 14px; align-items: flex-start }
#bar { width: 200px; height: 40px; background: #36c; transform-origin: 0 0; transform: scaleX(0.015) }
#bar.b { transform: scaleX(0.03) }
#flat { width: 120px; height: 60px; background: #c33; border-radius: 6px; scale: 1 0.02 }
#flat.b { background: #3a3 }
`,
		size = {260, 160},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "bar"), sk.col(id = "flat")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "bar", "b")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "bar", "b")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "flat", "b")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "flat", "b")}, .Partial},
		},
	},
	{
		// A clip that comes and goes on one box (its children are cut where
		// they were not) leaves the commands after it as they were, in a
		// list with a different state: only the box's own commands change.
		name = "a clip on an earlier sibling",
		css = `
:root { background: #fff }
#root { padding: 10px; gap: 6px; align-items: flex-start }
.bar { width: 280px; height: 30px; background: #36c; border-radius: 4px }
#first { width: 60px; height: 30px; background: #c33 }
#first.clip { overflow: hidden }
#first > col { width: 20px; height: 10px; background: #fc0 }
`,
		size = {300, 400},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {
				sk.col(id = "first", children = {sk.col()}),
				sk.col(class = "bar"), sk.col(class = "bar"), sk.col(class = "bar"), sk.col(class = "bar"),
				sk.col(class = "bar"), sk.col(class = "bar"), sk.col(class = "bar"), sk.col(class = "bar"),
				sk.col(class = "bar"), sk.col(class = "bar"), sk.col(class = "bar"),
			}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "first", "clip")}, .Partial},
			{proc(ui: ^sk.UI) {toggle(ui, "first", "clip")}, .Partial},
		},
	},
	{
		// -0 and +0 are the same px: a box that moves by a fraction that
		// snaps to the same edges changes nothing on screen.
		name = "a sub-pixel move that snaps to the same pixels",
		css = `
:root { background: #fff }
#root { align-items: flex-start }
#box { width: 50px; height: 30px; background: #3a3 }
#box.s { margin-left: -0.4px }
`,
		size = {120, 60},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "box")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {toggle(ui, "box", "s")}, .None},
			{proc(ui: ^sk.UI) {toggle(ui, "box", "s")}, .None},
		},
	},
	{
		// A layer that comes and goes over the page, with its ::backdrop.
		name = "dialog opening and closing",
		css = `
:root { background: #fff }
#root { padding: 10px; gap: 6px }
.row { height: 24px; background: #eef; border-radius: 4px }
#dlg { width: 120px; height: 60px; background: #fff; border: 2px solid #333; border-radius: 8px; box-shadow: 0 4px 12px rgba(0, 0, 0, 0.4) }
`,
		size = {240, 200},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(class = "row"), sk.col(class = "row"), sk.dialog(id = "dlg", children = {sk.button("OK", Msg.Inc, id = "ok")})}))
		},
		steps = {
			{proc(ui: ^sk.UI) {sk.open_dialog(ui, sk.find(ui, "dlg"))}, .Any},
			{proc(ui: ^sk.UI) {move_to(ui, "ok")}, .Any},
			{proc(ui: ^sk.UI) {sk.close_dialog(ui, sk.find(ui, "dlg"))}, .Any},
			{proc(ui: ^sk.UI) {sk.open_dialog(ui, sk.find(ui, "dlg"))}, .Any},
		},
	},
	{
		// A popup of options over the page, hovered and chosen from.
		name = "dropdown opening and choosing",
		css = `
:root { background: #fff }
#root { padding: 10px; gap: 6px; align-items: flex-start }
#dd { width: 120px }
.row { height: 24px; width: 180px; background: #eef }
`,
		size = {240, 200},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.dropdown({"Red", "Green", "Blue"}, 0, id = "dd"), sk.col(class = "row"), sk.col(class = "row")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "dd"))
				sk.pointer_down(ui, {r.x + 10, r.y + r.h / 2})
				sk.pointer_up(ui, {r.x + 10, r.y + r.h / 2})
			}, .Any},
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "dd"))
				sk.pointer_move(ui, {r.x + 10, r.y + r.h + 30})
			}, .Any},
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "dd"))
				sk.pointer_down(ui, {r.x + 10, r.y + r.h + 30})
				sk.pointer_up(ui, {r.x + 10, r.y + r.h + 30})
			}, .Any},
			{proc(ui: ^sk.UI) {sk.pointer_move(ui, {200, 190})}, .Any},
		},
	},
	{
		// A selection grown by dragging over text and shrunk again.
		name = "drag selection",
		css = `
:root { background: #fff }
#root { padding: 10px; gap: 8px; align-items: flex-start }
#t { width: 200px; user-select: text }
`,
		size = {260, 240},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.text("A paragraph of text that wraps over a few lines when it is narrow enough.", id = "t"), sk.col(id = "pad")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "t"))
				sk.pointer_down(ui, {r.x + 10, r.y + 6})
			}, .Any},
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "t"))
				sk.pointer_move(ui, {r.x + 120, r.y + 6})
			}, .Any},
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "t"))
				sk.pointer_move(ui, {r.x + 60, r.y + 40})
			}, .Any},
			{proc(ui: ^sk.UI) {
				r := sk.rect(ui, sk.find(ui, "t"))
				sk.pointer_move(ui, {r.x + 30, r.y + 6})
				sk.pointer_up(ui, {r.x + 30, r.y + 6})
			}, .Any},
		},
	},
	{
		name = "resize",
		css = `
:root { background: #fff }
#root { padding: 10px; gap: 4px }
.row { height: 20px; background: #eee }
.row:hover { background: #9cf }
`,
		size = {160, 100},
		build = proc(ui: ^sk.UI) {
			sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "r0", class = "row"), sk.col(id = "r1", class = "row")}))
		},
		steps = {
			{proc(ui: ^sk.UI) {sk.set_window_size(ui, {220, 130})}, .Full},
			{proc(ui: ^sk.UI) {move_to(ui, "r1")}, .Partial},
			{proc(ui: ^sk.UI) {sk.set_window_size(ui, {150, 90})}, .Full},
			{proc(ui: ^sk.UI) {move_to(ui, "r0")}, .Partial},
		},
	},
}

@(test)
partial_frames_match_whole_ones :: proc(t: ^testing.T) {
	for scene in SCENES {
		ui := new_ui(scene.css, scene.size)
		defer sk.destroy(ui)
		scene.build(ui)
		// Two GPUs: `part` draws every frame over the one before it, as a
		// window does, so its partial frames build on each other; `whole`
		// draws every frame whole and shares nothing with it. (One session
		// for both would heal `part` after every step.)
		part_s, whole_s: sk.Gpu_Session
		defer sk.end_gpu_session(&part_s)
		defer sk.end_gpu_session(&whole_s)
		whole_s.full = true
		first, ok := sk.render_gpu(ui, session = &part_s)
		if !ok {
			no_gpu(t, "partial_frames_match_whole_ones")
			return
		}
		raster.destroy_canvas(&first)
		first_whole, ref_ok := sk.render_gpu(ui, session = &whole_s)
		raster.destroy_canvas(&first_whole)
		if !testing.expectf(t, ref_ok, "%s: the reference GPU did not start", scene.name) do continue
		for step, k in scene.steps {
			step.change(ui)
			stats: sk.Gpu_Stats
			part, part_ok := sk.render_gpu(ui, stats = &stats, session = &part_s)
			defer raster.destroy_canvas(&part)
			whole, whole_ok := sk.render_gpu(ui, session = &whole_s)
			defer raster.destroy_canvas(&whole)
			if !testing.expectf(t, part_ok && whole_ok, "%s, step %d: a frame could not be drawn", scene.name, k) do continue
			all := whole.w * whole.h
			switch step.expect {
			case .Any:
			case .Partial: testing.expectf(t, stats.drawn_px > 0 && stats.drawn_px < all, "%s, step %d: drew %d px of %d, not part of the frame", scene.name, k, stats.drawn_px, all)
			case .Full:    testing.expectf(t, stats.drawn_px == all, "%s, step %d: drew %d px of %d, not the whole frame", scene.name, k, stats.drawn_px, all)
			case .None:    testing.expectf(t, stats.drawn_px == 0, "%s, step %d: drew %d px of an unchanged frame", scene.name, k, stats.drawn_px)
			}
			if !testing.expectf(t, part.w == whole.w && part.h == whole.h, "%s, step %d: sizes differ", scene.name, k) do continue
			for p, at in part.pixels do if p != whole.pixels[at] {
				testing.expectf(t, false, "%s, step %d: pixel (%d,%d) is %v drawn in part, %v drawn whole (%d px drawn)", scene.name, k, at % part.w, at / part.w, p, whole.pixels[at], stats.drawn_px)
				break
			}
		}
	}
}
