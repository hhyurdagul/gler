package gler_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../gler"
import css "../gler/css"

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
	sheet := css.parse(`@scope (.x) { a { color: red } }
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
		"1:1:at-rule '@scope'",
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

// A rule with nothing before its '{' is an "empty selector" error at the
// brace, not an out-of-range token read; the rest of the sheet still parses.
@(test)
css_empty_selector_is_an_error :: proc(t: ^testing.T) {
	cases := [][3]string {
		{"{}", "1:1", "empty selector"},
		{"{ color: red }", "1:1", "empty selector"},
		{"a{} { }", "1:5", "empty selector"},
		{"a { color: red }\n\n  { color: blue }", "3:3", "empty selector"},
		{"a { b { color: red } { color: blue } }", "1:22", "empty selector"},
		{"a, { color: red }", "1:2", "empty selector"},
	}
	for c in cases {
		sheet := css.parse(c[0])
		defer css.destroy(&sheet)
		testing.expectf(t, len(sheet.errors) == 1, "%q: %v", c[0], sheet.errors)
		if len(sheet.errors) == 1 {
			e := sheet.errors[0]
			testing.expectf(t, fmt.tprintf("%d:%d", e.line, e.col) == c[1] && e.message == c[2], "%q: got %d:%d %q", c[0], e.line, e.col, e.message)
		}
	}
	sheet := css.parse("{} ok { opacity: 0.5 }")
	defer css.destroy(&sheet)
	testing.expect_value(t, len(sheet.rules), 1)
}

// A string cut off right after a backslash ends at the end of the source;
// no token reaches past it and the declaration keeps what is there.
@(test)
css_string_ending_in_backslash :: proc(t: ^testing.T) {
	sources := []string{"a{content:\"x\\", "a{content:'x\\", "a{content:\"\\", "\"\\", "a{content:\"x\\\"", "a{content:\"x\\\n"}
	for src in sources {
		errors := make([dynamic]css.Error, context.temp_allocator)
		toks := css.tokenize(src, &errors, context.temp_allocator)
		for tok in toks {
			testing.expectf(t, int(tok.pos) <= int(tok.end) && int(tok.end) <= len(src), "%q: token %v ends at %d of %d", src, tok.kind, tok.end, len(src))
		}
		testing.expectf(t, len(errors) == 1 && errors[0].message == "unclosed string", "%q: %v", src, errors)

		sheet := css.parse(src)
		defer css.destroy(&sheet)
		testing.expectf(t, len(sheet.errors) >= 1 && sheet.errors[0].message == "unclosed string", "%q: %v", src, sheet.errors)
	}
	sheet := css.parse("a{content:\"x\\")
	defer css.destroy(&sheet)
	testing.expect_value(t, len(sheet.rules), 1)
	if len(sheet.rules) == 1 && len(sheet.rules[0].decls) == 1 do testing.expect_value(t, sheet.rules[0].decls[0].value_text, "\"x\\")

	// An escaped quote or newline stays inside the string and line numbers go on counting.
	sheet2 := css.parse("a{content:\"x\\\"y\\\nz\"}\nb{color:red}")
	defer css.destroy(&sheet2)
	testing.expect_value(t, len(sheet2.errors), 0)
	testing.expect_value(t, len(sheet2.rules), 2)
	if len(sheet2.rules) == 2 do testing.expect_value(t, sheet2.rules[1].line, 3)
}

@(private = "file")
repeat :: proc(s: string, n: int) -> string {
	return strings.repeat(s, n, context.temp_allocator)
}

@(private = "file")
nested_error_count :: proc(errors: []css.Error) -> int {
	n := 0
	for e in errors do if strings.contains(e.message, "nested too deeply") do n += 1
	return n
}

// Rule nesting is limited (128 levels, as in browsers) instead of overflowing
// the stack; the same for pseudo-class selectors and conditions.
@(test)
css_nesting_is_limited :: proc(t: ^testing.T) {
	deep_rules := strings.concatenate({repeat("a{", 20000), "color:red"}, context.temp_allocator)
	sheet := css.parse(deep_rules)
	testing.expect_value(t, nested_error_count(sheet.errors), 1)
	testing.expect_value(t, len(sheet.rules), 0)
	css.destroy(&sheet)

	// Balanced: one error for the level past the cap, the levels below it still parse.
	balanced := strings.concatenate({repeat("a{", 200), repeat("}", 200)}, context.temp_allocator)
	sheet = css.parse(balanced)
	testing.expect_value(t, len(sheet.errors), 1)
	testing.expect_value(t, nested_error_count(sheet.errors), 1)
	css.destroy(&sheet)

	// Within the limit a block of declarations deep inside still applies.
	within := strings.concatenate({repeat("a{", 100), "color:red}", repeat("}", 99)}, context.temp_allocator)
	sheet = css.parse(within)
	testing.expectf(t, len(sheet.errors) == 0, "%v", sheet.errors)
	testing.expect_value(t, len(sheet.rules), 1)
	css.destroy(&sheet)

	// @media / @supports blocks count too.
	for at in ([]string{"@media screen{", "@supports (color:red){"}) {
		src := strings.concatenate({repeat(at, 5000), "a{color:red}"}, context.temp_allocator)
		sheet = css.parse(src)
		testing.expectf(t, nested_error_count(sheet.errors) == 1, "%s: %v", at, sheet.errors[:min(len(sheet.errors), 3)])
		css.destroy(&sheet)
	}

	// Selectors: :not( chains in a rule and in a selector sent on its own.
	for fn in ([]string{":not(", ":is(", ":where(", ":has(", ":nth-child(2n of "}) {
		sel := strings.concatenate({repeat(fn, 3000), "a", repeat(")", 3000)}, context.temp_allocator)
		sheet = css.parse(strings.concatenate({sel, "{color:red}"}, context.temp_allocator))
		testing.expectf(t, len(sheet.errors) == 1 && nested_error_count(sheet.errors) == 1 && len(sheet.rules) == 0, "%s in a rule: %v", fn, sheet.errors[:min(len(sheet.errors), 3)])
		css.destroy(&sheet)

		sheet = css.parse_selectors(sel)
		testing.expectf(t, len(sheet.errors) == 1 && nested_error_count(sheet.errors) == 1 && len(sheet.rules) == 0, "%s as a selector: %v", fn, sheet.errors[:min(len(sheet.errors), 3)])
		css.destroy(&sheet)

		ok_sel := strings.concatenate({repeat(fn, 100), "a", repeat(")", 100)}, context.temp_allocator)
		sheet = css.parse_selectors(ok_sel)
		testing.expectf(t, len(sheet.errors) == 0 && len(sheet.rules) == 1, "%s x100: %v", fn, sheet.errors[:min(len(sheet.errors), 3)])
		css.destroy(&sheet)
	}

	// Parenthesized conditions, and selector() inside @supports.
	cond := strings.concatenate({"@media ", repeat("(", 3000), "color", repeat(")", 3000), "{a{color:red}}"}, context.temp_allocator)
	sheet = css.parse(cond)
	testing.expectf(t, nested_error_count(sheet.errors) >= 1, "media: %v", sheet.errors[:min(len(sheet.errors), 3)])
	css.destroy(&sheet)
	cond = strings.concatenate({"@supports ", repeat("(not ", 3000), "(a:b)", repeat(")", 3000), "{a{color:red}}"}, context.temp_allocator)
	sheet = css.parse(cond)
	testing.expectf(t, nested_error_count(sheet.errors) >= 1, "supports: %v", sheet.errors[:min(len(sheet.errors), 3)])
	css.destroy(&sheet)
	cond = strings.concatenate({"@supports selector(", repeat(":not(", 3000), "a", repeat(")", 3000), "){a{color:red}}"}, context.temp_allocator)
	sheet = css.parse(cond)
	testing.expectf(t, nested_error_count(sheet.errors) >= 1, "selector(): %v", sheet.errors[:min(len(sheet.errors), 3)])
	css.destroy(&sheet)
}

// CSS-7: an unknown at-rule without ';' ends at the enclosing '}', so the next
// rule survives. CSS-10: at the top level `;` is part of the prelude, so the
// whole rule is dropped. CSS-11: `!important` is case-insensitive.
@(test)
css_recovery_and_important_case :: proc(t: ^testing.T) {
	sheet := css.parse(`row { @apply foo } text { color: #ff0000 }`)
	testing.expect_value(t, len(sheet.errors), 1) // only "@apply is not supported"
	testing.expect_value(t, len(sheet.rules), 1)
	if len(sheet.rules) == 1 do testing.expect_value(t, sheet.rules[0].selectors[0].text, "text")
	css.destroy(&sheet)

	sheet = css.parse(`#zz; text { color: #ff0000 } row { color: #00ff00 }`)
	testing.expect_value(t, len(sheet.errors), 1)
	testing.expect_value(t, len(sheet.rules), 1)
	if len(sheet.rules) == 1 do testing.expect_value(t, sheet.rules[0].selectors[0].text, "row")
	css.destroy(&sheet)

	sheet = css.parse(`text { color: #ff0000 !IMPORTANT; width: 1px !Important }`)
	testing.expect_value(t, len(sheet.errors), 0)
	testing.expect_value(t, len(sheet.rules), 1)
	if len(sheet.rules) == 1 {
		testing.expect_value(t, len(sheet.rules[0].decls), 2)
		for d in sheet.rules[0].decls do testing.expect(t, d.important)
	}
	css.destroy(&sheet)
}

// Numbers carry an exponent when `e` is followed by digits or sign+digits;
// `1em` stays 1 with unit em.
@(test)
css_tokenizer_reads_exponents :: proc(t: ^testing.T) {
	Case :: struct { src: string, num: f64, unit: string, kind: css.Token_Kind }
	cases := []Case{
		{"1e3px", 1000, "px", .Dimension},
		{"2.5E-2", 0.025, "", .Number},
		{"1e+2", 100, "", .Number},
		{"1em", 1, "em", .Dimension},
		{"1e", 1, "e", .Dimension},
		{"1e-x", 1, "e-x", .Dimension},
		{"3e2%", 300, "", .Percentage},
	}
	for c in cases {
		errs: [dynamic]css.Error
		defer delete(errs)
		toks := css.tokenize(c.src, &errs)
		defer delete(toks)
		testing.expectf(t, len(toks) == 2, "%s: %d tokens", c.src, len(toks))
		if len(toks) != 2 do continue
		testing.expectf(t, toks[0].kind == c.kind && toks[0].num == c.num && toks[0].unit == c.unit, "%s: %v", c.src, toks[0])
	}
}

// IMP-01: the names a condition keeps (`@media (MIN-WIDTH: ...)`, `@supports
// (COLOR: red)`, a media type in capitals) are lowercase copies; they must
// not live in the temp allocator, which the event loop frees every turn.
@(test)
css_condition_names_outlive_the_temp_allocator :: proc(t: ^testing.T) {
	buf := make([]byte, 64 * 1024)
	defer delete(buf)
	scratch: mem.Arena
	mem.arena_init(&scratch, buf)
	saved := context.temp_allocator
	context.temp_allocator = mem.arena_allocator(&scratch)
	sheet := css.parse(`@media SCREEN and (MIN-WIDTH: 100px) and (400px <= WIDTH <= 900px) and (HOVER) { a { color: red } }
@supports (COLOR: red) and (not (DISPLAY: FLEX)) { a { color: red } }`)
	q := css.parse_media_queries("PRINT, (MAX-Width: 50px)")
	context.temp_allocator = saved
	defer css.destroy(&sheet)
	defer css.destroy_media_queries(&q)
	for &b in buf do b = 0xAA // what freeing and reusing the temp memory leaves behind

	testing.expect_value(t, len(sheet.errors), 0)
	names := make([dynamic]string, context.temp_allocator)
	collect :: proc(c: ^css.Cond, out: ^[dynamic]string) {
		if c.kind == .Feature || c.kind == .Media_Type || c.kind == .Supports_Decl do append(out, c.name)
		for k in c.children do collect(k, out)
	}
	for r in sheet.rules do for c in r.conditions do collect(c.root, &names)
	collect(q.root, &names)
	want := []string{"screen", "width", "width", "hover", "color", "display", "print", "width"}
	testing.expect_value(t, len(names), len(want))
	for w, k in want do if k < len(names) do testing.expect_value(t, names[k], w)
}

// An unsupported selector() is a false condition, not a syntax error, so
// `not selector(...)` and `... or (display: flex)` work.
@(test)
css_supports_selector_unsupported_is_false :: proc(t: ^testing.T) {
	sheet := css.parse(`@supports selector(:bogus) { a { color: red } }
@supports not selector(a[x]) { a { color: red } }
@supports selector(a >) or (display: flex) { a { color: red } }`)
	defer css.destroy(&sheet)
	testing.expectf(t, len(sheet.errors) == 0, "%v", sheet.errors)
	testing.expect_value(t, len(sheet.rules), 3)
	for r in sheet.rules do testing.expect_value(t, len(r.conditions), 1)
}

// Malformed text around a stray ')' does not make later commas look
// top-level inside a function.
@(test)
css_stray_close_paren_keeps_the_list_split :: proc(t: ^testing.T) {
	sheet := css.parse(`a ), b:is(c, d) { color: red }`)
	defer css.destroy(&sheet)
	testing.expectf(t, len(sheet.errors) == 1, "%v", sheet.errors)
	q := css.parse_media_queries("screen ), (min-width: 1px), print")
	defer css.destroy_media_queries(&q)
	testing.expect(t, q.root != nil && len(q.root.children) == 3)
}

@(test)
css_tokenizer_unquoted_url_keeps_line_numbers :: proc(t: ^testing.T) {
	sheet := css.parse("a { background: url(\n  x.png\n  ) }\nb { color: red; bogus-thing }")
	defer css.destroy(&sheet)
	testing.expect_value(t, len(sheet.rules), 2)
	if len(sheet.rules) == 2 do testing.expect_value(t, sheet.rules[1].line, 4)
	testing.expect_value(t, len(sheet.errors), 1)
	if len(sheet.errors) == 1 do testing.expect_value(t, sheet.errors[0].line, 4)
}

@(test)
css_tokenizer_crlf :: proc(t: ^testing.T) {
	// A quoted url with CRLF around its string, and an escaped CRLF inside one.
	sheet := css.parse("a { background: url(\r\n\"x.png\"\r\n) }\r\nb { content: \"x\\\r\ny\" }\r\nc { color: red }")
	defer css.destroy(&sheet)
	testing.expectf(t, len(sheet.errors) == 0, "%v", sheet.errors)
	testing.expect_value(t, len(sheet.rules), 3)
	if len(sheet.rules) == 3 {
		testing.expect_value(t, sheet.rules[2].line, 6)
		d := sheet.rules[0].decls[0]
		strs := 0
		for tok in d.value do if tok.kind == .String do strs += 1
		testing.expect_value(t, strs, 1)
		for tok in sheet.rules[1].decls[0].value do if tok.kind == .String do testing.expect_value(t, tok.text, "xy")
	}
}

@(test)
css_string_escapes_are_decoded :: proc(t: ^testing.T) {
	Case :: struct {
		src, want: string,
	}
	cases := []Case {
		{`"a\"b"`, `a"b`},
		{`'a\'b'`, `a'b`},
		{`"a\\b"`, `a\b`},
		{`"\2022 x"`, "\u2022x"},
		{`"\2022x"`, "\u2022x"},
		{`"\000041B"`, "AB"},
		{`"\41"`, "A"},
		{`"\a b"`, "\nb"},
		{`"\0"`, "\uFFFD"},
		{`"\110000"`, "\uFFFD"},
		{`"\D800"`, "\uFFFD"},
		{"\"x\\\ny\"", "xy"},
		{`"plain"`, "plain"},
	}
	for c in cases {
		errors := make([dynamic]css.Error, context.temp_allocator)
		toks := css.tokenize(c.src, &errors, context.temp_allocator)
		testing.expectf(t, len(errors) == 0 && len(toks) == 2 && toks[0].kind == .String && toks[0].text == c.want, "%q: got %v %v", c.src, toks[0].text, errors)
	}
}

@(test)
css_leading_bom_is_ignored :: proc(t: ^testing.T) {
	sheet := css.parse("\xEF\xBB\xBFrow { color: red }\nbad {")
	defer css.destroy(&sheet)
	testing.expect_value(t, len(sheet.rules), 1)
	if len(sheet.rules) == 1 {
		testing.expect_value(t, sheet.rules[0].selectors[0].compounds[0].type_name, "row")
		testing.expect_value(t, sheet.rules[0].selectors[0].compounds[0].col, 1)
	}
}

@(test)
css_type_selectors_and_property_names_ignore_case :: proc(t: ^testing.T) {
	sheet := css.parse("ROW.Big, Button { COLOR: red; --Mixed-Case: 1 }")
	defer css.destroy(&sheet)
	testing.expect_value(t, len(sheet.rules), 1)
	if len(sheet.rules) == 1 {
		r := sheet.rules[0]
		testing.expect_value(t, r.selectors[0].compounds[0].type_name, "row")
		testing.expect_value(t, r.selectors[0].compounds[0].classes[0], "Big") // class names do not
		testing.expect_value(t, r.selectors[1].compounds[0].type_name, "button")
		testing.expect_value(t, r.decls[0].name, "color")
		testing.expect_value(t, r.decls[1].name, "--Mixed-Case") // custom properties do not
	}
}

// `&` anywhere in a nested selector, including inside :is() / :not() /
// :where() / :has(), makes it a plain selector; a leading combinator keeps
// the selector relative to the parent even when it names `&` itself.
@(test)
css_nesting_amp_placement :: proc(t: ^testing.T) {
	sheet := css.parse(`.a { :is(&, .x) .y { color: red } :not(&) { color: red } > & { color: red } .z { color: red } }`)
	defer css.destroy(&sheet)
	testing.expectf(t, len(sheet.errors) == 0, "%v", sheet.errors)
	rules := make([dynamic]css.Rule, context.temp_allocator)
	for r in sheet.rules do if len(r.decls) > 0 do append(&rules, r)
	testing.expect_value(t, len(rules), 4)
	if len(rules) != 4 do return
	// `:is(&, .x) .y`: two compounds, no extra `&` in front of the first.
	s := rules[0].selectors[0]
	testing.expect_value(t, len(s.compounds), 2)
	testing.expect_value(t, s.compounds[0].fns[0].kind, css.Pseudo_Fn_Kind.Is)
	testing.expect_value(t, len(s.compounds[0].fns[0].args), 2)
	testing.expect_value(t, s.compounds[1].classes[0], "y")
	// `:not(&)`: one compound.
	testing.expect_value(t, len(rules[1].selectors[0].compounds), 1)
	// `> &`: `& > &`.
	s = rules[2].selectors[0]
	testing.expect_value(t, len(s.compounds), 2)
	if len(s.compounds) == 2 {
		testing.expect_value(t, s.compounds[0].combinator, css.Combinator.None)
		testing.expect_value(t, s.compounds[1].combinator, css.Combinator.Child)
	}
	// `.z` without `&`: `& .z`.
	s = rules[3].selectors[0]
	testing.expect_value(t, len(s.compounds), 2)
}

// An+B may hold comments; a pseudo-element cannot hide in `of S`.
@(test)
css_nth_child_comments_and_pseudo_elements :: proc(t: ^testing.T) {
	sheet := css.parse(`row:nth-child(2n/**/+1) { color: red } row:nth-child(/*x*/odd/*y*/) { color: red } row:nth-child(2/**/n) { color: red } row:nth-child(2n of text::before) { color: red }`)
	defer css.destroy(&sheet)
	testing.expectf(t, len(sheet.errors) == 2, "%v", sheet.errors)
	testing.expect_value(t, len(sheet.rules), 2)
	for r in sheet.rules {
		fn := r.selectors[0].compounds[0].fns[0]
		testing.expect_value(t, fn.a, 2)
		testing.expect(t, fn.b == 1)
	}
}

// Units and function names are ASCII case-insensitive; the tokens carry
// them lowercase, so every value parser and `var()` sees one spelling.
@(test)
css_units_and_function_names_ignore_case :: proc(t: ^testing.T) {
	errors := make([dynamic]css.Error, context.temp_allocator)
	toks := css.tokenize("10PX 2.5Em RGB(1) VAR(--Ab) Url(\"x\")", &errors, context.temp_allocator)
	got := make([dynamic]string, context.temp_allocator)
	for tok in toks do #partial switch tok.kind {
	case .Dimension: append(&got, tok.unit)
	case .Function:  append(&got, tok.text)
	}
	testing.expect_value(t, len(errors), 0)
	want := []string{"px", "em", "rgb", "var", "url"}
	testing.expect_value(t, len(got), len(want))
	for w, k in want do if k < len(got) do testing.expect_value(t, got[k], w)
}

// A declaration straight inside a top-level @supports or @media block is
// an error that ends at its ';': the block closes where it does, and the
// rules after it are neither lost nor taken into the block.
@(test)
a_bare_declaration_in_a_conditional_block_ends_at_its_semicolon :: proc(t: ^testing.T) {
	for at in ([]string{"@supports (nope: 1)", "@media (min-width: 5000px)", "@media all"}) {
		ui := new_ui(fmt.tprintf("%s {{ color: red; }}\n.b {{ color: #0000ff }}\n.c {{ color: #00ff00 }}\n", at))
		gler.mount(ui, gler.col(children = {gler.text("b", class = "b", id = "b"), gler.text("c", class = "c", id = "c")}))
		gler.update(ui)
		testing.expectf(t, gler.computed_style(ui, gler.find(ui, "b")).color == {0, 0, 255, 255}, "%s: .b does not apply", at)
		testing.expectf(t, gler.computed_style(ui, gler.find(ui, "c")).color == {0, 255, 0, 255}, "%s: .c does not apply", at)
		errs := gler.style_errors(ui)
		if at != "@supports (nope: 1)" { // a false @supports block's errors are not reported
			testing.expectf(t, len(errs) == 1 && strings.contains(errs[0].message, "declaration"), "%s: errors %v", at, errs)
		}
		gler.destroy(ui)
	}
}
