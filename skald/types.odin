package skald

Rect :: struct {
	x, y, w, h: f32,
}

// Straight (non-premultiplied) sRGB color.
Color :: [4]u8

Kind :: enum u8 {
	Root,   // the window; matched by `:root` and the type selector `window`
	Col,
	Row,
	Text,
	Button,
	Input, // single-line text field
}

KIND_NAMES := [Kind]string {
	.Root   = "window",
	.Col    = "col",
	.Row    = "row",
	.Text   = "text",
	.Button = "button",
	.Input  = "input",
}

Length_Unit :: enum u8 {
	Auto, // also `none` for max-width/max-height
	Px,
	Percent,
	Em,
}

Length :: struct {
	value: f32,
	unit:  Length_Unit,
}

Display :: enum u8 {
	Flex,
	None,
}

Direction :: enum u8 {
	Row,
	Column,
}

Align :: enum u8 {
	Auto, // align-self only: use the parent's align-items
	Start,
	Center,
	End,
	Stretch,
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

Text_Align :: enum u8 {
	Start,
	Center,
	End,
}

// Whether the text of a text node can be selected with the mouse.
User_Select :: enum u8 {
	Auto, // text nodes: yes; everything else: no
	Text,
	None,
	All,  // a click selects the whole text
}

// What a box does with content that does not fit.
Overflow :: enum u8 {
	Visible, // spills out (default)
	Hidden,  // clipped; scrolls only programmatically (scroll into view)
	Auto,    // clipped; the wheel and keyboard scroll it
	Scroll,  // same as auto (no scrollbars drawn yet)
}

// Index into the UI's font families; 0 is the bundled Inter.
Font_Id :: distinct u8

// Computed style of a node. All lengths except sizes are resolved to px.
Style :: struct {
	display:          Display,
	direction:        Direction,
	width, height:    Length,
	min_width:        Length,
	min_height:       Length,
	max_width:        Length,
	max_height:       Length,
	flex_basis:       Length,
	flex_grow:        f32,
	flex_shrink:      f32,
	padding:          [4]f32, // top, right, bottom, left
	margin:           [4]f32, // top, right, bottom, left
	border_width:     [4]f32, // top, right, bottom, left (0 when border_style is none)
	border_style:     Border_Style,
	radius:           [4]f32, // top-left, top-right, bottom-right, bottom-left
	gap:              [2]f32, // row, column
	align_items:      Align,
	align_self:       Align,
	justify:          Justify,
	background:       Color,
	color:            Color,
	border_color:     Color,
	opacity:          f32,
	font:             Font_Id,
	font_weight:      u16,
	font_size:        f32,
	line_height:      Length, // Auto = normal (font metrics), Px = absolute, Em = factor of font_size
	text_align:       Text_Align,
	caret_color:      Color,
	accent_color:     Color,  // inputs: selection highlight
	outline_width:    f32,    // 0 when outline_style is none
	outline_style:    Border_Style,
	outline_color:    Color,
	outline_offset:   f32,
	user_select:      User_Select,
	overflow:         [2]Overflow, // x, y; if one is not visible, visible on the other computes to auto
}
