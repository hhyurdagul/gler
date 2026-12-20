package skald_css

import "core:mem"
import "core:slice"
import "core:strings"

// A media query list parsed on its own (`(min-width: 600px), print`);
// free it with `destroy_media_queries`.
Media_Queries :: struct {
	root:   ^Cond,
	errors: []Error,
	arena:  ^mem.Dynamic_Arena,
}

parse_media_queries :: proc(source: string, allocator := context.allocator) -> Media_Queries {
	arena := new(mem.Dynamic_Arena, allocator)
	mem.dynamic_arena_init(arena, allocator, allocator)
	context.allocator = mem.dynamic_arena_allocator(arena)
	p := Parser{scratch = context.allocator}
	p.src = clone_string(source)
	p.errors = make([dynamic]Error)
	p.toks = tokenize(p.src, &p.errors)
	q := Media_Queries{arena = arena}
	toks := trim_ws(p.toks[:len(p.toks) - 1])
	if len(toks) == 0 {
		append(&p.errors, Error{1, 1, "empty media query"})
	} else if len(p.errors) == 0 {
		q.root = parse_media_list(&p, toks)
	}
	q.errors = p.errors[:]
	return q
}

destroy_media_queries :: proc(q: ^Media_Queries) {
	if q.arena == nil do return
	allocator := q.arena.block_allocator
	mem.dynamic_arena_destroy(q.arena)
	free(q.arena, allocator)
	q^ = {}
}

// Conditions of `@media` and `@supports` blocks. The parser builds the
// tree; Skald checks feature names and values and evaluates it.

Cond_Kind :: enum u8 {
	Never,             // a query that cannot match (unknown, or invalid)
	Unknown,           // @media: a feature Skald does not know or a value it cannot read; neither true nor false (`media_validate` sets it)
	Media_Type,        // name: all, screen, print, ...
	Feature,           // name, then n comparisons of the feature with values
	Supports_Decl,     // (name: values[0])
	Supports_Selector, // selector(...)
	Style_Feature,     // @container style(name[: values[0]]): n = 0 without a value; name as written
	And,
	Or,
	Not,
}

Cmp :: enum u8 {
	Lt,
	Le,
	Eq,
	Ge,
	Gt,
}

Cond :: struct {
	kind:      Cond_Kind,
	children:  []^Cond,
	name:      string,     // lowercase; for features without the min-/max- prefix
	n:         u8,         // comparisons (0: boolean context, `(hover)`)
	cmps:      [2]Cmp,     // feature `cmp` value
	values:    [2][]Token, // without whitespace (a style feature's: trimmed)
	prefixed:  bool,       // written min-/max-
	range:     bool,       // written with < > =
	selectors: []Selector, // selector()
	line, col: i32,
}

Condition_Kind :: enum u8 {
	Media,
	Supports,
	Container,
}

// The condition of one `@media`, `@supports` or `@container` block.
Condition :: struct {
	kind:      Condition_Kind,
	root:      ^Cond,  // @media: Or of its queries; @container: nil when it gives only a name
	name:      string, // @container: the container name it asks for ("": the nearest container)
	holds:     bool,   // @media, @supports: whether it holds now (set by Skald)
	sized:     bool,   // @container: the query reads a size, not only custom properties: it needs a size container (set by Skald)
	text:      string,
	line, col: i32,
	errors:    [2]int, // the errors the block's contents gave: [from, to) in Stylesheet.errors
}

// `@container` prelude: `[name] [query]`, at least one of them. The query
// is a condition of size features in parentheses and style() queries,
// with `not`, `and`, `or` (Skald checks the features).
@(private)
parse_container :: proc(p: ^Parser, toks: []Token, at: Token) -> (name: string, root: ^Cond, ok: bool) {
	if len(toks) == 0 {
		error_at(p, at, "@container needs a container name or a query")
		return "", nil, false
	}
	rest := toks
	if t := toks[0]; t.kind == .Ident && ascii_lower(t.text) != "not" {
		switch ascii_lower(t.text) {
		case "none", "and", "or", "initial", "inherit", "unset", "revert", "revert-layer", "default":
			error_at(p, t, "'%s' cannot be a container name", t.text)
			return "", nil, false
		}
		name = t.text
		rest = trim_ws(toks[1:])
	}
	if len(rest) == 0 do return name, nil, true
	p.container = true
	root, ok = parse_condition(p, rest, true)
	p.container = false
	return
}

// The inside of a container query's style(): `not (q)`, `(q) and (q) ...`,
// `(q) or (q) ...`, or one declaration, `--name: value` or `--name` alone,
// where each `(q)` is a declaration or such a query again.
@(private)
parse_style_query :: proc(p: ^Parser, inner: []Token, at: Token) -> (^Cond, bool) {
	toks := trim_ws(inner)
	if len(toks) == 0 {
		error_at(p, at, "empty style() query")
		return nil, false
	}
	if toks[0].kind != .Open_Paren && toks[0].kind != .Function && !(toks[0].kind == .Ident && ascii_lower(toks[0].text) == "not" && len(toks) > 1) do return parse_style_feature(p, toks)
	if p.depth >= MAX_NESTING_DEPTH {
		error_at(p, at, "conditions are nested too deeply (at most %d levels)", MAX_NESTING_DEPTH)
		return nil, false
	}
	was := p.style_query
	p.style_query = true
	p.depth += 1
	cond, ok := parse_condition(p, toks, true)
	p.depth -= 1
	p.style_query = was
	return cond, ok
}

// `name: value` or `name` in a style() query.
@(private)
parse_style_feature :: proc(p: ^Parser, toks: []Token) -> (^Cond, bool) {
	t := toks[0]
	if t.kind != .Ident {
		error_at(p, t, "expected a property name in style(), got %s", token_string(t))
		return nil, false
	}
	c := new(Cond)
	c^ = Cond{kind = .Style_Feature, name = t.text, line = t.line, col = t.col}
	k := 1
	for k < len(toks) && toks[k].kind == .Whitespace do k += 1
	if k == len(toks) do return c, true
	if toks[k].kind != .Colon {
		error_at(p, toks[k], "expected ':' after '%s' in style(), got %s", t.text, token_string(toks[k]))
		return nil, false
	}
	c.n = 1
	c.values[0] = slice.clone(trim_ws(toks[k + 1:])) // the token stream goes (release_tokens)
	return c, true
}

// `@media` prelude: a comma-separated list of queries.
@(private)
parse_media_list :: proc(p: ^Parser, toks: []Token) -> ^Cond {
	root := new(Cond)
	root.kind = .Or
	queries := make([dynamic]^Cond)
	start, depth := 0, 0
	for i := 0; i <= len(toks); i += 1 {
		if i < len(toks) {
			#partial switch toks[i].kind {
			case .Function, .Open_Paren: depth += 1
			case .Close_Paren:           depth = max(depth - 1, 0)
			}
			if toks[i].kind != .Comma || depth > 0 do continue
		}
		part := trim_ws(toks[start:i])
		start = i + 1
		q, ok := parse_media_query(p, part)
		if !ok {
			q = new(Cond)
			q.kind = .Never
		}
		append(&queries, q)
	}
	root.children = queries[:]
	return root
}

// `[not | only] type [and condition]` or a condition.
@(private)
parse_media_query :: proc(p: ^Parser, toks: []Token) -> (^Cond, bool) {
	if len(toks) == 0 {
		error_at(p, p.toks[max(p.i - 1, 0)], "empty media query")
		return nil, false
	}
	i := 0
	t := toks[0]
	if t.kind == .Ident {
		word := ascii_lower(t.text, context.allocator)
		negate := false
		if word == "not" || word == "only" {
			k := 1
			for k < len(toks) && toks[k].kind == .Whitespace do k += 1
			if k < len(toks) && toks[k].kind == .Ident {
				negate = word == "not"
				i = k
				t = toks[k]
				word = ascii_lower(t.text, context.allocator)
			} else if word == "only" {
				error_at(p, t, "expected a media type after 'only'")
				return nil, false
			} else {
				return parse_condition(p, toks, true)
			}
		}
		switch word {
		case "and", "or", "not", "only", "layer":
			error_at(p, t, "expected a media type, got '%s'", t.text)
			return nil, false
		}
		typ := new(Cond)
		typ^ = Cond{kind = .Media_Type, name = word, line = t.line, col = t.col}
		q := typ
		rest := trim_ws(toks[i + 1:])
		if len(rest) > 0 {
			if rest[0].kind != .Ident || ascii_lower(rest[0].text) != "and" {
				error_at(p, rest[0], "expected 'and' after the media type")
				return nil, false
			}
			cond, ok := parse_condition(p, trim_ws(rest[1:]), true, allow_or = false)
			if !ok do return nil, false
			and := new(Cond)
			and.kind = .And
			kids := make([]^Cond, 2)
			kids[0], kids[1] = typ, cond
			and.children = kids
			q = and
		}
		if negate {
			n := new(Cond)
			n.kind = .Not
			kids := make([]^Cond, 1)
			kids[0] = q
			n.children = kids
			q = n
		}
		return q, true
	}
	return parse_condition(p, toks, true)
}

// `not X`, `X and Y and ...`, `X or Y or ...` (no mixing without parens).
@(private)
parse_condition :: proc(p: ^Parser, raw: []Token, media: bool, allow_or := true) -> (^Cond, bool) {
	toks := trim_ws(raw)
	if len(toks) == 0 {
		error_at(p, p.toks[max(p.i - 1, 0)], "empty condition")
		return nil, false
	}
	if toks[0].kind == .Ident && ascii_lower(toks[0].text) == "not" {
		inner, ok := parse_in_parens(p, trim_ws(toks[1:]), media, true)
		if !ok do return nil, false
		n := new(Cond)
		n.kind = .Not
		kids := make([]^Cond, 1)
		kids[0] = inner
		n.children = kids
		return n, true
	}
	parts := make([dynamic]^Cond)
	joiner := ""
	i := 0
	for {
		for i < len(toks) && toks[i].kind == .Whitespace do i += 1
		if i >= len(toks) {
			error_at(p, toks[len(toks) - 1], "condition ends with '%s'", joiner)
			return nil, false
		}
		// One parenthesized part (or function).
		start := i
		if toks[i].kind != .Open_Paren && toks[i].kind != .Function {
			error_at(p, toks[i], "expected '(' in condition, got %s", token_string(toks[i]))
			return nil, false
		}
		close := matching_paren(toks, i)
		if close < 0 {
			error_at(p, toks[i], "unclosed '(' in condition")
			return nil, false
		}
		part, ok := parse_in_parens(p, toks[start:close + 1], media, false)
		if !ok do return nil, false
		append(&parts, part)
		i = close + 1
		for i < len(toks) && toks[i].kind == .Whitespace do i += 1
		if i >= len(toks) do break
		if toks[i].kind != .Ident {
			error_at(p, toks[i], "expected 'and' or 'or' in condition, got %s", token_string(toks[i]))
			return nil, false
		}
		word := ascii_lower(toks[i].text)
		if word != "and" && word != "or" {
			error_at(p, toks[i], "expected 'and' or 'or' in condition, got '%s'", toks[i].text)
			return nil, false
		}
		if word == "or" && !allow_or {
			error_at(p, toks[i], "'or' after a media type needs parentheses")
			return nil, false
		}
		if joiner != "" && joiner != word {
			error_at(p, toks[i], "mixing 'and' and 'or' needs parentheses")
			return nil, false
		}
		joiner = word
		i += 1
	}
	if len(parts) == 1 do return parts[0], true
	c := new(Cond)
	c.kind = .And if joiner == "and" else .Or
	c.children = parts[:]
	return c, true
}

// `(condition)`, `(feature...)` / `(property: value)`, `selector(...)`.
// `after_not`: the part follows `not` (which takes exactly one).
@(private)
parse_in_parens :: proc(p: ^Parser, raw: []Token, media: bool, after_not: bool) -> (^Cond, bool) {
	toks := trim_ws(raw)
	if len(toks) == 0 {
		error_at(p, p.toks[max(p.i - 1, 0)], "expected '(' in condition")
		return nil, false
	}
	t := toks[0]
	if matching_paren(toks, 0) != len(toks) - 1 {
		if after_not {
			error_at(p, t, "'not' takes one parenthesized condition: write '(not (a)) and (b)'")
		} else {
			error_at(p, t, "expected one parenthesized condition, got %s", token_string(t))
		}
		return nil, false
	}
	inner := trim_ws(toks[1:len(toks) - 1])
	if t.kind == .Function {
		name := ascii_lower(t.text, context.allocator)
		if !media && name == "selector" {
			if p.depth >= MAX_NESTING_DEPTH {
				error_at(p, t, "'selector(' is nested too deeply (at most %d levels)", MAX_NESTING_DEPTH)
				return nil, false
			}
			// A selector Skald cannot parse makes the condition false (so
			// `not selector(...)` holds); it is no syntax error.
			errors_before := len(p.errors)
			p.depth += 1
			sels, ok := parse_selector_list(p, inner)
			p.depth -= 1
			c := new(Cond)
			if !ok {
				// Only the depth limit stays an error.
				for e in p.errors[errors_before:] do if strings.contains(e.message, "nested too deeply") do return nil, false
				resize(&p.errors, errors_before)
				c^ = Cond{kind = .Never, name = "selector", line = t.line, col = t.col}
				return c, true
			}
			c^ = Cond{kind = .Supports_Selector, selectors = sels, line = t.line, col = t.col}
			return c, true
		}
		if p.container && !p.style_query && name == "style" do return parse_style_query(p, inner, t)
		// font-tech(), font-format() and unknown functions: never true.
		c := new(Cond)
		c^ = Cond{kind = .Never, name = name, line = t.line, col = t.col}
		return c, true
	}
	if t.kind != .Open_Paren {
		error_at(p, t, "expected '(' in condition, got %s", token_string(t))
		return nil, false
	}
	if len(inner) == 0 {
		error_at(p, t, "empty '()' in condition")
		return nil, false
	}
	// A nested condition: `((a) and (b))`, `(not (a))`.
	if inner[0].kind == .Open_Paren || inner[0].kind == .Function || (inner[0].kind == .Ident && ascii_lower(inner[0].text) == "not" && len(inner) > 1) {
		if p.depth >= MAX_NESTING_DEPTH {
			error_at(p, t, "conditions are nested too deeply (at most %d levels)", MAX_NESTING_DEPTH)
			return nil, false
		}
		p.depth += 1
		cond, ok := parse_condition(p, inner, media)
		p.depth -= 1
		return cond, ok
	}
	if !media do return parse_supports_decl(p, inner)
	if p.style_query do return parse_style_feature(p, inner)
	return parse_feature(p, inner)
}

@(private)
parse_supports_decl :: proc(p: ^Parser, toks: []Token) -> (^Cond, bool) {
	if toks[0].kind != .Ident {
		error_at(p, toks[0], "expected 'property: value' in @supports, got %s", token_string(toks[0]))
		return nil, false
	}
	k := 1
	for k < len(toks) && toks[k].kind == .Whitespace do k += 1
	if k >= len(toks) || toks[k].kind != .Colon {
		error_at(p, toks[0], "expected ':' after '%s' in @supports", toks[0].text)
		return nil, false
	}
	value := trim_ws(toks[k + 1:])
	if len(value) == 0 {
		error_at(p, toks[0], "empty value for '%s' in @supports", toks[0].text)
		return nil, false
	}
	c := new(Cond)
	c^ = Cond{kind = .Supports_Decl, name = ascii_lower(toks[0].text, context.allocator), line = toks[0].line, col = toks[0].col}
	c.values[0] = slice.clone(value) // the token stream goes (release_tokens)
	return c, true
}

// `name`, `name: value`, `min-name: value`, `name op value`, `value op
// name`, `v1 op name op v2` (op: < <= > >= =).
@(private)
parse_feature :: proc(p: ^Parser, toks: []Token) -> (^Cond, bool) {
	// Split at operators, dropping whitespace.
	segs := make([dynamic][dynamic]Token)
	ops := make([dynamic]Cmp)
	append(&segs, make([dynamic]Token))
	colon := false
	for k := 0; k < len(toks); k += 1 {
		t := toks[k]
		if t.kind == .Whitespace do continue
		if t.kind == .Colon {
			if colon || len(ops) > 0 || len(segs) != 1 {
				error_at(p, t, "unexpected ':' in media feature")
				return nil, false
			}
			colon = true
			append(&segs, make([dynamic]Token))
			continue
		}
		if t.kind == .Delim && (t.text == "<" || t.text == ">" || t.text == "=") {
			if colon {
				error_at(p, t, "a media feature uses ':' or a comparison, not both")
				return nil, false
			}
			op: Cmp
			eq := k + 1 < len(toks) && toks[k + 1].kind == .Delim && toks[k + 1].text == "="
			switch t.text {
			case "<": op = .Le if eq else .Lt
			case ">": op = .Ge if eq else .Gt
			case "=": op = .Eq
			}
			if eq && t.text != "=" do k += 1
			append(&ops, op)
			append(&segs, make([dynamic]Token))
			continue
		}
		append(&segs[len(segs) - 1], t)
	}
	for s in segs do if len(s) == 0 {
		error_at(p, toks[0], "incomplete media feature")
		return nil, false
	}
	c := new(Cond)
	c.kind = .Feature
	c.line, c.col = toks[0].line, toks[0].col
	is_name :: proc(s: [dynamic]Token) -> bool {return len(s) == 1 && s[0].kind == .Ident}
	flip :: proc(op: Cmp) -> Cmp {
		switch op {
		case .Lt: return .Gt
		case .Le: return .Ge
		case .Gt: return .Lt
		case .Ge: return .Le
		case .Eq: return .Eq
		}
		return op
	}
	switch {
	case len(segs) == 1:
		if !is_name(segs[0]) {
			error_at(p, toks[0], "expected a media feature name, got %s", token_string(toks[0]))
			return nil, false
		}
		c.name = ascii_lower(segs[0][0].text, context.allocator)
	case colon:
		if !is_name(segs[0]) {
			error_at(p, toks[0], "expected a media feature name before ':'")
			return nil, false
		}
		name := ascii_lower(segs[0][0].text, context.allocator)
		c.n, c.cmps[0], c.values[0] = 1, .Eq, segs[1][:]
		if len(name) > 4 && (name[:4] == "min-" || name[:4] == "max-") {
			c.cmps[0] = .Ge if name[:4] == "min-" else .Le
			name = name[4:]
			c.prefixed = true
		}
		c.name = name
	case len(ops) == 1:
		c.range = true
		if is_name(segs[0]) && !is_name(segs[1]) {
			c.name, c.n, c.cmps[0], c.values[0] = ascii_lower(segs[0][0].text, context.allocator), 1, ops[0], segs[1][:]
		} else if is_name(segs[1]) && !is_name(segs[0]) {
			c.name, c.n, c.cmps[0], c.values[0] = ascii_lower(segs[1][0].text, context.allocator), 1, flip(ops[0]), segs[0][:]
		} else if is_name(segs[0]) {
			// `(width = height)` style: treat the left as the feature.
			c.name, c.n, c.cmps[0], c.values[0] = ascii_lower(segs[0][0].text, context.allocator), 1, ops[0], segs[1][:]
		} else {
			error_at(p, toks[0], "a media range compares a feature name with a value")
			return nil, false
		}
	case len(ops) == 2:
		c.range = true
		if !is_name(segs[1]) {
			error_at(p, toks[0], "a media range 'a < name < b' has the feature in the middle")
			return nil, false
		}
		lower := ops[0] == .Lt || ops[0] == .Le
		if (ops[1] == .Lt || ops[1] == .Le) != lower || ops[0] == .Eq || ops[1] == .Eq {
			error_at(p, toks[0], "a media range 'a < name < b' points both comparisons the same way")
			return nil, false
		}
		c.name, c.n = ascii_lower(segs[1][0].text, context.allocator), 2
		c.cmps[0], c.values[0] = flip(ops[0]), segs[0][:]
		c.cmps[1], c.values[1] = ops[1], segs[2][:]
	case:
		error_at(p, toks[0], "too many comparisons in media feature")
		return nil, false
	}
	return c, true
}

// `@supports` prelude.
@(private)
parse_supports :: proc(p: ^Parser, toks: []Token) -> (^Cond, bool) {
	return parse_condition(p, toks, false)
}
