package gler_css

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

Stylesheet :: struct {
	source:     string,
	rules:      []Rule, // flattened: nested rules follow their parent, in cascade order
	keyframes:  []Keyframes,
	font_faces: []Font_Face,
	conditions: []^Condition, // every @media / @supports / @container block, outermost first
	layers:     []Layer,      // every cascade layer the sheet names, in order of first mention
	layer_uses: []Layer_Use,  // where it names them, in document order
	errors:     []Error,
	tokens:     []Token, // the token stream declarations' values point into, until `release_tokens`
	arena:      ^mem.Dynamic_Arena,
}

// A cascade layer (`@layer a.b`): `name` is its own part, `b` ("" for an
// anonymous `@layer { ... }`, which no other mention reaches), `parent` the
// layer it is in (an index into Stylesheet.layers, -1: none).
Layer :: struct {
	name:   string,
	parent: i32,
	path:   string, // the full dotted name, for messages ("a.b"; an anonymous part is "(anonymous)")
}

// A place the sheet names a layer, in an `@layer a, b;` statement or as an
// `@layer a { ... }` block: layers are ordered by where they are first
// named, in a block that applies (the @media and @supports blocks around
// it: `conditions`), all sheets in order.
Layer_Use :: struct {
	layer:      i32,
	conditions: []^Condition,
	line, col:  i32,
}

// An `@font-face { ... }` block.
Font_Face :: struct {
	decls:     []Declaration,
	line, col: i32,
}

// An `@keyframes name { ... }` block.
Keyframes :: struct {
	name:      string,
	frames:    []Keyframe,
	line, col: i32,
}

// One keyframe: its offsets (0..1; `from, 50%` gives two) and declarations.
Keyframe :: struct {
	offsets:   []f32,
	decls:     []Declaration,
	line, col: i32,
}

Rule :: struct {
	selectors:  []Selector,
	decls:      []Declaration,
	line:       i32,
	conditions: []^Condition, // the @media / @supports / @container blocks around it, outermost first
	layer:      i32,          // its cascade layer (an index into Stylesheet.layers), -1: none
}

Declaration :: struct {
	name:       string,
	value:      []Token, // trimmed, without `!important`
	value_text: string,
	important:  bool,
	line, col:  i32,
}

Combinator :: enum u8 {
	None,               // first compound of a selector
	Descendant,         // `a b`
	Child,              // `a > b`
	Next_Sibling,       // `a + b`
	Subsequent_Sibling, // `a ~ b`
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
	Indeterminate,
	First_Child,
	Last_Child,
	Only_Child,
	First_Of_Type,
	Last_Of_Type,
	Only_Of_Type,
	Empty,
	Root,
	Open,
	Read_Only,
	Read_Write,
	Invalid,
}
Pseudo_Set :: bit_set[Pseudo; u32]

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
	.Indeterminate     = "indeterminate",
	.First_Child       = "first-child",
	.Last_Child        = "last-child",
	.Only_Child        = "only-child",
	.First_Of_Type     = "first-of-type",
	.Last_Of_Type      = "last-of-type",
	.Only_Of_Type      = "only-of-type",
	.Empty             = "empty",
	.Root              = "root",
	.Open              = "open",
	.Read_Only         = "read-only",
	.Read_Write        = "read-write",
	.Invalid           = "invalid",
}

// Functional pseudo-classes.
Pseudo_Fn_Kind :: enum u8 {
	Not,
	Is,
	Where,
	Has,
	Nth_Child,
	Nth_Last_Child,
	Nth_Of_Type,
	Nth_Last_Of_Type,
}

PSEUDO_FN_NAMES := [Pseudo_Fn_Kind]string {
	.Not              = "not",
	.Is               = "is",
	.Where            = "where",
	.Has              = "has",
	.Nth_Child        = "nth-child",
	.Nth_Last_Child   = "nth-last-child",
	.Nth_Of_Type      = "nth-of-type",
	.Nth_Last_Of_Type = "nth-last-of-type",
}

Pseudo_Fn :: struct {
	kind: Pseudo_Fn_Kind,
	args: []Selector, // :not/:is/:where, :has (relative: compounds[0].combinator relates to the node), :nth-child(... of S)
	a, b: i32,        // An+B for :nth-*
}

// What a selector reads beyond the node and its ancestors, so a change
// elsewhere must restyle it.
Selector_Reach :: enum u8 {
	Siblings,  // `+`, `~`, :nth-child(An+B of S): earlier siblings' states and classes
	Positions, // :nth-*, :*-of-type: where a node stands among its siblings (changes only when they are added or removed)
	Children,  // :empty: its children
	Has,       // :has(): descendants and later siblings
}
Selector_Reaches :: bit_set[Selector_Reach; u8]

// A pseudo-element at the end of a selector: the rule styles that part of
// the matched node instead of the node.
Pseudo_Element :: enum u8 {
	None,
	Placeholder,
	Selection,
	Backdrop,
	Before,
	After,
	Highlight, // ::highlight(name): Selector.highlight
}
Pseudo_Elements :: bit_set[Pseudo_Element; u8]

PSEUDO_ELEMENT_NAMES := [Pseudo_Element]string {
	.None        = "",
	.Placeholder = "placeholder",
	.Selection   = "selection",
	.Backdrop    = "backdrop",
	.Before      = "before",
	.After       = "after",
	.Highlight   = "highlight",
}

Compound :: struct {
	combinator: Combinator, // relation to the previous compound
	type_name:  string,     // "" matches any type
	id:         string,
	classes:    []string,
	pseudos:    Pseudo_Set,
	fns:        []Pseudo_Fn,
	line, col:  i32,
}

Selector :: struct {
	compounds:      []Compound,
	pseudo_element: Pseudo_Element,
	highlight:      string, // ::highlight()'s name
	specificity:    u32, // ids << 16 | classes+pseudos << 8 | types (+ pseudo-element)
	reach:          Selector_Reaches,
	expanded:       u32,    // its compounds, those of its arguments and of each `&` included
	text:           string,
}

// Deepest nesting the parser accepts; past it the block or selector is
// reported as an error instead of recursing further. Rules: style rules and
// @media / @supports blocks inside each other (browsers allow the same 128),
// and layers (`@layer a.b.c` is three deep).
// Selectors and conditions: `:not(`/`:is(`/`:where(`/`:has(`/`:nth-child(... of`
// inside each other, and parenthesized @media / @supports conditions.
MAX_RULE_DEPTH :: 128
MAX_NESTING_DEPTH :: 128
// The most compounds a selector stands for with every `&` written out: each
// level of `& &` doubles them, and with them the time to match it.
MAX_SELECTOR_EXPANDED :: 16384

// Parses `source` into rules. Everything, including a copy of the source, is
// owned by the returned stylesheet; free it with `destroy`.
// Invalid rules and declarations are dropped and reported in `errors`.
// Declarations' values are slices of the token stream (`tokens`) until
// `release_tokens`.
parse :: proc(source: string, allocator := context.allocator) -> Stylesheet {
	arena := new(mem.Dynamic_Arena, allocator)
	// Blocks of 16 KiB: an app's small sheet fits in one or two.
	mem.dynamic_arena_init(arena, allocator, allocator, block_size = 16384, out_band_size = 4096)
	context.allocator = mem.dynamic_arena_allocator(arena)
	// The lists while they grow, freed on return: the sheet keeps each at
	// its final length.
	scratch: mem.Dynamic_Arena
	mem.dynamic_arena_init(&scratch, allocator, allocator)
	defer mem.dynamic_arena_destroy(&scratch)

	p := Parser{scratch = mem.dynamic_arena_allocator(&scratch)}
	p.src = clone_string(source)
	p.errors = make([dynamic]Error, p.scratch)
	p.toks = tokenize_into(p.src, &p.errors, allocator, context.allocator)
	p.rules = make([dynamic]Rule, p.scratch)
	p.keyframes = make([dynamic]Keyframes, p.scratch)
	p.font_faces = make([dynamic]Font_Face, p.scratch)
	p.conds = make([dynamic]^Condition, p.scratch)
	p.all_conds = make([dynamic]^Condition, p.scratch)
	p.layer = -1
	p.layers = make([dynamic]Layer, p.scratch)
	p.layer_uses = make([dynamic]Layer_Use, p.scratch)
	p.layer_ids = make(map[string]i32, p.scratch)
	parse_items(&p, nil, 0, 0)
	return Stylesheet {
		source     = p.src,
		rules      = slice.clone(p.rules[:]),
		keyframes  = slice.clone(p.keyframes[:]),
		font_faces = slice.clone(p.font_faces[:]),
		conditions = slice.clone(p.all_conds[:]),
		layers     = slice.clone(p.layers[:]),
		layer_uses = slice.clone(p.layer_uses[:]),
		errors     = slice.clone(p.errors[:]),
		tokens     = p.toks[:],
		arena      = arena,
	}
}

// Frees the token stream (`tokens`) once the declarations are compiled.
// Only what is read again later keeps its tokens, copied: custom
// properties and values with var() (substituted on each element). Other
// declarations' `value` becomes nil (`value_text` stays).
release_tokens :: proc(sheet: ^Stylesheet) {
	if sheet.tokens == nil do return
	context.allocator = mem.dynamic_arena_allocator(sheet.arena)
	for &r in sheet.rules do for &d in r.decls {
		d.value = slice.clone(d.value) if strings.has_prefix(d.name, "--") || has_var(d.value) else nil
	}
	for &k in sheet.keyframes do for &f in k.frames do for &d in f.decls do d.value = nil
	for &ff in sheet.font_faces do for &d in ff.decls do d.value = nil
	delete(sheet.tokens, sheet.arena.block_allocator)
	sheet.tokens = nil
}

@(private)
has_var :: proc(toks: []Token) -> bool {
	for t in toks do if t.kind == .Function && t.text == "var" do return true
	return false
}

// The items of the stylesheet (depth 0) or of a block: style rules and
// at-rules, and inside a style rule (`parent`, from line `line`) also
// declarations. Declarations between nested rules become rules of their
// own, so the flattened list keeps CSS order.
@(private)
parse_items :: proc(p: ^Parser, parent: []Selector, depth: int, line: i32) {
	decls := make([dynamic]Declaration, p.scratch)
	flush :: proc(p: ^Parser, parent: []Selector, decls: ^[dynamic]Declaration, line: i32) {
		if len(decls) == 0 do return
		d := make([]Declaration, len(decls))
		copy(d, decls[:])
		conds := make([]^Condition, len(p.conds))
		copy(conds, p.conds[:])
		append(&p.rules, Rule{selectors = parent, decls = d, line = line, conditions = conds, layer = p.layer})
		clear(decls)
	}
	for {
		for cur(p).kind == .Whitespace || cur(p).kind == .Semicolon do p.i += 1
		t := cur(p)
		#partial switch t.kind {
		case .EOF:
			if depth > 0 do error_at(p, t, "unclosed '{{' block")
			flush(p, parent, &decls, line)
			return
		case .Close_Brace:
			p.i += 1
			if depth == 0 {
				error_at(p, t, "unexpected '}'")
				continue
			}
			flush(p, parent, &decls, line)
			return
		case .At_Keyword:
			flush(p, parent, &decls, line)
			parse_at_rule(p, parent, depth, line)
			continue
		}
		if parent != nil && starts_declaration(p) {
			if d, ok := parse_one_declaration(p); ok do append(&decls, d)
			continue
		}
		if parent == nil && depth > 0 && starts_declaration(p) {
			// In a top-level @media or @supports block: no rule to hold it.
			// It ends at its ';' or the block's '}', so what follows parses.
			error_at(p, t, "a declaration needs a rule around it (selector {{ ... }})")
			skip_statement(p)
			continue
		}
		flush(p, parent, &decls, line)
		parse_style_rule(p, parent, depth)
	}
}

// Whether the tokens from the current one are a declaration (an identifier
// whose statement ends at ';' or '}') rather than a nested rule (`{`).
@(private)
starts_declaration :: proc(p: ^Parser) -> bool {
	if cur(p).kind != .Ident do return false
	depth := 0
	for k := p.i; k < len(p.toks); k += 1 {
		#partial switch p.toks[k].kind {
		case .Open_Paren, .Function, .Open_Bracket: depth += 1
		case .Close_Paren, .Close_Bracket:          depth = max(depth - 1, 0)
		case .Semicolon, .Close_Brace, .EOF:        if depth == 0 do return true
		case .Open_Brace:                           if depth == 0 do return false
		}
	}
	return true
}

// `selectors { ... }`, the selectors current; nested in `parent` when set.
@(private)
parse_style_rule :: proc(p: ^Parser, parent: []Selector, depth: int) {
	start := p.i
	// At the top level `;` and `}` belong to the prelude (the rule is invalid
	// as a whole); in a block (a rule's, an @media's) they end the statement.
	stray := false
	for cur(p).kind != .Open_Brace && cur(p).kind != .EOF {
		if cur(p).kind == .Semicolon || cur(p).kind == .Close_Brace {
			if parent != nil || depth > 0 do break
			stray = true
		}
		p.i += 1
	}
	if cur(p).kind != .Open_Brace {
		error_at(p, p.toks[start], "expected '{{' after selector")
		if cur(p).kind == .Semicolon do p.i += 1
		return
	}
	if stray {
		error_at(p, p.toks[start], "stray ';' or '}}' in a selector")
		skip_block(p)
		return
	}
	if depth >= MAX_RULE_DEPTH {
		error_at(p, p.toks[start], "rules are nested too deeply (at most %d levels)", MAX_RULE_DEPTH)
		skip_block(p)
		return
	}
	if parent != nil {
		for s in parent do if s.pseudo_element != .None {
			error_at(p, p.toks[start], "rules cannot nest inside a pseudo-element ('%s')", s.text)
			skip_block(p)
			return
		}
	}
	saved := p.nest
	p.nest = parent
	selectors, ok := parse_selector_list(p, trim_ws(p.toks[start:p.i]), nested = parent != nil)
	p.nest = saved
	if !ok {
		skip_block(p)
		return
	}
	p.i += 1 // '{'
	parse_items(p, selectors, depth + 1, p.toks[start].line)
}

// An at-rule in a block at `depth` (in the style rule `parent` when set).
@(private)
parse_at_rule :: proc(p: ^Parser, parent: []Selector, depth: int, line: i32) {
	t := cur(p)
	name := ascii_lower(t.text)
	switch name {
	case "keyframes":
		if parent != nil || len(p.conds) > 0 {
			error_at(p, t, "@keyframes must be at the top level")
			skip_statement(p)
			return
		}
		parse_keyframes(p)
	case "font-face":
		if parent != nil || len(p.conds) > 0 {
			error_at(p, t, "@font-face must be at the top level")
			skip_statement(p)
			return
		}
		p.i += 1
		skip_ws(p)
		if cur(p).kind != .Open_Brace {
			error_at(p, t, "expected '{{' after '@font-face'")
			skip_statement(p)
			return
		}
		p.i += 1
		append(&p.font_faces, Font_Face{decls = parse_declarations(p), line = t.line, col = t.col})
	case "media", "supports", "container":
		p.i += 1
		start := p.i
		for cur(p).kind != .Open_Brace && cur(p).kind != .EOF && cur(p).kind != .Semicolon && cur(p).kind != .Close_Brace do p.i += 1
		if cur(p).kind != .Open_Brace {
			error_at(p, t, "expected '{{' after '@%s ...'", name)
			if cur(p).kind == .Semicolon do p.i += 1
			return
		}
		prelude := trim_ws(p.toks[start:p.i])
		root: ^Cond
		container_name: string
		ok := true
		switch {
		case name == "container":
			container_name, root, ok = parse_container(p, prelude, t)
		case name == "supports":
			if len(prelude) == 0 {
				error_at(p, t, "@supports needs a condition")
				ok = false
			} else {
				root, ok = parse_supports(p, prelude)
			}
		case len(prelude) == 0:
			// `@media { ... }`: all.
			root = new(Cond)
			root.kind = .Media_Type
			root.name = "all"
		case:
			root = parse_media_list(p, prelude)
		}
		if !ok {
			skip_block(p)
			return
		}
		if depth >= MAX_RULE_DEPTH {
			error_at(p, t, "rules are nested too deeply (at most %d levels)", MAX_RULE_DEPTH)
			skip_block(p)
			return
		}
		c := new(Condition)
		kind := Condition_Kind.Media
		if name == "supports" do kind = .Supports
		if name == "container" do kind = .Container
		c^ = Condition{kind = kind, root = root, name = container_name, line = t.line, col = t.col}
		if len(prelude) > 0 do c.text = p.src[prelude[0].pos:prelude[len(prelude) - 1].end]
		append(&p.conds, c)
		append(&p.all_conds, c)
		p.i += 1 // '{'
		c.errors[0] = len(p.errors)
		parse_items(p, parent, depth + 1, line)
		c.errors[1] = len(p.errors)
		pop(&p.conds)
	case "layer":
		parse_layer(p, parent, depth, line)
	case "charset": // (said by the bytes before a sheet is read as text: browsers skip it too)
		for k := p.i + 1; k < len(p.toks) && p.toks[k].kind != .Semicolon; k += 1 {
			if p.toks[k].kind == .String && !strings.equal_fold(p.toks[k].text, "utf-8") do error_at(p, t, "@charset \"%s\": a stylesheet is UTF-8", p.toks[k].text)
		}
		skip_statement(p)
	case:
		error_at(p, t, "at-rule '@%s' is not supported", t.text)
		skip_statement(p)
	}
}

// `@layer a, b.c;` (declares the layers' order) or `@layer name { ... }` /
// `@layer { ... }` (an anonymous layer), the at-keyword current, in a block
// at `depth` (in the style rule `parent` when set). Layer names are
// relative to the layer open around them: `@layer a { @layer b {} }` is
// `a.b`.
@(private)
parse_layer :: proc(p: ^Parser, parent: []Selector, depth: int, line: i32) {
	at := cur(p)
	p.i += 1
	start := p.i
	for cur(p).kind != .Open_Brace && cur(p).kind != .EOF && cur(p).kind != .Semicolon && cur(p).kind != .Close_Brace do p.i += 1
	prelude := trim_ws(p.toks[start:p.i])
	if cur(p).kind != .Open_Brace {
		// A statement: one or more names, comma-separated.
		if cur(p).kind == .Semicolon do p.i += 1
		if len(prelude) == 0 {
			error_at(p, at, "'@layer;' needs a layer name (or a block: '@layer {{ ... }}')")
			return
		}
		names := make([dynamic][]Token, p.scratch)
		from := 0
		for k := 0; k <= len(prelude); k += 1 {
			if k < len(prelude) && prelude[k].kind != .Comma do continue
			name := trim_ws(prelude[from:k])
			if !layer_name_valid(p, name, prelude[min(from, len(prelude) - 1)]) do return // the whole statement is invalid
			append(&names, name)
			from = k + 1
		}
		for name in names do layer_use(p, layer_name(p, name), name[0])
		return
	}
	if depth >= MAX_RULE_DEPTH {
		error_at(p, at, "rules are nested too deeply (at most %d levels)", MAX_RULE_DEPTH)
		skip_block(p)
		return
	}
	id: i32
	if len(prelude) == 0 {
		id = layer_add(p, "", p.layer)
	} else {
		if !layer_name_valid(p, prelude, prelude[0]) {
			skip_block(p)
			return
		}
		id = layer_name(p, prelude)
	}
	layer_use(p, id, at)
	saved := p.layer
	p.layer = id
	p.i += 1 // '{'
	parse_items(p, parent, depth + 1, line)
	p.layer = saved
}

// Whether `toks` are a layer name, `a` or `a.b.c` (no space around the
// dots; not a CSS-wide keyword); reports why not. `at` is where to report
// an empty name.
@(private)
layer_name_valid :: proc(p: ^Parser, toks: []Token, at: Token) -> bool {
	if len(toks) == 0 {
		error_at(p, at, "expected a layer name")
		return false
	}
	for t, k in toks {
		if k % 2 == 1 {
			if t.kind != .Delim || t.text != "." {
				error_at(p, t, "expected a layer name like 'base' or 'base.reset', got %s", token_string(t))
				return false
			}
			continue
		}
		if t.kind != .Ident {
			error_at(p, t, "expected a layer name like 'base' or 'base.reset', got %s", token_string(t))
			return false
		}
		switch ascii_lower(t.text) {
		case "initial", "inherit", "unset", "revert", "revert-layer", "default":
			error_at(p, t, "'%s' cannot be a layer name", t.text)
			return false
		}
	}
	if len(toks) % 2 == 0 {
		error_at(p, toks[len(toks) - 1], "a layer name cannot end with '.'")
		return false
	}
	depth := len(toks) / 2 + 1
	for l := p.layer; l >= 0; l = p.layers[l].parent do depth += 1
	if depth > MAX_RULE_DEPTH {
		error_at(p, toks[0], "layers are nested too deeply (at most %d levels)", MAX_RULE_DEPTH)
		return false
	}
	return true
}

// The layer a valid name stands for, relative to the layer open now; its
// layers are added as they are first met.
@(private)
layer_name :: proc(p: ^Parser, toks: []Token) -> i32 {
	id := p.layer
	for k := 0; k < len(toks); k += 2 do id = layer_add(p, toks[k].text, id)
	return id
}

// The layer `name` in `parent` (-1: at the top), added when new; an
// anonymous one ("") is new each time.
@(private)
layer_add :: proc(p: ^Parser, name: string, parent: i32) -> i32 {
	key := ""
	if name != "" {
		key = fmt.aprintf("%d/%s", parent, name, allocator = p.scratch)
		if id, ok := p.layer_ids[key]; ok do return id
	}
	part := name if name != "" else "(anonymous)"
	path := part if parent < 0 else fmt.aprintf("%s.%s", p.layers[parent].path, part)
	append(&p.layers, Layer{name = name, parent = parent, path = path})
	id := i32(len(p.layers) - 1)
	if key != "" do p.layer_ids[key] = id
	return id
}

@(private)
layer_use :: proc(p: ^Parser, id: i32, at: Token) {
	conds := make([]^Condition, len(p.conds))
	copy(conds, p.conds[:])
	append(&p.layer_uses, Layer_Use{layer = id, conditions = conds, line = at.line, col = at.col})
}

// Parses a selector list on its own, such as `#save` or `row > button:last-child`.
// On success the result holds one rule with the selectors and no declarations;
// otherwise `errors` says why. Free it with `destroy`.
parse_selectors :: proc(source: string, allocator := context.allocator) -> Stylesheet {
	arena := new(mem.Dynamic_Arena, allocator)
	mem.dynamic_arena_init(arena, allocator, allocator)
	context.allocator = mem.dynamic_arena_allocator(arena)

	p := Parser{scratch = context.allocator}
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
			rules[0] = Rule{selectors = sels, line = 1, layer = -1}
			sheet.rules = rules
		}
	}
	sheet.errors = p.errors[:]
	return sheet
}

destroy :: proc(sheet: ^Stylesheet) {
	if sheet.arena == nil do return
	allocator := sheet.arena.block_allocator
	delete(sheet.tokens, allocator)
	mem.dynamic_arena_destroy(sheet.arena)
	free(sheet.arena, allocator)
	sheet^ = {}
}

@(private)
Parser :: struct {
	src:        string,
	toks:       [dynamic]Token,
	scratch:    mem.Allocator, // lists while they grow (`parse`)
	i:          int,
	errors:     [dynamic]Error,
	rules:      [dynamic]Rule,
	keyframes:  [dynamic]Keyframes,
	font_faces: [dynamic]Font_Face,
	conds:      [dynamic]^Condition, // the @media / @supports / @container blocks open now
	all_conds:  [dynamic]^Condition, // every one, in order of appearance
	layer:      i32,                 // the cascade layer open now (an index into `layers`), -1: none
	layers:     [dynamic]Layer,
	layer_uses: [dynamic]Layer_Use,
	layer_ids:  map[string]i32,      // named layers by parent index and name ("3/b")
	nest:       []Selector,          // the parent rule's selectors while parsing a nested one (`&`)
	amp_seen:   bool,                // `&` came up in the selector being parsed, directly or inside :is() and the like
	depth:      int,                 // selector / condition nesting being parsed now (MAX_NESTING_DEPTH)
	container:  bool,                // parsing an @container query: style() is a style query
	style_query: bool,               // parsing inside style(): parentheses hold declarations
}

// `s` lowercased: `s` itself when it has no capitals, otherwise a copy on
// `allocator`. Strings kept in the stylesheet need `context.allocator` (the
// sheet's arena); the temp default is for comparing only.
@(private)
ascii_lower :: proc(s: string, allocator := context.temp_allocator) -> string {
	upper := false
	for c in transmute([]byte)s do if c >= 'A' && c <= 'Z' {
		upper = true
		break
	}
	if !upper do return s
	b := make([]byte, len(s), allocator)
	for c, k in transmute([]byte)s do b[k] = c + 32 if c >= 'A' && c <= 'Z' else c
	return string(b)
}

// `@keyframes name { from { ... } 50% { ... } to { ... } }`, the at-keyword
// current. The name is an identifier (not a CSS-wide keyword) or a string.
@(private)
parse_keyframes :: proc(p: ^Parser) {
	at := cur(p)
	p.i += 1
	skip_ws(p)
	name := cur(p)
	bad_name := name.kind != .Ident && name.kind != .String
	if name.kind == .Ident {
		switch ascii_lower(name.text) {
		case "none", "initial", "inherit", "unset", "default", "revert": bad_name = true
		}
	}
	if bad_name {
		error_at(p, name, "expected a name after '@keyframes', got %s", token_string(name))
		skip_statement(p)
		return
	}
	p.i += 1
	skip_ws(p)
	if cur(p).kind != .Open_Brace {
		error_at(p, cur(p), "expected '{{' after '@keyframes %s'", name.text)
		skip_statement(p)
		return
	}
	p.i += 1
	frames := make([dynamic]Keyframe, p.scratch)
	for {
		for cur(p).kind == .Whitespace || cur(p).kind == .Semicolon do p.i += 1
		t := cur(p)
		if t.kind == .Close_Brace {
			p.i += 1
			break
		}
		if t.kind == .EOF {
			error_at(p, at, "unclosed '@keyframes %s' block", name.text)
			break
		}
		start := p.i
		for cur(p).kind != .Open_Brace && cur(p).kind != .EOF && cur(p).kind != .Close_Brace && cur(p).kind != .Semicolon do p.i += 1
		if cur(p).kind != .Open_Brace {
			error_at(p, t, "expected '{{' after a keyframe selector")
			if cur(p).kind == .Semicolon do p.i += 1
			continue
		}
		offsets, ok := parse_keyframe_selector(p, trim_ws(p.toks[start:p.i]))
		p.i += 1
		decls := parse_declarations(p)
		if ok do append(&frames, Keyframe{offsets = offsets, decls = decls, line = t.line, col = t.col})
	}
	append(&p.keyframes, Keyframes{name = name.text, frames = slice.clone(frames[:]), line = at.line, col = at.col})
}

// `from`, `to` and percentages, comma-separated, as offsets 0..1.
@(private)
parse_keyframe_selector :: proc(p: ^Parser, toks: []Token) -> ([]f32, bool) {
	out := make([dynamic]f32, p.scratch)
	want_value := true
	for t in toks {
		if t.kind == .Whitespace do continue
		if !want_value {
			if t.kind != .Comma {
				error_at(p, t, "expected ',' between keyframe selectors, got %s", token_string(t))
				return nil, false
			}
			want_value = true
			continue
		}
		switch {
		case t.kind == .Ident && ascii_lower(t.text) == "from":
			append(&out, 0)
		case t.kind == .Ident && ascii_lower(t.text) == "to":
			append(&out, 1)
		case t.kind == .Percentage && t.num >= 0 && t.num <= 100:
			append(&out, f32(t.num / 100))
		case:
			error_at(p, t, "invalid keyframe selector %s (expected from, to or a percentage from 0%% to 100%%)", token_string(t))
			return nil, false
		}
		want_value = false
	}
	if want_value {
		error_at(p, toks[0] if len(toks) > 0 else cur(p), "empty keyframe selector")
		return nil, false
	}
	return slice.clone(out[:]), true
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
// past a balanced `{...}` block, whichever comes first; stops before a '}'
// that closes the enclosing block.
@(private)
skip_statement :: proc(p: ^Parser) {
	for {
		#partial switch cur(p).kind {
		case .EOF:
			return
		case .Close_Brace:
			return // the enclosing block's end; the caller consumes it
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

// Declarations up to the block's '}' (keyframes, @font-face).
@(private)
parse_declarations :: proc(p: ^Parser) -> []Declaration {
	decls := make([dynamic]Declaration, p.scratch)
	for {
		for cur(p).kind == .Whitespace || cur(p).kind == .Semicolon do p.i += 1
		t := cur(p)
		#partial switch t.kind {
		case .Close_Brace:
			p.i += 1
			return slice.clone(decls[:])
		case .EOF:
			error_at(p, t, "unclosed '{{' block")
			return slice.clone(decls[:])
		}
		if d, ok := parse_one_declaration(p); ok do append(&decls, d)
	}
}

// `name: value [!important]`, the name current; ends past its ';' (or at
// the block's '}').
@(private)
parse_one_declaration :: proc(p: ^Parser) -> (Declaration, bool) {
	t := cur(p)
	if t.kind != .Ident {
		error_at(p, t, "unexpected %s in declaration block", token_string(t))
		skip_declaration(p)
		return {}, false
	}
	name_tok := t
	p.i += 1
	skip_ws(p)
	if cur(p).kind != .Colon {
		error_at(p, name_tok, "expected ':' after '%s'", name_tok.text)
		skip_declaration(p)
		return {}, false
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
		error_at(p, cur(p), "unexpected '{{' in a declaration")
		skip_block(p)
		return {}, false
	}

	value := p.toks[start:p.i]
	if cur(p).kind == .Semicolon do p.i += 1
	value = trim_ws(value)
	important := false
	if n := len(value); n >= 2 && value[n - 1].kind == .Ident && ascii_lower(value[n - 1].text) == "important" {
		bang := trim_ws(value[:n - 1])
		if m := len(bang); m >= 1 && bang[m - 1].kind == .Delim && bang[m - 1].text == "!" {
			important = true
			value = trim_ws(bang[:m - 1])
		}
	}
	custom := strings.has_prefix(name_tok.text, "--")
	if len(value) == 0 && !custom { // (`--x:;` is a value: var(--x) is nothing)
		error_at(p, name_tok, "empty value for '%s'", name_tok.text)
		return {}, false
	}
	return Declaration {
		name       = name_tok.text if custom else ascii_lower(name_tok.text, context.allocator),
		value      = value,
		value_text = p.src[value[0].pos:value[len(value) - 1].end] if len(value) > 0 else "",
		important  = important,
		line       = name_tok.line,
		col        = name_tok.col,
	}, true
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

// A comma-separated selector list (commas inside functions belong to them).
// `relative`: each selector may start with a combinator (`:has()`).
// `nested`: a nested style rule's selectors (Parser.nest is the parent's).
@(private)
parse_selector_list :: proc(p: ^Parser, toks: []Token, relative := false, nested := false) -> (sels: []Selector, ok: bool) {
	list := make([dynamic]Selector, p.scratch)
	ok = true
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
		if len(part) == 0 {
			// An empty list has no token of its own: the one after it (the '{').
			at := toks[i] if i < len(toks) else toks[i - 1] if i > 0 else cur(p)
			error_at(p, at, "empty selector")
			ok = false
			continue
		}
		sel, sel_ok := parse_selector(p, part, relative, nested)
		if !sel_ok {
			ok = false
			continue
		}
		append(&list, sel)
	}
	return slice.clone(list[:]), ok
}

// The index of the ')' closing the function or '(' at `open`.
@(private)
matching_paren :: proc(toks: []Token, open: int) -> int {
	depth := 0
	for k in open ..< len(toks) {
		#partial switch toks[k].kind {
		case .Function, .Open_Paren: depth += 1
		case .Close_Paren:
			depth -= 1
			if depth == 0 do return k
		}
	}
	return -1
}

// One complex selector. In a nested rule (`nested`), `&` is the parent's
// selectors (as :is()); without `&` the selector is relative to the parent
// (`> b` is `& > b`, `b` is `& b`).
@(private)
parse_selector :: proc(p: ^Parser, toks: []Token, relative := false, nested := false) -> (sel: Selector, ok: bool) {
	compounds := make([dynamic]Compound, p.scratch)
	classes := make([dynamic]string, context.temp_allocator)
	fns := make([dynamic]Pseudo_Fn, context.temp_allocator)
	pending := Combinator.Descendant if relative || nested else Combinator.None
	in_compound := false
	ids, cls, types: u32
	leading_comb := false // starts with a combinator: relative to `&` even when it names `&` itself
	// `&` inside a functional pseudo-class counts for the selector around it.
	outer_amp := p.amp_seen
	p.amp_seen = false
	defer p.amp_seen = outer_amp || p.amp_seen

	flush :: proc(compounds: ^[dynamic]Compound, classes: ^[dynamic]string, fns: ^[dynamic]Pseudo_Fn) {
		c := &compounds[len(compounds) - 1]
		if len(classes) > 0 {
			c.classes = make([]string, len(classes))
			copy(c.classes, classes[:])
		}
		if len(fns) > 0 {
			c.fns = make([]Pseudo_Fn, len(fns))
			copy(c.fns, fns[:])
		}
		clear(classes)
		clear(fns)
	}

	begin :: proc(compounds: ^[dynamic]Compound, in_compound: ^bool, pending: ^Combinator, t: Token) {
		if in_compound^ do return
		append(compounds, Compound{combinator = pending^, line = t.line, col = t.col})
		in_compound^ = true
		pending^ = .Descendant
	}

	// Adds the most specific selector's parts (for :is, :not, :has, :nth-*(of S)).
	add_max :: proc(args: []Selector, ids, cls, types: ^u32) {
		best: u32
		for a in args do best = max(best, a.specificity)
		ids^ += best >> 16
		cls^ += (best >> 8) & 0xFF
		types^ += best & 0xFF
	}

	i := 0
	for i < len(toks) {
		t := toks[i]
		#partial switch t.kind {
		case .Whitespace:
			if in_compound {
				flush(&compounds, &classes, &fns)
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
			compounds[len(compounds) - 1].type_name = ascii_lower(t.text, context.allocator)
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
			// `::name`, or CSS 2's single-colon `:before` and `:after`.
			double := i + 1 < len(toks) && toks[i + 1].kind == .Colon
			legacy := !double && i + 1 < len(toks) && toks[i + 1].kind == .Ident && (ascii_lower(toks[i + 1].text) == "before" || ascii_lower(toks[i + 1].text) == "after")
			if double || legacy {
				at := i + 2 if double else i + 1
				named := double && at < len(toks) && toks[at].kind == .Function && ascii_lower(toks[at].text) == "highlight"
				if at >= len(toks) || (toks[at].kind != .Ident && !named) {
					error_at(p, t, "expected a pseudo-element name after '::'")
					return {}, false
				}
				name := ascii_lower(toks[at].text)
				for pname, pe in PSEUDO_ELEMENT_NAMES do if pe != .None && pname == name do sel.pseudo_element = pe
				if sel.pseudo_element == .None {
					error_at(p, toks[at], "unsupported pseudo-element '::%s' (supported: ::before, ::after, ::placeholder, ::selection, ::backdrop, ::highlight())", toks[at].text)
					return {}, false
				}
				if named {
					// `(name)`, spaces around the name allowed.
					args := at + 1
					for args < len(toks) && toks[args].kind == .Whitespace do args += 1
					end := args + 1
					for end < len(toks) && toks[end].kind == .Whitespace do end += 1
					if end >= len(toks) || toks[args].kind != .Ident || toks[end].kind != .Close_Paren {
						error_at(p, toks[at], "::highlight() takes one name, ::highlight(typo)")
						return {}, false
					}
					sel.highlight = toks[args].text
					at = end
				} else if sel.pseudo_element == .Highlight {
					error_at(p, toks[at], "::highlight() takes a name, ::highlight(typo)")
					return {}, false
				}
				for k in at + 1 ..< len(toks) do if toks[k].kind != .Whitespace {
					error_at(p, toks[k], "nothing can follow the pseudo-element '::%s'", name)
					return {}, false
				}
				begin(&compounds, &in_compound, &pending, t) // `::placeholder` alone is `*::placeholder`
				types += 1
				i = len(toks)
				continue
			}
			if i + 1 < len(toks) && toks[i + 1].kind == .Function {
				fname := ascii_lower(toks[i + 1].text)
				fn: Pseudo_Fn
				found := false
				for n, k in PSEUDO_FN_NAMES do if n == fname {
					fn.kind, found = k, true
				}
				if !found {
					error_at(p, toks[i + 1], "unsupported pseudo-class ':%s()'", toks[i + 1].text)
					return {}, false
				}
				if p.depth >= MAX_NESTING_DEPTH {
					error_at(p, toks[i + 1], "':%s(' is nested too deeply (at most %d levels)", fname, MAX_NESTING_DEPTH)
					return {}, false
				}
				close := matching_paren(toks, i + 1)
				if close < 0 {
					error_at(p, toks[i + 1], "unclosed ':%s('", fname)
					return {}, false
				}
				args := trim_ws(toks[i + 2:close])
				if len(args) == 0 {
					error_at(p, toks[i + 1], "':%s()' needs an argument", fname)
					return {}, false
				}
				switch fn.kind {
				case .Not, .Is, .Where, .Has:
					p.depth += 1
					list, list_ok := parse_selector_list(p, args, fn.kind == .Has)
					p.depth -= 1
					if !list_ok do return {}, false
					for a in list do if a.pseudo_element != .None {
						error_at(p, toks[i + 1], "pseudo-elements cannot be inside ':%s()'", fname)
						return {}, false
					}
					fn.args = list
					if fn.kind != .Where do add_max(list, &ids, &cls, &types)
					if fn.kind == .Has do sel.reach += {.Has}
					for a in list do sel.reach += a.reach
				case .Nth_Child, .Nth_Last_Child, .Nth_Of_Type, .Nth_Last_Of_Type:
					anb := args
					of_at := -1
					for a, k in args do if a.kind == .Ident && ascii_lower(a.text) == "of" {
						of_at = k
						break
					}
					if of_at >= 0 {
						if fn.kind != .Nth_Child && fn.kind != .Nth_Last_Child {
							error_at(p, args[of_at], "'of' is only allowed in ':nth-child()' and ':nth-last-child()'")
							return {}, false
						}
						anb = trim_ws(args[:of_at])
						rest := trim_ws(args[of_at + 1:])
						if len(anb) == 0 || len(rest) == 0 || args[of_at - 1].kind != .Whitespace || args[of_at + 1].kind != .Whitespace {
							error_at(p, args[of_at], "expected ':%s(An+B of <selectors>)'", fname)
							return {}, false
						}
						p.depth += 1
						list, list_ok := parse_selector_list(p, rest)
						p.depth -= 1
						if !list_ok do return {}, false
						for a in list do if a.pseudo_element != .None {
							error_at(p, toks[i + 1], "pseudo-elements cannot be inside ':%s()'", fname)
							return {}, false
						}
						fn.args = list
						add_max(list, &ids, &cls, &types)
						for a in list do sel.reach += a.reach
					}
					anb_text := tokens_text(p, anb)
					a, b, anb_ok := parse_anb(anb_text)
					if !anb_ok {
						error_at(p, anb[0], "invalid An+B '%s' in ':%s()' (like 2n+1, odd, even, 3)", anb_text, fname)
						return {}, false
					}
					fn.a, fn.b = a, b
					// The position alone moves only with added or removed
					// siblings; `of S` also reads the siblings' states.
					sel.reach += {.Positions}
					if fn.args != nil do sel.reach += {.Siblings}
				}
				begin(&compounds, &in_compound, &pending, t)
				append(&fns, fn)
				cls += 1 if fn.kind != .Not && fn.kind != .Is && fn.kind != .Where && fn.kind != .Has else 0
				i = close + 1
				continue
			}
			if i + 1 >= len(toks) || toks[i + 1].kind != .Ident {
				what := "end of selector" if i + 1 >= len(toks) else token_string(toks[i + 1])
				error_at(p, t, "expected pseudo-class name after ':', got %s", what)
				return {}, false
			}
			name := ascii_lower(toks[i + 1].text)
			found := false
			for pname, pseudo in PSEUDO_NAMES {
				if pname == name {
					begin(&compounds, &in_compound, &pending, t)
					compounds[len(compounds) - 1].pseudos += {pseudo}
					found = true
					#partial switch pseudo {
					case .First_Of_Type, .Last_Of_Type, .Only_Of_Type: sel.reach += {.Positions}
					case .Empty:                                        sel.reach += {.Children}
					}
					break
				}
			}
			if !found {
				error_at(p, toks[i + 1], "unsupported pseudo-class ':%s'", toks[i + 1].text)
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
			case "&":
				if p.nest == nil {
					error_at(p, t, "'&' is only allowed in nested rules")
					return {}, false
				}
				begin(&compounds, &in_compound, &pending, t)
				append(&fns, Pseudo_Fn{kind = .Is, args = p.nest})
				add_max(p.nest, &ids, &cls, &types)
				for a in p.nest do sel.reach += a.reach
				p.amp_seen = true
			case ">", "+", "~":
				comb := Combinator.Child if t.text == ">" else .Next_Sibling if t.text == "+" else .Subsequent_Sibling
				if len(compounds) == 0 && !relative && !nested {
					error_at(p, t, "selector cannot start with '%s'", t.text)
					return {}, false
				}
				if len(compounds) == 0 do leading_comb = true
				if in_compound {
					flush(&compounds, &classes, &fns)
					in_compound = false
				} else if pending != .Descendant && pending != .None {
					error_at(p, t, "two combinators in a row")
					return {}, false
				}
				pending = comb
				if comb != .Child do sel.reach += {.Siblings}
			case:
				error_at(p, t, "unexpected %s in selector", token_string(t))
				return {}, false
			}
		case .Open_Bracket:
			error_at(p, t, "attribute selectors are not supported (nodes have no attributes; use classes)")
			return {}, false
		case:
			error_at(p, t, "unexpected %s in selector", token_string(t))
			return {}, false
		}
		i += 1
	}
	if in_compound do flush(&compounds, &classes, &fns)
	if len(compounds) == 0 || (!in_compound && pending != .Descendant) {
		error_at(p, toks[len(toks) - 1], "selector ends with a combinator")
		return {}, false
	}

	if nested && (!p.amp_seen || leading_comb) {
		// Relative to the parent: an `&` compound in front.
		amp := make([]Pseudo_Fn, 1)
		amp[0] = Pseudo_Fn{kind = .Is, args = p.nest}
		inject_at(&compounds, 0, Compound{combinator = .None, fns = amp, line = toks[0].line, col = toks[0].col})
		add_max(p.nest, &ids, &cls, &types)
		for a in p.nest do sel.reach += a.reach
	}
	sel.expanded = u32(len(compounds))
	for c in compounds do for f in c.fns do for a in f.args {
		sel.expanded += a.expanded
		if sel.expanded > MAX_SELECTOR_EXPANDED {
			error_at(p, toks[0], "selector stands for too many (at most %d compound selectors with every '&' written out)", MAX_SELECTOR_EXPANDED)
			return {}, false
		}
	}
	sel.compounds = slice.clone(compounds[:])
	sel.specificity = min(ids, 255) << 16 | min(cls, 255) << 8 | min(types, 255)
	sel.text = p.src[toks[0].pos:toks[len(toks) - 1].end]
	return sel, true
}

// The source text of `toks`, a comment between two of them a space (the
// tokens stay apart, as in CSS); the source's own slice when there are none.
@(private)
tokens_text :: proc(p: ^Parser, toks: []Token) -> string {
	gap := false
	for k in 1 ..< len(toks) do if toks[k - 1].end != toks[k].pos {
		gap = true
		break
	}
	if !gap do return p.src[toks[0].pos:toks[len(toks) - 1].end]
	b := strings.builder_make(context.temp_allocator)
	for t, k in toks {
		if k > 0 && toks[k - 1].end != t.pos do strings.write_byte(&b, ' ')
		strings.write_string(&b, p.src[t.pos:t.end])
	}
	return strings.to_string(b)
}

// An+B (`2n+1`, `-n + 3`, `odd`, `even`, `5`): no space inside An or B,
// optional space around the sign between them.
@(private)
parse_anb :: proc(src: string) -> (a, b: i32, ok: bool) {
	s := ascii_lower(strings.trim_space(src))
	switch s {
	case "odd":  return 2, 1, true
	case "even": return 2, 0, true
	}
	int_of :: proc(s: string, signed: bool) -> (i32, bool) {
		if len(s) == 0 do return 0, false
		v: i32
		neg := false
		digits := s
		if signed && (s[0] == '+' || s[0] == '-') {
			neg = s[0] == '-'
			digits = s[1:]
		}
		if len(digits) == 0 || len(digits) > 9 do return 0, false
		for c in transmute([]u8)digits {
			if c < '0' || c > '9' do return 0, false
			v = v * 10 + i32(c - '0')
		}
		return -v if neg else v, true
	}
	n_at := strings.index_byte(s, 'n')
	if n_at < 0 {
		b, ok = int_of(s, true)
		return 0, b, ok
	}
	head := s[:n_at]
	switch head {
	case "", "+": a = 1
	case "-":     a = -1
	case:
		a, ok = int_of(head, true)
		if !ok do return
	}
	rest := strings.trim_space(s[n_at + 1:])
	if rest == "" do return a, 0, true
	if rest[0] != '+' && rest[0] != '-' do return 0, 0, false
	digits := strings.trim_space(rest[1:])
	if len(digits) > 0 && (digits[0] == '+' || digits[0] == '-') do return 0, 0, false
	b, ok = int_of(digits, false)
	if rest[0] == '-' do b = -b
	return a, b, ok
}
