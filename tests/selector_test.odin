package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

// #list holds t1..t6 (classes a b a b a b), then button #btn; #box is empty.
@(private = "file")
tree :: proc(css := "") -> ^sk.UI {
	ui := new_ui(css)
	root := sk.mount(ui, sk.col(id = "root"))
	list := sk.add(ui, root, sk.col(id = "list"))
	for k in 1 ..= 6 do sk.add(ui, list, sk.text("x", id = fmt.tprintf("t%d", k), class = "a" if k % 2 == 1 else "b"))
	sk.add(ui, list, sk.Desc{kind = .Button, text = "go", id = "btn"})
	sk.add(ui, root, sk.col(id = "box"))
	sk.update(ui)
	return ui
}

@(private = "file")
ids_of :: proc(ui: ^sk.UI, sel: string) -> string {
	nodes, err := sk.find_all(ui, sel, allocator = context.temp_allocator)
	if err != "" do return err
	b := strings.builder_make(context.temp_allocator)
	for n, k in nodes {
		if k > 0 do strings.write_byte(&b, ' ')
		for id in ([]string{"root", "list", "t1", "t2", "t3", "t4", "t5", "t6", "btn", "box"}) do if sk.find(ui, id) == n do strings.write_string(&b, id)
	}
	return strings.to_string(b)
}

@(test)
structural_and_logical_selectors_match :: proc(t: ^testing.T) {
	ui := tree()
	defer sk.destroy(ui)
	Case :: struct {
		sel, want: string,
	}
	cases := []Case {
		{"text + text", "t2 t3 t4 t5 t6"},
		{"#t4 ~ *", "t5 t6 btn"},
		{".b + button", "btn"},
		{"text:nth-child(2n+1)", "t1 t3 t5"},
		{"#list > :nth-child(even)", "t2 t4 t6"},
		{"#list > :nth-child(-n + 2)", "t1 t2"},
		{"#list > :nth-last-child(2)", "t6"},
		{":nth-child(2 of .b)", "t4"},
		{":nth-last-child(odd of .a)", "t1 t5"},
		{"text:nth-of-type(3)", "t3"},
		{"#list > :first-of-type", "t1 btn"},
		{"#list > :last-of-type", "t6 btn"},
		{"#list > :only-of-type", "btn"},
		{"#box:only-child, #list > :only-child", ""},
		{"col:empty", "box"},
		{"text:not(.a)", "t2 t4 t6"},
		{"text:not(:first-child):not(:last-of-type)", "t2 t3 t4 t5"},
		{":is(#t1, #t3, button)", "t1 t3 btn"},
		{":where(.a):not(:nth-child(1))", "t3 t5"},
		{"col:has(> button)", "list"},
		{"col:has(text.b)", "root list"},
		{":has(+ button)", "t6"},
		{":has(~ #box)", "list"},
		{"text:has(*)", ""},
	}
	for c in cases {
		got := ids_of(ui, c.sel)
		testing.expectf(t, got == c.want, "%s: got %q, want %q", c.sel, got, c.want)
	}
}

@(test)
functional_pseudo_class_specificity :: proc(t: ^testing.T) {
	ui := tree(`
text:not(#nope) { color: #ff0000 }  /* (1,0,1) */
#list .a { color: #0000ff }         /* (1,1,0): wins on .a */
:where(#t2) { color: #00ff00 }      /* (0,0,0): loses */
text:is(#t4, .zzz) { color: #ffff00 } /* (1,0,1), later: wins on #t4 */
`)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	color :: proc(ui: ^sk.UI, id: string) -> sk.Color {return sk.computed_style(ui, sk.find(ui, id)).color}
	testing.expect_value(t, color(ui, "t1"), sk.Color{0, 0, 255, 255})
	testing.expect_value(t, color(ui, "t2"), sk.Color{255, 0, 0, 255})
	testing.expect_value(t, color(ui, "t4"), sk.Color{255, 255, 0, 255})
}

@(test)
sibling_and_has_selectors_restyle_on_changes :: proc(t: ^testing.T) {
	ui := tree(`
#list > :nth-child(2) { color: #ff0000 }
#t3 + text { color: #00ff00 }
col:has(.on) { opacity: 0.5 }
#list:empty { opacity: 0.25 }
`)
	defer sk.destroy(ui)
	color :: proc(ui: ^sk.UI, id: string) -> sk.Color {return sk.computed_style(ui, sk.find(ui, id)).color}
	testing.expect_value(t, color(ui, "t2"), sk.Color{255, 0, 0, 255})
	testing.expect_value(t, color(ui, "t4"), sk.Color{0, 255, 0, 255})
	// t1 goes: t3 becomes the 2nd child.
	sk.remove(ui, sk.find(ui, "t1"))
	sk.update(ui)
	testing.expect_value(t, color(ui, "t3"), sk.Color{255, 0, 0, 255})
	testing.expect(t, color(ui, "t2") != sk.Color{255, 0, 0, 255})
	// t3 goes: t4 no longer follows it.
	sk.remove(ui, sk.find(ui, "t3"))
	sk.update(ui)
	testing.expect(t, color(ui, "t4") != sk.Color{0, 255, 0, 255})
	// A class deep down changes its ancestors' :has().
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "list")).opacity, 1)
	sk.set_class(ui, sk.find(ui, "t5"), "on", true)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "list")).opacity, 0.5)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "root")).opacity, 0.5)
	sk.set_class(ui, sk.find(ui, "t5"), "on", false)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "root")).opacity, 1)
	// Emptied: :empty.
	for id in ([]string{"t2", "t4", "t5", "t6", "btn"}) do sk.remove(ui, sk.find(ui, id))
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "list")).opacity, 0.25)
}

@(test)
bad_selectors_are_reported :: proc(t: ^testing.T) {
	bad := []string {
		"a + + b",
		"a ~",
		"+ a",
		":nth-child(2 n)",
		":nth-child(n of)",
		":nth-child(2n+)",
		":nth-of-type(1 of .a)",
		":not()",
		":foo(a)",
		":not(::placeholder)",
		"[x]",
		":has(madeup)",
	}
	for sel in bad {
		ui := new_ui(fmt.tprintf("%s {{ color: red }}", sel))
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", sel, sk.style_errors(ui))
		sk.destroy(ui)
	}
}

// Restyles reach siblings only as far as the selectors read them: a class
// or hover change through `+`, `~` and :nth-child(of S); :nth-child
// positions when children come and go.
@(test)
selector_sibling_reach :: proc(t: ^testing.T) {
	ui := new_ui(`
		text { color: #000000; font-size: 10px }
		text:nth-child(2) { color: #ff0000 }
		text:nth-child(2 of .on) { font-size: 30px }
		.a:hover + text { opacity: 0.5 }
	`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("a", id = "t1", class = "a"),
		sk.text("b", id = "t2"),
		sk.text("c", id = "t3"),
		sk.text("d", id = "t4"),
	}))
	sk.update(ui)
	style :: proc(ui: ^sk.UI, id: string) -> sk.Style {return sk.computed_style(ui, sk.find(ui, id))}

	// :nth-child(2 of .on) reads the earlier siblings' classes.
	sk.set_class(ui, sk.find(ui, "t1"), "on", true)
	sk.set_class(ui, sk.find(ui, "t3"), "on", true)
	sk.update(ui)
	testing.expect_value(t, style(ui, "t3").font_size, 30)
	sk.set_class(ui, sk.find(ui, "t1"), "on", false)
	sk.update(ui)
	testing.expect_value(t, style(ui, "t3").font_size, 10)

	// `+` reads the previous sibling's hover.
	r := sk.rect(ui, sk.find(ui, "t1"))
	sk.pointer_move(ui, {r.x + 2, r.y + r.h / 2})
	sk.update(ui)
	testing.expect_value(t, style(ui, "t2").opacity, 0.5)

	// Removing the first child moves every :nth-child position.
	sk.remove(ui, sk.find(ui, "t1"))
	sk.update(ui)
	testing.expect_value(t, style(ui, "t3").color, sk.Color{255, 0, 0, 255})
	testing.expect_value(t, style(ui, "t2").color, sk.Color{0, 0, 0, 255})
}

// Element type selectors and property names are ASCII case-insensitive;
// class names and custom properties are not.
@(test)
type_selectors_and_property_names_ignore_case :: proc(t: ^testing.T) {
	ui := tree(`TEXT.a { COLOR: #ff0000; --Mixed: #00ff00; background-color: var(--Mixed) } Col { opacity: 0.5 } .a { Padding: 3px } .A { width: 1px }`)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	t1 := sk.find(ui, "t1") // class a
	testing.expect_value(t, sk.computed_style(ui, t1).color, sk.Color{255, 0, 0, 255})
	testing.expect_value(t, sk.computed_style(ui, t1).background, sk.Color{0, 255, 0, 255})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "t2")).color == sk.Color{255, 0, 0, 255}, false)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "list")).opacity, 0.5)
	testing.expect_value(t, sk.computed_style(ui, t1).padding, [4]f32{3, 3, 3, 3})
	nodes, err := sk.find_all(ui, "TEXT:NTH-CHILD(2)", allocator = context.temp_allocator)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(nodes), 1)
}

// `&` inside :is() makes the selector non-relative (it used to read
// `col :is(col)`); a leading combinator is relative to the parent even with
// `&` in it.
@(test)
nesting_amp_inside_functions_and_after_a_combinator :: proc(t: ^testing.T) {
	ui := tree(`
col {
  :is(&) { opacity: 0.5 }
  > & { padding: 7px }
}
`)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	// `:is(&)` is `:is(col)`: the root col too, not only a col inside a col.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "root")).opacity, 0.5)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "list")).opacity, 0.5)
	// `> &` is `col > col`: the list and the box, not the root.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "list")).padding, [4]f32{7, 7, 7, 7})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "box")).padding, [4]f32{7, 7, 7, 7})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "root")).padding, [4]f32{})
}

@(test)
values_ignore_case_in_units_and_function_names :: proc(t: ^testing.T) {
	ui := tree(`row, col { --Gap: 3PX } #box { WIDTH: 10PX; HEIGHT: VAR(--Gap); background-color: RGB(255 0 0) }`)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	box := sk.find(ui, "box")
	testing.expect_value(t, sk.rect(ui, box).w, 10)
	testing.expect_value(t, sk.rect(ui, box).h, 3)
	testing.expect_value(t, sk.computed_style(ui, box).background, sk.Color{255, 0, 0, 255})
}

// :nth-child and :nth-last-child follow children added and removed
// anywhere in a long list (positions are counted a parent's children at a
// time and kept until the tree changes).
@(test)
nth_child_follows_insertions_in_a_long_list :: proc(t: ^testing.T) {
	ui := new_ui(`.i:nth-child(odd) { color: #ff0000 } .i:nth-last-child(3) { background-color: #00ff00 }`)
	defer sk.destroy(ui)
	kids := make([dynamic]sk.Desc, context.temp_allocator)
	for _ in 0 ..< 200 do append(&kids, sk.col(class = "i"))
	list := sk.mount(ui, sk.col(children = kids[:]))
	check :: proc(t: ^testing.T, ui: ^sk.UI, list: sk.Node, what: string) {
		sk.update(ui)
		c := sk.children(ui, list)
		for n, k in c {
			odd := sk.computed_style(ui, n).color == {255, 0, 0, 255}
			third := sk.computed_style(ui, n).background == {0, 255, 0, 255}
			if odd != (k % 2 == 0) || third != (k == len(c) - 3) {
				testing.expectf(t, false, "%s: child %d of %d: odd %v, third from the end %v", what, k, len(c), odd, third)
				return
			}
		}
	}
	check(t, ui, list, "built")
	sk.add(ui, list, sk.col(class = "i"))
	check(t, ui, list, "one added at the end")
	sk.remove(ui, sk.children(ui, list)[0])
	check(t, ui, list, "the first removed")
	sk.remove(ui, sk.children(ui, list)[57])
	check(t, ui, list, "one removed in the middle")
}
