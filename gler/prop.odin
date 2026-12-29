package gler

import "base:runtime"
import "core:fmt"
import "core:strings"
import raster "raster"

// Longhand properties (PROP_INFO). Shorthands expand into these at parse
// time. 16 bits: past 256 longhands (the logical ones) nothing changes size;
// a Prop sits in padding wherever it is stored (Prop_Value, keyframe
// tracks, running transitions), and a Prop_Set grows a word per 64.
Prop :: enum u16 {
	Display,
	Flex_Direction,
	Width,
	Height,
	Min_Width,
	Min_Height,
	Max_Width,
	Max_Height,
	Flex_Grow,
	Flex_Shrink,
	Flex_Basis,
	Padding_Top,
	Padding_Right,
	Padding_Bottom,
	Padding_Left,
	Margin_Top,
	Margin_Right,
	Margin_Bottom,
	Margin_Left,
	Row_Gap,
	Column_Gap,
	Align_Items,
	Align_Self,
	Justify_Content,
	Background_Color,
	Color,
	Border_Top_Color,
	Border_Right_Color,
	Border_Bottom_Color,
	Border_Left_Color,
	Border_Top_Style,
	Border_Right_Style,
	Border_Bottom_Style,
	Border_Left_Style,
	Border_Top_Width,
	Border_Right_Width,
	Border_Bottom_Width,
	Border_Left_Width,
	Border_Top_Left_Radius,
	Border_Top_Right_Radius,
	Border_Bottom_Right_Radius,
	Border_Bottom_Left_Radius,
	Opacity,
	Font_Family,
	Font_Size,
	Font_Weight,
	Line_Height,
	Text_Align,
	Caret_Color,
	Accent_Color,
	Outline_Width,
	Outline_Style,
	Outline_Color,
	Outline_Offset,
	User_Select,
	Overflow_X,
	Overflow_Y,
	White_Space,
	Overflow_Wrap,
	Cursor,
	Scrollbar_Width,
	Scrollbar_Thumb, // scrollbar-color, first color
	Scrollbar_Track, // scrollbar-color, second color
	Position,
	Top,
	Right,
	Bottom,
	Left,
	Z_Index,
	Object_Fit,
	Transition_Property,
	Transition_Duration,
	Transition_Timing_Function,
	Transition_Delay,
	Visibility,
	Box_Shadow,
	Text_Overflow,
	Flex_Wrap,
	Align_Content,
	Font_Style,
	Font_Variant_Numeric,
	Letter_Spacing,
	Text_Decoration_Line,
	Text_Decoration_Style,
	Text_Decoration_Color,
	Text_Decoration_Thickness,
	Transform,
	Transform_Origin,
	Translate,
	Rotate,
	Scale,
	Animation_Name,
	Animation_Duration,
	Animation_Timing_Function,
	Animation_Delay,
	Animation_Iteration_Count,
	Animation_Direction,
	Animation_Fill_Mode,
	Animation_Play_State,
	Leave_Animation,
	Background_Image,
	Background_Size,
	Background_Position,
	Background_Repeat,
	Background_Origin,
	Background_Clip,
	Background_Attachment,
	Grid_Template_Columns,
	Grid_Template_Rows,
	Grid_Template_Areas,
	Grid_Auto_Columns,
	Grid_Auto_Rows,
	Grid_Auto_Flow,
	Grid_Row_Start,
	Grid_Row_End,
	Grid_Column_Start,
	Grid_Column_End,
	Justify_Items,
	Justify_Self,
	Box_Sizing,
	Order,
	Aspect_Ratio,
	Object_Position,
	Pointer_Events,
	Resize,
	Field_Sizing,
	Scroll_Behavior,
	Border_Image_Source,
	Border_Image_Slice,
	Border_Image_Width,
	Border_Image_Outset,
	Border_Image_Repeat,
	Text_Shadow,
	Isolation,
	Mix_Blend_Mode,
	Will_Change,
	Filter,
	Backdrop_Filter,
	Clip_Path,
	Mask_Image,
	Mask_Mode,
	Mask_Repeat,
	Mask_Position,
	Mask_Size,
	Mask_Origin,
	Mask_Clip,
	Mask_Composite,
	Direction,
	Word_Spacing,
	Tab_Size,
	Text_Transform,
	Text_Indent,
	Word_Break,
	Line_Clamp,
	Text_Align_Last,
	Font_Stretch,
	Font_Variant_Ligatures,
	Font_Variant_Caps,
	Font_Variant_East_Asian,
	Font_Variant_Position,
	Font_Feature_Settings,
	Hyphens,
	Writing_Mode,
	Text_Orientation,
	Content,
	Quotes,
	Counter_Reset,
	Counter_Increment,
	Counter_Set,
	// imp/layoutfeat: logical properties (CSS Logical Properties 1), each
	// mapped to a physical one by the element's writing mode and direction
	// when its style is computed (logical.odin). In the order LOGICAL_MAP has.
	Inline_Size,
	Block_Size,
	Min_Inline_Size,
	Min_Block_Size,
	Max_Inline_Size,
	Max_Block_Size,
	Margin_Block_Start,
	Margin_Block_End,
	Margin_Inline_Start,
	Margin_Inline_End,
	Padding_Block_Start,
	Padding_Block_End,
	Padding_Inline_Start,
	Padding_Inline_End,
	Inset_Block_Start,
	Inset_Block_End,
	Inset_Inline_Start,
	Inset_Inline_End,
	Border_Block_Start_Width,
	Border_Block_End_Width,
	Border_Inline_Start_Width,
	Border_Inline_End_Width,
	Border_Block_Start_Style,
	Border_Block_End_Style,
	Border_Inline_Start_Style,
	Border_Inline_End_Style,
	Border_Block_Start_Color,
	Border_Block_End_Color,
	Border_Inline_Start_Color,
	Border_Inline_End_Color,
	// imp/fontfeat
	Font_Variation_Settings,
	Font_Optical_Sizing,
	// imp/csslayers: container queries (container.odin)
	Container_Type,
	Container_Name,
	Color_Scheme,
}

// --- Property table ---------------------------------------------------------
//
// Everything Gler knows about a longhand that is data rather than code, in
// one place (PROP_INFO): its name, whether it is inherited, animates or is
// read by other nodes' styles, what a change of it makes Gler redo, and how
// its value parses. The lists other stages iterate (ANIMATABLE)
// and the sets they test (INTERPOLATES, TICK_REACH, LOGICAL, INHERITED_WORDS) are made from it once,
// before any UI runs. What stays code is exhaustive on `Prop`, so the
// compiler names a property that lacks it: computing (`apply_value`),
// copying (`copy_prop`); the table itself is a complete enumerated array.
// `anim_get`/`anim_set` (transition.odin) cover the .Animated ones, and
// `same_layout`/`same_ink` (cascade.odin) compare the fields of the .Layout
// and .Ink ones; tests/style_test.odin (style_prop_table) checks both against
// the table, property by property.

// What a change of a property's computed value makes Gler redo, at the
// least: layout when `same_layout` (cascade.odin) sees it, the ink of its box
// and its ancestors when `same_ink` does, else a repaint. (`same_ink` reads
// some by what they decide: whether opacity is below 1, a z-index is given;
// `same_layout` reads transforms, filters and will-change for whether the box
// holds positioned descendants.) Generated content (`content`, counters,
// quotes) is rebuilt by generate_content, whatever this says.
@(private)
Prop_Effect :: enum u8 {
	Paint,  // a repaint, or nothing to draw (cursor, pointer-events, transition-*)
	Ink,    // how far the box paints, whether it makes a stacking context or a layer
	Layout, // layout runs again
}

@(private)
Prop_Flag :: enum u8 {
	Inherited, // a node's value starts as its parent's (compute_style, same_inherited)
	Animated,  // interpolates in transitions and animations (anim_get, anim_set)
	Reaching,  // other nodes' styles read it though it is not inherited (tick_restyles)
	Logical,   // sets the physical property the element's writing mode and direction map it to (logical.odin)
}
@(private)
Prop_Flags :: bit_set[Prop_Flag; u8]

// How `parse_declaration` reads a property's value.
@(private)
Prop_Parse :: enum u8 {
	Custom,     // a parser of its own (parse_longhand, parse_shorthand)
	Keyword,    // one of `options`
	Length,     // a length (px, em, rem, viewport units, `0`), and what `allows` adds
	Color,      // a color or currentcolor
	Line_Width, // a border or outline width: a length, thin, medium or thick
	Grid,       // parse_grid (grid_parse.odin), on the raw tokens (line names use brackets)
}

Prop_Info :: struct {
	name:    string,
	effect:  Prop_Effect,
	flags:   Prop_Flags,
	parse:   Prop_Parse,
	allows:  Length_Allows,    // .Length
	options: []Keyword_Option, // .Keyword: each keyword and the value it computes to
}

// Keywords several longhands take. Constants: each property's entry holds
// its own copy, which procedures read (PROP_INFO[p].options); a constant
// slice named in a procedure would be built on its stack at every call.
@(private)
BORDER_STYLE_OPTIONS :: []Keyword_Option {
	{"none", u8(Border_Style.None)},
	{"hidden", u8(Border_Style.Hidden)},
	{"solid", u8(Border_Style.Solid)},
	{"dotted", u8(Border_Style.Dotted)},
	{"dashed", u8(Border_Style.Dashed)},
	{"double", u8(Border_Style.Double)},
	{"groove", u8(Border_Style.Groove)},
	{"ridge", u8(Border_Style.Ridge)},
	{"inset", u8(Border_Style.Inset)},
	{"outset", u8(Border_Style.Outset)},
}
@(private)
OVERFLOW_OPTIONS :: []Keyword_Option {
	{"visible", u8(Overflow.Visible)},
	{"hidden", u8(Overflow.Hidden)},
	{"clip", u8(Overflow.Hidden)},
	{"auto", u8(Overflow.Auto)},
	{"scroll", u8(Overflow.Scroll)},
}

// The CSS name of a longhand (a Transition_End event's `prop`).
prop_name :: proc(p: Prop) -> string {
	return PROP_INFO[p].name
}

// Every longhand (the parts of `scrollbar-color` have its name). A
// constant-initialized table: it is data in the binary, not code run at start.
// Internal: may change in any release.
PROP_INFO := [Prop]Prop_Info {
	.Display = {name = "display", effect = .Layout, flags = {.Reaching}, parse = .Keyword, options = {
		{"flex", u8(Display.Flex)}, {"inline-flex", u8(Display.Flex)}, {"grid", u8(Display.Grid)}, {"inline-grid", u8(Display.Grid)}, {"none", u8(Display.None)},
	}},
	.Flex_Direction = {name = "flex-direction", effect = .Layout, parse = .Keyword, options = {
		{"row", u8(Direction.Row)}, {"column", u8(Direction.Column)}, {"row-reverse", u8(Direction.Row_Reverse)}, {"column-reverse", u8(Direction.Column_Reverse)},
	}},
	.Width          = {name = "width", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Intrinsic}},
	.Height         = {name = "height", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Intrinsic}},
	.Min_Width      = {name = "min-width", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Min_Height     = {name = "min-height", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Max_Width      = {name = "max-width", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.None, .Percent}},
	.Max_Height     = {name = "max-height", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.None, .Percent}},
	.Flex_Grow      = {name = "flex-grow", effect = .Layout, flags = {.Animated}},
	.Flex_Shrink    = {name = "flex-shrink", effect = .Layout, flags = {.Animated}},
	.Flex_Basis     = {name = "flex-basis", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Intrinsic}},
	.Padding_Top    = {name = "padding-top", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Padding_Right  = {name = "padding-right", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Padding_Bottom = {name = "padding-bottom", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Padding_Left   = {name = "padding-left", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Margin_Top     = {name = "margin-top", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Right   = {name = "margin-right", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Bottom  = {name = "margin-bottom", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Left    = {name = "margin-left", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Row_Gap        = {name = "row-gap", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Column_Gap     = {name = "column-gap", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Align_Items = {name = "align-items", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align.Stretch)}, {"self-start", u8(Align.Self_Start)}, {"self-end", u8(Align.Self_End)}, {"flex-start", u8(Align.Flex_Start)}, {"start", u8(Align.Start)},
		{"center", u8(Align.Center)}, {"flex-end", u8(Align.Flex_End)}, {"end", u8(Align.End)}, {"stretch", u8(Align.Stretch)}, {"baseline", u8(Align.Baseline)},
	}},
	.Align_Self = {name = "align-self", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align.Stretch)}, {"self-start", u8(Align.Self_Start)}, {"self-end", u8(Align.Self_End)}, {"auto", u8(Align.Auto)}, {"flex-start", u8(Align.Flex_Start)},
		{"start", u8(Align.Start)}, {"center", u8(Align.Center)}, {"flex-end", u8(Align.Flex_End)}, {"end", u8(Align.End)}, {"stretch", u8(Align.Stretch)},
		{"baseline", u8(Align.Baseline)},
	}},
	.Justify_Content = {name = "justify-content", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Justify.Normal)}, {"stretch", u8(Justify.Stretch)}, {"left", u8(Justify.Left)}, {"right", u8(Justify.Right)},
		{"flex-start", u8(Justify.Flex_Start)}, {"start", u8(Justify.Start)}, {"center", u8(Justify.Center)}, {"flex-end", u8(Justify.Flex_End)}, {"end", u8(Justify.End)},
		{"space-between", u8(Justify.Space_Between)}, {"space-around", u8(Justify.Space_Around)}, {"space-evenly", u8(Justify.Space_Evenly)},
	}},
	.Background_Color           = {name = "background-color", flags = {.Animated}, parse = .Color},
	.Color                      = {name = "color", flags = {.Inherited, .Animated}, parse = .Color},
	.Border_Top_Color           = {name = "border-top-color", flags = {.Animated}, parse = .Color},
	.Border_Right_Color         = {name = "border-right-color", flags = {.Animated}, parse = .Color},
	.Border_Bottom_Color        = {name = "border-bottom-color", flags = {.Animated}, parse = .Color},
	.Border_Left_Color          = {name = "border-left-color", flags = {.Animated}, parse = .Color},
	.Border_Top_Style           = {name = "border-top-style", parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Right_Style         = {name = "border-right-style", parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Bottom_Style        = {name = "border-bottom-style", parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Left_Style          = {name = "border-left-style", parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Top_Width           = {name = "border-top-width", effect = .Layout, flags = {.Animated}, parse = .Line_Width},
	.Border_Right_Width         = {name = "border-right-width", effect = .Layout, flags = {.Animated}, parse = .Line_Width},
	.Border_Bottom_Width        = {name = "border-bottom-width", effect = .Layout, flags = {.Animated}, parse = .Line_Width},
	.Border_Left_Width          = {name = "border-left-width", effect = .Layout, flags = {.Animated}, parse = .Line_Width},
	.Border_Top_Left_Radius     = {name = "border-top-left-radius", flags = {.Animated}},
	.Border_Top_Right_Radius    = {name = "border-top-right-radius", flags = {.Animated}},
	.Border_Bottom_Right_Radius = {name = "border-bottom-right-radius", flags = {.Animated}},
	.Border_Bottom_Left_Radius  = {name = "border-bottom-left-radius", flags = {.Animated}},
	.Opacity                    = {name = "opacity", effect = .Ink, flags = {.Animated}},
	.Font_Family                = {name = "font-family", effect = .Layout, flags = {.Inherited}},
	.Font_Size                  = {name = "font-size", effect = .Layout, flags = {.Inherited, .Animated}, parse = .Length, allows = {.Percent}},
	.Font_Weight                = {name = "font-weight", effect = .Layout, flags = {.Inherited, .Animated}},
	.Line_Height                = {name = "line-height", effect = .Layout, flags = {.Inherited, .Animated}},
	.Text_Align = {name = "text-align", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"left", u8(Text_Align.Left)}, {"start", u8(Text_Align.Start)}, {"center", u8(Text_Align.Center)},
		{"right", u8(Text_Align.Right)}, {"end", u8(Text_Align.End)}, {"justify", u8(Text_Align.Justify)},
	}},
	.Caret_Color    = {name = "caret-color", flags = {.Animated}},
	.Accent_Color   = {name = "accent-color", flags = {.Inherited, .Animated}, parse = .Color},
	.Outline_Width  = {name = "outline-width", effect = .Ink, flags = {.Animated}, parse = .Line_Width},
	// No hidden; auto draws solid.
	.Outline_Style = {name = "outline-style", parse = .Keyword, options = {
		{"none", u8(Border_Style.None)}, {"auto", u8(Border_Style.Solid)}, {"solid", u8(Border_Style.Solid)}, {"dotted", u8(Border_Style.Dotted)},
		{"dashed", u8(Border_Style.Dashed)}, {"double", u8(Border_Style.Double)}, {"groove", u8(Border_Style.Groove)}, {"ridge", u8(Border_Style.Ridge)},
		{"inset", u8(Border_Style.Inset)}, {"outset", u8(Border_Style.Outset)},
	}},
	.Outline_Color  = {name = "outline-color", flags = {.Animated}, parse = .Color},
	.Outline_Offset = {name = "outline-offset", effect = .Ink, flags = {.Animated}, parse = .Length, allows = {.Negative}},
	.User_Select = {name = "user-select", flags = {.Inherited}, parse = .Keyword, options = {
		{"auto", u8(User_Select.Auto)}, {"text", u8(User_Select.Text)}, {"none", u8(User_Select.None)}, {"all", u8(User_Select.All)},
	}},
	.Overflow_X    = {name = "overflow-x", effect = .Layout, parse = .Keyword, options = OVERFLOW_OPTIONS},
	.Overflow_Y    = {name = "overflow-y", effect = .Layout, parse = .Keyword, options = OVERFLOW_OPTIONS},
	.White_Space   = {name = "white-space", effect = .Layout, flags = {.Inherited}},
	.Overflow_Wrap = {name = "overflow-wrap", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"normal", u8(Overflow_Wrap.Normal)}, {"break-word", u8(Overflow_Wrap.Break_Word)}, {"anywhere", u8(Overflow_Wrap.Anywhere)},
	}},
	.Cursor = {name = "cursor", flags = {.Inherited}},
	.Scrollbar_Width = {name = "scrollbar-width", parse = .Keyword, options = {
		{"auto", u8(Scrollbar_Width.Auto)}, {"thin", u8(Scrollbar_Width.Thin)}, {"none", u8(Scrollbar_Width.None)},
	}},
	.Scrollbar_Thumb = {name = "scrollbar-color", flags = {.Inherited, .Animated}, parse = .Color}, // its first color
	.Scrollbar_Track = {name = "scrollbar-color", flags = {.Inherited, .Animated}, parse = .Color}, // its second color
	.Position = {name = "position", effect = .Layout, flags = {.Reaching}, parse = .Keyword, options = {
		{"static", u8(Position.Static)}, {"relative", u8(Position.Relative)}, {"absolute", u8(Position.Absolute)}, {"fixed", u8(Position.Fixed)}, {"sticky", u8(Position.Sticky)},
	}},
	.Top     = {name = "top", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Right   = {name = "right", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Bottom  = {name = "bottom", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Left    = {name = "left", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Z_Index = {name = "z-index", effect = .Ink, flags = {.Animated}},
	.Object_Fit = {name = "object-fit", parse = .Keyword, options = {
		{"fill", u8(Object_Fit.Fill)}, {"contain", u8(Object_Fit.Contain)}, {"cover", u8(Object_Fit.Cover)}, {"none", u8(Object_Fit.None)}, {"scale-down", u8(Object_Fit.Scale_Down)},
	}},
	.Transition_Property        = {name = "transition-property"},
	.Transition_Duration        = {name = "transition-duration"},
	.Transition_Timing_Function = {name = "transition-timing-function"},
	.Transition_Delay           = {name = "transition-delay"},
	.Visibility = {name = "visibility", flags = {.Inherited, .Animated}, parse = .Keyword, options = {
		{"visible", u8(Visibility.Visible)}, {"hidden", u8(Visibility.Hidden)}, {"collapse", u8(Visibility.Hidden)},
	}},
	.Box_Shadow    = {name = "box-shadow", effect = .Ink, flags = {.Animated}},
	.Text_Overflow = {name = "text-overflow", parse = .Keyword, options = {{"clip", u8(Text_Overflow.Clip)}, {"ellipsis", u8(Text_Overflow.Ellipsis)}}},
	.Flex_Wrap = {name = "flex-wrap", effect = .Layout, parse = .Keyword, options = {
		{"nowrap", u8(Flex_Wrap.No_Wrap)}, {"wrap", u8(Flex_Wrap.Wrap)}, {"wrap-reverse", u8(Flex_Wrap.Wrap_Reverse)},
	}},
	.Align_Content = {name = "align-content", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align_Content.Stretch)}, {"stretch", u8(Align_Content.Stretch)}, {"flex-start", u8(Align_Content.Flex_Start)}, {"start", u8(Align_Content.Start)},
		{"center", u8(Align_Content.Center)}, {"flex-end", u8(Align_Content.Flex_End)}, {"end", u8(Align_Content.End)},
		{"space-between", u8(Align_Content.Space_Between)}, {"space-around", u8(Align_Content.Space_Around)}, {"space-evenly", u8(Align_Content.Space_Evenly)},
	}},
	.Font_Style            = {name = "font-style", effect = .Layout, flags = {.Inherited}},
	.Font_Variant_Numeric  = {name = "font-variant-numeric", effect = .Layout, flags = {.Inherited}},
	.Letter_Spacing        = {name = "letter-spacing", effect = .Layout, flags = {.Inherited, .Animated}},
	.Text_Decoration_Line  = {name = "text-decoration-line", flags = {.Reaching}},
	.Text_Decoration_Style = {name = "text-decoration-style", flags = {.Reaching}, parse = .Keyword, options = {
		{"solid", u8(Decoration_Style.Solid)}, {"double", u8(Decoration_Style.Double)}, {"dotted", u8(Decoration_Style.Dotted)},
		{"dashed", u8(Decoration_Style.Dashed)}, {"wavy", u8(Decoration_Style.Wavy)},
	}},
	.Text_Decoration_Color     = {name = "text-decoration-color", flags = {.Reaching, .Animated}, parse = .Color},
	.Text_Decoration_Thickness = {name = "text-decoration-thickness", flags = {.Reaching, .Animated}},
	.Transform                 = {name = "transform", effect = .Ink, flags = {.Animated}},
	.Transform_Origin          = {name = "transform-origin", effect = .Ink, flags = {.Animated}},
	.Translate                 = {name = "translate", effect = .Ink, flags = {.Animated}},
	.Rotate                    = {name = "rotate", effect = .Ink, flags = {.Animated}},
	.Scale                     = {name = "scale", effect = .Ink, flags = {.Animated}},
	.Animation_Name            = {name = "animation-name"},
	.Animation_Duration        = {name = "animation-duration"},
	.Animation_Timing_Function = {name = "animation-timing-function"},
	.Animation_Delay           = {name = "animation-delay"},
	.Animation_Iteration_Count = {name = "animation-iteration-count"},
	.Animation_Direction       = {name = "animation-direction"},
	.Animation_Fill_Mode       = {name = "animation-fill-mode"},
	.Animation_Play_State      = {name = "animation-play-state"},
	.Leave_Animation           = {name = "leave-animation"},
	.Background_Image          = {name = "background-image"},
	.Background_Size           = {name = "background-size", flags = {.Animated}},
	.Background_Position       = {name = "background-position", flags = {.Animated}},
	.Background_Repeat         = {name = "background-repeat"},
	.Background_Origin         = {name = "background-origin"},
	.Background_Clip           = {name = "background-clip"},
	.Background_Attachment     = {name = "background-attachment"},
	.Grid_Template_Columns     = {name = "grid-template-columns", effect = .Layout, parse = .Grid},
	.Grid_Template_Rows        = {name = "grid-template-rows", effect = .Layout, parse = .Grid},
	.Grid_Template_Areas       = {name = "grid-template-areas", effect = .Layout, parse = .Grid},
	.Grid_Auto_Columns         = {name = "grid-auto-columns", effect = .Layout, parse = .Grid},
	.Grid_Auto_Rows            = {name = "grid-auto-rows", effect = .Layout, parse = .Grid},
	.Grid_Auto_Flow            = {name = "grid-auto-flow", effect = .Layout, parse = .Grid},
	.Grid_Row_Start            = {name = "grid-row-start", effect = .Layout, parse = .Grid},
	.Grid_Row_End              = {name = "grid-row-end", effect = .Layout, parse = .Grid},
	.Grid_Column_Start         = {name = "grid-column-start", effect = .Layout, parse = .Grid},
	.Grid_Column_End           = {name = "grid-column-end", effect = .Layout, parse = .Grid},
	.Justify_Items = {name = "justify-items", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align.Stretch)}, {"legacy", u8(Align.Stretch)}, {"stretch", u8(Align.Stretch)}, {"start", u8(Align.Start)},
		{"self-start", u8(Align.Self_Start)}, {"flex-start", u8(Align.Start)}, {"left", u8(Align.Left)}, {"center", u8(Align.Center)},
		{"end", u8(Align.End)}, {"self-end", u8(Align.Self_End)}, {"flex-end", u8(Align.End)}, {"right", u8(Align.Right)},
	}},
	.Justify_Self = {name = "justify-self", effect = .Layout, parse = .Keyword, options = {
		{"auto", u8(Align.Auto)}, {"normal", u8(Align.Stretch)}, {"stretch", u8(Align.Stretch)}, {"start", u8(Align.Start)},
		{"self-start", u8(Align.Self_Start)}, {"flex-start", u8(Align.Start)}, {"left", u8(Align.Left)}, {"center", u8(Align.Center)},
		{"end", u8(Align.End)}, {"self-end", u8(Align.Self_End)}, {"flex-end", u8(Align.End)}, {"right", u8(Align.Right)},
	}},
	.Box_Sizing = {name = "box-sizing", effect = .Layout, parse = .Keyword, options = {{"border-box", u8(Box_Sizing.Border_Box)}, {"content-box", u8(Box_Sizing.Content_Box)}}},
	.Order           = {name = "order", effect = .Layout, flags = {.Animated}},
	.Aspect_Ratio    = {name = "aspect-ratio", effect = .Layout, flags = {.Animated}},
	.Object_Position = {name = "object-position", flags = {.Animated}},
	// The SVG values act as auto on boxes.
	.Pointer_Events = {name = "pointer-events", flags = {.Inherited}, parse = .Keyword, options = {
		{"auto", u8(Pointer_Events.Auto)}, {"none", u8(Pointer_Events.None)}, {"visiblePainted", u8(Pointer_Events.Auto)}, {"visibleFill", u8(Pointer_Events.Auto)},
		{"visibleStroke", u8(Pointer_Events.Auto)}, {"visible", u8(Pointer_Events.Auto)}, {"painted", u8(Pointer_Events.Auto)}, {"fill", u8(Pointer_Events.Auto)},
		{"stroke", u8(Pointer_Events.Auto)}, {"all", u8(Pointer_Events.Auto)}, {"bounding-box", u8(Pointer_Events.Auto)},
	}},
	// block and inline follow the box's writing mode (resize.odin: resize_axes).
	.Resize = {name = "resize", parse = .Keyword, options = {
		{"none", u8(Resize.None)}, {"both", u8(Resize.Both)}, {"horizontal", u8(Resize.Horizontal)},
		{"vertical", u8(Resize.Vertical)}, {"block", u8(Resize.Block)}, {"inline", u8(Resize.Inline)},
	}},
	.Field_Sizing        = {name = "field-sizing", effect = .Layout, parse = .Keyword, options = {{"fixed", u8(Field_Sizing.Fixed)}, {"content", u8(Field_Sizing.Content)}}},
	.Scroll_Behavior     = {name = "scroll-behavior", parse = .Keyword, options = {{"auto", u8(Scroll_Behavior.Auto)}, {"smooth", u8(Scroll_Behavior.Smooth)}}},
	.Border_Image_Source = {name = "border-image-source", effect = .Ink},
	.Border_Image_Slice  = {name = "border-image-slice", flags = {.Animated}},
	.Border_Image_Width  = {name = "border-image-width", flags = {.Animated}},
	.Border_Image_Outset = {name = "border-image-outset", effect = .Ink, flags = {.Animated}},
	.Border_Image_Repeat = {name = "border-image-repeat"},
	.Text_Shadow         = {name = "text-shadow", effect = .Ink, flags = {.Inherited, .Animated}},
	.Isolation           = {name = "isolation", effect = .Ink, parse = .Keyword, options = {{"auto", 0}, {"isolate", 1}}},
	.Mix_Blend_Mode = {name = "mix-blend-mode", effect = .Ink, parse = .Keyword, options = {
		{"normal", u8(raster.Blend_Mode.Normal)}, {"multiply", u8(raster.Blend_Mode.Multiply)}, {"screen", u8(raster.Blend_Mode.Screen)},
		{"overlay", u8(raster.Blend_Mode.Overlay)}, {"darken", u8(raster.Blend_Mode.Darken)}, {"lighten", u8(raster.Blend_Mode.Lighten)},
		{"color-dodge", u8(raster.Blend_Mode.Color_Dodge)}, {"color-burn", u8(raster.Blend_Mode.Color_Burn)}, {"hard-light", u8(raster.Blend_Mode.Hard_Light)},
		{"soft-light", u8(raster.Blend_Mode.Soft_Light)}, {"difference", u8(raster.Blend_Mode.Difference)}, {"exclusion", u8(raster.Blend_Mode.Exclusion)},
		{"hue", u8(raster.Blend_Mode.Hue)}, {"saturation", u8(raster.Blend_Mode.Saturation)}, {"color", u8(raster.Blend_Mode.Color)},
		{"luminosity", u8(raster.Blend_Mode.Luminosity)}, {"plus-lighter", u8(raster.Blend_Mode.Plus_Lighter)},
	}},
	.Will_Change     = {name = "will-change", effect = .Ink},
	.Filter          = {name = "filter", effect = .Ink, flags = {.Animated}},
	.Backdrop_Filter = {name = "backdrop-filter", effect = .Ink, flags = {.Animated}},
	.Clip_Path       = {name = "clip-path", effect = .Ink, flags = {.Animated}},
	.Mask_Image      = {name = "mask-image", effect = .Ink},
	.Mask_Mode       = {name = "mask-mode"},
	.Mask_Repeat     = {name = "mask-repeat"},
	.Mask_Position   = {name = "mask-position", flags = {.Animated}},
	.Mask_Size       = {name = "mask-size", flags = {.Animated}},
	.Mask_Origin     = {name = "mask-origin"},
	.Mask_Clip       = {name = "mask-clip"},
	.Mask_Composite  = {name = "mask-composite"},
	.Direction       = {name = "direction", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {{"ltr", u8(Text_Direction.Ltr)}, {"rtl", u8(Text_Direction.Rtl)}}},
	.Word_Spacing    = {name = "word-spacing", effect = .Layout, flags = {.Inherited, .Animated}},
	.Tab_Size        = {name = "tab-size", effect = .Layout, flags = {.Inherited, .Animated}},
	.Text_Transform = {name = "text-transform", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"none", u8(Text_Transform.None)}, {"uppercase", u8(Text_Transform.Uppercase)}, {"lowercase", u8(Text_Transform.Lowercase)}, {"capitalize", u8(Text_Transform.Capitalize)},
	}},
	.Text_Indent = {name = "text-indent", effect = .Layout, flags = {.Inherited, .Animated}, parse = .Length, allows = {.Percent, .Negative}},
	.Word_Break = {name = "word-break", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"normal", u8(Word_Break.Normal)}, {"break-all", u8(Word_Break.Break_All)}, {"keep-all", u8(Word_Break.Keep_All)}, {"break-word", u8(Word_Break.Break_Word)},
	}},
	.Line_Clamp = {name = "line-clamp", effect = .Layout},
	.Text_Align_Last = {name = "text-align-last", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"auto", u8(Text_Align_Last.Auto)}, {"left", u8(Text_Align_Last.Left)}, {"start", u8(Text_Align_Last.Start)}, {"center", u8(Text_Align_Last.Center)},
		{"right", u8(Text_Align_Last.Right)}, {"end", u8(Text_Align_Last.End)}, {"justify", u8(Text_Align_Last.Justify)},
	}},
	.Font_Stretch            = {name = "font-stretch", effect = .Layout, flags = {.Inherited, .Animated}},
	.Font_Variant_Ligatures  = {name = "font-variant-ligatures", effect = .Layout, flags = {.Inherited}},
	.Font_Variant_Caps       = {name = "font-variant-caps", effect = .Layout, flags = {.Inherited}},
	.Font_Variant_East_Asian = {name = "font-variant-east-asian", effect = .Layout, flags = {.Inherited}},
	.Font_Variant_Position   = {name = "font-variant-position", effect = .Layout, flags = {.Inherited}},
	.Font_Feature_Settings   = {name = "font-feature-settings", effect = .Layout, flags = {.Inherited}},
	.Hyphens = {name = "hyphens", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {{"manual", u8(Hyphens.Manual)}, {"none", u8(Hyphens.None)}, {"auto", u8(Hyphens.Auto)}}},
	.Writing_Mode = {name = "writing-mode", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"horizontal-tb", u8(Writing_Mode.Horizontal_Tb)}, {"vertical-rl", u8(Writing_Mode.Vertical_Rl)}, {"vertical-lr", u8(Writing_Mode.Vertical_Lr)},
		{"sideways-rl", u8(Writing_Mode.Sideways_Rl)}, {"sideways-lr", u8(Writing_Mode.Sideways_Lr)},
	}},
	.Text_Orientation = {name = "text-orientation", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"mixed", u8(Text_Orientation.Mixed)}, {"upright", u8(Text_Orientation.Upright)}, {"sideways", u8(Text_Orientation.Sideways)},
	}},
	.Content           = {name = "content", flags = {.Reaching}},
	.Quotes            = {name = "quotes", flags = {.Inherited}},
	.Counter_Reset     = {name = "counter-reset", flags = {.Reaching}},
	.Counter_Increment = {name = "counter-increment", flags = {.Reaching}},
	.Counter_Set       = {name = "counter-set", flags = {.Reaching}},
	// imp/layoutfeat: logical properties; effect and parsing as the physical ones.
	.Inline_Size               = {name = "inline-size", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent, .Intrinsic}},
	.Block_Size                = {name = "block-size", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent, .Intrinsic}},
	.Min_Inline_Size           = {name = "min-inline-size", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent}},
	.Min_Block_Size            = {name = "min-block-size", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent}},
	.Max_Inline_Size           = {name = "max-inline-size", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.None, .Percent}},
	.Max_Block_Size            = {name = "max-block-size", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.None, .Percent}},
	.Margin_Block_Start        = {name = "margin-block-start", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Block_End          = {name = "margin-block-end", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Inline_Start       = {name = "margin-inline-start", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Inline_End         = {name = "margin-inline-end", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Padding_Block_Start       = {name = "padding-block-start", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Percent}},
	.Padding_Block_End         = {name = "padding-block-end", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Percent}},
	.Padding_Inline_Start      = {name = "padding-inline-start", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Percent}},
	.Padding_Inline_End        = {name = "padding-inline-end", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Percent}},
	.Inset_Block_Start         = {name = "inset-block-start", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Inset_Block_End           = {name = "inset-block-end", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Inset_Inline_Start        = {name = "inset-inline-start", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Inset_Inline_End          = {name = "inset-inline-end", effect = .Layout, flags = {.Logical}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Border_Block_Start_Width  = {name = "border-block-start-width", effect = .Layout, flags = {.Logical}, parse = .Line_Width},
	.Border_Block_End_Width    = {name = "border-block-end-width", effect = .Layout, flags = {.Logical}, parse = .Line_Width},
	.Border_Inline_Start_Width = {name = "border-inline-start-width", effect = .Layout, flags = {.Logical}, parse = .Line_Width},
	.Border_Inline_End_Width   = {name = "border-inline-end-width", effect = .Layout, flags = {.Logical}, parse = .Line_Width},
	.Border_Block_Start_Style  = {name = "border-block-start-style", flags = {.Logical}, parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Block_End_Style    = {name = "border-block-end-style", flags = {.Logical}, parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Inline_Start_Style = {name = "border-inline-start-style", flags = {.Logical}, parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Inline_End_Style   = {name = "border-inline-end-style", flags = {.Logical}, parse = .Keyword, options = BORDER_STYLE_OPTIONS},
	.Border_Block_Start_Color  = {name = "border-block-start-color", flags = {.Logical}, parse = .Color},
	.Border_Block_End_Color    = {name = "border-block-end-color", flags = {.Logical}, parse = .Color},
	.Border_Inline_Start_Color = {name = "border-inline-start-color", flags = {.Logical}, parse = .Color},
	.Border_Inline_End_Color   = {name = "border-inline-end-color", flags = {.Logical}, parse = .Color},
	// imp/fontfeat
	.Font_Variation_Settings = {name = "font-variation-settings", effect = .Layout, flags = {.Inherited, .Animated}},
	.Font_Optical_Sizing     = {name = "font-optical-sizing", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {{"auto", u8(Font_Optical.Auto)}, {"none", u8(Font_Optical.None)}}},
	// imp/csslayers: container queries (container.odin). Descendants'
	// @container rules read both.
	.Container_Type = {name = "container-type", effect = .Layout, flags = {.Reaching}, parse = .Keyword, options = {
		{"normal", u8(Container_Type.Normal)}, {"size", u8(Container_Type.Size)}, {"inline-size", u8(Container_Type.Inline_Size)},
	}},
	.Container_Name = {name = "container-name", flags = {.Reaching}},
	.Color_Scheme   = {name = "color-scheme", flags = {.Inherited}},
}

// Shorthands: each expands into its longhands at parse time (parse_shorthand).
@(private)
Shorthand :: enum u8 {
	Padding,
	Margin,
	Font,
	Font_Variant,
	Border,
	Border_Width,
	Border_Color,
	Border_Style,
	Border_Top,
	Border_Right,
	Border_Bottom,
	Border_Left,
	Border_Radius,
	Border_Image,
	Flex,
	Flex_Flow,
	Gap,
	Background,
	Mask,
	Outline,
	Overflow,
	Scrollbar_Color,
	Inset,
	Transition,
	Text_Decoration,
	Animation,
	Grid,
	Grid_Template,
	Grid_Row,
	Grid_Column,
	Grid_Area,
	Place_Items,
	Place_Self,
	Place_Content,
	// imp/layoutfeat: logical shorthands.
	Margin_Block,
	Margin_Inline,
	Padding_Block,
	Padding_Inline,
	Inset_Block,
	Inset_Inline,
	Border_Block,
	Border_Inline,
	Border_Block_Start,
	Border_Block_End,
	Border_Inline_Start,
	Border_Inline_End,
	Border_Block_Width,
	Border_Inline_Width,
	Border_Block_Style,
	Border_Inline_Style,
	Border_Block_Color,
	Border_Inline_Color,
	// imp/csslayers
	Container,
}

@(private)
Shorthand_Info :: struct {
	name:      string,
	longhands: []Prop, // what it sets: `inherit`, `initial`, transition-property; sides in CSS order
	parse:     Prop_Parse, // .Custom or .Grid
}

@(private)
SHORTHAND_INFO := [Shorthand]Shorthand_Info {
	.Padding      = {name = "padding", longhands = {.Padding_Top, .Padding_Right, .Padding_Bottom, .Padding_Left}},
	.Margin       = {name = "margin", longhands = {.Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left}},
	.Font         = {name = "font", longhands = {
		.Font_Style, .Font_Weight, .Font_Size, .Line_Height, .Font_Family, .Font_Stretch,
		.Font_Variant_Numeric, .Font_Variant_Ligatures, .Font_Variant_Caps, .Font_Variant_East_Asian, .Font_Variant_Position,
		.Font_Variation_Settings, .Font_Optical_Sizing,
	}},
	.Font_Variant = {name = "font-variant", longhands = {.Font_Variant_Ligatures, .Font_Variant_Caps, .Font_Variant_Numeric, .Font_Variant_East_Asian, .Font_Variant_Position}},
	.Border       = {name = "border", longhands = {
		.Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width,
		.Border_Top_Style, .Border_Right_Style, .Border_Bottom_Style, .Border_Left_Style,
		.Border_Top_Color, .Border_Right_Color, .Border_Bottom_Color, .Border_Left_Color,
		.Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat,
	}},
	.Border_Width    = {name = "border-width", longhands = {.Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width}},
	.Border_Color    = {name = "border-color", longhands = {.Border_Top_Color, .Border_Right_Color, .Border_Bottom_Color, .Border_Left_Color}},
	.Border_Style    = {name = "border-style", longhands = {.Border_Top_Style, .Border_Right_Style, .Border_Bottom_Style, .Border_Left_Style}},
	// Width, style, color (parse_border).
	.Border_Top      = {name = "border-top", longhands = {.Border_Top_Width, .Border_Top_Style, .Border_Top_Color}},
	.Border_Right    = {name = "border-right", longhands = {.Border_Right_Width, .Border_Right_Style, .Border_Right_Color}},
	.Border_Bottom   = {name = "border-bottom", longhands = {.Border_Bottom_Width, .Border_Bottom_Style, .Border_Bottom_Color}},
	.Border_Left     = {name = "border-left", longhands = {.Border_Left_Width, .Border_Left_Style, .Border_Left_Color}},
	.Border_Radius   = {name = "border-radius", longhands = {.Border_Top_Left_Radius, .Border_Top_Right_Radius, .Border_Bottom_Right_Radius, .Border_Bottom_Left_Radius}},
	.Border_Image    = {name = "border-image", longhands = {.Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat}},
	.Flex            = {name = "flex", longhands = {.Flex_Grow, .Flex_Shrink, .Flex_Basis}},
	.Flex_Flow       = {name = "flex-flow", longhands = {.Flex_Direction, .Flex_Wrap}},
	.Gap             = {name = "gap", longhands = {.Row_Gap, .Column_Gap}},
	.Background      = {name = "background", longhands = {.Background_Color, .Background_Image, .Background_Size, .Background_Position, .Background_Repeat, .Background_Origin, .Background_Clip, .Background_Attachment}},
	.Mask            = {name = "mask", longhands = {.Mask_Image, .Mask_Size, .Mask_Position, .Mask_Repeat, .Mask_Origin, .Mask_Clip, .Mask_Mode, .Mask_Composite}},
	.Outline         = {name = "outline", longhands = {.Outline_Width, .Outline_Style, .Outline_Color}},
	.Overflow        = {name = "overflow", longhands = {.Overflow_X, .Overflow_Y}},
	.Scrollbar_Color = {name = "scrollbar-color", longhands = {.Scrollbar_Thumb, .Scrollbar_Track}},
	.Inset           = {name = "inset", longhands = {.Top, .Right, .Bottom, .Left}},
	.Transition      = {name = "transition", longhands = {.Transition_Property, .Transition_Duration, .Transition_Timing_Function, .Transition_Delay}},
	.Text_Decoration = {name = "text-decoration", longhands = {.Text_Decoration_Line, .Text_Decoration_Style, .Text_Decoration_Color, .Text_Decoration_Thickness}},
	.Animation       = {name = "animation", longhands = {
		.Animation_Name, .Animation_Duration, .Animation_Timing_Function, .Animation_Delay,
		.Animation_Iteration_Count, .Animation_Direction, .Animation_Fill_Mode, .Animation_Play_State,
	}},
	.Grid            = {name = "grid", parse = .Grid, longhands = {.Grid_Template_Rows, .Grid_Template_Columns, .Grid_Template_Areas, .Grid_Auto_Rows, .Grid_Auto_Columns, .Grid_Auto_Flow}},
	.Grid_Template   = {name = "grid-template", parse = .Grid, longhands = {.Grid_Template_Rows, .Grid_Template_Columns, .Grid_Template_Areas}},
	.Grid_Row        = {name = "grid-row", parse = .Grid, longhands = {.Grid_Row_Start, .Grid_Row_End}},
	.Grid_Column     = {name = "grid-column", parse = .Grid, longhands = {.Grid_Column_Start, .Grid_Column_End}},
	.Grid_Area       = {name = "grid-area", parse = .Grid, longhands = {.Grid_Row_Start, .Grid_Column_Start, .Grid_Row_End, .Grid_Column_End}},
	// Align, then justify.
	.Place_Items     = {name = "place-items", longhands = {.Align_Items, .Justify_Items}},
	.Place_Self      = {name = "place-self", longhands = {.Align_Self, .Justify_Self}},
	.Place_Content   = {name = "place-content", longhands = {.Align_Content, .Justify_Content}},
	// imp/layoutfeat: logical shorthands, start then end (border-block and
	// -inline: widths, styles, colors; each side: width, style, color).
	.Margin_Block        = {name = "margin-block", longhands = {.Margin_Block_Start, .Margin_Block_End}},
	.Margin_Inline       = {name = "margin-inline", longhands = {.Margin_Inline_Start, .Margin_Inline_End}},
	.Padding_Block       = {name = "padding-block", longhands = {.Padding_Block_Start, .Padding_Block_End}},
	.Padding_Inline      = {name = "padding-inline", longhands = {.Padding_Inline_Start, .Padding_Inline_End}},
	.Inset_Block         = {name = "inset-block", longhands = {.Inset_Block_Start, .Inset_Block_End}},
	.Inset_Inline        = {name = "inset-inline", longhands = {.Inset_Inline_Start, .Inset_Inline_End}},
	.Border_Block        = {name = "border-block", longhands = {
		.Border_Block_Start_Width, .Border_Block_End_Width, .Border_Block_Start_Style, .Border_Block_End_Style, .Border_Block_Start_Color, .Border_Block_End_Color,
	}},
	.Border_Inline       = {name = "border-inline", longhands = {
		.Border_Inline_Start_Width, .Border_Inline_End_Width, .Border_Inline_Start_Style, .Border_Inline_End_Style, .Border_Inline_Start_Color, .Border_Inline_End_Color,
	}},
	.Border_Block_Start  = {name = "border-block-start", longhands = {.Border_Block_Start_Width, .Border_Block_Start_Style, .Border_Block_Start_Color}},
	.Border_Block_End    = {name = "border-block-end", longhands = {.Border_Block_End_Width, .Border_Block_End_Style, .Border_Block_End_Color}},
	.Border_Inline_Start = {name = "border-inline-start", longhands = {.Border_Inline_Start_Width, .Border_Inline_Start_Style, .Border_Inline_Start_Color}},
	.Border_Inline_End   = {name = "border-inline-end", longhands = {.Border_Inline_End_Width, .Border_Inline_End_Style, .Border_Inline_End_Color}},
	.Border_Block_Width  = {name = "border-block-width", longhands = {.Border_Block_Start_Width, .Border_Block_End_Width}},
	.Border_Inline_Width = {name = "border-inline-width", longhands = {.Border_Inline_Start_Width, .Border_Inline_End_Width}},
	.Border_Block_Style  = {name = "border-block-style", longhands = {.Border_Block_Start_Style, .Border_Block_End_Style}},
	.Border_Inline_Style = {name = "border-inline-style", longhands = {.Border_Inline_Start_Style, .Border_Inline_End_Style}},
	.Border_Block_Color  = {name = "border-block-color", longhands = {.Border_Block_Start_Color, .Border_Block_End_Color}},
	.Border_Inline_Color = {name = "border-inline-color", longhands = {.Border_Inline_Start_Color, .Border_Inline_End_Color}},
	// imp/csslayers: a name (or none), then `/` and a type.
	.Container       = {name = "container", longhands = {.Container_Name, .Container_Type}},
}

// Made from PROP_INFO once, before any UI runs (UIs on several threads read
// them): where a Style holds the inherited properties, as a mask of its
// words (`compute_style` copies them from the parent, `same_inherited`
// compares them); the animatable ones, which `transition_apply` goes through; the
// same as a set (keyframes test it); and what a running transition or
// animation reaches beyond its node when it moves (`tick_restyles`).
@(private)
INHERITED_WORDS: Style_Words
@(private)
Style_Words :: [size_of(Style) / 4]u32
@(private)
ANIMATABLE: []Prop
@(private)
INTERPOLATES: Prop_Set
@(private)
TICK_REACH: Prop_Set
@(private)
LOGICAL: Prop_Set
@(private)
animatable_props: [len(Prop)]Prop
@(private)
TRANSITION_ALL: [1]Prop_Set // `transition-property: all`

@(private, init)
prop_tables_init :: proc "contextless" () {
	context = runtime.default_context()
	n: int
	ones: Style
	for &w in (^Style_Words)(&ones) do w = ~u32(0)
	for info, p in PROP_INFO {
		if .Inherited in info.flags do copy_prop(nil, (^Style)(&INHERITED_WORDS), &ones, p) // (none is part of a pooled record)
		if p >= FIRST_LOGICAL && p <= LAST_LOGICAL do prop_incl(&LOGICAL, p)
		if .Animated in info.flags {
			animatable_props[n] = p
			n += 1
			prop_incl(&INTERPOLATES, p)
		}
		if info.flags & {.Inherited, .Reaching} != {} do prop_incl(&TICK_REACH, p)
	}
	ANIMATABLE = animatable_props[:n]
	TRANSITION_ALL = prop_all()
	for info, sh in SHORTHAND_INFO do name_entry(info.name)^ = u16(sh) + 1 + SHORTHAND_ENTRY
	for info, p in PROP_INFO do if e := name_entry(info.name); e^ == 0 do e^ = u16(p) + 1
}

// The properties by name (made in prop_tables_init): a hash table whose
// entries are a longhand + 1, or a shorthand + 1 + SHORTHAND_ENTRY; 0 is
// empty. A name both have (`scrollbar-color`) is the shorthand's.
@(private = "file")
NAMES: [1024]u16
@(private = "file")
SHORTHAND_ENTRY :: 1 << 15

// The entry of `name`, or the empty one where it would go.
@(private = "file")
name_entry :: proc "contextless" (name: string) -> ^u16 {
	h: u32 = 0x811c9dc5
	for b in transmute([]byte)name do h = (h ~ u32(b)) * 0x01000193
	for k := (h ~ h >> 15) % len(NAMES);; k = (k + 1) % len(NAMES) {
		e := &NAMES[k]
		if e^ == 0 do return e
		have := SHORTHAND_INFO[Shorthand(e^ - 1 - SHORTHAND_ENTRY)].name if e^ > SHORTHAND_ENTRY else PROP_INFO[Prop(e^ - 1)].name
		if have == name do return e
	}
}

// The shorthand named `name`.
@(private)
find_shorthand :: proc(name: string) -> (Shorthand, bool) {
	e := name_entry(name)^
	return Shorthand(e - 1 - SHORTHAND_ENTRY) if e > SHORTHAND_ENTRY else {}, e > SHORTHAND_ENTRY
}

// The longhand named `name`, when no shorthand is.
@(private)
find_longhand :: proc(name: string) -> (Prop, bool) {
	e := name_entry(name)^
	return Prop(e - 1) if e != 0 && e < SHORTHAND_ENTRY else {}, e != 0 && e < SHORTHAND_ENTRY
}

// Real CSS properties Gler does not implement yet; they get a clearer error than a typo.
@(private)
NOT_YET_SUPPORTED := [?]string {
	"vertical-align",
	"float", "clear", "columns", "list-style", "scroll-snap-type",
	"appearance",
}

// Longhands a property name sets, or nil if the name is unknown.
@(private)
longhands_of :: proc(name: string) -> []Prop {
	if sh, ok := find_shorthand(name); ok do return SHORTHAND_INFO[sh].longhands
	if p, ok := find_longhand(name); ok {
		out := make([]Prop, 1, context.temp_allocator)
		out[0] = p
		return out
	}
	return nil
}

@(private)
is_known_property :: proc(name: string) -> bool {
	return longhands_of(name) != nil
}

// Message for a property name that is not supported, with a suggestion for typos.
@(private)
unknown_property_message :: proc(name: string) -> string {
	for n in NOT_YET_SUPPORTED {
		if n == name do return fmt.tprintf("property '%s' is not supported yet", name)
	}
	if name == "text-wrap" || name == "text-wrap-mode" do return fmt.tprintf("property '%s' is not supported ('white-space: pre' does not wrap)", name)
	near := Nearest{to = name}
	for info in PROP_INFO do nearest_try(&near, info.name)
	for info in SHORTHAND_INFO do nearest_try(&near, info.name)
	return fmt.tprintf("unknown property '%s'%s", name, nearest_hint(near, ""))
}

// The name closest to one that was not found, for a message about a typo:
// `nearest_try` each name there is, then `nearest_hint`.
@(private)
Nearest :: struct {
	to:       string,
	best:     string, // "": none tried is close
	distance: int,
}

@(private)
nearest_try :: proc(n: ^Nearest, name: string) {
	far := max(2, len(n.to) / 3)
	if name == "" || abs(len(name) - len(n.to)) > far do return
	d := strings.levenshtein_distance(n.to, name, context.temp_allocator)
	// (Nothing in common is no typo.)
	if d > far || d >= max(len(name), len(n.to)) || n.best != "" && d >= n.distance do return
	n.best, n.distance = name, d
}

// ` (did you mean 'NAME'?)`, `mark` before the name (`#`); "" for none.
@(private)
nearest_hint :: proc(n: Nearest, mark: string) -> string {
	return fmt.tprintf(" (did you mean '%s%s'?)", mark, n.best) if n.best != "" else ""
}
