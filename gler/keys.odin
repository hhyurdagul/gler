package gler

import "core:strings"

// Keys by meaning, independent of the keyboard layout (SDL keycodes map onto
// these). Names are what the `key` command accepts: KEY_NAMES.
Key :: enum u8 {
	None,
	A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
	Num_0, Num_1, Num_2, Num_3, Num_4, Num_5, Num_6, Num_7, Num_8, Num_9,
	Enter, Escape, Backspace, Tab, Space, Delete, Insert,
	Home, End, Page_Up, Page_Down, Left, Right, Up, Down,
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	Minus, Equals, Comma, Period, Slash, Semicolon, Quote, Backquote, Bracket_Left, Bracket_Right, Backslash,
	Menu, // the context menu key
}

KEY_NAMES := [Key]string {
	.None = "none",
	.A = "a", .B = "b", .C = "c", .D = "d", .E = "e", .F = "f", .G = "g", .H = "h", .I = "i", .J = "j",
	.K = "k", .L = "l", .M = "m", .N = "n", .O = "o", .P = "p", .Q = "q", .R = "r", .S = "s", .T = "t",
	.U = "u", .V = "v", .W = "w", .X = "x", .Y = "y", .Z = "z",
	.Num_0 = "0", .Num_1 = "1", .Num_2 = "2", .Num_3 = "3", .Num_4 = "4",
	.Num_5 = "5", .Num_6 = "6", .Num_7 = "7", .Num_8 = "8", .Num_9 = "9",
	.Enter = "enter", .Escape = "escape", .Backspace = "backspace", .Tab = "tab", .Space = "space",
	.Delete = "delete", .Insert = "insert", .Home = "home", .End = "end", .Page_Up = "pageup",
	.Page_Down = "pagedown", .Left = "left", .Right = "right", .Up = "up", .Down = "down",
	.F1 = "f1", .F2 = "f2", .F3 = "f3", .F4 = "f4", .F5 = "f5", .F6 = "f6",
	.F7 = "f7", .F8 = "f8", .F9 = "f9", .F10 = "f10", .F11 = "f11", .F12 = "f12",
	.Minus = "minus", .Equals = "equals", .Comma = "comma", .Period = "period", .Slash = "slash",
	.Semicolon = "semicolon", .Quote = "quote", .Backquote = "backquote",
	.Bracket_Left = "bracketleft", .Bracket_Right = "bracketright", .Backslash = "backslash",
	.Menu = "menu",
}

Mod :: enum u8 {
	Ctrl,
	Shift,
	Alt,
	Super, // Cmd on macOS, the Windows/Super key elsewhere
}
Mods :: bit_set[Mod; u8]

@(private)
MOD_NAMES := [Mod]string {
	.Ctrl  = "ctrl",
	.Shift = "shift",
	.Alt   = "alt",
	.Super = "super",
}

// The modifier of standard shortcuts (copy, paste, select all, undo): Cmd on
// macOS, Ctrl elsewhere. The `key` command calls it "primary".
PRIMARY_MOD :: Mod.Super when ODIN_OS == .Darwin else Mod.Ctrl

// Moves by word with arrow keys: Option on macOS, Ctrl elsewhere.
@(private)
WORD_MOD :: Mod.Alt when ODIN_OS == .Darwin else Mod.Ctrl

// True when `ev` is a key event for exactly `key` with exactly `mods`:
//
//	if gler.is_key(ev, .S, {gler.PRIMARY_MOD}) do save()
is_key :: proc(ev: Event, key: Key, mods: Mods = {}) -> bool {
	return ev.kind == .Key && ev.key == key && ev.mods == mods
}

// "ctrl+shift+a", "enter", "primary+c" (Cmd on macOS, Ctrl elsewhere).
// Returns false for unknown names.
parse_key :: proc(s: string) -> (key: Key, mods: Mods, ok: bool) {
	parts := strings.split(strings.to_lower(s, context.temp_allocator), "+", context.temp_allocator)
	for p, i in parts {
		if i < len(parts) - 1 {
			m, known := mod_named(p)
			if !known do return .None, {}, false
			mods += {m}
			continue
		}
		for name, k in KEY_NAMES {
			if k != .None && name == p do return k, mods, true
		}
		switch p {
		case "return": return .Enter, mods, true
		case "esc":    return .Escape, mods, true
		}
	}
	return .None, {}, false
}

// "ctrl+shift", "primary": modifiers alone (the `click` command's `--mods`).
@(private)
parse_mods :: proc(s: string) -> (mods: Mods, ok: bool) {
	for p in strings.split(strings.to_lower(s, context.temp_allocator), "+", context.temp_allocator) {
		m := mod_named(p) or_return
		mods += {m}
	}
	return mods, true
}

@(private)
mod_named :: proc(name: string) -> (Mod, bool) {
	switch name {
	case "ctrl", "control":             return .Ctrl, true
	case "shift":                       return .Shift, true
	case "alt", "option":               return .Alt, true
	case "super", "cmd", "meta", "win": return .Super, true
	case "primary":                     return PRIMARY_MOD, true
	}
	return {}, false
}

// "ctrl+shift+a"
key_string :: proc(key: Key, mods: Mods, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for m in Mod {
		if m in mods {
			strings.write_string(&b, MOD_NAMES[m])
			strings.write_byte(&b, '+')
		}
	}
	strings.write_string(&b, KEY_NAMES[key])
	return strings.to_string(b)
}

// Keys that type a character (when no Ctrl/Alt/Super is held).
@(private)
is_printable_key :: proc(k: Key) -> bool {
	#partial switch k {
	case .A ..= .Num_9, .Space, .Minus ..= .Backslash: return true
	}
	return false
}

// Whether a printable key pressed with `mods` may be AltGr typing a
// character: Windows (and browsers there) report AltGr as Ctrl+Alt. Only the
// text that follows the key tells (take_back_altgr). Never on macOS, where
// Option types characters itself (TYPING_BLOCKERS).
@(private)
may_be_altgr :: proc(key: Key, mods: Mods) -> bool {
	when ODIN_OS == .Darwin {
		return false
	} else {
		return is_printable_key(key) && mods - {.Shift} == {.Ctrl, .Alt}
	}
}

// A key press as a keyboard makes it: the key, then, for a printable key
// without shortcut modifiers, the character it types into the focused input
// (US layout). Used by the `key` command; real keyboards send both through
// the window. The press ends here: text typed after it is not its own.
@(private)
press_key :: proc(ui: ^UI, key: Key, mods: Mods) {
	ch := key_char(key, .Shift in mods)
	key_down(ui, key, mods, char = rune(ch[0]) if ch != "" else 0)
	ui.altgr = false
	if mods & TYPING_BLOCKERS != {} || focused_input(ui) == 0 do return
	if ch != "" do text_input(ui, ch)
}

@(private)
key_char :: proc(key: Key, shift: bool) -> string {
	@(static) letters := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
	@(static) digits := "0123456789)!@#$%^&*("
	#partial switch key {
	case .A ..= .Z:
		k := int(key - .A) + (26 if shift else 0)
		return letters[k:k + 1]
	case .Num_0 ..= .Num_9:
		k := int(key - .Num_0) + (10 if shift else 0)
		return digits[k:k + 1]
	case .Space:         return " "
	case .Minus:         return "_" if shift else "-"
	case .Equals:        return "+" if shift else "="
	case .Comma:         return "<" if shift else ","
	case .Period:        return ">" if shift else "."
	case .Slash:         return "?" if shift else "/"
	case .Semicolon:     return ":" if shift else ";"
	case .Quote:         return "\"" if shift else "'"
	case .Backquote:     return "~" if shift else "`"
	case .Bracket_Left:  return "{" if shift else "["
	case .Bracket_Right: return "}" if shift else "]"
	case .Backslash:     return "|" if shift else "\\"
	}
	return ""
}
