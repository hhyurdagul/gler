package skald_css

import "core:fmt"
import "core:strconv"
import "core:strings"

Token_Kind :: enum u8 {
	EOF,
	Whitespace,
	Ident,         // text = name
	Function,      // text = name, the '(' is consumed
	At_Keyword,    // text = name without '@'
	Hash,          // text = name without '#'
	String,        // text = contents without quotes, escapes kept verbatim
	Number,        // num
	Percentage,    // num
	Dimension,     // num, unit
	Colon,
	Semicolon,
	Comma,
	Open_Brace,
	Close_Brace,
	Open_Paren,
	Close_Paren,
	Open_Bracket,
	Close_Bracket,
	Delim,         // text = the single character
	Url,           // url(...) without quotes: text = the address
}

Token :: struct {
	kind:      Token_Kind,
	text:      string,
	unit:      string,
	num:       f64,
	line, col: i32,
	pos, end:  i32, // byte range in the source
}

Error :: struct {
	line, col: i32,
	message:   string,
}

// Splits `src` into tokens. Comments are dropped. The final token is always EOF.
// Token strings are slices of `src`.
tokenize :: proc(src: string, errors: ^[dynamic]Error, allocator := context.allocator) -> [dynamic]Token {
	toks := make([dynamic]Token, 0, len(src) / 3 + 1, allocator)
	i := 0
	line: i32 = 1
	line_start := 0

	newline_scan :: proc(src: string, from, to: int, line: ^i32, line_start: ^int) {
		for j in from ..< to {
			if src[j] == '\n' {
				line^ += 1
				line_start^ = j + 1
			}
		}
	}

	for i < len(src) {
		c := src[i]
		tok := Token {
			line = line,
			col  = i32(i - line_start) + 1,
			pos  = i32(i),
		}
		start := i

		switch {
		case c == '/' && peek(src, i + 1) == '*':
			end := strings.index(src[i + 2:], "*/")
			if end < 0 {
				append(errors, Error{tok.line, tok.col, "unclosed comment"})
				newline_scan(src, i, len(src), &line, &line_start)
				i = len(src)
			} else {
				stop := i + 2 + end + 2
				newline_scan(src, i, stop, &line, &line_start)
				i = stop
			}
			continue

		case is_ws(c):
			for i < len(src) && is_ws(src[i]) do i += 1
			newline_scan(src, start, i, &line, &line_start)
			tok.kind = .Whitespace

		case c == '"' || c == '\'':
			i += 1
			for i < len(src) && src[i] != c && src[i] != '\n' {
				// A backslash takes the next byte with it, unless the source ends.
				if src[i] == '\\' && i + 1 < len(src) do i += 1
				i += 1
			}
			newline_scan(src, start, i, &line, &line_start) // an escaped newline stays inside the string
			if i >= len(src) || src[i] != c {
				append(errors, Error{tok.line, tok.col, "unclosed string"})
				tok.text = src[start + 1:min(i, len(src))]
			} else {
				tok.text = src[start + 1:i]
				i += 1
			}
			tok.kind = .String

		case starts_number(src, i):
			if c == '+' || c == '-' do i += 1
			for i < len(src) && is_digit(src[i]) do i += 1
			if peek(src, i) == '.' && is_digit(peek(src, i + 1)) {
				i += 1
				for i < len(src) && is_digit(src[i]) do i += 1
			}
			// Exponent (CSS Syntax): `e`/`E`, an optional sign, then a digit.
			if e := peek(src, i); e == 'e' || e == 'E' {
				n := peek(src, i + 1)
				sign := 1 if n == '+' || n == '-' else 0
				if is_digit(peek(src, i + 1 + sign)) {
					i += 1 + sign
					for i < len(src) && is_digit(src[i]) do i += 1
				}
			}
			tok.num, _ = strconv.parse_f64(src[start:i])
			if peek(src, i) == '%' {
				i += 1
				tok.kind = .Percentage
			} else if is_name_start(peek(src, i)) {
				unit_start := i
				for i < len(src) && is_name_char(src[i]) do i += 1
				tok.kind = .Dimension
				tok.unit = src[unit_start:i]
			} else {
				tok.kind = .Number
			}

		case c == '#' && is_name_char(peek(src, i + 1)):
			i += 1
			for i < len(src) && is_name_char(src[i]) do i += 1
			tok.kind = .Hash
			tok.text = src[start + 1:i]

		case c == '@' && starts_ident(src, i + 1):
			i += 1
			for i < len(src) && is_name_char(src[i]) do i += 1
			tok.kind = .At_Keyword
			tok.text = src[start + 1:i]

		case starts_ident(src, i):
			for i < len(src) && is_name_char(src[i]) do i += 1
			tok.text = src[start:i]
			if peek(src, i) == '(' {
				i += 1
				tok.kind = .Function
				// url( without a quote: the address up to ')' is one token (CSS).
				if len(tok.text) == 3 && (tok.text[0] | 32) == 'u' && (tok.text[1] | 32) == 'r' && (tok.text[2] | 32) == 'l' {
					j := i
					for j < len(src) && (src[j] == ' ' || src[j] == '\t' || src[j] == '\n') do j += 1
					if j >= len(src) || (src[j] != '"' && src[j] != '\'') {
						end := j
						for end < len(src) && src[end] != ')' do end += 1
						if end >= len(src) {
							append(errors, Error{tok.line, tok.col, "unclosed 'url('"})
							i = end
						} else {
							i = end + 1
						}
						k := end
						for k > j && (src[k - 1] == ' ' || src[k - 1] == '\t' || src[k - 1] == '\n') do k -= 1
						tok.kind = .Url
						tok.text = src[j:k]
					}
				}
			} else {
				tok.kind = .Ident
			}

		case:
			i += 1
			switch c {
			case ':': tok.kind = .Colon
			case ';': tok.kind = .Semicolon
			case ',': tok.kind = .Comma
			case '{': tok.kind = .Open_Brace
			case '}': tok.kind = .Close_Brace
			case '(': tok.kind = .Open_Paren
			case ')': tok.kind = .Close_Paren
			case '[': tok.kind = .Open_Bracket
			case ']': tok.kind = .Close_Bracket
			case:
				tok.kind = .Delim
				// Keep multi-byte characters whole so error messages show them intact.
				for i < len(src) && src[i] & 0xC0 == 0x80 do i += 1
				tok.text = src[start:i]
			}
		}

		tok.end = i32(i)
		append(&toks, tok)
	}

	append(&toks, Token{kind = .EOF, line = line, col = i32(len(src) - line_start) + 1, pos = i32(len(src)), end = i32(len(src))})
	return toks
}

// Human-readable form of a token for error messages.
token_string :: proc(t: Token, allocator := context.temp_allocator) -> string {
	switch t.kind {
	case .EOF:           return "end of input"
	case .Whitespace:    return "whitespace"
	case .Ident:         return fmt.aprintf("'%s'", t.text, allocator = allocator)
	case .Function:      return fmt.aprintf("'%s('", t.text, allocator = allocator)
	case .At_Keyword:    return fmt.aprintf("'@%s'", t.text, allocator = allocator)
	case .Hash:          return fmt.aprintf("'#%s'", t.text, allocator = allocator)
	case .String:        return fmt.aprintf("string \"%s\"", t.text, allocator = allocator)
	case .Number:        return fmt.aprintf("'%v'", t.num, allocator = allocator)
	case .Percentage:    return fmt.aprintf("'%v%%'", t.num, allocator = allocator)
	case .Dimension:     return fmt.aprintf("'%v%s'", t.num, t.unit, allocator = allocator)
	case .Colon:         return "':'"
	case .Semicolon:     return "';'"
	case .Comma:         return "','"
	case .Open_Brace:    return "'{'"
	case .Close_Brace:   return "'}'"
	case .Open_Paren:    return "'('"
	case .Close_Paren:   return "')'"
	case .Open_Bracket:  return "'['"
	case .Close_Bracket: return "']'"
	case .Delim:         return fmt.aprintf("'%s'", t.text, allocator = allocator)
	case .Url:           return fmt.aprintf("'url(%s)'", t.text, allocator = allocator)
	}
	return "?"
}

@(private)
peek :: #force_inline proc(s: string, i: int) -> u8 {
	return s[i] if i < len(s) else 0
}

@(private)
is_ws :: #force_inline proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'
}

@(private)
is_digit :: #force_inline proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
is_name_start :: #force_inline proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c >= 0x80
}

@(private)
is_name_char :: #force_inline proc(c: u8) -> bool {
	return is_name_start(c) || is_digit(c) || c == '-'
}

@(private)
starts_ident :: proc(s: string, i: int) -> bool {
	c := peek(s, i)
	if is_name_start(c) do return true
	if c == '-' {
		n := peek(s, i + 1)
		return is_name_start(n) || n == '-'
	}
	return false
}

@(private)
starts_number :: proc(s: string, i: int) -> bool {
	c := peek(s, i)
	if is_digit(c) do return true
	if c == '.' do return is_digit(peek(s, i + 1))
	if c == '+' || c == '-' {
		n := peek(s, i + 1)
		return is_digit(n) || (n == '.' && is_digit(peek(s, i + 2)))
	}
	return false
}
