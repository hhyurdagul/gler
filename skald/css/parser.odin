package skald_css

import "core:fmt"
import "core:mem"

Stylesheet :: struct {
	source: string,
	rules:  []Rule,
	errors: []Error,
	arena:  ^mem.Dynamic_Arena,
}

Rule :: struct {
	selectors: []Selector,
	decls:     []Declaration,
	line:      i32,
}

Declaration :: struct {
	name:       string,
	value:      []Token, // trimmed, without `!important`
	value_text: string,
	important:  bool,
	line, col:  i32,
}

Combinator :: enum u8 {
	None,       // first compound of a selector
	Descendant, // `a b`
	Child,      // `a > b`
}

Pseudo :: enum u8 {
	Hover,
	Active,
	Focus,
	Focus_Visible,
	Focus_Within,
	Disabled,
	Enabled,
	Placeholder_Shown,
	Checked,
	First_Child,
	Last_Child,
	Root,
	Open,
}
Pseudo_Set :: bit_set[Pseudo; u16]

PSEUDO_NAMES := [Pseudo]string {
	.Hover             = "hover",
	.Active            = "active",
	.Focus             = "focus",
	.Focus_Visible     = "focus-visible",
	.Focus_Within      = "focus-within",
	.Disabled          = "disabled",
	.Enabled           = "enabled",
	.Placeholder_Shown = "placeholder-shown",
	.Checked           = "checked",
	.First_Child       = "first-child",
	.Last_Child        = "last-child",
	.Root              = "root",
	.Open              = "open",
}

Compound :: struct {
	combinator: Combinator, // relation to the previous compound
	type_name:  string,     // "" matches any type
	id:         string,
	classes:    []string,
	pseudos:    Pseudo_Set,
	line, col:  i32,
}

Selector :: struct {
	compounds:   []Compound,
	specificity: u32, // ids << 16 | classes+pseudos << 8 | types
	text:        string,
}

// Parses `source` into rules. Everything, including a copy of the source, is
// owned by the returned stylesheet; free it with `destroy`.
// Invalid rules and declarations are dropped and reported in `errors`.
parse :: proc(source: string, allocator := context.allocator) -> Stylesheet {
	arena := new(mem.Dynamic_Arena, allocator)
	mem.dynamic_arena_init(arena, allocator, allocator)
	context.allocator = mem.dynamic_arena_allocator(arena)

	p := Parser{}
	p.src = clone_string(source)
	p.errors = make([dynamic]Error)
	p.toks = tokenize(p.src, &p.errors)
	rules := make([dynamic]Rule)

	for {
		skip_ws(&p)
		t := cur(&p)
		#partial switch t.kind {
		case .EOF:
			return Stylesheet{source = p.src, rules = rules[:], errors = p.errors[:], arena = arena}
		case .At_Keyword:
			error_at(&p, t, "at-rule '@%s' is not supported", t.text)
			skip_statement(&p)
			continue
		case .Close_Brace:
			error_at(&p, t, "unexpected '}'")
			p.i += 1
			continue
		}

		prelude_start := p.i
		for cur(&p).kind != .Open_Brace && cur(&p).kind != .EOF && cur(&p).kind != .Semicolon do p.i += 1
		if cur(&p).kind != .Open_Brace {
			error_at(&p, p.toks[prelude_start], "expected '{' after selector")
			if cur(&p).kind == .Semicolon do p.i += 1
			continue
		}
		selectors, sel_ok := parse_selector_list(&p, p.toks[prelude_start:p.i])
		rule_line := p.toks[prelude_start].line
		p.i += 1 // '{'
		decls := parse_declarations(&p)
		if sel_ok do append(&rules, Rule{selectors = selectors, decls = decls, line = rule_line})
	}
}

// Parses a selector list on its own, such as `#save` or `row > button:last-child`.
// On success the result holds one rule with the selectors and no declarations;
// otherwise `errors` says why. Free it with `destroy`.
parse_selectors :: proc(source: string, allocator := context.allocator) -> Stylesheet {
	arena := new(mem.Dynamic_Arena, allocator)
	mem.dynamic_arena_init(arena, allocator, allocator)
	context.allocator = mem.dynamic_arena_allocator(arena)

	p := Parser{}
	p.src = clone_string(source)
	p.errors = make([dynamic]Error)
	p.toks = tokenize(p.src, &p.errors)
	sheet := Stylesheet{source = p.src, arena = arena}
	toks := trim_ws(p.toks[:len(p.toks) - 1]) // without EOF
	if len(toks) == 0 {
		append(&p.errors, Error{1, 1, "empty selector"})
	} else if len(p.errors) == 0 {
		sels, ok := parse_selector_list(&p, toks)
		if ok {
			rules := make([]Rule, 1)
			rules[0] = Rule{selectors = sels, line = 1}
			sheet.rules = rules
		}
	}
	sheet.errors = p.errors[:]
	return sheet
}

destroy :: proc(sheet: ^Stylesheet) {
	if sheet.arena == nil do return
	allocator := sheet.arena.block_allocator
	mem.dynamic_arena_destroy(sheet.arena)
	free(sheet.arena, allocator)
	sheet^ = {}
}

@(private)
Parser :: struct {
	src:    string,
	toks:   [dynamic]Token,
	i:      int,
	errors: [dynamic]Error,
}

@(private)
cur :: #force_inline proc(p: ^Parser) -> Token {
	return p.toks[p.i]
}

@(private)
skip_ws :: proc(p: ^Parser) {
	for p.toks[p.i].kind == .Whitespace do p.i += 1
}

@(private)
error_at :: proc(p: ^Parser, t: Token, format: string, args: ..any) {
	append(&p.errors, Error{t.line, t.col, fmt.aprintf(format, ..args)})
}

@(private)
clone_string :: proc(s: string) -> string {
	b := make([]byte, len(s))
	copy(b, s)
	return string(b)
}

// Skips to the end of the current statement: past the next top-level ';' or
// past a balanced `{...}` block, whichever comes first.
@(private)
skip_statement :: proc(p: ^Parser) {
	for {
		#partial switch cur(p).kind {
		case .EOF:
			return
		case .Semicolon:
			p.i += 1
			return
		case .Open_Brace:
			skip_block(p)
			return
		}
		p.i += 1
	}
}

// Expects the current token to be '{' and skips past its matching '}'.
@(private)
skip_block :: proc(p: ^Parser) {
	depth := 0
	for {
		#partial switch cur(p).kind {
		case .EOF:
			return
		case .Open_Brace:
			depth += 1
		case .Close_Brace:
			depth -= 1
			if depth == 0 {
				p.i += 1
				return
			}
		}
		p.i += 1
	}
}

@(private)
parse_declarations :: proc(p: ^Parser) -> []Declaration {
	decls := make([dynamic]Declaration)
	for {
		for cur(p).kind == .Whitespace || cur(p).kind == .Semicolon do p.i += 1
		t := cur(p)
		#partial switch t.kind {
		case .Close_Brace:
			p.i += 1
			return decls[:]
		case .EOF:
			error_at(p, t, "unclosed '{' block")
			return decls[:]
		case .Ident:
		case:
			error_at(p, t, "unexpected %s in declaration block (nested rules are not supported)", token_string(t))
			skip_declaration(p)
			continue
		}

		name_tok := t
		p.i += 1
		skip_ws(p)
		if cur(p).kind != .Colon {
			error_at(p, name_tok, "expected ':' after '%s'", name_tok.text)
			skip_declaration(p)
			continue
		}
		p.i += 1

		start := p.i
		depth := 0
		nested := false
		loop: for {
			#partial switch cur(p).kind {
			case .EOF:
				break loop
			case .Open_Paren, .Function, .Open_Bracket:
				depth += 1
			case .Close_Paren, .Close_Bracket:
				depth = max(depth - 1, 0)
			case .Semicolon:
				if depth == 0 do break loop
			case .Close_Brace:
				break loop
			case .Open_Brace:
				nested = true
				break loop
			}
			p.i += 1
		}
		if nested {
			error_at(p, cur(p), "unexpected '{' (nested rules are not supported)")
			skip_block(p)
			continue
		}

		value := p.toks[start:p.i]
		value = trim_ws(value)
		important := false
		if n := len(value); n >= 2 && value[n - 1].kind == .Ident && value[n - 1].text == "important" {
			bang := trim_ws(value[:n - 1])
			if m := len(bang); m >= 1 && bang[m - 1].kind == .Delim && bang[m - 1].text == "!" {
				important = true
				value = trim_ws(bang[:m - 1])
			}
		}
		if len(value) == 0 {
			error_at(p, name_tok, "empty value for '%s'", name_tok.text)
			continue
		}
		append(&decls, Declaration {
			name       = name_tok.text,
			value      = value,
			value_text = p.src[value[0].pos:value[len(value) - 1].end],
			important  = important,
			line       = name_tok.line,
			col        = name_tok.col,
		})
	}
}

// Skips a broken declaration: to the next ';' at depth 0, or to the block's
// closing '}' (left for the caller), skipping nested blocks entirely.
@(private)
skip_declaration :: proc(p: ^Parser) {
	for {
		#partial switch cur(p).kind {
		case .EOF, .Close_Brace:
			return
		case .Semicolon:
			p.i += 1
			return
		case .Open_Brace:
			skip_block(p)
			return
		}
		p.i += 1
	}
}

@(private)
trim_ws :: proc(toks: []Token) -> []Token {
	s := toks
	for len(s) > 0 && s[0].kind == .Whitespace do s = s[1:]
	for len(s) > 0 && s[len(s) - 1].kind == .Whitespace do s = s[:len(s) - 1]
	return s
}

@(private)
parse_selector_list :: proc(p: ^Parser, toks: []Token) -> (sels: []Selector, ok: bool) {
	list := make([dynamic]Selector)
	ok = true
	start := 0
	for i := 0; i <= len(toks); i += 1 {
		if i < len(toks) && toks[i].kind != .Comma do continue
		part := trim_ws(toks[start:i])
		start = i + 1
		if len(part) == 0 {
			at := toks[i] if i < len(toks) else toks[max(i - 1, 0)]
			error_at(p, at, "empty selector")
			ok = false
			continue
		}
		sel, sel_ok := parse_selector(p, part)
		if !sel_ok {
			ok = false
			continue
		}
		append(&list, sel)
	}
	return list[:], ok
}

@(private)
parse_selector :: proc(p: ^Parser, toks: []Token) -> (sel: Selector, ok: bool) {
	compounds := make([dynamic]Compound)
	classes := make([dynamic]string, context.temp_allocator)
	pending := Combinator.None
	in_compound := false
	ids, cls, types: u32

	flush :: proc(compounds: ^[dynamic]Compound, classes: ^[dynamic]string) {
		c := &compounds[len(compounds) - 1]
		if len(classes) > 0 {
			c.classes = make([]string, len(classes))
			copy(c.classes, classes[:])
		}
		clear(classes)
	}

	begin :: proc(compounds: ^[dynamic]Compound, in_compound: ^bool, pending: ^Combinator, t: Token) {
		if in_compound^ do return
		append(compounds, Compound{combinator = pending^, line = t.line, col = t.col})
		in_compound^ = true
		pending^ = .Descendant
	}

	i := 0
	for i < len(toks) {
		t := toks[i]
		#partial switch t.kind {
		case .Whitespace:
			if in_compound {
				flush(&compounds, &classes)
				in_compound = false
			}
			i += 1
			continue
		case .Ident:
			if in_compound {
				error_at(p, t, "type selector %s must come first in a compound selector", token_string(t))
				return {}, false
			}
			begin(&compounds, &in_compound, &pending, t)
			compounds[len(compounds) - 1].type_name = t.text
			types += 1
		case .Hash:
			begin(&compounds, &in_compound, &pending, t)
			c := &compounds[len(compounds) - 1]
			if c.id != "" {
				error_at(p, t, "compound selector has two ids")
				return {}, false
			}
			c.id = t.text
			ids += 1
		case .Colon:
			if i + 1 < len(toks) && toks[i + 1].kind == .Colon {
				error_at(p, t, "pseudo-elements are not supported")
				return {}, false
			}
			if i + 1 >= len(toks) || toks[i + 1].kind != .Ident {
				what := "end of selector" if i + 1 >= len(toks) else token_string(toks[i + 1])
				error_at(p, t, "expected pseudo-class name after ':', got %s (functional pseudo-classes are not supported)", what)
				return {}, false
			}
			name := toks[i + 1].text
			found := false
			for pname, pseudo in PSEUDO_NAMES {
				if pname == name {
					begin(&compounds, &in_compound, &pending, t)
					compounds[len(compounds) - 1].pseudos += {pseudo}
					found = true
					break
				}
			}
			if !found {
				error_at(p, toks[i + 1], "unsupported pseudo-class ':%s'", name)
				return {}, false
			}
			cls += 1
			i += 2
			continue
		case .Delim:
			switch t.text {
			case ".":
				if i + 1 >= len(toks) || toks[i + 1].kind != .Ident {
					error_at(p, t, "expected class name after '.'")
					return {}, false
				}
				begin(&compounds, &in_compound, &pending, t)
				append(&classes, toks[i + 1].text)
				cls += 1
				i += 2
				continue
			case "*":
				if in_compound {
					error_at(p, t, "'*' must come first in a compound selector")
					return {}, false
				}
				begin(&compounds, &in_compound, &pending, t)
			case ">":
				if len(compounds) == 0 {
					error_at(p, t, "selector cannot start with '>'")
					return {}, false
				}
				if in_compound {
					flush(&compounds, &classes)
					in_compound = false
				}
				pending = .Child
			case "+", "~":
				error_at(p, t, "combinator '%s' is not supported", t.text)
				return {}, false
			case:
				error_at(p, t, "unexpected %s in selector", token_string(t))
				return {}, false
			}
		case .Open_Bracket:
			error_at(p, t, "attribute selectors are not supported")
			return {}, false
		case .Function:
			error_at(p, t, "unexpected %s in selector", token_string(t))
			return {}, false
		case:
			error_at(p, t, "unexpected %s in selector", token_string(t))
			return {}, false
		}
		i += 1
	}
	if in_compound do flush(&compounds, &classes)
	if len(compounds) == 0 || (!in_compound && pending == .Child) {
		error_at(p, toks[len(toks) - 1], "selector ends with a combinator")
		return {}, false
	}

	sel.compounds = compounds[:]
	sel.specificity = min(ids, 255) << 16 | min(cls, 255) << 8 | min(types, 255)
	sel.text = p.src[toks[0].pos:toks[len(toks) - 1].end]
	return sel, true
}
