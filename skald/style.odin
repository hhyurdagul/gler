package skald

import "core:mem"
import css "css"
import raster "raster"

@(private)
Keyword :: distinct u8
@(private)
Global :: enum u8 {
	Inherit,
	Initial,
}

// `currentcolor` for color properties.
@(private)
CURRENT_COLOR :: Keyword(255)
// `normal` for line-height.
@(private)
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
@(private)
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
	Variation_Ref,      // font-variation-settings
	Content_Ref,        // content
	Counter_Ref,        // counter-reset, counter-increment, counter-set
	Quotes_Ref,         // quotes
	Container_Name_Ref, // container-name
	^Deferred_Color,    // a color function that reads currentcolor (color.odin)
}

// A color function with `currentcolor` inside (`color-mix(in srgb,
// currentcolor, red)`, `rgb(from currentcolor r g b / 50%)`), as CSS text:
// it is parsed again against the element's color when the style is computed.
@(private)
Deferred_Color :: struct {
	len:  u8,
	text: [255]u8,
}

@(private)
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
		case ^Deferred_Color:     v^ = new_clone(x^, allocator)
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
		case ^Deferred_Color:     free(x, allocator)
		}
	}
	delete(values, allocator)
}

// A box-shadow list as written: lengths still in their units.
@(private)
Shadow_Specs :: struct {
	items: [MAX_SHADOWS]Shadow_Spec,
	count: u8,
}

@(private)
Shadow_Spec :: struct {
	lengths: [4]Length, // x, y, blur, spread
	color:   Color,
	current: bool, // no color given: currentcolor
	inset:   bool,
}

@(private)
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
