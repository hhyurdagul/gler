package gler

import raster "raster"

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
	Input,    // single-line text field
	Textarea, // multi-line text field: wraps, scrolls vertically
	Checkbox, // a box that is checked or not, with its label
	Toggle,   // an on/off switch, with its label
	Dropdown, // shows its current option; opens a popup of options (a select)
	Image,    // a PNG (or JPEG, WebP, SVG: gler/formats)
	Option,   // an option in an open dropdown's popup
	Slider,   // a value in a range, set by dragging its thumb or with arrow keys
	Radio_Group, // a column of radios, one of which is checked
	Radio,       // one choice of a radio group, with its label
	Tabs,        // a tab list over panels; the checked tab's panel shows
	Tab_List,    // the row of tabs (built by Gler)
	Tab,         // one tab (built by Gler)
	Tab_Panel,   // the panel of one tab (built by Gler around the app's)
	Dialog,      // a modal dialog: hidden until opened, then centered over the window
	Tooltip,     // a node's tooltip, shown after the pointer rests on it (built by Gler)
	List,        // a virtual list: nodes only for the rows in view
	Span,        // a run of a paragraph's text in its own style (a text node's child; runs.odin)
	Link,        // a span that reports an action when clicked or Enter is pressed on it
	Popover,     // content shown against a node or a point: hidden until opened, dismissed by Escape or a press outside (popover.odin)
	Menu,        // a popover of menu items: a context menu, a menu button's menu, a submenu
	Menu_Item,   // one command of a menu: reports its action when chosen; holds a submenu when it has one
	Separator,   // a thin line between groups (of menu items, or any boxes)
}

@(private)
KIND_NAMES := [Kind]string {
	.Root     = "window",
	.Col      = "col",
	.Row      = "row",
	.Text     = "text",
	.Button   = "button",
	.Input    = "input",
	.Textarea = "textarea",
	.Checkbox = "checkbox",
	.Toggle   = "toggle",
	.Dropdown = "dropdown",
	.Image    = "image",
	.Option   = "option",
	.Slider   = "slider",
	.Radio_Group = "radio-group",
	.Radio       = "radio",
	.Tabs        = "tabs",
	.Tab_List    = "tab-list",
	.Tab         = "tab",
	.Tab_Panel   = "tab-panel",
	.Dialog      = "dialog",
	.Tooltip     = "tooltip",
	.List        = "list",
	.Span        = "span",
	.Link        = "link",
	.Popover     = "popover",
	.Menu        = "menu",
	.Menu_Item   = "menu-item",
	.Separator   = "separator",
}

// Spans and links: inline runs of their paragraph's text (runs.odin).
@(private)
is_span :: #force_inline proc(k: Kind) -> bool {
	return k == .Span || k == .Link
}

// Text fields: the user edits their text.
@(private)
is_field :: #force_inline proc(k: Kind) -> bool {
	return k == .Input || k == .Textarea
}

// Checkboxes and toggles: a click or Space flips them.
@(private)
is_checkable :: #force_inline proc(k: Kind) -> bool {
	return k == .Checkbox || k == .Toggle
}

// Kinds drawn with an indicator before their label.
@(private)
has_indicator :: #force_inline proc(k: Kind) -> bool {
	return is_checkable(k) || k == .Radio
}

// Radio groups and tabs: a group whose items (radios, tabs) are chosen.
@(private)
is_choice_group :: #force_inline proc(k: Kind) -> bool {
	return k == .Radio_Group || k == .Tabs
}

// What a person operates: focusable, pressable, checked by `check`.
@(private)
is_control :: #force_inline proc(k: Kind) -> bool {
	return k == .Button || is_field(k) || is_checkable(k) || k == .Dropdown || k == .Slider || k == .Radio || k == .Tab || k == .Link || k == .Menu_Item
}

// A col or row made clickable (`clickable`): it acts as a button.
@(private)
is_clickable_box :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	k := ui.nodes[i].kind
	return (k == .Col || k == .Row) && ui.nodes[i].action.type != nil
}

// Node `i` is operated as a control: a control kind, or a clickable box.
@(private)
is_operable :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	#partial switch ui.nodes[i].kind {
	case .Text: return is_rich(ui, i) // an editable paragraph
	case .Link: if is_rich(ui, ui.nodes[i].parent) do return false // its text
	}
	return is_control(ui.nodes[i].kind) || is_clickable_box(ui, i)
}

// A click, Enter or Space reports node `i`'s action: a button or a
// clickable box.
@(private)
acts_as_button :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].kind == .Button || is_clickable_box(ui, i)
}

// Nodes whose `text` the tree shows (a field's value, a slider's value, a
// group's chosen option). A span's text paints as part of its paragraph's.
@(private)
shows_text :: #force_inline proc(k: Kind) -> bool {
	return k == .Text || k == .Button || is_field(k) || has_indicator(k) || k == .Dropdown || k == .Option || k == .Slider || k == .Tab || is_choice_group(k) || k == .Tooltip || is_span(k) || k == .Menu_Item
}

// Nodes that draw their `text` as text (a slider's value and a group's
// chosen option are only data).
@(private)
paints_text :: #force_inline proc(k: Kind) -> bool {
	return shows_text(k) && k != .Slider && !is_choice_group(k)
}

Length_Unit :: enum u8 {
	Auto, // also `none` for max-width/max-height
	Px,
	Percent,
	Em,   // the units below resolve to px when the style is computed
	Rem,
	Vw,
	Vh,
	Vmin,
	Vmax,
	// Container query units (container.odin): 1% of the nearest size
	// container's content box along an axis (cqi, cqb: the element's
	// inline and block axes), else of the window.
	Cqw,
	Cqh,
	Cqi,
	Cqb,
	Cqmin,
	Cqmax,
	// A mix of units a percentage depends on (`calc(100% - 20px)`,
	// `min(50%, 20em)`): `value` is the index of the expression in the UI's
	// pools (calc.odin). Only computed styles hold it; it resolves at layout
	// (`resolve`), against the percentage's basis.
	Calc,
}

Length :: struct {
	value: f32,
	unit:  Length_Unit,
}

Display :: enum u8 {
	Flex,
	None,
	Grid, // grid.odin; on container kinds
}

// What width/height (and min-/max-, flex-basis) size. Gler's initial value
// is border-box (CSS: content-box).
Box_Sizing :: enum u8 {
	Border_Box,
	Content_Box,
}

// flex-direction. The main axis is the value's low bit (main_axis); the
// reversed ones place their items from the main end (arrange.odin:
// place_main).
Direction :: enum u8 {
	Row,
	Column,
	Row_Reverse,
	Column_Reverse,
}

Align :: enum u8 {
	Auto, // align-self only: use the parent's align-items
	Start,
	Center,
	End,
	Stretch,
	Baseline, // first baseline (baseline.odin); start alignment along an inline axis
	// flex-start and flex-end: the cross start and end, which wrap-reverse
	// swaps (start and end are the writing mode's); a grid's start and end.
	Flex_Start,
	Flex_End,
	// A side of the item's own writing direction, or of the window (`align_in`
	// makes them Start or End).
	Self_Start,
	Self_End,
	Left,
	Right,
}

Justify :: enum u8 {
	Normal,  // flex: like start; grid: stretches auto tracks
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
	Stretch, // flex: like start; grid: stretches auto tracks
	// flex-start and flex-end: the main start and end, which a reversed
	// flex direction swaps (start and end are the writing mode's); a grid's
	// start and end.
	Flex_Start,
	Flex_End,
	Left, // whatever the direction; along a column, both are start
	Right,
}

Text_Align :: enum u8 {
	Start, // the direction's start
	Center,
	End,
	Left,
	Right,
	Justify,
}

// text-align-last: Auto follows text-align (justify's last line: start).
Text_Align_Last :: enum u8 {
	Auto,
	Start,
	Center,
	End,
	Left,
	Right,
	Justify,
}

// `direction`: the paragraph direction (bidi) and the inline start side.
Text_Direction :: enum u8 {
	Ltr,
	Rtl,
}

Text_Transform :: enum u8 {
	None,
	Uppercase,
	Lowercase,
	Capitalize,
}

Word_Break :: enum u8 {
	Normal,
	Break_All,  // breaks between any letters
	Keep_All,   // no breaks between letters (CJK words stay whole)
	Break_Word, // normal, plus overflow-wrap: anywhere
}

Hyphens :: enum u8 {
	Manual, // soft hyphens are break opportunities (initial)
	None,   // no hyphenation, soft hyphens included
	Auto,   // soft hyphens, and points found by the patterns (hyphen.odin)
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

// How text breaks into lines. Text shows as written: spaces and newlines are
// kept (Gler does not collapse white space).
White_Space :: enum u8 {
	Pre_Wrap, // newlines break, long lines wrap at spaces (Gler's initial value)
	Pre,      // newlines break, nothing wraps
}

// Whether a word longer than its line may break between characters.
Overflow_Wrap :: enum u8 {
	Normal,     // no: it overflows
	Break_Word, // yes, when nothing else fits; does not lower the minimum width
	Anywhere,   // yes, and the minimum width is one character
}

// How an image fills its content box (CSS `object-fit`), placed by
// `object-position`.
Object_Fit :: enum u8 {
	Fill,       // stretched to the box (the initial value)
	Contain,    // as large as fits, aspect kept
	Cover,      // covers the box, aspect kept, the rest cut off
	None,       // natural size
	Scale_Down, // none or contain, whichever is smaller
}

// Whether a box is a target for the mouse (CSS `pointer-events`).
Pointer_Events :: enum u8 {
	Auto,
	None, // hits pass through to what is under it (its children still hit)
}

// Which way the user may resize a box by dragging its corner (CSS `resize`).
// Block and Inline are its writing mode's axes (resize_axes).
Resize :: enum u8 {
	None,
	Both,
	Horizontal,
	Vertical,
	Block,
	Inline,
}

// Whether an input's or a textarea's size without a width or height goes by
// what it holds (CSS `field-sizing`).
Field_Sizing :: enum u8 {
	Fixed, // the built-in stylesheet's
	Content,
}

// How programmatic scrolls move (CSS `scroll-behavior`).
Scroll_Behavior :: enum u8 {
	Auto,
	Smooth,
}

// Mouse cursor over a node (CSS `cursor`). Auto: text over fields and
// selectable text, the arrow elsewhere.
Cursor :: enum u8 {
	Auto,
	Default,
	None, // hidden
	Context_Menu,
	Help,
	Pointer,
	Progress,
	Wait,
	Cell,
	Crosshair,
	Text,
	Vertical_Text,
	Alias,
	Copy,
	Move,
	No_Drop,
	Not_Allowed,
	Grab,
	Grabbing,
	All_Scroll,
	Col_Resize,
	Row_Resize,
	N_Resize,
	E_Resize,
	S_Resize,
	W_Resize,
	Ne_Resize,
	Nw_Resize,
	Se_Resize,
	Sw_Resize,
	Ew_Resize,
	Ns_Resize,
	Nesw_Resize,
	Nwse_Resize,
	Zoom_In,
	Zoom_Out,
}

// The CSS keywords (also the web cursors, `auto` aside).
@(private)
CURSOR_NAMES := [Cursor]string {
	.Auto          = "auto",
	.Default       = "default",
	.None          = "none",
	.Context_Menu  = "context-menu",
	.Help          = "help",
	.Pointer       = "pointer",
	.Progress      = "progress",
	.Wait          = "wait",
	.Cell          = "cell",
	.Crosshair     = "crosshair",
	.Text          = "text",
	.Vertical_Text = "vertical-text",
	.Alias         = "alias",
	.Copy          = "copy",
	.Move          = "move",
	.No_Drop       = "no-drop",
	.Not_Allowed   = "not-allowed",
	.Grab          = "grab",
	.Grabbing      = "grabbing",
	.All_Scroll    = "all-scroll",
	.Col_Resize    = "col-resize",
	.Row_Resize    = "row-resize",
	.N_Resize      = "n-resize",
	.E_Resize      = "e-resize",
	.S_Resize      = "s-resize",
	.W_Resize      = "w-resize",
	.Ne_Resize     = "ne-resize",
	.Nw_Resize     = "nw-resize",
	.Se_Resize     = "se-resize",
	.Sw_Resize     = "sw-resize",
	.Ew_Resize     = "ew-resize",
	.Ns_Resize     = "ns-resize",
	.Nesw_Resize   = "nesw-resize",
	.Nwse_Resize   = "nwse-resize",
	.Zoom_In       = "zoom-in",
	.Zoom_Out      = "zoom-out",
}

Scrollbar_Width :: enum u8 {
	Auto,
	Thin,
	None, // no scrollbar; the box still scrolls
}

Position :: enum u8 {
	Static,
	Relative, // shifted by its insets; a containing block for absolute descendants
	Absolute, // out of the flow, in its containing block
	Fixed,    // out of the flow, in the window
	Sticky,   // in the flow, moved by scrolling to keep its insets in its scroll container (scroll.odin)
}

// Index into the UI's resolved font-family lists (fallback.odin); 0 is the
// bundled Inter.
Font_Id :: distinct u8

// Computed style of a node. All lengths except sizes are resolved to px.
// Fields are ordered by alignment (4, 2, then 1 byte), which leaves no
// padding. Large values most nodes leave at their initial value are records
// in `UI.pools` (style_pool.odin), held by index: 0 = the initial value.
Style :: struct {
	// 4-byte aligned
	width, height:    Length,
	min_width:        Length,
	min_height:       Length,
	max_width:        Length,
	max_height:       Length,
	flex_basis:       Length,
	flex_grow:        f32,
	flex_shrink:      f32,
	padding:          [4]f32, // top, right, bottom, left: the px part (used values, % resolved: Node_Data.edges)
	margin:           [4]f32, // top, right, bottom, left: the px part (auto: 0)
	padding_pct:      [4]f32, // % of the containing block's width, on top of the px part
	margin_pct:       [4]f32,
	edge_calc:        [10]u32, // padding, margin, then row-gap and column-gap: a calc() expression (calc.odin) that is not `px + %` (a gap: any), replacing the other parts; 0 = none
	order:            i32,
	aspect_ratio:     f32, // width / height; 0 = auto
	border_width:     [4]f32, // top, right, bottom, left (0 where the style is none or hidden)
	radius:           Radius_Ref, // (x, y) per corner: top-left, top-right, bottom-right, bottom-left; px or %
	gap:              [2]f32, // row, column: px, or a percentage negated (gaps are never negative: gap_along)
	grid_template:    [2]Grid_Ref,  // columns, rows (grid_parse.odin)
	grid_auto:        [2]Grid_Ref,  // grid-auto-columns, grid-auto-rows
	grid_areas:       Grid_Ref,
	opacity:          f32,
	font_size:        f32,
	line_height:      Length, // Auto = normal (font metrics), Px = absolute, Em = factor of font_size
	outline_width:    f32,    // 0 when outline_style is none
	outline_offset:   f32,
	inset:            [4]Length, // top, right, bottom, left (Auto = auto)
	z_index:          i32,
	object_position:  Position_Ref,
	filter:           Filter_Ref, // filter, in px
	backdrop_filter:  Filter_Ref,
	clip_path:        Clip_Ref,
	border_image:     Bg_Ref, // border-image-source (a one-image list), 0 = none
	border_image_sizes: Border_Image_Ref, // border-image-slice, -width (em resolved to px), -outset
	shadows:          Shadow_Ref, // box-shadow, first = topmost
	text_shadows:     Shadow_Ref, // text-shadow (inherited), first = topmost
	oblique_angle:    f32, // font-style: oblique <angle>, degrees (14 for italic and bare oblique)
	font_stretch:     f32, // percent; 100 = normal
	letter_spacing:   f32, // px; 0 = normal
	word_spacing:     f32, // px, added to each space; 0 = normal
	tab_size:         Length, // Auto: a number of spaces; Px: a width
	text_indent:      Length, // px or %
	line_clamp:       i32, // lines shown at most (the last ends in "…"); 0 = none
	decoration:       Decoration, // this box's own text-decoration-* (color resolved)
	// Decorations in effect on this box's text: an in-flow box's parent's,
	// then its own (CSS propagates them; each draws in its own color).
	decorations:      Decoration_Ref,
	// transform.odin: individual transforms, then the list, about the origin.
	transform:        Transform_Ref,
	// transition-* lists (transition.odin); 0 = the initial value
	transition_property: Anim_Ref,
	transition_duration: Anim_Ref,
	transition_timing:   Anim_Ref,
	transition_delay:    Anim_Ref,
	// animation-* lists (animation.odin); 0 = the initial value
	animation_name:      Anim_Ref,
	animation_duration:  Anim_Ref,
	animation_timing:    Anim_Ref,
	animation_delay:     Anim_Ref,
	animation_count:     Anim_Ref,
	animation_direction: Anim_Ref,
	animation_fill:      Anim_Ref,
	animation_state:     Anim_Ref,
	leave_animation:     Anim_Ref, // its name, time and easing (leave.odin); 0 = none
	// background-* lists (background.odin); 0 = the initial value
	bg_image:            Bg_Ref,
	bg_size:             Bg_Ref,
	bg_position:         Bg_Ref,
	bg_repeat:           Bg_Ref,
	bg_origin:           Bg_Ref,
	bg_clip:             Bg_Ref,
	bg_attachment:       Bg_Ref,
	mask_image:          Bg_Ref, // mask-* lists (mask.odin)
	mask_mode:           Bg_Ref,
	mask_repeat:         Bg_Ref,
	mask_position:       Bg_Ref,
	mask_size:           Bg_Ref,
	mask_origin:         Bg_Ref,
	mask_clip:           Bg_Ref,
	mask_composite:      Bg_Ref,
	// 2-byte aligned
	font_weight:      u16,
	grid_lines:       [2][2]Grid_Line, // [columns, rows][start, end]
	cursor_image:     Cursor_Ref, // cursor url() images (cursor.odin)
	font_features:    Feature_Ref, // font-feature-settings (ui.fonts.feature_lists); 0 = normal
	font_variations:  Variation_Ref, // font-variation-settings (ui.fonts.variation_lists); 0 = normal
	content:          Content_Ref, // ::before/::after (generated.odin); 0 = none
	quotes:           Quotes_Ref,  // 0 = auto
	counter_reset:    Counter_Ref, // 0 = none
	counter_increment: Counter_Ref,
	counter_set:      Counter_Ref,
	container_name:   Container_Name_Ref, // 0 = none
	// 1-byte aligned
	display:          Display,
	direction:        Direction,
	margin_auto:      [4]bool,
	box_sizing:       Box_Sizing,
	aspect_auto:      bool, // `auto` too: an image keeps its natural ratio
	border_styles:    [4]Border_Style,
	align_items:      Align,
	align_self:       Align,
	justify:          Justify,
	justify_items:    Align, // grid items' default justify-self (Stretch: normal)
	justify_self:     Align, // Auto: the container's justify-items
	grid_flow:        Grid_Flows,
	background:       Color,
	color:            Color,
	border_colors:    [4]Color,
	font:             Font_Id,
	text_align:       Text_Align,
	text_dir:         Text_Direction, // direction
	caret_color:      Color,
	accent_color:     Color,  // inputs: selection highlight
	outline_style:    Border_Style,
	outline_color:    Color,
	user_select:      User_Select,
	overflow:         [2]Overflow, // x, y; if one is not visible, visible on the other computes to auto
	white_space:      White_Space,
	overflow_wrap:    Overflow_Wrap,
	cursor:           Cursor,
	scrollbar_width:  Scrollbar_Width,
	scrollbar_thumb:  Color, // scrollbar-color; both zero = auto
	scrollbar_track:  Color,
	position:         Position,
	has_z:            bool,      // z-index is not auto
	object_fit:       Object_Fit,
	pointer_events:   Pointer_Events,
	isolate:          bool,              // isolation: isolate
	blend:            raster.Blend_Mode, // mix-blend-mode
	will_change:      u8,                // WILL_CHANGE_* bits
	resize:           Resize,
	field_sizing:     Field_Sizing,
	scroll_behavior:  Scroll_Behavior,
	border_image_repeat: [2]Image_Repeat,
	visibility:       Visibility,
	text_overflow:    Text_Overflow,
	wrap:             Flex_Wrap,
	align_content:    Align_Content,
	font_style:       Font_Style,
	font_optical:     Font_Optical,
	font_numeric:     Numeric_Variants,
	font_ligatures:   Ligatures,
	font_caps:        Font_Caps,
	font_east_asian:  u8, // packed (text_style.odin)
	font_position:    Font_Position,
	text_transform:   Text_Transform,
	word_break:       Word_Break,
	hyphens:          Hyphens,
	writing_mode:     Writing_Mode,
	text_orientation: Text_Orientation,
	text_align_last:  Text_Align_Last,
	current_colors:   Current_Colors, // colors that are `currentcolor` (follow `color` as it animates)
	container_type:   Container_Type,
	color_scheme:     Color_Schemes,
}

// The colors that can be `currentcolor` (their initial value): they take the
// color the text shows, also while it transitions or animates.
Current_Color :: enum u8 {
	Border_Top,
	Border_Right,
	Border_Bottom,
	Border_Left,
	Caret,
	Outline,
	Decoration,
}
Current_Colors :: bit_set[Current_Color; u8]

MAX_SHADOWS :: 4
MAX_DECORATIONS :: 4
MAX_TRANSFORM_OPS :: 8

// One transform function, normalized: translateX(a) is a Translate of (a, 0),
// scaleY(s) a Scale of (1, s), skewX(a) a Skew of (a, 0).
Transform_Op :: struct {
	kind:  Transform_Kind,
	units: [2]Length_Unit, // Translate: Px or Percent (of the border box) once computed
	v:     [6]f32,         // Translate x y; Scale x y; Rotate deg; Skew x y deg; Matrix a b c d e f
}

Transform_Kind :: enum u8 {
	None,
	Translate,
	Scale,
	Rotate,
	Skew,
	Matrix,
}

// A `transform` value: functions applied left to right (0 = none).
Transform_List :: struct {
	ops:   [MAX_TRANSFORM_OPS]Transform_Op,
	count: u8,
}

// CSS `font-style`. Without an italic face in the family, italic and oblique
// are synthesized by slanting the upright glyphs.
Font_Style :: enum u8 {
	Normal,
	Italic,
	Oblique,
	Left,  // an italic face that leans clockwise (an oblique of +14deg when there is none)
	Right, // an italic face that leans counter-clockwise (an oblique of -14deg)
}

// CSS `font-optical-sizing`: `auto` sets a font's 'opsz' axis to the font
// size (CSS px), `none` leaves it at its default.
Font_Optical :: enum u8 {
	Auto,
	None,
}

// CSS `font-variant-numeric` values: OpenType features, used when the font
// has them.
Numeric_Variant :: enum u8 {
	Lining,             // lnum
	Oldstyle,           // onum
	Proportional,       // pnum
	Tabular,            // tnum
	Diagonal_Fractions, // frac
	Stacked_Fractions,  // afrc
	Ordinal,            // ordn
	Slashed_Zero,       // zero
}
Numeric_Variants :: bit_set[Numeric_Variant; u8]

Decoration_Line :: enum u8 {
	Underline,
	Overline,
	Line_Through,
}
Decoration_Lines :: bit_set[Decoration_Line; u8]

Decoration_Style :: enum u8 {
	Solid,
	Double,
	Dotted,
	Dashed,
	Wavy,
}

// One box's text decoration (CSS `text-decoration`).
Decoration :: struct {
	lines:     Decoration_Lines,
	style:     Decoration_Style,
	color:     Color,
	thickness: Length, // Auto: 0 = auto (a tenth of the font size), 1 = from-font; else Px
}

// Whether a flex container breaks its items into lines (CSS `flex-wrap`).
Flex_Wrap :: enum u8 {
	No_Wrap,
	Wrap,
	Wrap_Reverse, // lines stack from the cross end
}

// How a wrapping container spreads its lines across (CSS `align-content`).
Align_Content :: enum u8 {
	Stretch, // also `normal`: lines grow to fill the space
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
	Flex_Start, // as Align's
	Flex_End,
}

// What a line that runs past a clipping box's content shows at its end
// (CSS `text-overflow`; needs `overflow` other than visible).
Text_Overflow :: enum u8 {
	Clip,     // cut at the box's edge
	Ellipsis, // cut at a grapheme that leaves room for "…"
}

// One box-shadow or text-shadow, resolved to px.
Shadow :: struct {
	offset:  [2]f32,
	blur:    f32, // the CSS blur radius: the Gaussian's sigma is half of it
	spread:  f32,
	color:   Color,
	inset:   bool,
	current: bool, // currentcolor: an inheriting element recolors it
}

// Whether a node paints (CSS `visibility`, inherited). Hidden nodes keep
// their space but do not paint, hit or take focus; children may set
// `visible` again.
Visibility :: enum u8 {
	Visible,
	Hidden, // also `collapse`
}
