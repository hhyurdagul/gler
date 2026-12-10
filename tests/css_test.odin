package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import css "../skald/css"

@(test)
css_parses_rules_selectors_and_declarations :: proc(t: ^testing.T) {
	sheet := css.parse(`
/* comment */
button.ghost:hover, #root > row .x {
  background: var(--surface, #fff);
  padding: 8px 16px !important;
}
`)
	defer css.destroy(&sheet)

	testing.expect_value(t, len(sheet.errors), 0)
	testing.expect_value(t, len(sheet.rules), 1)
	rule := sheet.rules[0]
	testing.expect_value(t, rule.line, 3)
	testing.expect_value(t, len(rule.selectors), 2)

	a := rule.selectors[0]
	testing.expect_value(t, a.text, "button.ghost:hover")
	testing.expect_value(t, len(a.compounds), 1)
	testing.expect_value(t, a.compounds[0].type_name, "button")
	testing.expect_value(t, a.compounds[0].classes[0], "ghost")
	testing.expect(t, .Hover in a.compounds[0].pseudos)
	testing.expect_value(t, a.specificity, 0 << 16 | 2 << 8 | 1)

	b := rule.selectors[1]
	testing.expect_value(t, len(b.compounds), 3)
	testing.expect_value(t, b.compounds[0].id, "root")
	testing.expect_value(t, b.compounds[1].combinator, css.Combinator.Child)
	testing.expect_value(t, b.compounds[1].type_name, "row")
	testing.expect_value(t, b.compounds[2].combinator, css.Combinator.Descendant)
	testing.expect_value(t, b.specificity, 1 << 16 | 1 << 8 | 1)

	testing.expect_value(t, len(rule.decls), 2)
	testing.expect_value(t, rule.decls[0].name, "background")
	testing.expect_value(t, rule.decls[0].value_text, "var(--surface, #fff)")
	testing.expect_value(t, rule.decls[0].value[0].kind, css.Token_Kind.Function)
	testing.expect(t, !rule.decls[0].important)
	testing.expect_value(t, rule.decls[1].value_text, "8px 16px")
	testing.expect(t, rule.decls[1].important)
	testing.expect_value(t, rule.decls[1].value[0].kind, css.Token_Kind.Dimension)
	testing.expect_value(t, rule.decls[1].value[0].num, 8)
	testing.expect_value(t, rule.decls[1].value[0].unit, "px")
}

@(test)
css_reports_errors_and_keeps_going :: proc(t: ^testing.T) {
	sheet := css.parse(`@layer base { a { color: red } }
a:dir(ltr) { color: red }
b { color red; width: 10px }
c { @import "x.css"; height: 4px }
d::first-letter { color: red }
[x] f { color: red }
g > { color: red }
ok { opacity: 0.5 }
`)
	defer css.destroy(&sheet)

	want := []string {
		"1:1:at-rule '@layer'",
		"2:3:unsupported pseudo-class ':dir()'",
		"3:5:expected ':' after 'color'",
		"4:5:at-rule '@import'",
		"5:4:unsupported pseudo-element '::first-letter'",
		"6:1:attribute selectors are not supported",
		"7:3:selector ends with a combinator",
	}
	testing.expect_value(t, len(sheet.errors), len(want))
	for w, i in want {
		if i >= len(sheet.errors) do break
		e := sheet.errors[i]
		got := fmt.tprintf("%d:%d:%s", e.line, e.col, e.message)
		testing.expectf(t, strings.has_prefix(got, w), "error %d: got %q, want prefix %q", i, got, w)
	}

	// Rules with bad selectors are dropped; good declarations in good rules survive.
	names := make([dynamic]string, context.temp_allocator)
	for r in sheet.rules do append(&names, r.selectors[0].compounds[0].type_name)
	testing.expect_value(t, len(names), 3)
	testing.expect_value(t, names[0], "b")
	testing.expect_value(t, names[1], "c")
	testing.expect_value(t, names[2], "ok")
	testing.expect_value(t, len(sheet.rules[0].decls), 1) // width survives the broken color
	testing.expect_value(t, sheet.rules[0].decls[0].name, "width")
	testing.expect_value(t, len(sheet.rules[1].decls), 1) // height survives the nested rule
	testing.expect_value(t, sheet.rules[1].decls[0].name, "height")
}

@(test)
css_tokenizes_values :: proc(t: ^testing.T) {
	sheet := css.parse(`x { a: -1.5em 50% #1a2b3c --var "s" rgb(1, 2, 3) .5px; }`)
	defer css.destroy(&sheet)
	testing.expect_value(t, len(sheet.errors), 0)
	kinds := [dynamic]css.Token_Kind{}
	defer delete(kinds)
	for tok in sheet.rules[0].decls[0].value {
		if tok.kind != .Whitespace do append(&kinds, tok.kind)
	}
	want := []css.Token_Kind{.Dimension, .Percentage, .Hash, .Ident, .String, .Function, .Number, .Comma, .Number, .Comma, .Number, .Close_Paren, .Dimension}
	testing.expect_value(t, len(kinds), len(want))
	for k, i in want {
		if i < len(kinds) do testing.expect_value(t, kinds[i], k)
	}
	v := sheet.rules[0].decls[0].value
	testing.expect_value(t, v[0].num, -1.5)
	testing.expect_value(t, v[0].unit, "em")
	testing.expect_value(t, v[len(v) - 1].num, 0.5)
}

// Messages that quote a brace come out whole (they go through fmt, where
// '{' is a directive).
@(test)
css_error_messages_quote_braces :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"a", "expected '{' after selector"},
		{"@media screen", "expected '{' after '@media ...'"},
		{"@keyframes spin", "expected '{' after '@keyframes spin'"},
	}
	for c in cases {
		sheet := css.parse(c[0])
		defer css.destroy(&sheet)
		testing.expectf(t, len(sheet.errors) == 1 && sheet.errors[0].message == c[1], "%q: %v", c[0], sheet.errors)
	}
}
