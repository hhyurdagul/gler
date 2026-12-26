package gler_svg

import "core:fmt"
import "core:strconv"
import "core:strings"

// A small XML reader for SVG files: elements and their attributes, nothing
// else kept (text, comments, processing instructions, CDATA and the
// DOCTYPE are skipped; its entities are not expanded, so no entity can
// grow the document). The five predefined entities and character
// references are decoded in attribute values. Malformed XML is an error, as
// in a browser. At most MAX_ELEMENTS elements, MAX_DEPTH deep.

MAX_ELEMENTS :: 1 << 16
MAX_DEPTH :: 128

Attr :: struct {
	name, value: string,
}

Element :: struct {
	name:       string,
	attrs:      []Attr,
	parent:     i32, // -1 for the root
	first, next: i32, // first child, next sibling (-1: none)
}

Doc :: struct {
	elements: [dynamic]Element, // in document order; 0 is the root
}

// Parses `data` (temp-allocated, the strings point into it but for
// attribute values with references in them).
parse_xml :: proc(data: []byte) -> (doc: Doc, err: string) {
	s := string(data)
	if strings.has_prefix(s, "\xef\xbb\xbf") do s = s[3:]
	doc.elements = make([dynamic]Element, 0, 64, context.temp_allocator)
	attrs := make([dynamic]Attr, 0, 16, context.temp_allocator)
	stack: [MAX_DEPTH]i32
	depth := 0
	last_child: [MAX_DEPTH]i32
	done := false // the root has closed
	i := 0
	for i < len(s) {
		if s[i] != '<' {
			if depth == 0 && !is_space(s[i]) do return doc, "text outside the root element"
			j := strings.index_byte(s[i:], '<')
			if j < 0 do break
			i += j
			continue
		}
		rest := s[i:]
		switch {
		case strings.has_prefix(rest, "<!--"):
			j := strings.index(rest[4:], "-->")
			if j < 0 do return doc, "unclosed comment"
			i += 4 + j + 3
		case strings.has_prefix(rest, "<![CDATA["):
			j := strings.index(rest, "]]>")
			if j < 0 do return doc, "unclosed CDATA section"
			i += j + 3
		case strings.has_prefix(rest, "<?"):
			j := strings.index(rest, "?>")
			if j < 0 do return doc, "unclosed processing instruction"
			i += j + 2
		case strings.has_prefix(rest, "<!"):
			// A DOCTYPE, with its internal subset in brackets.
			j, bracket := 2, 0
			for j < len(rest) {
				c := rest[j]
				if c == '[' do bracket += 1
				if c == ']' do bracket -= 1
				if c == '>' && bracket <= 0 do break
				j += 1
			}
			if j >= len(rest) do return doc, "unclosed declaration"
			i += j + 1
		case strings.has_prefix(rest, "</"):
			j := strings.index_byte(rest, '>')
			if j < 0 do return doc, "unclosed end tag"
			name := strings.trim_right(rest[2:j], " \t\r\n")
			if depth == 0 do return doc, fmt.tprintf("end tag </%s> without a start tag", name)
			if doc.elements[stack[depth - 1]].name != name do return doc, fmt.tprintf("end tag </%s> does not close <%s>", name, doc.elements[stack[depth - 1]].name)
			depth -= 1
			if depth == 0 do done = true
			i += j + 1
		case:
			if done do return doc, "a second root element"
			j := 1
			for j < len(rest) && !is_space(rest[j]) && rest[j] != '>' && rest[j] != '/' do j += 1
			name := rest[1:j]
			if name == "" do return doc, "a tag without a name"
			clear(&attrs)
			closed := false
			for {
				for j < len(rest) && is_space(rest[j]) do j += 1
				if j >= len(rest) do return doc, fmt.tprintf("unclosed tag <%s>", name)
				if rest[j] == '>' {
					j += 1
					break
				}
				if rest[j] == '/' {
					if j + 1 >= len(rest) || rest[j + 1] != '>' do return doc, fmt.tprintf("unclosed tag <%s>", name)
					j += 2
					closed = true
					break
				}
				a := j
				for j < len(rest) && !is_space(rest[j]) && rest[j] != '=' && rest[j] != '>' && rest[j] != '/' do j += 1
				an := rest[a:j]
				for j < len(rest) && is_space(rest[j]) do j += 1
				if an == "" || j >= len(rest) || rest[j] != '=' do return doc, fmt.tprintf("attribute '%s' of <%s> without a value", an, name)
				j += 1
				for j < len(rest) && is_space(rest[j]) do j += 1
				if j >= len(rest) || (rest[j] != '"' && rest[j] != '\'') do return doc, fmt.tprintf("attribute '%s' of <%s> without a quoted value", an, name)
				q := rest[j]
				k := strings.index_byte(rest[j + 1:], q)
				if k < 0 do return doc, fmt.tprintf("attribute '%s' of <%s>: unclosed value", an, name)
				append(&attrs, Attr{an, decode_refs(rest[j + 1:][:k])})
				j += 1 + k + 1
			}
			if len(doc.elements) >= MAX_ELEMENTS do return doc, fmt.tprintf("more than %d elements", MAX_ELEMENTS)
			if depth >= MAX_DEPTH do return doc, fmt.tprintf("elements nested more than %d deep", MAX_DEPTH)
			e := Element {
				name   = name,
				attrs  = make([]Attr, len(attrs), context.temp_allocator),
				parent = stack[depth - 1] if depth > 0 else -1,
				first  = -1,
				next   = -1,
			}
			copy(e.attrs, attrs[:])
			id := i32(len(doc.elements))
			append(&doc.elements, e)
			if depth > 0 {
				p := &doc.elements[stack[depth - 1]]
				if p.first < 0 do p.first = id
				else do doc.elements[last_child[depth - 1]].next = id
				last_child[depth - 1] = id
			}
			if closed {
				if depth == 0 do done = true
			} else {
				stack[depth] = id
				depth += 1
			}
			i += j
		}
	}
	if len(doc.elements) == 0 do return doc, "no root element"
	if depth > 0 do return doc, fmt.tprintf("unclosed element <%s>", doc.elements[stack[depth - 1]].name)
	return doc, ""
}

@(private)
is_space :: #force_inline proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

// `v` with its entity and character references decoded (temp-allocated
// when it has any); unknown ones stay as they are.
@(private)
decode_refs :: proc(v: string) -> string {
	if strings.index_byte(v, '&') < 0 do return v
	b := strings.builder_make(0, len(v), context.temp_allocator)
	i := 0
	for i < len(v) {
		if v[i] != '&' {
			strings.write_byte(&b, v[i])
			i += 1
			continue
		}
		j := strings.index_byte(v[i:min(i + 13, len(v))], ';') // no reference is longer
		if j < 0 {
			strings.write_byte(&b, '&')
			i += 1
			continue
		}
		ref := v[i + 1:][:j - 1]
		switch ref {
		case "lt": strings.write_byte(&b, '<')
		case "gt": strings.write_byte(&b, '>')
		case "amp": strings.write_byte(&b, '&')
		case "quot": strings.write_byte(&b, '"')
		case "apos": strings.write_byte(&b, '\'')
		case:
			r: u64
			ok := false
			if strings.has_prefix(ref, "#x") || strings.has_prefix(ref, "#X") {
				r, ok = strconv.parse_u64_of_base(ref[2:], 16)
			} else if strings.has_prefix(ref, "#") {
				r, ok = strconv.parse_u64_of_base(ref[1:], 10)
			}
			if ok && r > 0 && r <= 0x10ffff {
				strings.write_rune(&b, rune(r))
			} else {
				strings.write_string(&b, v[i:][:j + 1])
			}
		}
		i += j + 1
	}
	return strings.to_string(b)
}

// The value of attribute `name` of `e`, "" when it has none.
attr :: proc(e: ^Element, name: string) -> (string, bool) {
	for a in e.attrs do if a.name == name do return a.value, true
	return "", false
}
