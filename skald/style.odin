package skald

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import css "css"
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
}

// --- Property table ---------------------------------------------------------
//
// Everything Skald knows about a longhand that is data rather than code, in
// one place (PROP_INFO): its name, whether it is inherited, animates or is
// read by other nodes' styles, what a change of it makes Skald redo, and how
// its value parses. The lists other stages iterate (INHERITED, ANIMATABLE)
// and the sets they test (INTERPOLATES, TICK_REACH) are made from it once,
// before any UI runs. What stays code is exhaustive on `Prop`, so the
// compiler names a property that lacks it: computing (`apply_value`),
// copying (`copy_prop`); the table itself is a complete enumerated array.
// `anim_get`/`anim_set` (transition.odin) cover the .Animated ones, and
// `same_layout`/`same_ink` (cascade.odin) compare the fields of the .Layout
// and .Ink ones; tests/style_test.odin (style_prop_table) checks both against
// the table, property by property.

// What a change of a property's computed value makes Skald redo, at the
// least: layout when `same_layout` (cascade.odin) sees it, the ink of its box
// and its ancestors when `same_ink` does, else a repaint. (`same_ink` reads
// some by what they decide: whether opacity is below 1, a z-index is given;
// `same_layout` reads transforms, filters and will-change for whether the box
// holds positioned descendants.) Generated content (`content`, counters,
// quotes) is rebuilt by generate_content, whatever this says.
Prop_Effect :: enum u8 {
	Paint,  // a repaint, or nothing to draw (cursor, pointer-events, transition-*)
	Ink,    // how far the box paints, whether it makes a stacking context or a layer
	Layout, // layout runs again
}

Prop_Flag :: enum u8 {
	Inherited, // a node's value starts as its parent's (compute_style, same_inherited)
	Animated,  // interpolates in transitions and animations (anim_get, anim_set)
	Reaching,  // other nodes' styles read it though it is not inherited (tick_restyles)
}
Prop_Flags :: bit_set[Prop_Flag; u8]

// How `parse_declaration` reads a property's value.
Prop_Parse :: enum u8 {
	Custom,     // a parser of its own (parse_longhand, parse_shorthand)
	Keyword,    // one of `options`
	Length,     // a length (px, em, rem, viewport units, `0`), and what `allows` adds
	Color,      // a color or currentcolor
	Line_Width, // a border or outline width: a length, thin, medium or thick
	Grid,       // parse_grid (grid.odin), on the raw tokens (line names use brackets)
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

// Every longhand (the parts of `scrollbar-color` have its name). A
// constant-initialized table: it is data in the binary, not code run at start.
PROP_INFO := [Prop]Prop_Info {
	.Display = {name = "display", effect = .Layout, flags = {.Reaching}, parse = .Keyword, options = {
		{"flex", u8(Display.Flex)}, {"inline-flex", u8(Display.Flex)}, {"grid", u8(Display.Grid)}, {"inline-grid", u8(Display.Grid)}, {"none", u8(Display.None)},
	}},
	.Flex_Direction = {name = "flex-direction", effect = .Layout, parse = .Keyword, options = {{"row", u8(Direction.Row)}, {"column", u8(Direction.Column)}}},
	.Width          = {name = "width", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Height         = {name = "height", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Min_Width      = {name = "min-width", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Min_Height     = {name = "min-height", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Max_Width      = {name = "max-width", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.None, .Percent}},
	.Max_Height     = {name = "max-height", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.None, .Percent}},
	.Flex_Grow      = {name = "flex-grow", effect = .Layout, flags = {.Animated}},
	.Flex_Shrink    = {name = "flex-shrink", effect = .Layout, flags = {.Animated}},
	.Flex_Basis     = {name = "flex-basis", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent}},
	.Padding_Top    = {name = "padding-top", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Padding_Right  = {name = "padding-right", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Padding_Bottom = {name = "padding-bottom", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Padding_Left   = {name = "padding-left", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Percent}},
	.Margin_Top     = {name = "margin-top", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Right   = {name = "margin-right", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Bottom  = {name = "margin-bottom", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Margin_Left    = {name = "margin-left", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Negative, .Percent, .Auto}},
	.Row_Gap        = {name = "row-gap", effect = .Layout, flags = {.Animated}, parse = .Length},
	.Column_Gap     = {name = "column-gap", effect = .Layout, flags = {.Animated}, parse = .Length},
	.Align_Items = {name = "align-items", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align.Stretch)}, {"self-start", u8(Align.Start)}, {"self-end", u8(Align.End)}, {"flex-start", u8(Align.Start)}, {"start", u8(Align.Start)},
		{"center", u8(Align.Center)}, {"flex-end", u8(Align.End)}, {"end", u8(Align.End)}, {"stretch", u8(Align.Stretch)},
	}},
	.Align_Self = {name = "align-self", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align.Stretch)}, {"self-start", u8(Align.Start)}, {"self-end", u8(Align.End)}, {"auto", u8(Align.Auto)}, {"flex-start", u8(Align.Start)},
		{"start", u8(Align.Start)}, {"center", u8(Align.Center)}, {"flex-end", u8(Align.End)}, {"end", u8(Align.End)}, {"stretch", u8(Align.Stretch)},
	}},
	.Justify_Content = {name = "justify-content", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Justify.Normal)}, {"stretch", u8(Justify.Stretch)}, {"left", u8(Justify.Start)}, {"right", u8(Justify.End)},
		{"flex-start", u8(Justify.Start)}, {"start", u8(Justify.Start)}, {"center", u8(Justify.Center)}, {"flex-end", u8(Justify.End)}, {"end", u8(Justify.End)},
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
		{"static", u8(Position.Static)}, {"relative", u8(Position.Relative)}, {"absolute", u8(Position.Absolute)}, {"fixed", u8(Position.Fixed)},
	}},
	.Top     = {name = "top", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Right   = {name = "right", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Bottom  = {name = "bottom", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Left    = {name = "left", effect = .Layout, flags = {.Animated}, parse = .Length, allows = {.Auto, .Percent, .Negative}},
	.Z_Index = {name = "z-index", effect = .Ink},
	.Object_Fit = {name = "object-fit", parse = .Keyword, options = {
		{"fill", u8(Object_Fit.Fill)}, {"contain", u8(Object_Fit.Contain)}, {"cover", u8(Object_Fit.Cover)}, {"none", u8(Object_Fit.None)}, {"scale-down", u8(Object_Fit.Scale_Down)},
	}},
	.Transition_Property        = {name = "transition-property"},
	.Transition_Duration        = {name = "transition-duration"},
	.Transition_Timing_Function = {name = "transition-timing-function"},
	.Transition_Delay           = {name = "transition-delay"},
	.Visibility = {name = "visibility", flags = {.Inherited}, parse = .Keyword, options = {
		{"visible", u8(Visibility.Visible)}, {"hidden", u8(Visibility.Hidden)}, {"collapse", u8(Visibility.Hidden)},
	}},
	.Box_Shadow    = {name = "box-shadow", effect = .Ink, flags = {.Animated}},
	.Text_Overflow = {name = "text-overflow", parse = .Keyword, options = {{"clip", u8(Text_Overflow.Clip)}, {"ellipsis", u8(Text_Overflow.Ellipsis)}}},
	.Flex_Wrap = {name = "flex-wrap", effect = .Layout, parse = .Keyword, options = {
		{"nowrap", u8(Flex_Wrap.No_Wrap)}, {"wrap", u8(Flex_Wrap.Wrap)}, {"wrap-reverse", u8(Flex_Wrap.Wrap_Reverse)},
	}},
	.Align_Content = {name = "align-content", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align_Content.Stretch)}, {"stretch", u8(Align_Content.Stretch)}, {"flex-start", u8(Align_Content.Start)}, {"start", u8(Align_Content.Start)},
		{"center", u8(Align_Content.Center)}, {"flex-end", u8(Align_Content.End)}, {"end", u8(Align_Content.End)},
		{"space-between", u8(Align_Content.Space_Between)}, {"space-around", u8(Align_Content.Space_Around)}, {"space-evenly", u8(Align_Content.Space_Evenly)},
	}},
	.Font_Style            = {name = "font-style", effect = .Layout, flags = {.Inherited}},
	.Font_Variant_Numeric  = {name = "font-variant-numeric", effect = .Layout, flags = {.Inherited}},
	.Letter_Spacing        = {name = "letter-spacing", effect = .Layout, flags = {.Inherited}},
	.Text_Decoration_Line  = {name = "text-decoration-line", flags = {.Reaching}},
	.Text_Decoration_Style = {name = "text-decoration-style", flags = {.Reaching}, parse = .Keyword, options = {
		{"solid", u8(Decoration_Style.Solid)}, {"double", u8(Decoration_Style.Double)}, {"dotted", u8(Decoration_Style.Dotted)},
		{"dashed", u8(Decoration_Style.Dashed)}, {"wavy", u8(Decoration_Style.Wavy)},
	}},
	.Text_Decoration_Color     = {name = "text-decoration-color", flags = {.Reaching}, parse = .Color},
	.Text_Decoration_Thickness = {name = "text-decoration-thickness", flags = {.Reaching}},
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
	.Background_Image          = {name = "background-image"},
	.Background_Size           = {name = "background-size"},
	.Background_Position       = {name = "background-position"},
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
	// Left and right as start and end.
	.Justify_Items = {name = "justify-items", effect = .Layout, parse = .Keyword, options = {
		{"normal", u8(Align.Stretch)}, {"legacy", u8(Align.Stretch)}, {"stretch", u8(Align.Stretch)}, {"start", u8(Align.Start)},
		{"self-start", u8(Align.Start)}, {"flex-start", u8(Align.Start)}, {"left", u8(Align.Start)}, {"center", u8(Align.Center)},
		{"end", u8(Align.End)}, {"self-end", u8(Align.End)}, {"flex-end", u8(Align.End)}, {"right", u8(Align.End)},
	}},
	.Justify_Self = {name = "justify-self", effect = .Layout, parse = .Keyword, options = {
		{"auto", u8(Align.Auto)}, {"normal", u8(Align.Stretch)}, {"stretch", u8(Align.Stretch)}, {"start", u8(Align.Start)},
		{"self-start", u8(Align.Start)}, {"flex-start", u8(Align.Start)}, {"left", u8(Align.Start)}, {"center", u8(Align.Center)},
		{"end", u8(Align.End)}, {"self-end", u8(Align.End)}, {"flex-end", u8(Align.End)}, {"right", u8(Align.End)},
	}},
	.Box_Sizing = {name = "box-sizing", effect = .Layout, parse = .Keyword, options = {{"border-box", u8(Box_Sizing.Border_Box)}, {"content-box", u8(Box_Sizing.Content_Box)}}},
	.Order           = {name = "order", effect = .Layout},
	.Aspect_Ratio    = {name = "aspect-ratio", effect = .Layout},
	.Object_Position = {name = "object-position"},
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
	.Scroll_Behavior     = {name = "scroll-behavior", parse = .Keyword, options = {{"auto", u8(Scroll_Behavior.Auto)}, {"smooth", u8(Scroll_Behavior.Smooth)}}},
	.Border_Image_Source = {name = "border-image-source", effect = .Ink},
	.Border_Image_Slice  = {name = "border-image-slice"},
	.Border_Image_Width  = {name = "border-image-width"},
	.Border_Image_Outset = {name = "border-image-outset", effect = .Ink},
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
	.Clip_Path       = {name = "clip-path", effect = .Ink},
	.Mask_Image      = {name = "mask-image", effect = .Ink},
	.Mask_Mode       = {name = "mask-mode"},
	.Mask_Repeat     = {name = "mask-repeat"},
	.Mask_Position   = {name = "mask-position"},
	.Mask_Size       = {name = "mask-size"},
	.Mask_Origin     = {name = "mask-origin"},
	.Mask_Clip       = {name = "mask-clip"},
	.Mask_Composite  = {name = "mask-composite"},
	.Direction       = {name = "direction", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {{"ltr", u8(Text_Direction.Ltr)}, {"rtl", u8(Text_Direction.Rtl)}}},
	.Word_Spacing    = {name = "word-spacing", effect = .Layout, flags = {.Inherited}},
	.Tab_Size        = {name = "tab-size", effect = .Layout, flags = {.Inherited}},
	.Text_Transform = {name = "text-transform", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"none", u8(Text_Transform.None)}, {"uppercase", u8(Text_Transform.Uppercase)}, {"lowercase", u8(Text_Transform.Lowercase)}, {"capitalize", u8(Text_Transform.Capitalize)},
	}},
	.Text_Indent = {name = "text-indent", effect = .Layout, flags = {.Inherited}, parse = .Length, allows = {.Percent, .Negative}},
	.Word_Break = {name = "word-break", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"normal", u8(Word_Break.Normal)}, {"break-all", u8(Word_Break.Break_All)}, {"keep-all", u8(Word_Break.Keep_All)}, {"break-word", u8(Word_Break.Break_Word)},
	}},
	.Line_Clamp = {name = "line-clamp", effect = .Layout},
	.Text_Align_Last = {name = "text-align-last", effect = .Layout, flags = {.Inherited}, parse = .Keyword, options = {
		{"auto", u8(Text_Align_Last.Auto)}, {"left", u8(Text_Align_Last.Left)}, {"start", u8(Text_Align_Last.Start)}, {"center", u8(Text_Align_Last.Center)},
		{"right", u8(Text_Align_Last.Right)}, {"end", u8(Text_Align_Last.End)}, {"justify", u8(Text_Align_Last.Justify)},
	}},
	.Font_Stretch            = {name = "font-stretch", effect = .Layout, flags = {.Inherited}},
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
}

// Shorthands: each expands into its longhands at parse time (parse_shorthand).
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
}

Shorthand_Info :: struct {
	name:      string,
	longhands: []Prop, // what it sets: `inherit`, `initial`, transition-property; sides in CSS order
	parse:     Prop_Parse, // .Custom or .Grid
}

SHORTHAND_INFO := [Shorthand]Shorthand_Info {
	.Padding      = {name = "padding", longhands = {.Padding_Top, .Padding_Right, .Padding_Bottom, .Padding_Left}},
	.Margin       = {name = "margin", longhands = {.Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left}},
	.Font         = {name = "font", longhands = {
		.Font_Style, .Font_Weight, .Font_Size, .Line_Height, .Font_Family, .Font_Stretch,
		.Font_Variant_Numeric, .Font_Variant_Ligatures, .Font_Variant_Caps, .Font_Variant_East_Asian, .Font_Variant_Position,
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
}

// Made from PROP_INFO once, before any UI runs (UIs on several threads read
// them): the inherited properties, which `compute_style` copies from the
// parent; the animatable ones, which `transition_apply` goes through; the
// same as a set (keyframes test it); and what a running transition or
// animation reaches beyond its node when it moves (`tick_restyles`).
@(private)
INHERITED: []Prop
@(private)
ANIMATABLE: []Prop
@(private)
INTERPOLATES: Prop_Set
@(private)
TICK_REACH: Prop_Set
@(private)
prop_lists: [2][len(Prop)]Prop

@(private, init)
prop_tables_init :: proc "contextless" () {
	n: [2]int
	for info, p in PROP_INFO {
		if .Inherited in info.flags {
			prop_lists[0][n[0]] = p
			n[0] += 1
		}
		if .Animated in info.flags {
			prop_lists[1][n[1]] = p
			n[1] += 1
			prop_incl(&INTERPOLATES, p)
		}
		if info.flags & {.Inherited, .Reaching} != {} do prop_incl(&TICK_REACH, p)
	}
	INHERITED, ANIMATABLE = prop_lists[0][:n[0]], prop_lists[1][:n[1]]
}

// The shorthand named `name`.
@(private)
find_shorthand :: proc(name: string) -> (Shorthand, bool) {
	for info, sh in SHORTHAND_INFO do if info.name == name do return sh, true
	return {}, false
}

// The longhand named `name` (shorthands first: `scrollbar-color` is one).
@(private)
find_longhand :: proc(name: string) -> (Prop, bool) {
	for info, p in PROP_INFO do if info.name == name do return p, true
	return {}, false
}

// Real CSS properties Skald does not implement yet; they get a clearer error than a typo.
@(private)
NOT_YET_SUPPORTED := [?]string {
	"vertical-align",
	"float", "clear", "columns", "list-style", "scroll-snap-type",
	"appearance",
}

// `auto | <ratio> | auto && <ratio>`, a ratio being `w [/ h]` (h defaults
// to 1; a zero side makes it auto). The value: 0 for auto, the ratio, or
// minus it with auto.
@(private)
parse_aspect_ratio :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	EXPECTED :: "'aspect-ratio' takes auto, a ratio (width / height) or both"
	auto, have_ratio := false, false
	ratio: f32
	for k := 0; k < len(comps); k += 1 {
		c := comps[k]
		if c.tok.kind == .Ident && c.tok.text == "auto" && !auto {
			auto = true
			continue
		}
		if c.tok.kind != .Number || have_ratio do return EXPECTED
		w, h := c.tok.num, f64(1)
		if k + 1 < len(comps) && comps[k + 1].tok.kind == .Delim && comps[k + 1].tok.text == "/" {
			if k + 2 >= len(comps) || comps[k + 2].tok.kind != .Number do return EXPECTED
			h = comps[k + 2].tok.num
			k += 2
		}
		if w < 0 || h < 0 do return "a ratio in 'aspect-ratio' cannot be negative"
		// Sides past the largest length count as it (1e40 / 1e40 is 1, not
		// infinity over infinity); the ratio stays between 1/MAX and MAX.
		if w > 0 && h > 0 do ratio = f32(clamp(min(w, MAX_LENGTH) / min(h, MAX_LENGTH), 1.0 / MAX_LENGTH, MAX_LENGTH))
		have_ratio = true
	}
	if !auto && !have_ratio do return EXPECTED
	append(out, Prop_Value{.Aspect_Ratio, -ratio if auto else ratio})
	return ""
}

Keyword :: distinct u8
Global :: enum u8 {
	Inherit,
	Initial,
}

// `currentcolor` for color properties.
CURRENT_COLOR :: Keyword(255)
// `normal` for line-height.
NORMAL :: Keyword(0)

Border_Style :: enum u8 {
	None,
	Hidden,
	Solid,
	Dotted,
	Dashed,
	Double,
	Groove,
	Ridge,
	Inset,
	Outset,
}

// The line a border (or outline) style draws; none and hidden draw nothing.
@(private)
line_style :: proc(b: Border_Style) -> raster.Line_Style {
	#partial switch b {
	case .Dotted: return .Dotted
	case .Dashed: return .Dashed
	case .Double: return .Double
	case .Groove: return .Groove
	case .Ridge:  return .Ridge
	case .Inset:  return .Inset
	case .Outset: return .Outset
	}
	return .Solid
}

// A compiled declaration value. The large ones are held by pointer, into
// the allocator of the values list they were parsed into (a sheet's arena,
// the var() parse store), so a value stays a few words.
Value :: union {
	Length,
	f32,
	Color,
	Keyword,
	Global,
	Anim_Ref, // transition-* lists
	^Shadow_Specs,
	^Transform_List, // transform
	Length_Pair,    // translate, scale (numbers as Px), transform-origin
	Bg_Ref,         // background-* lists
	Cursor_Value,   // cursor with url() images
	Grid_Ref,       // grid-template-*, grid-auto-* lists, grid-template-areas
	Grid_Line,      // grid-row/column-start/end
	^Object_Position, // object-position
	^Border_Image_Sides, // border-image-slice, -width, -outset
	^Filter_Specs,       // filter, backdrop-filter
	Clip_Ref,           // clip-path
	Feature_Ref,        // font-feature-settings
	Content_Ref,        // content
	Counter_Ref,        // counter-reset, counter-increment, counter-set
	Quotes_Ref,         // quotes
}

Object_Position :: distinct [2]Bg_Offset

// `v` in a new value of `out`'s allocator, for a large Value variant.
@(private)
value_ptr :: proc(out: ^[dynamic]Prop_Value, v: $T) -> ^T {
	p := new(T, out.allocator)
	p^ = v
	return p
}

// `values` with their large variants copied too, in `allocator`
// (`free_values` frees them).
@(private)
clone_values :: proc(values: []Prop_Value, allocator: mem.Allocator) -> []Prop_Value {
	out := make([]Prop_Value, len(values), allocator)
	for pv, k in values {
		out[k] = pv
		v := &out[k].value
		#partial switch x in pv.value {
		case ^Shadow_Specs:       v^ = new_clone(x^, allocator)
		case ^Transform_List:     v^ = new_clone(x^, allocator)
		case ^Object_Position:    v^ = new_clone(x^, allocator)
		case ^Border_Image_Sides: v^ = new_clone(x^, allocator)
		case ^Filter_Specs:       v^ = new_clone(x^, allocator)
		}
	}
	return out
}

@(private)
free_values :: proc(values: []Prop_Value, allocator: mem.Allocator) {
	for pv in values {
		#partial switch x in pv.value {
		case ^Shadow_Specs:       free(x, allocator)
		case ^Transform_List:     free(x, allocator)
		case ^Object_Position:    free(x, allocator)
		case ^Border_Image_Sides: free(x, allocator)
		case ^Filter_Specs:       free(x, allocator)
		}
	}
	delete(values, allocator)
}

// A box-shadow list as written: lengths still in their units.
Shadow_Specs :: struct {
	items: [MAX_SHADOWS]Shadow_Spec,
	count: u8,
}

Shadow_Spec :: struct {
	lengths: [4]Length, // x, y, blur, spread
	color:   Color,
	current: bool, // no color given: currentcolor
	inset:   bool,
}

Prop_Value :: struct {
	prop:  Prop,
	value: Value,
}

@(private)
Component :: struct {
	tok:  css.Token,
	args: []css.Token, // contents of a function, without the closing ')'
	at:   int,         // the index of its first token in the tokens it was split from
}

@(private)
Keyword_Option :: struct {
	name:  string,
	value: u8,
}

@(private)
WHITE_SPACE_OPTIONS := []Keyword_Option{{"pre-wrap", u8(White_Space.Pre_Wrap)}, {"pre", u8(White_Space.Pre)}}
@(private)
CURSOR_OPTIONS := []Keyword_Option {
	{"auto", u8(Cursor.Auto)},
	{"default", u8(Cursor.Default)},
	{"none", u8(Cursor.None)},
	{"context-menu", u8(Cursor.Context_Menu)},
	{"help", u8(Cursor.Help)},
	{"pointer", u8(Cursor.Pointer)},
	{"progress", u8(Cursor.Progress)},
	{"wait", u8(Cursor.Wait)},
	{"cell", u8(Cursor.Cell)},
	{"crosshair", u8(Cursor.Crosshair)},
	{"text", u8(Cursor.Text)},
	{"vertical-text", u8(Cursor.Vertical_Text)},
	{"alias", u8(Cursor.Alias)},
	{"copy", u8(Cursor.Copy)},
	{"move", u8(Cursor.Move)},
	{"no-drop", u8(Cursor.No_Drop)},
	{"not-allowed", u8(Cursor.Not_Allowed)},
	{"grab", u8(Cursor.Grab)},
	{"grabbing", u8(Cursor.Grabbing)},
	{"all-scroll", u8(Cursor.All_Scroll)},
	{"col-resize", u8(Cursor.Col_Resize)},
	{"row-resize", u8(Cursor.Row_Resize)},
	{"n-resize", u8(Cursor.N_Resize)},
	{"e-resize", u8(Cursor.E_Resize)},
	{"s-resize", u8(Cursor.S_Resize)},
	{"w-resize", u8(Cursor.W_Resize)},
	{"ne-resize", u8(Cursor.Ne_Resize)},
	{"nw-resize", u8(Cursor.Nw_Resize)},
	{"se-resize", u8(Cursor.Se_Resize)},
	{"sw-resize", u8(Cursor.Sw_Resize)},
	{"ew-resize", u8(Cursor.Ew_Resize)},
	{"ns-resize", u8(Cursor.Ns_Resize)},
	{"nesw-resize", u8(Cursor.Nesw_Resize)},
	{"nwse-resize", u8(Cursor.Nwse_Resize)},
	{"zoom-in", u8(Cursor.Zoom_In)},
	{"zoom-out", u8(Cursor.Zoom_Out)},
}

@(private)
Named_Color :: struct {
	name:  string,
	color: Color,
}

@(private)
NAMED_COLORS := []Named_Color {
	{"transparent", {0, 0, 0, 0}},
	{"aliceblue", {240, 248, 255, 255}},
	{"antiquewhite", {250, 235, 215, 255}},
	{"aqua", {0, 255, 255, 255}},
	{"aquamarine", {127, 255, 212, 255}},
	{"azure", {240, 255, 255, 255}},
	{"beige", {245, 245, 220, 255}},
	{"bisque", {255, 228, 196, 255}},
	{"black", {0, 0, 0, 255}},
	{"blanchedalmond", {255, 235, 205, 255}},
	{"blue", {0, 0, 255, 255}},
	{"blueviolet", {138, 43, 226, 255}},
	{"brown", {165, 42, 42, 255}},
	{"burlywood", {222, 184, 135, 255}},
	{"cadetblue", {95, 158, 160, 255}},
	{"chartreuse", {127, 255, 0, 255}},
	{"chocolate", {210, 105, 30, 255}},
	{"coral", {255, 127, 80, 255}},
	{"cornflowerblue", {100, 149, 237, 255}},
	{"cornsilk", {255, 248, 220, 255}},
	{"crimson", {220, 20, 60, 255}},
	{"cyan", {0, 255, 255, 255}},
	{"darkblue", {0, 0, 139, 255}},
	{"darkcyan", {0, 139, 139, 255}},
	{"darkgoldenrod", {184, 134, 11, 255}},
	{"darkgray", {169, 169, 169, 255}},
	{"darkgreen", {0, 100, 0, 255}},
	{"darkgrey", {169, 169, 169, 255}},
	{"darkkhaki", {189, 183, 107, 255}},
	{"darkmagenta", {139, 0, 139, 255}},
	{"darkolivegreen", {85, 107, 47, 255}},
	{"darkorange", {255, 140, 0, 255}},
	{"darkorchid", {153, 50, 204, 255}},
	{"darkred", {139, 0, 0, 255}},
	{"darksalmon", {233, 150, 122, 255}},
	{"darkseagreen", {143, 188, 143, 255}},
	{"darkslateblue", {72, 61, 139, 255}},
	{"darkslategray", {47, 79, 79, 255}},
	{"darkslategrey", {47, 79, 79, 255}},
	{"darkturquoise", {0, 206, 209, 255}},
	{"darkviolet", {148, 0, 211, 255}},
	{"deeppink", {255, 20, 147, 255}},
	{"deepskyblue", {0, 191, 255, 255}},
	{"dimgray", {105, 105, 105, 255}},
	{"dimgrey", {105, 105, 105, 255}},
	{"dodgerblue", {30, 144, 255, 255}},
	{"firebrick", {178, 34, 34, 255}},
	{"floralwhite", {255, 250, 240, 255}},
	{"forestgreen", {34, 139, 34, 255}},
	{"fuchsia", {255, 0, 255, 255}},
	{"gainsboro", {220, 220, 220, 255}},
	{"ghostwhite", {248, 248, 255, 255}},
	{"gold", {255, 215, 0, 255}},
	{"goldenrod", {218, 165, 32, 255}},
	{"gray", {128, 128, 128, 255}},
	{"green", {0, 128, 0, 255}},
	{"greenyellow", {173, 255, 47, 255}},
	{"grey", {128, 128, 128, 255}},
	{"honeydew", {240, 255, 240, 255}},
	{"hotpink", {255, 105, 180, 255}},
	{"indianred", {205, 92, 92, 255}},
	{"indigo", {75, 0, 130, 255}},
	{"ivory", {255, 255, 240, 255}},
	{"khaki", {240, 230, 140, 255}},
	{"lavender", {230, 230, 250, 255}},
	{"lavenderblush", {255, 240, 245, 255}},
	{"lawngreen", {124, 252, 0, 255}},
	{"lemonchiffon", {255, 250, 205, 255}},
	{"lightblue", {173, 216, 230, 255}},
	{"lightcoral", {240, 128, 128, 255}},
	{"lightcyan", {224, 255, 255, 255}},
	{"lightgoldenrodyellow", {250, 250, 210, 255}},
	{"lightgray", {211, 211, 211, 255}},
	{"lightgreen", {144, 238, 144, 255}},
	{"lightgrey", {211, 211, 211, 255}},
	{"lightpink", {255, 182, 193, 255}},
	{"lightsalmon", {255, 160, 122, 255}},
	{"lightseagreen", {32, 178, 170, 255}},
	{"lightskyblue", {135, 206, 250, 255}},
	{"lightslategray", {119, 136, 153, 255}},
	{"lightslategrey", {119, 136, 153, 255}},
	{"lightsteelblue", {176, 196, 222, 255}},
	{"lightyellow", {255, 255, 224, 255}},
	{"lime", {0, 255, 0, 255}},
	{"limegreen", {50, 205, 50, 255}},
	{"linen", {250, 240, 230, 255}},
	{"magenta", {255, 0, 255, 255}},
	{"maroon", {128, 0, 0, 255}},
	{"mediumaquamarine", {102, 205, 170, 255}},
	{"mediumblue", {0, 0, 205, 255}},
	{"mediumorchid", {186, 85, 211, 255}},
	{"mediumpurple", {147, 112, 219, 255}},
	{"mediumseagreen", {60, 179, 113, 255}},
	{"mediumslateblue", {123, 104, 238, 255}},
	{"mediumspringgreen", {0, 250, 154, 255}},
	{"mediumturquoise", {72, 209, 204, 255}},
	{"mediumvioletred", {199, 21, 133, 255}},
	{"midnightblue", {25, 25, 112, 255}},
	{"mintcream", {245, 255, 250, 255}},
	{"mistyrose", {255, 228, 225, 255}},
	{"moccasin", {255, 228, 181, 255}},
	{"navajowhite", {255, 222, 173, 255}},
	{"navy", {0, 0, 128, 255}},
	{"oldlace", {253, 245, 230, 255}},
	{"olive", {128, 128, 0, 255}},
	{"olivedrab", {107, 142, 35, 255}},
	{"orange", {255, 165, 0, 255}},
	{"orangered", {255, 69, 0, 255}},
	{"orchid", {218, 112, 214, 255}},
	{"palegoldenrod", {238, 232, 170, 255}},
	{"palegreen", {152, 251, 152, 255}},
	{"paleturquoise", {175, 238, 238, 255}},
	{"palevioletred", {219, 112, 147, 255}},
	{"papayawhip", {255, 239, 213, 255}},
	{"peachpuff", {255, 218, 185, 255}},
	{"peru", {205, 133, 63, 255}},
	{"pink", {255, 192, 203, 255}},
	{"plum", {221, 160, 221, 255}},
	{"powderblue", {176, 224, 230, 255}},
	{"purple", {128, 0, 128, 255}},
	{"rebeccapurple", {102, 51, 153, 255}},
	{"red", {255, 0, 0, 255}},
	{"rosybrown", {188, 143, 143, 255}},
	{"royalblue", {65, 105, 225, 255}},
	{"saddlebrown", {139, 69, 19, 255}},
	{"salmon", {250, 128, 114, 255}},
	{"sandybrown", {244, 164, 96, 255}},
	{"seagreen", {46, 139, 87, 255}},
	{"seashell", {255, 245, 238, 255}},
	{"sienna", {160, 82, 45, 255}},
	{"silver", {192, 192, 192, 255}},
	{"skyblue", {135, 206, 235, 255}},
	{"slateblue", {106, 90, 205, 255}},
	{"slategray", {112, 128, 144, 255}},
	{"slategrey", {112, 128, 144, 255}},
	{"snow", {255, 250, 250, 255}},
	{"springgreen", {0, 255, 127, 255}},
	{"steelblue", {70, 130, 180, 255}},
	{"tan", {210, 180, 140, 255}},
	{"teal", {0, 128, 128, 255}},
	{"thistle", {216, 191, 216, 255}},
	{"tomato", {255, 99, 71, 255}},
	{"turquoise", {64, 224, 208, 255}},
	{"violet", {238, 130, 238, 255}},
	{"wheat", {245, 222, 179, 255}},
	{"white", {255, 255, 255, 255}},
	{"whitesmoke", {245, 245, 245, 255}},
	{"yellow", {255, 255, 0, 255}},
	{"yellowgreen", {154, 205, 50, 255}},
}

@(private)
Length_Allow :: enum u8 {
	Auto,
	None,
	Percent,
	Negative,
}
@(private)
Length_Allows :: bit_set[Length_Allow; u8]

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
	best, best_dist := "", max(int)
	consider :: proc(name, candidate: string, best: ^string, best_dist: ^int) {
		d := strings.levenshtein_distance(name, candidate, context.temp_allocator)
		if d < best_dist^ {
			best^ = candidate
			best_dist^ = d
		}
	}
	for info in PROP_INFO do consider(name, info.name, &best, &best_dist)
	for info in SHORTHAND_INFO do consider(name, info.name, &best, &best_dist)
	if best_dist <= max(2, len(name) / 3) do return fmt.tprintf("unknown property '%s' (did you mean '%s'?)", name, best)
	return fmt.tprintf("unknown property '%s'", name)
}

// Parses one declaration into longhands appended to `out`. Returns an error
// message (temp-allocated) or "" on success. `ui` resolves font families.
@(private, optimization_mode = "favor_size")
parse_declaration :: proc(ui: ^UI, name: string, toks: []css.Token, out: ^[dynamic]Prop_Value) -> string {
	sh, shorthand := find_shorthand(name)
	p, longhand := Prop{}, false
	if !shorthand do p, longhand = find_longhand(name)
	if !shorthand && !longhand do return unknown_property_message(name)
	if (SHORTHAND_INFO[sh].parse if shorthand else PROP_INFO[p].parse) == .Grid do return parse_grid(ui, name, toks, out) // line names use [brackets]

	comps, cerr := split_components(toks)
	if cerr != "" do return cerr
	if len(comps) == 0 do return fmt.tprintf("empty value for '%s'", name)

	if len(comps) == 1 && comps[0].tok.kind == .Ident && (comps[0].tok.text == "inherit" || comps[0].tok.text == "initial") {
		g := Global.Inherit if comps[0].tok.text == "inherit" else Global.Initial
		if shorthand {
			for q in SHORTHAND_INFO[sh].longhands do append(out, Prop_Value{q, g})
		} else {
			append(out, Prop_Value{p, g})
		}
		return ""
	}
	if shorthand do return parse_shorthand(ui, sh, name, toks, comps, out)

	info := &PROP_INFO[p]
	if info.parse == .Custom do return parse_longhand(ui, p, name, toks, comps, out)
	if len(comps) != 1 do return fmt.tprintf("'%s' takes a single value", name)
	v: Value
	err: string
	switch info.parse {
	case .Keyword:       v, err = parse_keyword(comps[0], name, info.options)
	case .Length:        v, err = parse_length(comps[0], name, info.allows)
	case .Color:         v, err = parse_color(comps[0])
	case .Line_Width:    v, err = parse_line_width(comps[0], name)
	case .Custom, .Grid: unreachable()
	}
	if err != "" do return err
	append(out, Prop_Value{p, v})
	return ""
}

// A shorthand's value, into its longhands (SHORTHAND_INFO).
@(private, optimization_mode = "favor_size")
parse_shorthand :: proc(ui: ^UI, sh: Shorthand, name: string, toks: []css.Token, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	longhands := SHORTHAND_INFO[sh].longhands
	switch sh {
	case .Padding:
		return parse_sides(comps, name, {.Percent}, longhands, out)
	case .Margin:
		return parse_sides(comps, name, {.Negative, .Percent, .Auto}, longhands, out)
	case .Border_Width:
		return parse_sides(comps, name, {}, longhands, out)
	case .Inset:
		return parse_sides(comps, name, {.Auto, .Percent, .Negative}, longhands, out)
	case .Border_Radius:
		return parse_radius(comps, out)
	case .Border_Color:
		if len(comps) > 4 do return "'border-color' takes one to four colors"
		vals: [4]Value
		for c, k in comps {
			v, err := parse_color(c)
			if err != "" do return err
			vals[k] = v
		}
		expand_sides(&vals, len(comps))
		for p, k in longhands do append(out, Prop_Value{p, vals[k]})
		return ""
	case .Border_Style:
		if len(comps) > 4 do return "'border-style' takes one to four styles"
		vals: [4]Value
		for c, k in comps {
			v, err := parse_keyword(c, name, PROP_INFO[.Border_Top_Style].options)
			if err != "" do return err
			vals[k] = v
		}
		expand_sides(&vals, len(comps))
		for p, k in longhands do append(out, Prop_Value{p, vals[k]})
		return ""
	case .Border_Top, .Border_Right, .Border_Bottom, .Border_Left, .Outline:
		return parse_border(comps, name, longhands[:1], longhands[1:2], longhands[2:3], out)
	case .Border:
		if err := parse_border(comps, name, longhands[:4], longhands[4:8], longhands[8:12], out); err != "" do return err
		// The border shorthand resets border-image too (CSS).
		append(out, Prop_Value{.Border_Image_Source, Bg_Ref(0)}, Prop_Value{.Border_Image_Slice, value_ptr(out, BI_SLICE_INITIAL)}, Prop_Value{.Border_Image_Width, value_ptr(out, BI_WIDTH_INITIAL)},
			Prop_Value{.Border_Image_Outset, value_ptr(out, BI_OUTSET_INITIAL)}, Prop_Value{.Border_Image_Repeat, Keyword(0)})
		return ""
	case .Gap:
		if len(comps) > 2 do return fmt.tprintf("'gap' takes one or two lengths")
		row, err := parse_length(comps[0], name, {})
		if err != "" do return err
		column := row
		if len(comps) == 2 {
			column, err = parse_length(comps[1], name, {})
			if err != "" do return err
		}
		append(out, Prop_Value{.Row_Gap, row}, Prop_Value{.Column_Gap, column})
		return ""
	case .Border_Image:
		return parse_border_image(ui, name, comps, out)
	case .Flex:
		return parse_flex(comps, out)
	case .Font:
		return parse_font(ui, toks, comps, out)
	case .Font_Variant:
		return parse_font_variant(name, comps, out)
	case .Text_Decoration:
		return parse_text_decoration(comps, out)
	case .Flex_Flow:
		// A direction and a wrap, either order, either optional.
		if len(comps) > 2 do return "'flex-flow' takes a direction and a wrap"
		dir: Value = Keyword(Direction.Row)
		wrap: Value = Keyword(Flex_Wrap.No_Wrap)
		have_dir, have_wrap := false, false
		for c in comps {
			if v, err := parse_keyword(c, name, PROP_INFO[.Flex_Direction].options); err == "" && !have_dir {
				dir, have_dir = v, true
				continue
			}
			v, err := parse_keyword(c, name, PROP_INFO[.Flex_Wrap].options)
			if err != "" || have_wrap do return fmt.tprintf("invalid value %s for 'flex-flow' (expected a direction and a wrap)", css.token_string(c.tok))
			wrap, have_wrap = v, true
		}
		append(out, Prop_Value{.Flex_Direction, dir}, Prop_Value{.Flex_Wrap, wrap})
		return ""
	case .Overflow:
		if len(comps) > 2 do return "'overflow' takes one or two values (x then y)"
		options := PROP_INFO[.Overflow_X].options
		x, err := parse_keyword(comps[0], name, options)
		if err != "" do return err
		y := x
		if len(comps) == 2 {
			y, err = parse_keyword(comps[1], name, options)
			if err != "" do return err
		}
		append(out, Prop_Value{.Overflow_X, x}, Prop_Value{.Overflow_Y, y})
		return ""
	case .Scrollbar_Color:
		// `auto`, or the thumb color then the track color.
		if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "auto" {
			append(out, Prop_Value{.Scrollbar_Thumb, Color{}}, Prop_Value{.Scrollbar_Track, Color{}})
			return ""
		}
		if len(comps) != 2 do return "'scrollbar-color' takes auto or two colors (thumb, then track)"
		thumb, err := parse_color(comps[0])
		if err != "" do return err
		track: Value
		track, err = parse_color(comps[1])
		if err != "" do return err
		append(out, Prop_Value{.Scrollbar_Thumb, thumb}, Prop_Value{.Scrollbar_Track, track})
		return ""
	case .Background:
		return parse_background(ui, name, comps, out)
	case .Mask:
		return parse_mask(ui, name, comps, out)
	case .Transition:
		return parse_transition(ui, name, comps, out)
	case .Animation:
		return parse_animation(ui, name, comps, out)
	case .Place_Items, .Place_Self, .Place_Content:
		// Align, then justify: one value sets both.
		if len(comps) > 2 do return fmt.tprintf("'%s' takes one or two values", name)
		for p, k in longhands {
			v, err := parse_keyword(comps[min(k, len(comps) - 1)], name, PROP_INFO[p].options)
			if err != "" do return err
			append(out, Prop_Value{p, v})
		}
		return ""
	case .Grid, .Grid_Template, .Grid_Row, .Grid_Column, .Grid_Area:
		unreachable() // parse_grid, on the tokens before they are split
	}
	return ""
}

// A longhand that has a parser of its own (PROP_INFO's .Custom).
@(private, optimization_mode = "favor_size")
parse_longhand :: proc(ui: ^UI, p: Prop, name: string, toks: []css.Token, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	// Lists, url()s and values of several parts.
	#partial switch p {
	case .Box_Shadow, .Text_Shadow:
		return parse_shadows(name, comps, out)
	case .Animation_Name, .Animation_Duration, .Animation_Timing_Function, .Animation_Delay,
	     .Animation_Iteration_Count, .Animation_Direction, .Animation_Fill_Mode, .Animation_Play_State:
		return parse_animation(ui, name, comps, out)
	case .Transition_Property, .Transition_Duration, .Transition_Timing_Function, .Transition_Delay:
		return parse_transition(ui, name, comps, out)
	case .Border_Top_Left_Radius, .Border_Top_Right_Radius, .Border_Bottom_Right_Radius, .Border_Bottom_Left_Radius:
		return parse_corner_radius(comps, name, out)
	case .Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat:
		return parse_border_image(ui, name, comps, out)
	case .Aspect_Ratio:
		return parse_aspect_ratio(comps, out)
	case .Object_Position:
		pos, err := parse_bg_position(comps, name)
		if err != "" do return err
		append(out, Prop_Value{.Object_Position, value_ptr(out, Object_Position(pos))})
		return ""
	case .Font_Style:
		return parse_font_style(comps, out)
	case .Font_Variant_Numeric:
		return parse_font_variant_numeric(comps, out)
	case .Font_Variant_Ligatures, .Font_Variant_Caps, .Font_Variant_East_Asian, .Font_Variant_Position:
		return parse_font_variant(name, comps, out)
	case .Content:
		return parse_content(ui, comps, out)
	case .Quotes:
		return parse_quotes(ui, comps, out)
	case .Counter_Reset:
		return parse_counters(ui, .Counter_Reset, name, comps, 0, out)
	case .Counter_Increment:
		return parse_counters(ui, .Counter_Increment, name, comps, 1, out)
	case .Counter_Set:
		return parse_counters(ui, .Counter_Set, name, comps, 0, out)
	case .Font_Feature_Settings:
		return parse_font_feature_settings(ui, comps, out)
	case .Text_Decoration_Line:
		return parse_decoration_line(comps, out)
	case .Transform:
		return parse_transform(comps, out)
	case .Translate:
		return parse_translate_prop(comps, out)
	case .Rotate:
		return parse_rotate_prop(comps, out)
	case .Scale:
		return parse_scale_prop(comps, out)
	case .Transform_Origin:
		return parse_transform_origin(comps, out)
	case .Background_Image, .Background_Size, .Background_Position, .Background_Repeat, .Background_Origin, .Background_Clip, .Background_Attachment:
		return parse_background(ui, name, comps, out)
	case .Cursor:
		return parse_cursor(ui, comps, out)
	case .Will_Change:
		return parse_will_change(comps, out)
	case .Clip_Path:
		return parse_clip_path(ui, comps, out)
	case .Mask_Image, .Mask_Mode, .Mask_Repeat, .Mask_Position, .Mask_Size, .Mask_Origin, .Mask_Clip, .Mask_Composite:
		return parse_mask(ui, name, comps, out)
	case .Filter, .Backdrop_Filter:
		return parse_filters(name, comps, out)
	case .Font_Family: // a comma-separated list: several components
		return parse_font_family(ui, toks, out)
	}

	// The others take a single value.
	if len(comps) != 1 do return fmt.tprintf("'%s' takes a single value", name)
	c := comps[0]
	v: Value
	err: string
	#partial switch p {
	case .Order:
		if c.tok.kind != .Number || !is_integer(c.tok.num, -1e6, 1e6) do return fmt.tprintf("invalid value %s for 'order' (an integer)", css.token_string(c.tok))
		v = f32(c.tok.num)
	case .Font_Stretch:
		stretch: f32
		stretch, err = parse_font_stretch(c, name)
		v = stretch
	case .Word_Spacing, .Letter_Spacing:
		if c.tok.kind == .Ident && c.tok.text == "normal" {
			v = Length{0, .Px}
		} else {
			v, err = parse_length(c, name, {.Negative})
		}
	case .Tab_Size: // a number of spaces, or a length
		if c.tok.kind == .Number {
			if c.tok.num < 0 do return "'tab-size' must not be negative"
			v = Length{clamp_length(f32(c.tok.num)), .Auto}
		} else {
			v, err = parse_length(c, name, {})
		}
	case .Line_Clamp:
		if c.tok.kind == .Ident && c.tok.text == "none" {
			v = f32(0)
		} else if c.tok.kind != .Number || !is_integer(c.tok.num, 1, 1e6) {
			return fmt.tprintf("invalid value %s for 'line-clamp' (none or a positive integer)", css.token_string(c.tok))
		} else {
			v = f32(c.tok.num)
		}
	case .Text_Decoration_Thickness:
		v, err = parse_thickness(c, name)
	case .Z_Index:
		if c.tok.kind == .Ident && c.tok.text == "auto" {
			v = Keyword(0) // auto: anything but a number
		} else if c.tok.kind == .Number && is_integer(c.tok.num, f64(min(i32)), f64(max(i32))) {
			v = f32(c.tok.num)
		} else {
			err = fmt.tprintf("'z-index' takes auto or an integer, got '%s'", css.token_string(c.tok))
		}
	case .White_Space:
		v, err = parse_keyword(c, name, WHITE_SPACE_OPTIONS)
		if err != "" && c.tok.kind == .Ident {
			switch c.tok.text {
			case "normal", "nowrap", "pre-line", "break-spaces":
				err = fmt.tprintf("'white-space: %s' is not supported: Skald shows text as written (no collapsing); use pre-wrap (wraps, the default) or pre (no wrapping)", c.tok.text)
			}
		}
	case .Flex_Grow, .Flex_Shrink:
		v, err = parse_number(c, name, 0, max(f32))
	case .Opacity:
		if c.tok.kind == .Percentage {
			v = clamp(f32(c.tok.num) / 100, 0, 1)
		} else {
			n: f32
			n, err = parse_number(c, name, min(f32), max(f32))
			v = clamp(n, 0, 1)
		}
	case .Caret_Color:
		if c.tok.kind == .Ident && c.tok.text == "auto" {
			v = CURRENT_COLOR
		} else {
			v, err = parse_color(c)
		}
	case .Font_Weight:
		if c.tok.kind == .Ident {
			switch c.tok.text {
			case "normal": v = f32(400)
			case "bold":   v = f32(700)
			case:          err = fmt.tprintf("invalid value '%s' for 'font-weight' (expected normal, bold or 1-1000)", c.tok.text)
			}
		} else {
			v, err = parse_number(c, name, 1, 1000)
		}
	case .Line_Height:
		if c.tok.kind == .Ident && c.tok.text == "normal" {
			v = NORMAL
		} else if c.tok.kind == .Number {
			v, err = parse_number(c, name, 0, max(f32))
		} else {
			v, err = parse_length(c, name, {.Percent})
		}
	case:
		panic(fmt.tprintf("skald: '%s' is parsed by its own parser (PROP_INFO) but parse_longhand has none", name))
	}
	if err != "" do return err
	append(out, Prop_Value{p, v})
	return ""
}

@(private)
RADIUS_PROPS :: [4]Prop{.Border_Top_Left_Radius, .Border_Top_Right_Radius, .Border_Bottom_Right_Radius, .Border_Bottom_Left_Radius}
@(private)
BORDER_COLOR_PROPS :: [4]Prop{.Border_Top_Color, .Border_Right_Color, .Border_Bottom_Color, .Border_Left_Color}

// Fills the sides (or corners) 1-3 values leave out, the CSS way.
@(private)
expand_sides :: proc(vals: ^[4]$T, n: int) {
	switch n {
	case 1: vals[1], vals[2], vals[3] = vals[0], vals[0], vals[0]
	case 2: vals[2], vals[3] = vals[0], vals[1]
	case 3: vals[3] = vals[1]
	}
}

// `border-radius: x{1,4} [/ y{1,4}]`: lengths or percentages per corner
// (top-left, top-right, bottom-right, bottom-left); y defaults to x.
@(private)
parse_radius :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	slash := len(comps)
	for c, k in comps do if c.tok.kind == .Delim && c.tok.text == "/" {
		slash = k
		break
	}
	xs, ys := comps[:slash], comps[min(slash + 1, len(comps)):]
	if len(xs) == 0 || len(xs) > 4 || (slash < len(comps) && (len(ys) == 0 || len(ys) > 4)) do return "'border-radius' takes one to four radii, then optionally '/' and one to four vertical radii"
	x, y: [4]Length
	for c, k in xs {
		l, err := parse_length(c, "border-radius", {.Percent})
		if err != "" do return err
		x[k] = l
	}
	expand_sides(&x, len(xs))
	y = x
	if slash < len(comps) {
		for c, k in ys {
			l, err := parse_length(c, "border-radius", {.Percent})
			if err != "" do return err
			y[k] = l
		}
		expand_sides(&y, len(ys))
	}
	for p, k in RADIUS_PROPS do append(out, Prop_Value{p, Length_Pair{x[k], y[k]}})
	return ""
}

// A corner's `x [y]` radii.
@(private)
parse_corner_radius :: proc(comps: []Component, name: string, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 0 || len(comps) > 2 do return fmt.tprintf("'%s' takes one or two radii", name)
	x, err := parse_length(comps[0], name, {.Percent})
	if err != "" do return err
	y := x
	if len(comps) == 2 {
		y, err = parse_length(comps[1], name, {.Percent})
		if err != "" do return err
	}
	p: Prop
	switch name {
	case "border-top-left-radius":     p = .Border_Top_Left_Radius
	case "border-top-right-radius":    p = .Border_Top_Right_Radius
	case "border-bottom-right-radius": p = .Border_Bottom_Right_Radius
	case:                              p = .Border_Bottom_Left_Radius
	}
	append(out, Prop_Value{p, Length_Pair{x, y}})
	return ""
}

// 1-4 values expanded the CSS way: all; vertical horizontal; top horizontal bottom; top right bottom left.
@(private)
parse_sides :: proc(comps: []Component, name: string, allow: Length_Allows, props: []Prop, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) > 4 do return fmt.tprintf("'%s' takes one to four values", name)
	vals: [4]Length
	for c, i in comps {
		if name == "border-width" && c.tok.kind == .Ident {
			switch c.tok.text {
			case "thin":   vals[i] = {1, .Px}; continue
			case "medium": vals[i] = {3, .Px}; continue
			case "thick":  vals[i] = {5, .Px}; continue
			}
		}
		l, err := parse_length(c, name, allow)
		if err != "" do return err
		vals[i] = l
	}
	switch len(comps) {
	case 1: vals[1], vals[2], vals[3] = vals[0], vals[0], vals[0]
	case 2: vals[2], vals[3] = vals[0], vals[1]
	case 3: vals[3] = vals[1]
	}
	for p, i in props do append(out, Prop_Value{p, vals[i]})
	return ""
}

@(private)
parse_flex :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	grow, shrink: f32 = 1, 1
	basis := Length{0, .Px}
	if len(comps) == 1 && comps[0].tok.kind == .Ident {
		switch comps[0].tok.text {
		case "none": grow, shrink, basis = 0, 0, {}
		case "auto": basis = {}
		case:        return fmt.tprintf("invalid value '%s' for 'flex'", comps[0].tok.text)
		}
	} else {
		if len(comps) > 3 do return "'flex' takes at most three values"
		numbers := 0
		have_basis := false
		prev_number := false
		for c in comps {
			is_number := c.tok.kind == .Number && numbers < 2 && (numbers == 0 || prev_number)
			prev_number = is_number
			if is_number {
				n, err := parse_number(c, "flex", 0, max(f32))
				if err != "" do return err
				if numbers == 0 {
					grow = n
				} else {
					shrink = n
				}
				numbers += 1
				continue
			}
			if have_basis do return "'flex' takes a single basis"
			l, err := parse_length(c, "flex", {.Auto, .Percent})
			if err != "" do return err
			basis = l
			have_basis = true
		}
	}
	append(out, Prop_Value{.Flex_Grow, grow}, Prop_Value{.Flex_Shrink, shrink}, Prop_Value{.Flex_Basis, basis})
	return ""
}

// `box-shadow`: `none`, or comma-separated shadows, each `[inset] x y
// [blur [spread]] [color]` (color and inset anywhere; at most MAX_SHADOWS).
// `text-shadow`: the same without inset and spread.
@(private)
parse_shadows :: proc(name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	prop := Prop.Text_Shadow if name == "text-shadow" else Prop.Box_Shadow
	max_lengths := 3 if prop == .Text_Shadow else 4
	specs: Shadow_Specs
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{prop, value_ptr(out, specs)})
		return ""
	}
	start := 0
	for k := 0; k <= len(comps); k += 1 {
		if k < len(comps) && comps[k].tok.kind != .Comma do continue
		group := comps[start:k]
		start = k + 1
		if len(group) == 0 do return fmt.tprintf("empty shadow in '%s'", name)
		if int(specs.count) == MAX_SHADOWS do return fmt.tprintf("'%s' takes at most %d shadows", name, MAX_SHADOWS)
		sp := Shadow_Spec{current = true}
		lengths := 0
		have_color := false
		lengths_ended := false // a color followed a length: no more lengths
		for c in group {
			if c.tok.kind == .Ident && c.tok.text == "inset" {
				if prop == .Text_Shadow do return "'text-shadow' has no 'inset'"
				if sp.inset do return "'inset' twice in one shadow"
				sp.inset = true
				continue
			}
			if c.tok.kind == .Dimension || c.tok.kind == .Number {
				if lengths_ended do return "the lengths of a shadow must be contiguous (no color between them)"
				if lengths == max_lengths {
					if prop == .Text_Shadow do return "a text shadow takes at most three lengths (x y blur)"
					return "a shadow takes at most four lengths (x y blur spread)"
				}
				l, err := parse_length(c, name, {.Negative})
				if err != "" do return err
				if lengths == 2 && l.value < 0 do return fmt.tprintf("negative blur in '%s'", name)
				sp.lengths[lengths] = l
				lengths += 1
				continue
			}
			if have_color do return "a shadow takes a single color"
			col, err := parse_color(c)
			if err != "" do return err
			if rgba, is_color := col.(Color); is_color {
				sp.color, sp.current = rgba, false
			}
			have_color = true
			if lengths > 0 do lengths_ended = true
		}
		if lengths < 2 do return "a shadow needs an x and a y offset"
		specs.items[specs.count] = sp
		specs.count += 1
	}
	append(out, Prop_Value{prop, value_ptr(out, specs)})
	return ""
}

// A style's box-shadow or text-shadow list.
@(private)
shadow_ref :: proc(s: ^Style, p: Prop) -> ^Shadow_Ref {
	return &s.text_shadows if p == .Text_Shadow else &s.shadows
}

// `will-change` bits: a property named there can make a stacking context, or
// a containing block for positioned descendants (CSS asks for both now).
@(private)
WILL_CHANGE_CONTEXT :: 1
@(private)
WILL_CHANGE_BLOCK :: 2

// `will-change`: `auto`, or comma-separated property names (any ident;
// unknown ones do nothing).
@(private)
parse_will_change :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "auto" {
		append(out, Prop_Value{.Will_Change, Keyword(0)})
		return ""
	}
	bits: u8
	want := true // a name comes next
	for c in comps {
		if c.tok.kind == .Comma {
			if want do return "empty entry in 'will-change'"
			want = true
			continue
		}
		if c.tok.kind != .Ident || !want do return fmt.tprintf("invalid value %s for 'will-change' (expected property names)", css.token_string(c.tok))
		want = false
		switch c.tok.text {
		case "auto", "none", "all", "will-change":
			return fmt.tprintf("'%s' cannot be listed in 'will-change'", c.tok.text)
		case "transform", "translate", "rotate", "scale", "perspective", "filter", "backdrop-filter":
			bits |= WILL_CHANGE_CONTEXT | WILL_CHANGE_BLOCK
		case "opacity", "isolation", "mix-blend-mode", "clip-path", "mask", "z-index", "position":
			bits |= WILL_CHANGE_CONTEXT
		}
	}
	if want do return "empty entry in 'will-change'"
	append(out, Prop_Value{.Will_Change, Keyword(bits)})
	return ""
}

// `border` and `outline`: width, style and color in any order (the styles
// the style longhands take).
@(private)
parse_border :: proc(comps: []Component, name: string, width_props, style_props, color_props: []Prop, out: ^[dynamic]Prop_Value) -> string {
	styles := PROP_INFO[style_props[0]].options
	width := Length{3, .Px} // medium
	style := Border_Style.None
	color: Value = CURRENT_COLOR
	have_width, have_style, have_color := false, false, false
	for c in comps {
		if c.tok.kind == .Ident {
			found := false
			for o in styles {
				if o.name == c.tok.text {
					if have_style do return fmt.tprintf("'%s' takes a single style", name)
					style = Border_Style(o.value)
					have_style, found = true, true
				}
			}
			if found do continue
			switch c.tok.text {
			case "thin", "medium", "thick":
				if have_width do return fmt.tprintf("'%s' takes a single width", name)
				switch c.tok.text {
				case "thin":   width = {1, .Px}
				case "medium": width = {3, .Px}
				case "thick":  width = {5, .Px}
				}
				have_width = true
				continue
			}
		}
		if c.tok.kind == .Dimension || c.tok.kind == .Number {
			if have_width do return fmt.tprintf("'%s' takes a single width (per-side widths: use 'border-width')", name)
			l, err := parse_length(c, name, {})
			if err != "" do return err
			width = l
			have_width = true
			continue
		}
		if have_color do return fmt.tprintf("'%s' takes a single color", name)
		col, err := parse_color(c)
		if err != "" do return err
		color = col
		have_color = true
	}
	for p in width_props do append(out, Prop_Value{p, width})
	for p in style_props do append(out, Prop_Value{p, Keyword(style)})
	for p in color_props do append(out, Prop_Value{p, color})
	return ""
}

@(private)
parse_font_family :: proc(ui: ^UI, toks: []css.Token, out: ^[dynamic]Prop_Value) -> string {
	// Comma-separated list of strings or space-separated identifier runs.
	names := make([dynamic]string, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for t in toks {
		#partial switch t.kind {
		case .Comma:
			append(&names, strings.trim_space(strings.to_string(b)))
			b = strings.builder_make(context.temp_allocator)
		case .String, .Ident:
			if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
			strings.write_string(&b, t.text)
		case .Whitespace:
		case:
			return fmt.tprintf("unexpected %s in 'font-family'", css.token_string(t))
		}
	}
	append(&names, strings.trim_space(strings.to_string(b)))
	// The available families, in order, as one font list (the first draws,
	// the others are fallbacks).
	list: Font_List
	for n in names {
		id, ok := font_family_index(ui, n)
		if !ok || int(list.count) == MAX_FONT_LIST do continue
		dup := false
		for k in 0 ..< int(list.count) do dup ||= int(list.ids[k]) == id
		if dup do continue
		list.ids[list.count] = u16(id)
		list.count += 1
	}
	if list.count == 0 do return fmt.tprintf("no available font in '%s' (available: %s)", strings.join(names[:], ", ", context.temp_allocator), font_family_list(ui))
	append(out, Prop_Value{.Font_Family, Keyword(font_list_ref(ui, list))})
	return ""
}

@(private)
split_components :: proc(toks: []css.Token) -> ([]Component, string) {
	out := make([dynamic]Component, context.temp_allocator)
	i := 0
	for i < len(toks) {
		t := toks[i]
		#partial switch t.kind {
		case .Whitespace:
			i += 1
			continue
		case .Function:
			depth := 1
			j := i + 1
			for j < len(toks) && depth > 0 {
				#partial switch toks[j].kind {
				case .Function, .Open_Paren: depth += 1
				case .Close_Paren:           depth -= 1
				}
				if depth > 0 do j += 1
			}
			if j >= len(toks) do return nil, fmt.tprintf("unclosed '%s('", t.text)
			append(&out, Component{tok = t, args = toks[i + 1:j], at = i})
			i = j + 1
			continue
		case .Open_Paren, .Open_Bracket, .Open_Brace, .Close_Paren, .Close_Bracket, .Semicolon, .Colon:
			return nil, fmt.tprintf("unexpected %s in value", css.token_string(t))
		}
		append(&out, Component{tok = t, at = i})
		i += 1
	}
	return out[:], ""
}

@(private)
parse_keyword :: proc(c: Component, name: string, options: []Keyword_Option) -> (Value, string) {
	if c.tok.kind == .Ident {
		for o in options do if o.name == c.tok.text do return Keyword(o.value), ""
	}
	b := strings.builder_make(context.temp_allocator)
	for o, i in options {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, o.name)
	}
	return nil, fmt.tprintf("invalid value %s for '%s' (expected one of: %s)", css.token_string(c.tok), name, strings.to_string(b))
}

// The largest magnitude a length or number takes, in px for lengths: 2^25 - 1,
// what Chromium's layout units saturate at. Bigger values (and the infinity a
// long digit string parses to) are clamped to it, as browsers do, so layout
// and painting only see finite sizes.
MAX_LENGTH :: 33554431

// The largest font size, in px (Blink's limit): bigger sizes compute to it.
MAX_FONT_SIZE :: 10000

// `x` limited to ±MAX_LENGTH (NaN becomes 0).
@(private)
clamp_length :: #force_inline proc(x: f32) -> f32 {
	if x != x do return 0
	return clamp(x, -MAX_LENGTH, MAX_LENGTH)
}

// Whether `n` is a whole number in [lo, hi]: checked before any integer cast,
// which is undefined (and traps on the web) for NaN and out of range values.
@(private)
is_integer :: #force_inline proc(n, lo, hi: f64) -> bool {
	return n >= lo && n <= hi && n == math.floor(n)
}

// `n` em at font size `fs`, in px.
@(private)
em_px :: #force_inline proc(n, fs: f32) -> f32 {
	return clamp_length(n * fs)
}

// A border or outline width: a length (not negative), or thin (1px), medium
// (3px) or thick (5px).
@(private)
parse_line_width :: proc(c: Component, name: string) -> (Length, string) {
	if c.tok.kind == .Ident {
		switch c.tok.text {
		case "thin":   return {1, .Px}, ""
		case "medium": return {3, .Px}, ""
		case "thick":  return {5, .Px}, ""
		}
	}
	return parse_length(c, name, {})
}

@(private)
parse_number :: proc(c: Component, name: string, lo, hi: f32) -> (f32, string) {
	if c.tok.kind != .Number do return 0, fmt.tprintf("invalid value %s for '%s' (expected a number)", css.token_string(c.tok), name)
	n := clamp_length(f32(c.tok.num))
	if n < lo || n > hi do return 0, fmt.tprintf("value %v for '%s' is out of range [%v, %v]", n, name, lo, hi)
	return n, ""
}

@(private)
parse_length :: proc(c: Component, name: string, allow: Length_Allows) -> (Length, string) {
	t := c.tok
	l: Length
	#partial switch t.kind {
	case .Dimension:
		switch t.unit {
		case "px":   l = {clamp_length(f32(t.num)), .Px}
		case "em":   l = {clamp_length(f32(t.num)), .Em}
		case "rem":  l = {clamp_length(f32(t.num)), .Rem}
		case "vw":   l = {clamp_length(f32(t.num)), .Vw}
		case "vh":   l = {clamp_length(f32(t.num)), .Vh}
		case "vmin": l = {clamp_length(f32(t.num)), .Vmin}
		case "vmax": l = {clamp_length(f32(t.num)), .Vmax}
		case:        return {}, fmt.tprintf("unsupported unit '%s' in '%s' (use px, em, rem, vw, vh, vmin, vmax or %%)", t.unit, name)
		}
	case .Number:
		if t.num != 0 do return {}, fmt.tprintf("missing unit in '%s' (did you mean '%vpx'?)", name, t.num)
		l = {0, .Px}
	case .Percentage:
		if .Percent not_in allow do return {}, fmt.tprintf("percentages are not supported in '%s'", name)
		l = {clamp_length(f32(t.num)), .Percent}
	case .Ident:
		if t.text == "auto" && .Auto in allow do return {}, ""
		if t.text == "none" && .None in allow do return {}, ""
		return {}, fmt.tprintf("invalid value '%s' for '%s'", t.text, name)
	case:
		return {}, fmt.tprintf("invalid value %s for '%s' (expected a length)", css.token_string(t), name)
	}
	if l.value < 0 && .Negative not_in allow do return {}, fmt.tprintf("negative value in '%s'", name)
	return l, ""
}

@(private)
parse_color :: proc(c: Component) -> (Value, string) {
	t := c.tok
	#partial switch t.kind {
	case .Hash:
		hex := t.text
		digits: [8]u8
		if len(hex) != 3 && len(hex) != 4 && len(hex) != 6 && len(hex) != 8 {
			return nil, fmt.tprintf("invalid color '#%s' (expected 3, 4, 6 or 8 hex digits)", hex)
		}
		for ch, i in transmute([]u8)hex {
			switch ch {
			case '0' ..= '9': digits[i] = ch - '0'
			case 'a' ..= 'f': digits[i] = ch - 'a' + 10
			case 'A' ..= 'F': digits[i] = ch - 'A' + 10
			case:             return nil, fmt.tprintf("invalid color '#%s'", hex)
			}
		}
		col := Color{0, 0, 0, 255}
		switch len(hex) {
		case 3, 4:
			for i in 0 ..< len(hex) do col[i] = digits[i] * 17
		case 6, 8:
			for i in 0 ..< len(hex) / 2 do col[i] = digits[2 * i] * 16 + digits[2 * i + 1]
		}
		return col, ""
	case .Ident:
		if strings.equal_fold(t.text, "currentcolor") do return CURRENT_COLOR, ""
		for n in NAMED_COLORS do if strings.equal_fold(n.name, t.text) do return n.color, ""
		return nil, fmt.tprintf("unknown color '%s'", t.text)
	case .Function:
		return parse_color_function(c)
	}
	return nil, fmt.tprintf("invalid color %s", css.token_string(t))
}

@(private)
initial_style :: proc(kind: Kind) -> Style {
	return Style {
		direction    = .Row if kind == .Row || kind == .Tab_List else .Column,
		flex_shrink  = 1,
		align_items  = .Stretch,
		justify_items = .Stretch,
		align_self   = .Auto,
		color        = {0, 0, 0, 255},
		opacity      = 1,
		font_weight  = 400,
		font_size    = 16,
		tab_size     = {8, .Auto},
		font_stretch = 100,
		accent_color = {47, 111, 237, 89}, // 35% blue: readable selection on light and dark
		outline_width = 3,                 // medium
		// The pooled values (transform, border-image sizes, object-position)
		// are their initial records at index 0.
	}
}

// What `rem` and viewport units resolve against while styles are computed.
@(private)
Unit_Base :: struct {
	root_font:     f32,    // rem: the root's font size (the initial 16px for its own font-size)
	viewport:      [2]f32, // vw, vh: the window
	used_viewport: bool,   // some value used vw/vh/vmin/vmax: a resize restyles
}

// `l` with rem and viewport units turned into px; em and % stay.
@(private)
resolve_units :: proc(l: Length, u: ^Unit_Base) -> Length {
	#partial switch l.unit {
	case .Rem:
		return {em_px(l.value, u.root_font), .Px}
	case .Vw, .Vh, .Vmin, .Vmax:
		u.used_viewport = true
		v := u.viewport
		base := v.x
		#partial switch l.unit {
		case .Vh:   base = v.y
		case .Vmin: base = min(v.x, v.y)
		case .Vmax: base = max(v.x, v.y)
		}
		return {clamp_length(l.value * base / 100), .Px}
	}
	return l
}

// Computes a node's style from its specified values (nil = not set). The
// values stay as they are: rem and viewport units resolve on a copy. It
// starts from the parent's values of the inherited properties (INHERITED,
// from PROP_INFO); what else reads the parent's style (`inherit`, text
// decorations) is here and in `apply_value`, and the animation tick
// (`tick_restyles`) relies on that being all.
@(private)
compute_style :: proc(ui: ^UI, kind: Kind, specified: ^[Prop]^Value, parent: ^Style) -> Style {
	s := initial_style(kind)
	if parent != nil do for p in INHERITED do copy_prop(ui, &s, parent, p)
	initial := initial_style(kind)

	// font-size first (em units depend on it), then color (currentcolor depends on it).
	if v := specified[.Font_Size]; v != nil do apply_specified(ui, &s, .Font_Size, v, parent, &initial)
	// The root's own font-size takes rem as the initial size; its other
	// properties (and every other node) take it as the root's font size.
	if kind == .Root && parent == nil do ui.units.root_font = s.font_size
	if v := specified[.Color]; v != nil do apply_specified(ui, &s, .Color, v, parent, &initial)
	for v, prop in specified^ {
		if v == nil || prop == .Font_Size || prop == .Color do continue
		apply_specified(ui, &s, prop, v, parent, &initial)
	}
	for p, k in BORDER_COLOR_PROPS do if specified[p] == nil do s.border_colors[k] = s.color
	if specified[.Caret_Color] == nil do s.caret_color = s.color
	if specified[.Outline_Color] == nil do s.outline_color = s.color
	if specified[.Text_Decoration_Color] == nil do s.decoration.color = s.color
	// Which of them are currentcolor (unset, `currentcolor`, `initial`):
	// they follow an animated `color` (current_colors_follow).
	s.current_colors = {}
	is_current :: proc(v: ^Value) -> bool {
		if v == nil do return true
		if k, ok := v^.(Keyword); ok do return k == CURRENT_COLOR
		if g, ok := v^.(Global); ok do return g == .Initial
		return false
	}
	for p, k in BORDER_COLOR_PROPS do if is_current(specified[p]) do s.current_colors += {Current_Color(k)}
	if is_current(specified[.Caret_Color]) do s.current_colors += {.Caret}
	if is_current(specified[.Outline_Color]) do s.current_colors += {.Outline}
	if is_current(specified[.Text_Decoration_Color]) do s.current_colors += {.Decoration}
	decorations_in_effect(ui, &s, parent)
	// An inherited currentcolor shadow takes this element's color (CSS keeps
	// currentcolor in the computed value).
	if s.text_shadows != 0 {
		l := ui.pools.shadows.items[s.text_shadows]
		recolored := false
		for &sh in l.items[:l.count] do if sh.current && sh.color != s.color {
			sh.color = s.color
			recolored = true
		}
		if recolored do s.text_shadows = intern_shadows(ui, l)
	}
	for st, k in s.border_styles do if st == .None || st == .Hidden do s.border_width[k] = 0
	if s.outline_style == .None do s.outline_width = 0
	// CSS: visible next to a non-visible axis computes to auto.
	for axis in 0 ..< 2 {
		if s.overflow[axis] == .Visible && s.overflow[1 - axis] != .Visible do s.overflow[axis] = .Auto
	}
	s.edge_fixed = {s.padding, s.margin} // % edges resolve at layout on top of these
	// A vertical box's descendants share its writing mode (vertical.odin).
	if parent != nil && is_vertical(parent.writing_mode) do s.writing_mode = parent.writing_mode
	return s
}

// Applies specified value `v` with its rem and viewport units resolved
// (they do not depend on the node), on a copy: the value stays as it is.
// (`apply_value` resolves those of the large values, which it copies.)
@(private)
apply_specified :: proc(ui: ^UI, s: ^Style, prop: Prop, v: ^Value, parent, initial: ^Style) {
	units := &ui.units
	#partial switch x in v^ {
	case Length:
		if x.unit < .Rem do break
		apply_value(ui, s, prop, resolve_units(x, units), parent, initial)
		return
	case Length_Pair:
		r := x
		for &l in r do l = resolve_units(l, units)
		apply_value(ui, s, prop, r, parent, initial)
		return
	}
	apply_value(ui, s, prop, v^, parent, initial)
}

// The decorations a box's text shows: its in-flow parent's (CSS propagates
// them, each in its own color), then its own.
@(private)
decorations_in_effect :: proc(ui: ^UI, s: ^Style, parent: ^Style) {
	s.decorations = 0
	if parent != nil && s.position != .Absolute && s.position != .Fixed do s.decorations = parent.decorations
	if s.decoration.lines != {} {
		l := ui.pools.decorations.items[s.decorations]
		if l.count == MAX_DECORATIONS {
			copy(l.items[:], l.items[1:])
			l.count -= 1
		}
		l.items[l.count] = s.decoration
		l.count += 1
		s.decorations = intern_decorations(ui, l)
	}
}

@(private)
apply_value :: proc(ui: ^UI, s: ^Style, prop: Prop, v: Value, parent, initial: ^Style) {
	if g, is_global := v.(Global); is_global {
		src := initial
		if g == .Inherit && parent != nil do src = parent
		copy_prop(ui, s, src, prop)
		// The initial value of these colors is currentcolor, not transparent.
		if src == initial {
			#partial switch prop {
			case .Border_Top_Color:        s.border_colors[0] = s.color
			case .Border_Right_Color:      s.border_colors[1] = s.color
			case .Border_Bottom_Color:     s.border_colors[2] = s.color
			case .Border_Left_Color:       s.border_colors[3] = s.color
			case .Caret_Color:             s.caret_color = s.color
			case .Outline_Color:           s.outline_color = s.color
			case .Text_Decoration_Color:   s.decoration.color = s.color
			}
		}
		return
	}
	px :: proc(v: Value, font_size: f32) -> f32 {
		l := v.(Length)
		return em_px(l.value, font_size) if l.unit == .Em else l.value
	}
	// A padding or margin: px, or a percentage (of the containing block's
	// width, resolved at layout), or auto (margins).
	edge :: proc(v: Value, font_size: f32) -> (px_value, pct: f32, auto: bool) {
		l := v.(Length)
		#partial switch l.unit {
		case .Percent: return 0, l.value, false
		case .Auto:    return 0, 0, true
		}
		return em_px(l.value, font_size) if l.unit == .Em else l.value, 0, false
	}
	len_value :: proc(v: Value, font_size: f32) -> Length {
		l := v.(Length)
		if l.unit == .Em do return {em_px(l.value, font_size), .Px}
		return l
	}
	pair_value :: proc(v: Value, font_size: f32) -> Length_Pair {
		p := v.(Length_Pair)
		for &l in p do if l.unit == .Em do l = {em_px(l.value, font_size), .Px}
		return p
	}
	color_value :: proc(v: Value, current: Color) -> Color {
		if k, ok := v.(Keyword); ok && k == CURRENT_COLOR do return current
		return v.(Color)
	}
	fs := s.font_size
	switch prop {
	case .Display:                    s.display = Display(v.(Keyword))
	case .Flex_Direction:             s.direction = Direction(v.(Keyword))
	case .Width:                      s.width = len_value(v, fs)
	case .Height:                     s.height = len_value(v, fs)
	case .Min_Width:                  s.min_width = len_value(v, fs)
	case .Min_Height:                 s.min_height = len_value(v, fs)
	case .Max_Width:                  s.max_width = len_value(v, fs)
	case .Max_Height:                 s.max_height = len_value(v, fs)
	case .Flex_Grow:                  s.flex_grow = v.(f32)
	case .Flex_Shrink:                s.flex_shrink = v.(f32)
	case .Flex_Basis:                 s.flex_basis = len_value(v, fs)
	// The px part goes to `edge_fixed` too: layout overwrites `padding` and
	// `margin` with the used values (percentages resolved), `edge_fixed`
	// keeps the computed one that comparisons and animations read.
	case .Padding_Top:                s.padding[0], s.padding_pct[0], _ = edge(v, fs); s.edge_fixed[0][0] = s.padding[0]
	case .Padding_Right:              s.padding[1], s.padding_pct[1], _ = edge(v, fs); s.edge_fixed[0][1] = s.padding[1]
	case .Padding_Bottom:             s.padding[2], s.padding_pct[2], _ = edge(v, fs); s.edge_fixed[0][2] = s.padding[2]
	case .Padding_Left:               s.padding[3], s.padding_pct[3], _ = edge(v, fs); s.edge_fixed[0][3] = s.padding[3]
	case .Margin_Top:                 s.margin[0], s.margin_pct[0], s.margin_auto[0] = edge(v, fs); s.edge_fixed[1][0] = s.margin[0]
	case .Margin_Right:               s.margin[1], s.margin_pct[1], s.margin_auto[1] = edge(v, fs); s.edge_fixed[1][1] = s.margin[1]
	case .Margin_Bottom:              s.margin[2], s.margin_pct[2], s.margin_auto[2] = edge(v, fs); s.edge_fixed[1][2] = s.margin[2]
	case .Margin_Left:                s.margin[3], s.margin_pct[3], s.margin_auto[3] = edge(v, fs); s.edge_fixed[1][3] = s.margin[3]
	case .Row_Gap:                    s.gap[0] = px(v, fs)
	case .Column_Gap:                 s.gap[1] = px(v, fs)
	case .Align_Items:                s.align_items = Align(v.(Keyword))
	case .Justify_Items:              s.justify_items = Align(v.(Keyword))
	case .Justify_Self:               s.justify_self = Align(v.(Keyword))
	case .Box_Sizing:                 s.box_sizing = Box_Sizing(v.(Keyword))
	case .Order:                      s.order = i32(v.(f32))
	case .Aspect_Ratio:
		r := v.(f32)
		s.aspect_ratio, s.aspect_auto = abs(r), r < 0
	case .Object_Position:            s.object_position = intern_position(ui, ([2]Bg_Offset)(v.(^Object_Position)^))
	case .Pointer_Events:             s.pointer_events = Pointer_Events(v.(Keyword))
	case .Isolation:                  s.isolate = v.(Keyword) == 1
	case .Mix_Blend_Mode:             s.blend = raster.Blend_Mode(v.(Keyword))
	case .Will_Change:                s.will_change = u8(v.(Keyword))
	case .Filter, .Backdrop_Filter:
		specs := v.(^Filter_Specs)^
		for &op in specs.ops[:specs.count] do for &l in op.lengths do l = resolve_units(l, &ui.units)
		ref := intern_filters(ui, filters_px(specs, fs, s.color))
		if prop == .Filter do s.filter = ref
		else do s.backdrop_filter = ref
	case .Clip_Path:                  s.clip_path = v.(Clip_Ref)
	case .Mask_Image:                 s.mask_image = v.(Bg_Ref)
	case .Mask_Mode:                  s.mask_mode = v.(Bg_Ref)
	case .Mask_Repeat:                s.mask_repeat = v.(Bg_Ref)
	case .Mask_Position:              s.mask_position = v.(Bg_Ref)
	case .Mask_Size:                  s.mask_size = v.(Bg_Ref)
	case .Mask_Origin:                s.mask_origin = v.(Bg_Ref)
	case .Mask_Clip:                  s.mask_clip = v.(Bg_Ref)
	case .Mask_Composite:             s.mask_composite = v.(Bg_Ref)
	case .Resize:                     s.resize = Resize(v.(Keyword))
	case .Scroll_Behavior:            s.scroll_behavior = Scroll_Behavior(v.(Keyword))
	case .Border_Image_Source:        s.border_image = v.(Bg_Ref)
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset:
		b := style_border_image(ui, s)^
		sides := v.(^Border_Image_Sides)^
		for &l in sides.lengths do l = resolve_units(l, &ui.units)
		#partial switch prop {
		case .Border_Image_Slice: b.slice = sides
		case .Border_Image_Width: b.width = bi_px(sides, fs)
		case:                     b.outset = bi_px(sides, fs)
		}
		s.border_image_sizes = intern_border_image(ui, b)
	case .Border_Image_Repeat:
		k := u8(v.(Keyword))
		s.border_image_repeat = {Image_Repeat(k & 15), Image_Repeat(k >> 4)}
	case .Grid_Template_Columns:      s.grid_template[0] = v.(Grid_Ref)
	case .Grid_Template_Rows:         s.grid_template[1] = v.(Grid_Ref)
	case .Grid_Auto_Columns:          s.grid_auto[0] = v.(Grid_Ref)
	case .Grid_Auto_Rows:             s.grid_auto[1] = v.(Grid_Ref)
	case .Grid_Template_Areas:        s.grid_areas = v.(Grid_Ref)
	case .Grid_Auto_Flow:             s.grid_flow = transmute(Grid_Flows)u8(v.(Keyword))
	case .Grid_Column_Start:          s.grid_lines[0][0] = v.(Grid_Line)
	case .Grid_Column_End:            s.grid_lines[0][1] = v.(Grid_Line)
	case .Grid_Row_Start:             s.grid_lines[1][0] = v.(Grid_Line)
	case .Grid_Row_End:               s.grid_lines[1][1] = v.(Grid_Line)
	case .Align_Self:                 s.align_self = Align(v.(Keyword))
	case .Justify_Content:            s.justify = Justify(v.(Keyword))
	case .Background_Color:           s.background = color_value(v, s.color)
	case .Color:                      s.color = color_value(v, parent.color if parent != nil else initial.color)
	case .Border_Top_Color:           s.border_colors[0] = color_value(v, s.color)
	case .Border_Right_Color:         s.border_colors[1] = color_value(v, s.color)
	case .Border_Bottom_Color:        s.border_colors[2] = color_value(v, s.color)
	case .Border_Left_Color:          s.border_colors[3] = color_value(v, s.color)
	case .Border_Top_Style:           s.border_styles[0] = Border_Style(v.(Keyword))
	case .Border_Right_Style:         s.border_styles[1] = Border_Style(v.(Keyword))
	case .Border_Bottom_Style:        s.border_styles[2] = Border_Style(v.(Keyword))
	case .Border_Left_Style:          s.border_styles[3] = Border_Style(v.(Keyword))
	case .Border_Top_Width:           s.border_width[0] = px(v, fs)
	case .Border_Right_Width:         s.border_width[1] = px(v, fs)
	case .Border_Bottom_Width:        s.border_width[2] = px(v, fs)
	case .Border_Left_Width:          s.border_width[3] = px(v, fs)
	case .Border_Top_Left_Radius:     set_corner(ui, s, 0, pair_value(v, fs))
	case .Border_Top_Right_Radius:    set_corner(ui, s, 1, pair_value(v, fs))
	case .Border_Bottom_Right_Radius: set_corner(ui, s, 2, pair_value(v, fs))
	case .Border_Bottom_Left_Radius:  set_corner(ui, s, 3, pair_value(v, fs))
	case .Opacity:                    s.opacity = v.(f32)
	case .Font_Family:                s.font = Font_Id(v.(Keyword))
	case .Font_Weight:                s.font_weight = u16(v.(f32))
	case .Text_Align:                 s.text_align = Text_Align(v.(Keyword))
	case .Direction:                  s.text_dir = Text_Direction(v.(Keyword))
	case .Caret_Color:                s.caret_color = color_value(v, s.color)
	case .Accent_Color:               s.accent_color = color_value(v, s.color)
	case .Outline_Width:              s.outline_width = px(v, fs)
	case .Outline_Style:              s.outline_style = Border_Style(v.(Keyword))
	case .Outline_Color:              s.outline_color = color_value(v, s.color)
	case .Outline_Offset:             s.outline_offset = px(v, fs)
	case .User_Select:                s.user_select = User_Select(v.(Keyword))
	case .Overflow_X:                 s.overflow[0] = Overflow(v.(Keyword))
	case .Overflow_Y:                 s.overflow[1] = Overflow(v.(Keyword))
	case .White_Space:                s.white_space = White_Space(v.(Keyword))
	case .Overflow_Wrap:              s.overflow_wrap = Overflow_Wrap(v.(Keyword))
	case .Cursor:
		switch x in v {
		case Cursor_Value: s.cursor, s.cursor_image = x.keyword, x.images
		case Length, f32, Color, Keyword, Global, Anim_Ref, ^Shadow_Specs, ^Transform_List, Length_Pair, Bg_Ref, Grid_Ref, Grid_Line, ^Object_Position, ^Border_Image_Sides, ^Filter_Specs, Clip_Ref, Feature_Ref, Content_Ref, Counter_Ref, Quotes_Ref:
			s.cursor, s.cursor_image = Cursor(v.(Keyword)), 0
		}
	case .Object_Fit:                 s.object_fit = Object_Fit(v.(Keyword))
	case .Transition_Property:        s.transition_property = v.(Anim_Ref)
	case .Transition_Duration:        s.transition_duration = v.(Anim_Ref)
	case .Transition_Timing_Function: s.transition_timing = v.(Anim_Ref)
	case .Transition_Delay:           s.transition_delay = v.(Anim_Ref)
	case .Animation_Name:             s.animation_name = v.(Anim_Ref)
	case .Animation_Duration:         s.animation_duration = v.(Anim_Ref)
	case .Animation_Timing_Function:  s.animation_timing = v.(Anim_Ref)
	case .Animation_Delay:            s.animation_delay = v.(Anim_Ref)
	case .Animation_Iteration_Count:  s.animation_count = v.(Anim_Ref)
	case .Animation_Direction:        s.animation_direction = v.(Anim_Ref)
	case .Animation_Fill_Mode:        s.animation_fill = v.(Anim_Ref)
	case .Animation_Play_State:       s.animation_state = v.(Anim_Ref)
	case .Background_Image:           s.bg_image = v.(Bg_Ref)
	case .Background_Size:            s.bg_size = v.(Bg_Ref)
	case .Background_Position:        s.bg_position = v.(Bg_Ref)
	case .Background_Repeat:          s.bg_repeat = v.(Bg_Ref)
	case .Background_Origin:          s.bg_origin = v.(Bg_Ref)
	case .Background_Clip:            s.bg_clip = v.(Bg_Ref)
	case .Background_Attachment:      s.bg_attachment = v.(Bg_Ref)
	case .Visibility:                 s.visibility = Visibility(v.(Keyword))
	case .Text_Overflow:              s.text_overflow = Text_Overflow(v.(Keyword))
	case .Flex_Wrap:                  s.wrap = Flex_Wrap(v.(Keyword))
	case .Align_Content:              s.align_content = Align_Content(v.(Keyword))
	case .Font_Style:
		switch x in v {
		case Keyword: s.font_style, s.oblique_angle = Font_Style(x), DEFAULT_OBLIQUE
		case f32:     s.font_style, s.oblique_angle = .Oblique, x
		case Length, Color, Global, Anim_Ref, ^Shadow_Specs, ^Transform_List, Length_Pair, Bg_Ref, Cursor_Value, Grid_Ref, Grid_Line, ^Object_Position, ^Border_Image_Sides, ^Filter_Specs, Clip_Ref, Feature_Ref, Content_Ref, Counter_Ref, Quotes_Ref:
		}
	case .Font_Variant_Numeric:       s.font_numeric = transmute(Numeric_Variants)u8(v.(Keyword))
	case .Font_Stretch:               s.font_stretch = v.(f32)
	case .Font_Variant_Ligatures:     s.font_ligatures = transmute(Ligatures)u8(v.(Keyword))
	case .Font_Variant_Caps:          s.font_caps = Font_Caps(v.(Keyword))
	case .Font_Variant_East_Asian:    s.font_east_asian = u8(v.(Keyword))
	case .Font_Variant_Position:      s.font_position = Font_Position(v.(Keyword))
	case .Font_Feature_Settings:      s.font_features = v.(Feature_Ref)
	case .Letter_Spacing:             s.letter_spacing = px(v, fs)
	case .Word_Spacing:               s.word_spacing = px(v, fs)
	case .Tab_Size:
		l := v.(Length)
		s.tab_size = l if l.unit == .Auto else Length{px(v, fs), .Px}
	case .Text_Transform:             s.text_transform = Text_Transform(v.(Keyword))
	case .Text_Indent:                s.text_indent = len_value(v, fs)
	case .Word_Break:                 s.word_break = Word_Break(v.(Keyword))
	case .Hyphens:                    s.hyphens = Hyphens(v.(Keyword))
	case .Writing_Mode:               s.writing_mode = Writing_Mode(v.(Keyword))
	case .Text_Orientation:           s.text_orientation = Text_Orientation(v.(Keyword))
	case .Content:                    s.content = v.(Content_Ref)
	case .Quotes:                     s.quotes = v.(Quotes_Ref)
	case .Counter_Reset:              s.counter_reset = v.(Counter_Ref)
	case .Counter_Increment:          s.counter_increment = v.(Counter_Ref)
	case .Counter_Set:                s.counter_set = v.(Counter_Ref)
	case .Line_Clamp:                 s.line_clamp = i32(v.(f32))
	case .Text_Align_Last:            s.text_align_last = Text_Align_Last(v.(Keyword))
	case .Text_Decoration_Line:       s.decoration.lines = transmute(Decoration_Lines)u8(v.(Keyword))
	case .Text_Decoration_Style:      s.decoration.style = Decoration_Style(v.(Keyword))
	case .Text_Decoration_Color:      s.decoration.color = color_value(v, s.color)
	case .Text_Decoration_Thickness:  s.decoration.thickness = len_value(v, fs)
	case .Transform, .Translate, .Rotate, .Scale, .Transform_Origin:
		t := style_transform(ui, s)^
		#partial switch prop {
		case .Transform:
			t.list = v.(^Transform_List)^
			for &op in t.list.ops[:t.list.count] do if op.kind == .Translate {
				for a in 0 ..< 2 {
					l := resolve_units({op.v[a], op.units[a]}, &ui.units)
					op.v[a], op.units[a] = l.value, l.unit
				}
			}
			for &op in t.list.ops[:t.list.count] do for a in 0 ..< 2 {
				if op.kind == .Translate && op.units[a] == .Em do op.v[a], op.units[a] = em_px(op.v[a], fs), .Px
			}
		case .Translate:
			p := v.(Length_Pair)
			t.translate = {len_value(p[0], fs), len_value(p[1], fs)}
		case .Rotate: t.rotate = v.(f32)
		case .Scale:  t.scale = {v.(Length_Pair)[0].value, v.(Length_Pair)[1].value}
		case:
			p := v.(Length_Pair)
			t.origin = {len_value(p[0], fs), len_value(p[1], fs)}
		}
		s.transform = intern_transform(ui, t)
	case .Box_Shadow, .Text_Shadow:
		specs := v.(^Shadow_Specs)^
		for k in 0 ..< int(specs.count) do for &l in specs.items[k].lengths do l = resolve_units(l, &ui.units)
		em :: proc(l: Length, fs: f32) -> f32 {
			return em_px(l.value, fs) if l.unit == .Em else l.value
		}
		list := Shadow_List{count = specs.count}
		for k in 0 ..< int(specs.count) {
			sp := &specs.items[k]
			l := sp.lengths
			list.items[k] = Shadow {
				offset  = {em(l[0], fs), em(l[1], fs)},
				blur    = em(l[2], fs),
				spread  = em(l[3], fs),
				color   = s.color if sp.current else sp.color,
				inset   = sp.inset,
				current = sp.current,
			}
		}
		shadow_ref(s, prop)^ = intern_shadows(ui, list)
	case .Scrollbar_Width:            s.scrollbar_width = Scrollbar_Width(v.(Keyword))
	case .Scrollbar_Thumb:            s.scrollbar_thumb = color_value(v, s.color)
	case .Scrollbar_Track:            s.scrollbar_track = color_value(v, s.color)
	case .Position:                   s.position = Position(v.(Keyword))
	case .Top:                        s.inset[0] = len_value(v, fs)
	case .Right:                      s.inset[1] = len_value(v, fs)
	case .Bottom:                     s.inset[2] = len_value(v, fs)
	case .Left:                       s.inset[3] = len_value(v, fs)
	case .Z_Index:
		if n, ok := v.(f32); ok {
			s.z_index, s.has_z = i32(clamp(n, -2147483520, 2147483520)), true // f32 rounds 2^31 - 1 up to 2^31
		} else {
			s.z_index, s.has_z = 0, false
		}
	case .Font_Size:
		parent_fs := parent.font_size if parent != nil else initial.font_size
		l := v.(Length)
		switch l.unit {
		case .Px:      s.font_size = l.value
		case .Em:      s.font_size = l.value * parent_fs
		case .Percent: s.font_size = l.value * parent_fs / 100
		case .Auto:    s.font_size = parent_fs
		case .Rem, .Vw, .Vh, .Vmin, .Vmax: // resolved to px by compute_style
		}
		s.font_size = min(s.font_size, MAX_FONT_SIZE)
	case .Line_Height:
		// Numbers stay factors (unit Em) so children scale them with their own
		// font size; lengths resolve to px here, as in CSS.
		switch x in v {
		case Keyword: s.line_height = {}
		case f32:     s.line_height = {x, .Em}
		case Length:
			switch x.unit {
			case .Px:      s.line_height = {x.value, .Px}
			case .Em:      s.line_height = {em_px(x.value, fs), .Px}
			case .Percent: s.line_height = {clamp_length(x.value * fs / 100), .Px}
			case .Auto:    s.line_height = {}
			case .Rem, .Vw, .Vh, .Vmin, .Vmax: // resolved to px by compute_style
			}
		case Color, Global, Anim_Ref, ^Shadow_Specs, ^Transform_List, Length_Pair, Bg_Ref, Cursor_Value, Grid_Ref, Grid_Line, ^Object_Position, ^Border_Image_Sides, ^Filter_Specs, Clip_Ref, Feature_Ref, Content_Ref, Counter_Ref, Quotes_Ref:
		}
	}
}

// Sets corner `k`'s radii of `s`.
@(private)
set_corner :: proc(ui: ^UI, s: ^Style, k: int, p: Length_Pair) {
	r := style_radius(ui, s)^
	p := p
	if mem.compare_ptrs(&r[k], &p, size_of(p)) == 0 do return
	r[k] = p
	s.radius = intern_radius(ui, r)
}

// Copies property `prop` of `src` into `dst`. Properties sharing a record
// with others (border-image sizes, transforms, corner radii) intern a new one.
@(private)
copy_prop :: proc(ui: ^UI, dst, src: ^Style, prop: Prop) {
	switch prop {
	case .Display:                    dst.display = src.display
	case .Flex_Direction:             dst.direction = src.direction
	case .Width:                      dst.width = src.width
	case .Height:                     dst.height = src.height
	case .Min_Width:                  dst.min_width = src.min_width
	case .Min_Height:                 dst.min_height = src.min_height
	case .Max_Width:                  dst.max_width = src.max_width
	case .Max_Height:                 dst.max_height = src.max_height
	case .Flex_Grow:                  dst.flex_grow = src.flex_grow
	case .Flex_Shrink:                dst.flex_shrink = src.flex_shrink
	case .Flex_Basis:                 dst.flex_basis = src.flex_basis
	case .Padding_Top:                dst.padding[0], dst.padding_pct[0], dst.edge_fixed[0][0] = src.edge_fixed[0][0], src.padding_pct[0], src.edge_fixed[0][0]
	case .Padding_Right:              dst.padding[1], dst.padding_pct[1], dst.edge_fixed[0][1] = src.edge_fixed[0][1], src.padding_pct[1], src.edge_fixed[0][1]
	case .Padding_Bottom:             dst.padding[2], dst.padding_pct[2], dst.edge_fixed[0][2] = src.edge_fixed[0][2], src.padding_pct[2], src.edge_fixed[0][2]
	case .Padding_Left:               dst.padding[3], dst.padding_pct[3], dst.edge_fixed[0][3] = src.edge_fixed[0][3], src.padding_pct[3], src.edge_fixed[0][3]
	case .Margin_Top:                 dst.margin[0], dst.margin_pct[0], dst.margin_auto[0], dst.edge_fixed[1][0] = src.edge_fixed[1][0], src.margin_pct[0], src.margin_auto[0], src.edge_fixed[1][0]
	case .Margin_Right:               dst.margin[1], dst.margin_pct[1], dst.margin_auto[1], dst.edge_fixed[1][1] = src.edge_fixed[1][1], src.margin_pct[1], src.margin_auto[1], src.edge_fixed[1][1]
	case .Margin_Bottom:              dst.margin[2], dst.margin_pct[2], dst.margin_auto[2], dst.edge_fixed[1][2] = src.edge_fixed[1][2], src.margin_pct[2], src.margin_auto[2], src.edge_fixed[1][2]
	case .Margin_Left:                dst.margin[3], dst.margin_pct[3], dst.margin_auto[3], dst.edge_fixed[1][3] = src.edge_fixed[1][3], src.margin_pct[3], src.margin_auto[3], src.edge_fixed[1][3]
	case .Row_Gap:                    dst.gap[0] = src.gap[0]
	case .Column_Gap:                 dst.gap[1] = src.gap[1]
	case .Align_Items:                dst.align_items = src.align_items
	case .Justify_Items:              dst.justify_items = src.justify_items
	case .Justify_Self:               dst.justify_self = src.justify_self
	case .Box_Sizing:                 dst.box_sizing = src.box_sizing
	case .Order:                      dst.order = src.order
	case .Aspect_Ratio:               dst.aspect_ratio, dst.aspect_auto = src.aspect_ratio, src.aspect_auto
	case .Object_Position:            dst.object_position = src.object_position
	case .Pointer_Events:             dst.pointer_events = src.pointer_events
	case .Isolation:                  dst.isolate = src.isolate
	case .Mix_Blend_Mode:             dst.blend = src.blend
	case .Will_Change:                dst.will_change = src.will_change
	case .Filter:                     dst.filter = src.filter
	case .Backdrop_Filter:            dst.backdrop_filter = src.backdrop_filter
	case .Clip_Path:                  dst.clip_path = src.clip_path
	case .Mask_Image:                 dst.mask_image = src.mask_image
	case .Mask_Mode:                  dst.mask_mode = src.mask_mode
	case .Mask_Repeat:                dst.mask_repeat = src.mask_repeat
	case .Mask_Position:              dst.mask_position = src.mask_position
	case .Mask_Size:                  dst.mask_size = src.mask_size
	case .Mask_Origin:                dst.mask_origin = src.mask_origin
	case .Mask_Clip:                  dst.mask_clip = src.mask_clip
	case .Mask_Composite:             dst.mask_composite = src.mask_composite
	case .Resize:                     dst.resize = src.resize
	case .Scroll_Behavior:            dst.scroll_behavior = src.scroll_behavior
	case .Border_Image_Source:        dst.border_image = src.border_image
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset:
		if dst.border_image_sizes == src.border_image_sizes do break
		b, from := style_border_image(ui, dst)^, style_border_image(ui, src)
		#partial switch prop {
		case .Border_Image_Slice: b.slice = from.slice
		case .Border_Image_Width: b.width = from.width
		case:                     b.outset = from.outset
		}
		dst.border_image_sizes = intern_border_image(ui, b)
	case .Border_Image_Repeat:        dst.border_image_repeat = src.border_image_repeat
	case .Grid_Template_Columns:      dst.grid_template[0] = src.grid_template[0]
	case .Grid_Template_Rows:         dst.grid_template[1] = src.grid_template[1]
	case .Grid_Auto_Columns:          dst.grid_auto[0] = src.grid_auto[0]
	case .Grid_Auto_Rows:             dst.grid_auto[1] = src.grid_auto[1]
	case .Grid_Template_Areas:        dst.grid_areas = src.grid_areas
	case .Grid_Auto_Flow:             dst.grid_flow = src.grid_flow
	case .Grid_Column_Start:          dst.grid_lines[0][0] = src.grid_lines[0][0]
	case .Grid_Column_End:            dst.grid_lines[0][1] = src.grid_lines[0][1]
	case .Grid_Row_Start:             dst.grid_lines[1][0] = src.grid_lines[1][0]
	case .Grid_Row_End:               dst.grid_lines[1][1] = src.grid_lines[1][1]
	case .Align_Self:                 dst.align_self = src.align_self
	case .Justify_Content:            dst.justify = src.justify
	case .Background_Color:           dst.background = src.background
	case .Color:                      dst.color = src.color
	case .Border_Top_Color:           dst.border_colors[0] = src.border_colors[0]
	case .Border_Right_Color:         dst.border_colors[1] = src.border_colors[1]
	case .Border_Bottom_Color:        dst.border_colors[2] = src.border_colors[2]
	case .Border_Left_Color:          dst.border_colors[3] = src.border_colors[3]
	case .Border_Top_Style:           dst.border_styles[0] = src.border_styles[0]
	case .Border_Right_Style:         dst.border_styles[1] = src.border_styles[1]
	case .Border_Bottom_Style:        dst.border_styles[2] = src.border_styles[2]
	case .Border_Left_Style:          dst.border_styles[3] = src.border_styles[3]
	case .Border_Top_Width:           dst.border_width[0] = src.border_width[0]
	case .Border_Right_Width:         dst.border_width[1] = src.border_width[1]
	case .Border_Bottom_Width:        dst.border_width[2] = src.border_width[2]
	case .Border_Left_Width:          dst.border_width[3] = src.border_width[3]
	case .Border_Top_Left_Radius:     set_corner(ui, dst, 0, style_radius(ui, src)[0])
	case .Border_Top_Right_Radius:    set_corner(ui, dst, 1, style_radius(ui, src)[1])
	case .Border_Bottom_Right_Radius: set_corner(ui, dst, 2, style_radius(ui, src)[2])
	case .Border_Bottom_Left_Radius:  set_corner(ui, dst, 3, style_radius(ui, src)[3])
	case .Opacity:                    dst.opacity = src.opacity
	case .Font_Family:                dst.font = src.font
	case .Font_Size:                  dst.font_size = src.font_size
	case .Font_Weight:                dst.font_weight = src.font_weight
	case .Line_Height:                dst.line_height = src.line_height
	case .Text_Align:                 dst.text_align = src.text_align
	case .Direction:                  dst.text_dir = src.text_dir
	case .Caret_Color:                dst.caret_color = src.caret_color
	case .Accent_Color:               dst.accent_color = src.accent_color
	case .Outline_Width:              dst.outline_width = src.outline_width
	case .Outline_Style:              dst.outline_style = src.outline_style
	case .Outline_Color:              dst.outline_color = src.outline_color
	case .Outline_Offset:             dst.outline_offset = src.outline_offset
	case .User_Select:                dst.user_select = src.user_select
	case .Overflow_X:                 dst.overflow[0] = src.overflow[0]
	case .Overflow_Y:                 dst.overflow[1] = src.overflow[1]
	case .White_Space:                dst.white_space = src.white_space
	case .Overflow_Wrap:              dst.overflow_wrap = src.overflow_wrap
	case .Cursor:                     dst.cursor, dst.cursor_image = src.cursor, src.cursor_image
	case .Scrollbar_Width:            dst.scrollbar_width = src.scrollbar_width
	case .Scrollbar_Thumb:            dst.scrollbar_thumb = src.scrollbar_thumb
	case .Scrollbar_Track:            dst.scrollbar_track = src.scrollbar_track
	case .Position:                   dst.position = src.position
	case .Top:                        dst.inset[0] = src.inset[0]
	case .Right:                      dst.inset[1] = src.inset[1]
	case .Bottom:                     dst.inset[2] = src.inset[2]
	case .Left:                       dst.inset[3] = src.inset[3]
	case .Z_Index:                    dst.z_index, dst.has_z = src.z_index, src.has_z
	case .Object_Fit:                 dst.object_fit = src.object_fit
	case .Transition_Property:        dst.transition_property = src.transition_property
	case .Transition_Duration:        dst.transition_duration = src.transition_duration
	case .Transition_Timing_Function: dst.transition_timing = src.transition_timing
	case .Transition_Delay:           dst.transition_delay = src.transition_delay
	case .Visibility:                 dst.visibility = src.visibility
	case .Box_Shadow:                 dst.shadows = src.shadows
	case .Text_Shadow:                dst.text_shadows = src.text_shadows
	case .Text_Overflow:              dst.text_overflow = src.text_overflow
	case .Flex_Wrap:                  dst.wrap = src.wrap
	case .Align_Content:              dst.align_content = src.align_content
	case .Font_Style:                 dst.font_style, dst.oblique_angle = src.font_style, src.oblique_angle
	case .Font_Variant_Numeric:       dst.font_numeric = src.font_numeric
	case .Font_Stretch:               dst.font_stretch = src.font_stretch
	case .Font_Variant_Ligatures:     dst.font_ligatures = src.font_ligatures
	case .Font_Variant_Caps:          dst.font_caps = src.font_caps
	case .Font_Variant_East_Asian:    dst.font_east_asian = src.font_east_asian
	case .Font_Variant_Position:      dst.font_position = src.font_position
	case .Font_Feature_Settings:      dst.font_features = src.font_features
	case .Letter_Spacing:             dst.letter_spacing = src.letter_spacing
	case .Word_Spacing:               dst.word_spacing = src.word_spacing
	case .Tab_Size:                   dst.tab_size = src.tab_size
	case .Text_Transform:             dst.text_transform = src.text_transform
	case .Text_Indent:                dst.text_indent = src.text_indent
	case .Word_Break:                 dst.word_break = src.word_break
	case .Hyphens:                    dst.hyphens = src.hyphens
	case .Writing_Mode:               dst.writing_mode = src.writing_mode
	case .Text_Orientation:           dst.text_orientation = src.text_orientation
	case .Content:                    dst.content = src.content
	case .Quotes:                     dst.quotes = src.quotes
	case .Counter_Reset:              dst.counter_reset = src.counter_reset
	case .Counter_Increment:          dst.counter_increment = src.counter_increment
	case .Counter_Set:                dst.counter_set = src.counter_set
	case .Line_Clamp:                 dst.line_clamp = src.line_clamp
	case .Text_Align_Last:            dst.text_align_last = src.text_align_last
	case .Text_Decoration_Line:       dst.decoration.lines = src.decoration.lines
	case .Text_Decoration_Style:      dst.decoration.style = src.decoration.style
	case .Text_Decoration_Color:      dst.decoration.color = src.decoration.color
	case .Text_Decoration_Thickness:  dst.decoration.thickness = src.decoration.thickness
	case .Transform, .Transform_Origin, .Translate, .Rotate, .Scale:
		if dst.transform == src.transform do break
		t, from := style_transform(ui, dst)^, style_transform(ui, src)
		#partial switch prop {
		case .Transform:        t.list = from.list
		case .Transform_Origin: t.origin = from.origin
		case .Translate:        t.translate = from.translate
		case .Rotate:           t.rotate = from.rotate
		case:                   t.scale = from.scale
		}
		dst.transform = intern_transform(ui, t)
	case .Animation_Name:             dst.animation_name = src.animation_name
	case .Animation_Duration:         dst.animation_duration = src.animation_duration
	case .Animation_Timing_Function:  dst.animation_timing = src.animation_timing
	case .Animation_Delay:            dst.animation_delay = src.animation_delay
	case .Animation_Iteration_Count:  dst.animation_count = src.animation_count
	case .Animation_Direction:        dst.animation_direction = src.animation_direction
	case .Animation_Fill_Mode:        dst.animation_fill = src.animation_fill
	case .Animation_Play_State:       dst.animation_state = src.animation_state
	case .Background_Image:           dst.bg_image = src.bg_image
	case .Background_Size:            dst.bg_size = src.bg_size
	case .Background_Position:        dst.bg_position = src.bg_position
	case .Background_Repeat:          dst.bg_repeat = src.bg_repeat
	case .Background_Origin:          dst.bg_origin = src.bg_origin
	case .Background_Clip:            dst.bg_clip = src.bg_clip
	case .Background_Attachment:      dst.bg_attachment = src.bg_attachment
	}
}
