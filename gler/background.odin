package gler

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import css "css"
import raster "raster"

// Background layers (CSS Backgrounds 3, CSS Images 3): `background-image`
// (none, url(), linear-, radial- and conic-gradient() and their repeating
// forms) with `background-size`, `-position`, `-repeat`, `-origin`, `-clip`
// and `-attachment`, comma-separated per layer, and the `background`
// shorthand. As in CSS the image list sets the number of layers and the
// other lists cycle; the first layer paints on top; the background color
// paints under all of them, clipped like the last layer. Lengths keep their
// units until paint (they depend on the box). A url() names an image given
// to `add_image`, else a file (image.odin). Gradients interpolate in the
// color space their `in <space> [<method> hue]` names (CSS Images 4: every
// space color-mix() takes), else in Oklab when a stop is not a legacy sRGB
// color (lab(), oklch(), color(), color-mix(), a relative color), else in
// sRGB; premultiplied, a powerless hue (a gray's, transparent's) taking the
// other stop's, as color-mix() mixes. Color hints are approximated with
// extra stops, which CSS allows. Positions and sizes transition
// (transition_lists.odin); the rest change at once.

@(private)
MAX_BG_LAYERS :: 8
@(private)
MAX_STOPS :: 32

// Index into `UI.bg_lists`, plus one; 0 = the initial value.
Bg_Ref :: distinct u32

Bg_Image_Kind :: enum u8 {
	None,
	Url,
	Linear,
	Radial,
	Conic,
}

// How a gradient in a polar space interpolates hues (CSS Color 4 §12.4).
Hue_Method :: enum u8 {
	Shorter,
	Longer,
	Increasing,
	Decreasing,
}

Radial_Extent :: enum u8 {
	Farthest_Corner,
	Closest_Side,
	Farthest_Side,
	Closest_Corner,
	Explicit,
}

// A color stop or, with `hint`, a color hint (position only). Conic
// positions are stored as percentages of a turn.
Gradient_Stop :: struct {
	color:   Color,
	current: bool, // currentcolor
	hint:    bool,
	pos:     Length, // Auto: none given
}

// An offset along one axis: `pct`% of the free space (background-position)
// or of the box (gradient centers), plus `len`.
Bg_Offset :: struct {
	pct: f32,
	len: Length,
}

Bg_Image :: struct {
	kind:      Bg_Image_Kind,
	repeating: bool,
	url:       string,
	angle:     f32,   // linear: degrees, 0 = to top, clockwise; conic: `from`
	corner:    [2]i8, // linear `to` a corner: x -1 left / 1 right, y -1 top / 1 bottom
	circle:    bool,
	extent:    Radial_Extent,
	radii:     [2]Length, // explicit radial size (a circle uses [0])
	at:        [2]Bg_Offset,
	stops:     []Gradient_Stop,
	space:     raster.Gradient_Space, // what the stops interpolate in (resolved when parsed)
	hue:       Hue_Method,
}

Bg_Size_Kind :: enum u8 {
	Lengths, // w and h; Auto = auto
	Cover,
	Contain,
}

Bg_Size :: struct {
	kind: Bg_Size_Kind,
	w, h: Length,
}

Bg_Repeat :: enum u8 {
	Repeat,
	No_Repeat,
	Space,
	Round,
}

Bg_Box :: enum u8 {
	Border_Box,
	Padding_Box,
	Content_Box,
	Margin_Box, // clip-path's reference box
	No_Clip,    // mask-clip: no-clip
}

Bg_Attachment :: enum u8 {
	Scroll,
	Fixed, // positioned in the window, not scrolled
}

// One parsed background-* (or mask-*) list; each longhand uses one slice.
@(private)
Bg_List :: struct {
	images:      []Bg_Image,
	sizes:       []Bg_Size,
	positions:   [][2]Bg_Offset,
	repeats:     [][2]Bg_Repeat,
	boxes:       []Bg_Box,
	attachments: []Bg_Attachment,
	modes:       []u8, // mask-mode, mask-composite
	transient:   bool, // made by a transition or animation (position and size lists only), or with relative units resolved (computed_bg_list): swept when no style holds it
}

// --- Lists ---

// The list of one longhand (one of `list`'s fields, `initial_box` the
// initial value of a box list); 0 for its initial value (one layer), so
// `background: #fff` leaves a style's lists as they start.
@(private)
new_bg_list :: proc(ui: ^UI, list: Bg_List, initial_box := Bg_Box.Border_Box) -> Bg_Ref {
	if len(list.images) + len(list.sizes) + len(list.positions) + len(list.repeats) + len(list.boxes) + len(list.attachments) + len(list.modes) == 1 {
		switch {
		case len(list.images) == 1:
			im := list.images[0]
			if im.kind == .None && !im.repeating && im.url == "" && im.angle == 0 && im.corner == {} && !im.circle && im.extent == {} && im.radii == {} && im.at == {} && len(im.stops) == 0 do return 0
		case len(list.sizes) == 1:       if list.sizes[0] == {} do return 0
		case len(list.positions) == 1:   if list.positions[0] == {} do return 0
		case len(list.repeats) == 1:     if list.repeats[0] == {} do return 0
		case len(list.boxes) == 1:       if list.boxes[0] == initial_box do return 0
		case len(list.attachments) == 1: if list.attachments[0] == .Scroll do return 0
		case len(list.modes) == 1:       if list.modes[0] == 0 do return 0
		}
	}
	if ui.bg_lists == nil do ui.bg_lists = make([dynamic]Bg_List, ui.allocator)
	// A value that uses var() is parsed again on every restyle: reuse an
	// equal list instead of growing the UI's storage each time.
	list := list
	h := content_hash(&list)
	same :: proc(l, list: Bg_List) -> bool {
		return(
			same_slice(l.sizes, list.sizes) && same_slice(l.positions, list.positions) && same_slice(l.repeats, list.repeats) &&
			same_slice(l.boxes, list.boxes) && same_slice(l.attachments, list.attachments) && same_slice(l.modes, list.modes) &&
			same_images(l.images, list.images) && l.transient == list.transient \
		)
	}
	if k, found := list_find(&ui.pools.lists.bg, h, ui.bg_lists[:], list, same); found do return Bg_Ref(k + 1)
	l := Bg_List {
		images      = clone_slice(list.images, ui.allocator),
		sizes       = clone_slice(list.sizes, ui.allocator),
		positions   = clone_slice(list.positions, ui.allocator),
		repeats     = clone_slice(list.repeats, ui.allocator),
		boxes       = clone_slice(list.boxes, ui.allocator),
		attachments = clone_slice(list.attachments, ui.allocator),
		modes       = clone_slice(list.modes, ui.allocator),
		transient   = list.transient,
	}
	for &im in l.images {
		im.url = clone(im.url, ui.allocator)
		im.stops = clone_slice(im.stops, ui.allocator)
	}
	if l.transient do ui.pools.bg_transient.live += 1
	return Bg_Ref(list_put(&ui.pools.lists.bg, h, &ui.bg_lists, l, ui.allocator) + 1)
}

@(private)
same_images :: proc(a, b: []Bg_Image) -> bool {
	if len(a) != len(b) do return false
	for x, k in a {
		y := b[k]
		if x.kind != y.kind || x.repeating != y.repeating || x.url != y.url || x.angle != y.angle || x.corner != y.corner do return false
		if x.circle != y.circle || x.extent != y.extent || x.radii != y.radii || x.at != y.at || !same_slice(x.stops, y.stops) do return false
		if x.space != y.space || x.hue != y.hue do return false
	}
	return true
}

@(private)
bg_destroy :: proc(ui: ^UI) {
	for &l in ui.bg_lists do bg_list_free(ui, &l)
	delete(ui.bg_lists)
}

@(private)
bg_list_free :: proc(ui: ^UI, l: ^Bg_List) {
	for im in l.images {
		delete(im.url, ui.allocator)
		delete(im.stops, ui.allocator)
	}
	delete(l.images, ui.allocator)
	delete(l.sizes, ui.allocator)
	delete(l.positions, ui.allocator)
	delete(l.repeats, ui.allocator)
	delete(l.boxes, ui.allocator)
	delete(l.attachments, ui.allocator)
	delete(l.modes, ui.allocator)
}

@(private)
bg_images :: proc(ui: ^UI, ref: Bg_Ref) -> []Bg_Image {
	@(static) none := [1]Bg_Image{{}}
	return ui.bg_lists[ref - 1].images if ref != 0 else none[:]
}

@(private)
bg_sizes :: proc(ui: ^UI, ref: Bg_Ref) -> []Bg_Size {
	@(static) auto := [1]Bg_Size{{}}
	return ui.bg_lists[ref - 1].sizes if ref != 0 else auto[:]
}

@(private)
bg_positions :: proc(ui: ^UI, ref: Bg_Ref) -> [][2]Bg_Offset {
	@(static) start := [1][2]Bg_Offset{{}}
	return ui.bg_lists[ref - 1].positions if ref != 0 else start[:]
}

@(private)
bg_repeats :: proc(ui: ^UI, ref: Bg_Ref) -> [][2]Bg_Repeat {
	@(static) repeat := [1][2]Bg_Repeat{{}}
	return ui.bg_lists[ref - 1].repeats if ref != 0 else repeat[:]
}

@(private)
bg_boxes :: proc(ui: ^UI, ref: Bg_Ref, initial: Bg_Box) -> []Bg_Box {
	@(static) border := [1]Bg_Box{.Border_Box}
	@(static) padding := [1]Bg_Box{.Padding_Box}
	if ref != 0 do return ui.bg_lists[ref - 1].boxes
	return padding[:] if initial == .Padding_Box else border[:]
}

@(private)
bg_attachments :: proc(ui: ^UI, ref: Bg_Ref) -> []Bg_Attachment {
	@(static) scroll := [1]Bg_Attachment{.Scroll}
	return ui.bg_lists[ref - 1].attachments if ref != 0 else scroll[:]
}

@(private)
bg_modes :: proc(ui: ^UI, ref: Bg_Ref) -> []u8 {
	@(static) zero := [1]u8{0}
	return ui.bg_lists[ref - 1].modes if ref != 0 else zero[:]
}

// --- Parsing ---

@(private)
BG_REPEAT_OPTIONS := []Keyword_Option{{"repeat", u8(Bg_Repeat.Repeat)}, {"no-repeat", u8(Bg_Repeat.No_Repeat)}, {"space", u8(Bg_Repeat.Space)}, {"round", u8(Bg_Repeat.Round)}}
@(private)
BG_BOX_OPTIONS := []Keyword_Option{{"border-box", u8(Bg_Box.Border_Box)}, {"padding-box", u8(Bg_Box.Padding_Box)}, {"content-box", u8(Bg_Box.Content_Box)}}
@(private)
BG_ATTACHMENT_OPTIONS := []Keyword_Option{{"scroll", u8(Bg_Attachment.Scroll)}, {"fixed", u8(Bg_Attachment.Fixed)}}

// The background-* longhands and the `background` shorthand.
@(private)
parse_background :: proc(ui: ^UI, name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	items, err := comma_items(comps, name)
	if err != "" do return err
	if len(items) > MAX_BG_LAYERS do return fmt.tprintf("'%s' takes at most %d layers", name, MAX_BG_LAYERS)
	list: struct {
		images:      [dynamic]Bg_Image,
		sizes:       [dynamic]Bg_Size,
		positions:   [dynamic][2]Bg_Offset,
		repeats:     [dynamic][2]Bg_Repeat,
		origins:     [dynamic]Bg_Box,
		clips:       [dynamic]Bg_Box,
		attachments: [dynamic]Bg_Attachment,
	}
	list.images = make([dynamic]Bg_Image, context.temp_allocator)
	list.sizes = make([dynamic]Bg_Size, context.temp_allocator)
	list.positions = make([dynamic][2]Bg_Offset, context.temp_allocator)
	list.repeats = make([dynamic][2]Bg_Repeat, context.temp_allocator)
	list.origins = make([dynamic]Bg_Box, context.temp_allocator)
	list.clips = make([dynamic]Bg_Box, context.temp_allocator)
	list.attachments = make([dynamic]Bg_Attachment, context.temp_allocator)
	color: Value = Color{}
	for item, k in items {
		switch name {
		case "background-image":
			if len(item) != 1 do return "'background-image' takes one image per comma-separated layer"
			im, e := parse_bg_image(item[0])
			if e != "" do return e
			append(&list.images, im)
		case "background-size":
			sz, e := parse_bg_size(item)
			if e != "" do return e
			append(&list.sizes, sz)
		case "background-position":
			pos, e := parse_bg_position(item, name)
			if e != "" do return e
			append(&list.positions, pos)
		case "background-repeat":
			rep, e := parse_bg_repeat(item)
			if e != "" do return e
			append(&list.repeats, rep)
		case "background-origin", "background-clip":
			if len(item) != 1 do return fmt.tprintf("'%s' takes one box per layer", name)
			if item[0].tok.kind == .Ident && item[0].tok.text == "text" do return "'background-clip: text' is not supported"
			v, e := parse_keyword(item[0], name, BG_BOX_OPTIONS)
			if e != "" do return e
			append(&list.origins if name == "background-origin" else &list.clips, Bg_Box(v.(Keyword)))
		case "background-attachment":
			if len(item) != 1 do return "'background-attachment' takes one value per layer"
			if item[0].tok.kind == .Ident && item[0].tok.text == "local" do return "'background-attachment: local' is not supported (use scroll or fixed)"
			v, e := parse_keyword(item[0], name, BG_ATTACHMENT_OPTIONS)
			if e != "" do return e
			append(&list.attachments, Bg_Attachment(v.(Keyword)))
		case "background":
			layer, c, e := parse_bg_layer(item, k == len(items) - 1)
			if e != "" do return e
			if c != nil do color = c
			append(&list.images, layer.image)
			append(&list.sizes, layer.size)
			append(&list.positions, layer.position)
			append(&list.repeats, layer.repeat)
			append(&list.origins, layer.origin)
			append(&list.clips, layer.clip)
			append(&list.attachments, layer.attachment)
		}
	}
	switch name {
	case "background-image":      append(out, Prop_Value{.Background_Image, new_bg_list(ui, {images = list.images[:]})})
	case "background-size":       append(out, Prop_Value{.Background_Size, new_bg_list(ui, {sizes = list.sizes[:]})})
	case "background-position":   append(out, Prop_Value{.Background_Position, new_bg_list(ui, {positions = list.positions[:]})})
	case "background-repeat":     append(out, Prop_Value{.Background_Repeat, new_bg_list(ui, {repeats = list.repeats[:]})})
	case "background-origin":     append(out, Prop_Value{.Background_Origin, new_bg_list(ui, {boxes = list.origins[:]}, .Padding_Box)})
	case "background-clip":       append(out, Prop_Value{.Background_Clip, new_bg_list(ui, {boxes = list.clips[:]})})
	case "background-attachment": append(out, Prop_Value{.Background_Attachment, new_bg_list(ui, {attachments = list.attachments[:]})})
	case "background":
		append(out, Prop_Value{.Background_Color, color})
		append(out, Prop_Value{.Background_Image, new_bg_list(ui, {images = list.images[:]})})
		append(out, Prop_Value{.Background_Size, new_bg_list(ui, {sizes = list.sizes[:]})})
		append(out, Prop_Value{.Background_Position, new_bg_list(ui, {positions = list.positions[:]})})
		append(out, Prop_Value{.Background_Repeat, new_bg_list(ui, {repeats = list.repeats[:]})})
		append(out, Prop_Value{.Background_Origin, new_bg_list(ui, {boxes = list.origins[:]}, .Padding_Box)})
		append(out, Prop_Value{.Background_Clip, new_bg_list(ui, {boxes = list.clips[:]})})
		append(out, Prop_Value{.Background_Attachment, new_bg_list(ui, {attachments = list.attachments[:]})})
	}
	return ""
}

@(private)
Bg_Layer :: struct {
	image:      Bg_Image,
	size:       Bg_Size,
	position:   [2]Bg_Offset,
	repeat:     [2]Bg_Repeat,
	origin:     Bg_Box,
	clip:       Bg_Box,
	attachment: Bg_Attachment,
	mode:       u8, // a mask layer's Mask_Mode
	op:         u8, // a mask layer's Mask_Op
}

// One layer of the shorthand: `<image> || <position> [/ <size>] ||
// <repeat> || <attachment> || <box> [<box>]`, and a color in the last. A
// `mask` layer (`mask`) has no attachment or color but a mode and a
// compositing operator, a `no-clip`, and boxes that default to the border box.
@(private)
parse_bg_layer :: proc(item: []Component, last: bool, mask := false) -> (layer: Bg_Layer, color: Value, err: string) {
	layer.origin, layer.clip = .Padding_Box, .Border_Box
	if mask do layer.origin = .Border_Box
	have: bit_set[enum {Image, Position, Repeat, Attachment, Color, Mode, Op, No_Clip}]
	boxes := 0
	is_pos :: proc(c: Component) -> bool {
		#partial switch c.tok.kind {
		case .Dimension, .Percentage: return true
		case .Number:                 return c.tok.num == 0
		case .Ident:
			switch c.tok.text {
			case "left", "right", "top", "bottom", "center": return true
			}
		}
		return false
	}
	i := 0
	for i < len(item) {
		c := item[i]
		t := c.tok
		if t.kind == .Url || t.kind == .Function || (t.kind == .Ident && t.text == "none") {
			// An image, unless it is a color function.
			if !(t.kind == .Function && is_color_function(t.text)) {
				if .Image in have do return {}, nil, "'background' takes one image per layer"
				layer.image, err = parse_bg_image(c)
				if err != "" do return
				have += {.Image}
				i += 1
				continue
			}
		}
		if t.kind == .Ident {
			if _, ok := keyword_in(BG_REPEAT_OPTIONS, t.text); ok || t.text == "repeat-x" || t.text == "repeat-y" {
				if .Repeat in have do return {}, nil, "'background' takes one repeat style per layer"
				n := 1
				if i + 1 < len(item) && item[i + 1].tok.kind == .Ident {
					if _, ok2 := keyword_in(BG_REPEAT_OPTIONS, item[i + 1].tok.text); ok2 && t.text != "repeat-x" && t.text != "repeat-y" do n = 2
				}
				layer.repeat, err = parse_bg_repeat(item[i:i + n])
				if err != "" do return
				have += {.Repeat}
				i += n
				continue
			}
			if mask {
				if v, ok := keyword_in(MASK_MODE_OPTIONS, t.text); ok {
					if .Mode in have do return {}, nil, "'mask' takes one mode per layer"
					layer.mode = v
					have += {.Mode}
					i += 1
					continue
				}
				if v, ok := keyword_in(MASK_OP_OPTIONS, t.text); ok {
					if .Op in have do return {}, nil, "'mask' takes one compositing operator per layer"
					layer.op = v
					have += {.Op}
					i += 1
					continue
				}
				if t.text == "no-clip" {
					if .No_Clip in have || boxes > 1 do return {}, nil, "'mask' takes at most one 'no-clip' with one box"
					layer.clip = .No_Clip
					have += {.No_Clip}
					i += 1
					continue
				}
				if t.text == "scroll" || t.text == "fixed" do return {}, nil, fmt.tprintf("'%s' is not a mask value", t.text)
			}
			if v, ok := keyword_in(BG_ATTACHMENT_OPTIONS, t.text); ok {
				if .Attachment in have do return {}, nil, "'background' takes one attachment per layer"
				layer.attachment = Bg_Attachment(v)
				have += {.Attachment}
				i += 1
				continue
			}
			if t.text == "local" do return {}, nil, "'background-attachment: local' is not supported (use scroll or fixed)"
			if v, ok := keyword_in(MASK_BOX_OPTIONS if mask else BG_BOX_OPTIONS, t.text); ok {
				switch boxes {
				case 0:
					layer.origin = Bg_Box(v)
					if .No_Clip not_in have do layer.clip = Bg_Box(v)
				case 1: if .No_Clip in have do return {}, nil, "'mask' takes at most one box next to 'no-clip'"
					layer.clip = Bg_Box(v)
				case:   return {}, nil, "'background' takes at most two boxes per layer"
				}
				boxes += 1
				i += 1
				continue
			}
		}
		if is_pos(c) {
			if .Position in have do return {}, nil, "'background' takes one position per layer"
			j := i
			for j < len(item) && j - i < 4 && is_pos(item[j]) do j += 1
			layer.position, err = parse_bg_position(item[i:j], "background")
			if err != "" do return
			have += {.Position}
			i = j
			if i < len(item) && item[i].tok.kind == .Delim && item[i].tok.text == "/" {
				i += 1
				k := i
				for k < len(item) && k - i < 2 {
					x := item[k].tok
					if !(x.kind == .Dimension || x.kind == .Percentage || (x.kind == .Number && x.num == 0) || (x.kind == .Ident && (x.text == "auto" || x.text == "cover" || x.text == "contain"))) do break
					k += 1
				}
				if k == i do return {}, nil, "expected a size after '/' in 'background'"
				layer.size, err = parse_bg_size(item[i:k])
				if err != "" do return
				i = k
			}
			continue
		}
		if t.kind == .Delim && t.text == "/" do return {}, nil, "a size in 'background' goes after a position: 'center / cover'"
		if v, cerr := parse_color(c, true); cerr == "" {
			if !last do return {}, nil, "only the last layer of 'background' may have a color"
			if .Color in have do return {}, nil, "'background' takes one color"
			color = v
			have += {.Color}
			i += 1
			continue
		}
		return {}, nil, fmt.tprintf("unexpected %s in 'background'", css.token_string(t))
	}
	return
}

@(private)
is_color_function :: proc(name: string) -> bool {
	switch strings.to_lower(name, context.temp_allocator) {
	case "rgb", "rgba", "hsl", "hsla", "hwb", "lab", "lch", "oklab", "oklch", "color", "color-mix":
		return true
	}
	return false
}

@(private)
parse_bg_image :: proc(c: Component) -> (im: Bg_Image, err: string) {
	t := c.tok
	#partial switch t.kind {
	case .Ident:
		if t.text == "none" do return {}, ""
	case .Url, .Function:
		if src, is_url, uerr := url_of(c); is_url {
			if uerr != "" do return {}, uerr
			return Bg_Image{kind = .Url, url = src}, ""
		}
		name := strings.to_lower(t.text, context.temp_allocator)
		switch name {
		case "linear-gradient", "repeating-linear-gradient":
			return parse_gradient(c, .Linear, strings.has_prefix(name, "repeating"))
		case "radial-gradient", "repeating-radial-gradient":
			return parse_gradient(c, .Radial, strings.has_prefix(name, "repeating"))
		case "conic-gradient", "repeating-conic-gradient":
			return parse_gradient(c, .Conic, strings.has_prefix(name, "repeating"))
		case "image-set", "cross-fade", "element", "paint":
			return {}, fmt.tprintf("'%s()' is not supported", t.text)
		}
	}
	return {}, fmt.tprintf("invalid image %s (expected none, url() or a gradient)", css.token_string(t))
}

@(private)
parse_gradient :: proc(c: Component, kind: Bg_Image_Kind, repeating: bool) -> (im: Bg_Image, err: string) {
	fn := c.tok.text
	im = Bg_Image{kind = kind, repeating = repeating, angle = 180 if kind == .Linear else 0}
	im.at = {{50, {}}, {50, {}}}
	args, serr := split_components(c.args)
	if serr != "" do return {}, serr
	items, ierr := comma_items(args, fn)
	if ierr != "" do return {}, ierr
	first := 0
	// The first item configures the gradient unless it is a color stop: its
	// interpolation method goes first or last, the shape, size, angle or
	// position in the rest.
	asked := false
	if len(items) > 0 {
		if _, cerr := parse_color(items[0][0]); cerr != "" {
			config := items[0]
			for word, k in config do if word.tok.kind == .Ident && word.tok.text == "in" {
				n: int
				im.space, im.hue, n, err = parse_interpolation(config[k:])
				if err == "" && k != 0 && k + n != len(config) do err = "the color interpolation method goes before or after the rest"
				if err != "" do return {}, fmt.tprintf("%s in '%s()'", err, fn)
				config = config[:k] if k > 0 else config[n:]
				asked = true
				break
			}
			if len(config) > 0 {
				switch kind {
				case .Linear: err = parse_linear_config(config, &im)
				case .Radial: err = parse_radial_config(config, &im)
				case .Conic:  err = parse_conic_config(config, &im)
				case .None, .Url:
				}
			}
			if err != "" do return {}, fmt.tprintf("%s in '%s()'", err, fn)
			first = 1
		}
	}
	stops := make([dynamic]Gradient_Stop, context.temp_allocator)
	for item in items[first:] {
		// A hint is a lone position between two color stops.
		if len(item) == 1 {
			if pos, ok := stop_position(item[0], kind); ok {
				if len(stops) == 0 || stops[len(stops) - 1].hint do return {}, fmt.tprintf("a color hint in '%s()' must be between two color stops", fn)
				append(&stops, Gradient_Stop{hint = true, pos = pos})
				continue
			}
		}
		col, cerr := parse_color(item[0])
		if cerr != "" do return {}, fmt.tprintf("%s in '%s()'", cerr, fn)
		if !asked && !legacy_color(item[0]) do im.space = .Oklab
		stop := Gradient_Stop{}
		if k, is_kw := col.(Keyword); is_kw && k == CURRENT_COLOR {
			stop.current = true
		} else {
			stop.color = col.(Color)
		}
		if len(item) > 3 do return {}, fmt.tprintf("a color stop in '%s()' takes a color and at most two positions", fn)
		if len(item) == 1 {
			append(&stops, stop)
			continue
		}
		for p in item[1:] {
			pos, ok := stop_position(p, kind)
			if !ok do return {}, fmt.tprintf("invalid stop position %s in '%s()'", css.token_string(p.tok), fn)
			stop.pos = pos
			append(&stops, stop)
		}
	}
	colors := 0
	for s in stops do if !s.hint do colors += 1
	if colors < 2 do return {}, fmt.tprintf("'%s()' needs at least two color stops", fn)
	if len(stops) > 0 && stops[len(stops) - 1].hint do return {}, fmt.tprintf("a color hint in '%s()' must be between two color stops", fn)
	if len(stops) > MAX_STOPS / 2 do return {}, fmt.tprintf("'%s()' takes at most %d stops", fn, MAX_STOPS / 2)
	im.stops = stops[:]
	return
}

// `in <space> [<method> hue]` at the start of `item`: the space, the hue
// method and how many components it took.
@(private)
parse_interpolation :: proc(item: []Component) -> (space: raster.Gradient_Space, hue: Hue_Method, n: int, err: string) {
	if len(item) < 2 || item[1].tok.kind != .Ident do return {}, {}, 0, "expected a color space after 'in'"
	name := strings.to_lower(item[1].tok.text, context.temp_allocator)
	switch name {
	case "srgb":           space = .Srgb
	case "srgb-linear":    space = .Srgb_Linear
	case "display-p3":     space = .Display_P3
	case "xyz", "xyz-d65": space = .Xyz_D65
	case "xyz-d50":        space = .Xyz_D50
	case "lab":            space = .Lab
	case "lch":            space = .Lch
	case "oklab":          space = .Oklab
	case "oklch":          space = .Oklch
	case "hsl":            space = .Hsl
	case "hwb":            space = .Hwb
	case:                  return {}, {}, 0, fmt.tprintf("unsupported color space '%s' (srgb, srgb-linear, display-p3, xyz, xyz-d50, xyz-d65, lab, lch, oklab, oklch, hsl, hwb)", item[1].tok.text)
	}
	n = 2
	if len(item) >= 4 && item[2].tok.kind == .Ident && item[3].tok.kind == .Ident && strings.to_lower(item[3].tok.text, context.temp_allocator) == "hue" {
		switch strings.to_lower(item[2].tok.text, context.temp_allocator) {
		case "shorter":    hue = .Shorter
		case "longer":     hue = .Longer
		case "increasing": hue = .Increasing
		case "decreasing": hue = .Decreasing
		case:              return {}, {}, 0, fmt.tprintf("invalid hue method '%s'", item[2].tok.text)
		}
		#partial switch space {
		case .Lch, .Oklch, .Hsl, .Hwb:
		case: return {}, {}, 0, fmt.tprintf("'%s hue' needs a polar color space (hsl, hwb, lch, oklch), not '%s'", item[2].tok.text, item[1].tok.text)
		}
		n = 4
	}
	return
}

// Whether a color is a legacy sRGB one (CSS Color 4 §12.1): a hex color, a
// name, transparent, currentcolor, rgb(), rgba(), hsl(), hsla() or hwb()
// (not a relative color, as Chromium counts them).
@(private)
legacy_color :: proc(c: Component) -> bool {
	if c.tok.kind != .Function do return true
	switch strings.to_lower(c.tok.text, context.temp_allocator) {
	case "rgb", "rgba", "hsl", "hsla", "hwb": return !is_relative_color(c.args)
	}
	return false
}

// A stop or hint position: a length or percentage (an angle or percentage
// for conic gradients, stored as a percentage of a turn).
@(private)
stop_position :: proc(c: Component, kind: Bg_Image_Kind) -> (Length, bool) {
	if kind == .Conic {
		if c.tok.kind == .Percentage do return {clamp_length(f32(c.tok.num)), .Percent}, true
		a, err := parse_angle(c, "conic-gradient")
		if err != "" do return {}, false
		return {a / 360 * 100, .Percent}, true
	}
	l, err := parse_length(c, "gradient", {.Percent, .Negative})
	return l, err == ""
}

@(private)
parse_linear_config :: proc(item: []Component, im: ^Bg_Image) -> string {
	if item[0].tok.kind == .Ident && item[0].tok.text == "to" {
		if len(item) < 2 || len(item) > 3 do return "expected 'to' and a side or corner"
		x, y: i8
		for c in item[1:] {
			if c.tok.kind != .Ident do return fmt.tprintf("invalid side %s", css.token_string(c.tok))
			switch c.tok.text {
			case "left", "right":
				if x != 0 do return "two horizontal sides"
				x = -1 if c.tok.text == "left" else 1
			case "top", "bottom":
				if y != 0 do return "two vertical sides"
				y = -1 if c.tok.text == "top" else 1
			case:
				return fmt.tprintf("invalid side '%s'", c.tok.text)
			}
		}
		if x != 0 && y != 0 {
			im.corner = {x, y}
		} else if x != 0 {
			im.angle = 90 if x > 0 else 270
		} else {
			im.angle = 180 if y > 0 else 0
		}
		return ""
	}
	if len(item) != 1 do return "expected an angle or 'to' a side"
	a, err := parse_angle(item[0], "linear-gradient")
	if err != "" do return err
	im.angle = a
	return ""
}

@(private)
parse_radial_config :: proc(item: []Component, im: ^Bg_Image) -> string {
	i := 0
	shape_set, size_set := false, false
	sizes := make([dynamic]Length, context.temp_allocator)
	for i < len(item) {
		c := item[i]
		if c.tok.kind == .Ident {
			switch c.tok.text {
			case "circle", "ellipse":
				if shape_set do return "two shapes"
				im.circle, shape_set = c.tok.text == "circle", true
				i += 1
				continue
			case "closest-side", "farthest-side", "closest-corner", "farthest-corner":
				if size_set do return "two sizes"
				switch c.tok.text {
				case "closest-side":    im.extent = .Closest_Side
				case "farthest-side":   im.extent = .Farthest_Side
				case "closest-corner":  im.extent = .Closest_Corner
				case "farthest-corner": im.extent = .Farthest_Corner
				}
				size_set = true
				i += 1
				continue
			case "at":
				pos, err := parse_bg_position(item[i + 1:], "radial-gradient")
				if err != "" do return err
				im.at = pos
				i = len(item)
				continue
			}
		}
		l, err := parse_length(c, "radial-gradient", {.Percent})
		if err != "" do return err
		if size_set && len(sizes) == 0 do return "two sizes"
		append(&sizes, l)
		size_set = true
		i += 1
	}
	switch len(sizes) {
	case 0:
	case 1:
		if shape_set && !im.circle do return "an ellipse takes two radii"
		if sizes[0].unit == .Percent do return "a circle's radius cannot be a percentage"
		im.circle, im.extent, im.radii = true, .Explicit, {sizes[0], sizes[0]}
	case 2:
		if im.circle do return "a circle takes one radius"
		im.extent, im.radii = .Explicit, {sizes[0], sizes[1]}
	case:
		return "too many radii"
	}
	return ""
}

@(private)
parse_conic_config :: proc(item: []Component, im: ^Bg_Image) -> string {
	i := 0
	for i < len(item) {
		c := item[i]
		if c.tok.kind == .Ident && c.tok.text == "from" && i + 1 < len(item) {
			a, err := parse_angle(item[i + 1], "conic-gradient")
			if err != "" do return err
			im.angle = a
			i += 2
			continue
		}
		if c.tok.kind == .Ident && c.tok.text == "at" {
			pos, err := parse_bg_position(item[i + 1:], "conic-gradient")
			if err != "" do return err
			im.at = pos
			return ""
		}
		return fmt.tprintf("unexpected %s", css.token_string(c.tok))
	}
	return ""
}

// `auto`, lengths and percentages (one or two), `cover`, `contain`.
@(private)
parse_bg_size :: proc(item: []Component) -> (sz: Bg_Size, err: string) {
	name :: "background-size"
	if len(item) == 1 && item[0].tok.kind == .Ident {
		switch item[0].tok.text {
		case "cover":   return {kind = .Cover}, ""
		case "contain": return {kind = .Contain}, ""
		}
	}
	if len(item) == 0 || len(item) > 2 do return {}, "'background-size' takes cover, contain, or one or two sizes"
	vals: [2]Length
	for c, k in item {
		vals[k], err = parse_length(c, name, {.Auto, .Percent})
		if err != "" do return
	}
	return {kind = .Lengths, w = vals[0], h = vals[1] if len(item) == 2 else Length{}}, ""
}

@(private)
parse_bg_repeat :: proc(item: []Component) -> (rep: [2]Bg_Repeat, err: string) {
	name :: "background-repeat"
	if len(item) == 1 && item[0].tok.kind == .Ident {
		switch item[0].tok.text {
		case "repeat-x": return {.Repeat, .No_Repeat}, ""
		case "repeat-y": return {.No_Repeat, .Repeat}, ""
		}
	}
	if len(item) == 0 || len(item) > 2 do return {}, "'background-repeat' takes one or two repeat styles"
	for c, k in item {
		v, e := parse_keyword(c, name, BG_REPEAT_OPTIONS)
		if e != "" do return {}, e
		rep[k] = Bg_Repeat(v.(Keyword))
	}
	if len(item) == 1 do rep[1] = rep[0]
	return
}

// A position: 1 or 2 of keywords, lengths and percentages (x then y, keywords
// may swap), or 3–4 values with edge offsets (`right 10px bottom 20px`).
@(private)
parse_bg_position :: proc(item: []Component, name: string) -> (pos: [2]Bg_Offset, err: string) {
	EXPECTED :: "a position: keywords (left, center, right, top, bottom), lengths or percentages"
	if len(item) == 0 || len(item) > 4 do return {}, fmt.tprintf("'%s' takes %s", name, EXPECTED)
	Axis_Kw :: struct {
		axis:  int, // 0 x, 1 y, -1 either (center)
		pct:   f32,
		ok:    bool,
	}
	kw :: proc(c: Component) -> Axis_Kw {
		if c.tok.kind != .Ident do return {}
		switch c.tok.text {
		case "left":   return {0, 0, true}
		case "right":  return {0, 100, true}
		case "top":    return {1, 0, true}
		case "bottom": return {1, 100, true}
		case "center": return {-1, 50, true}
		}
		return {}
	}
	length :: proc(c: Component, name: string) -> (Bg_Offset, string) {
		if c.tok.kind == .Percentage do return {clamp_length(f32(c.tok.num)), {}}, ""
		l, err := parse_length(c, name, {.Negative, .Percent}) // only a calc() can hold one here: its % is of the same room
		return {0, l}, err
	}
	center := Bg_Offset{50, {}}
	if len(item) <= 2 {
		vals: [2]Bg_Offset
		axes: [2]int
		for c, k in item {
			if a := kw(c); a.ok {
				vals[k], axes[k] = {a.pct, {}}, a.axis
			} else {
				vals[k], err = length(c, name)
				if err != "" do return
				axes[k] = -2 // a length: x first, then y
			}
		}
		if len(item) == 1 {
			if axes[0] == 1 do return {center, vals[0]}, ""
			return {vals[0], center}, ""
		}
		if axes[0] == 1 || axes[1] == 0 {
			// Swapped keywords: only when both are keywords.
			if axes[0] == -2 || axes[1] == -2 || axes[0] == 0 || axes[1] == 1 do return {}, fmt.tprintf("invalid position in '%s': x comes first (keywords may swap)", name)
			return {vals[1], vals[0]}, ""
		}
		return {vals[0], vals[1]}, ""
	}
	// Edge offsets: keyword [offset] keyword [offset].
	// `center` takes the axis the other keyword leaves, so it is placed last.
	set: [2]bool
	entries: [2]struct {
		axis: int,
		v:    Bg_Offset,
	}
	n := 0
	i := 0
	for i < len(item) {
		a := kw(item[i])
		if !a.ok do return {}, fmt.tprintf("invalid position in '%s': with 3 or 4 values each offset follows a keyword", name)
		if n == 2 do return {}, fmt.tprintf("invalid position in '%s': two values for one axis", name)
		off: Bg_Offset
		has_off := false
		if i + 1 < len(item) && !kw(item[i + 1]).ok {
			if a.axis == -1 do return {}, fmt.tprintf("invalid position in '%s': center takes no offset", name)
			off, err = length(item[i + 1], name)
			if err != "" do return
			has_off = true
		}
		v := Bg_Offset{a.pct, {}}
		if has_off {
			// From the far edge the offset counts back: right 10px = 100% - 10px.
			v.pct += off.pct if a.pct == 0 else -off.pct
			v.len = off.len
			if a.pct == 100 {
				if v.len.unit == .Calc {
					ok: bool
					if v.len, ok = calc_negate(parsing_ui(), v.len); !ok do return {}, fmt.tprintf("the calc() in '%s' is too complex", name)
				} else {
					v.len.value = -v.len.value
				}
			}
		}
		entries[n] = {a.axis, v}
		n += 1
		i += 2 if has_off else 1
	}
	for e in entries[:n] do if e.axis >= 0 {
		if set[e.axis] do return {}, fmt.tprintf("invalid position in '%s': two values for one axis", name)
		set[e.axis] = true
		pos[e.axis] = e.v
	}
	for e in entries[:n] do if e.axis == -1 {
		axis := 1 if set[0] else 0
		if set[axis] do return {}, fmt.tprintf("invalid position in '%s': two values for one axis", name)
		set[axis] = true
		pos[axis] = e.v
	}
	if !set[0] do pos[0] = center
	if !set[1] do pos[1] = center
	return
}

// --- Paint ---

// A gradient over one tile inside its painting area (raster.Gradient);
// its stops live in UI.paint_arena until the next paint.
@(private)
Draw_Gradient :: distinct raster.Gradient

// Length `l` in logical px: percentages of `ref`, font units of `fs`.
@(private)
bg_px :: proc(ui: ^UI, l: Length, fs, ref: f32) -> f32 {
	switch l.unit {
	case .Auto:    return 0
	case .Px:      return l.value
	case .Percent: return clamp_length(l.value * ref / 100)
	case .Em:      return em_px(l.value, fs)
	case .Rem:     return em_px(l.value, ui.units.root_font)
	case .Vw:      return clamp_length(l.value * ui.size.x / 100)
	case .Vh:      return clamp_length(l.value * ui.size.y / 100)
	case .Vmin:    return clamp_length(l.value * min(ui.size.x, ui.size.y) / 100)
	case .Vmax:    return clamp_length(l.value * max(ui.size.x, ui.size.y) / 100)
	case .Calc:    return calc_value(ui, l, {ref = ref, fs = fs, root = ui.units.root_font, viewport = ui.size})
	case .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax: // px once computed (computed_bg_list)
	}
	return 0
}

// A border box `lr`'s border, padding or content box, in logical px, and
// its radii.
@(private)
bg_box :: proc(ui: ^UI, lr: Rect, s: ^Style, e: Box_Edges, box: Bg_Box) -> (r: Rect, radii: raster.Radii) {
	r = lr
	radii = box_radii(ui, s, lr.w, lr.h)
	if box == .Border_Box || box == .No_Clip do return
	if box == .Margin_Box {
		m := e[MARGIN]
		r = Rect{r.x - m[3], r.y - m[0], r.w + m[1] + m[3], r.h + m[0] + m[2]}
		radii = raster.outset_radii(radii, m)
		return
	}
	geo := raster.box_geometry(raster.Box{rect = raster.Rect(r), radii = radii, border = s.border_width})
	r, radii = Rect(geo.inner), geo.inner_radii
	if box == .Content_Box {
		p := e[PADDING]
		r = Rect{r.x + p[3], r.y + p[0], max(0, r.w - p[1] - p[3]), max(0, r.h - p[0] - p[2])}
		radii = raster.inset_radii(radii, p)
	}
	return
}

// Whether node `i` has background images (then its border paints over them).
@(private)
has_bg_images :: proc(ui: ^UI, s: ^Style) -> bool {
	if s.bg_image == 0 do return false
	for im in bg_images(ui, s.bg_image) do if im.kind != .None do return true
	return false
}

// The box the background color fills: the last layer's clip.
@(private)
bg_color_box :: proc(ui: ^UI, s: ^Style) -> Bg_Box {
	n := len(bg_images(ui, s.bg_image))
	return list_at(bg_boxes(ui, s.bg_clip, .Border_Box), n - 1)
}

// The border, padding or content box of a painted box: `r`, its `radii` and
// device `border` in physical px, so clips meet the border as drawn.
@(private)
paint_box :: proc(r: Rect, radii: raster.Radii, border, pad: [4]f32, scale: f32, box: Bg_Box) -> (Rect, raster.Radii) {
	switch box {
	case .Border_Box, .Margin_Box:
		return r, radii
	case .No_Clip:
		return {-1e6, -1e6, 2e6, 2e6}, {}
	case .Padding_Box, .Content_Box:
	}
	geo := raster.box_geometry(raster.Box{rect = raster.Rect(r), radii = radii, border = border})
	inner, ir := Rect(geo.inner), geo.inner_radii
	if box == .Padding_Box do return inner, ir
	p := pad * scale
	c := Rect{inner.x + p[3], inner.y + p[0], max(0, inner.w - p[1] - p[3]), max(0, inner.h - p[0] - p[2])}
	return c, raster.inset_radii(ir, p)
}

// Paints the background image layers of the box `lr` (its border box in
// logical px), last first; `r`, `radii` and `border` are that box, its
// radii and its borders in physical px, as painted.
@(private)
paint_bg_images :: proc(ui: ^UI, lr: Rect, s: ^Style, e: Box_Edges, r: Rect, radii: raster.Radii, border: [4]f32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	for k := len(bg_images(ui, s.bg_image)) - 1; k >= 0; k -= 1 do paint_bg_layer(ui, lr, s, e, k, r, radii, border, opacity, scale, .Padding_Box, out)
}

// Layer `k` of `s`'s background-* lists (or mask-* ones: masks position in
// the border box by default, `default_origin`).
@(private)
paint_bg_layer :: proc(ui: ^UI, lr: Rect, s: ^Style, e: Box_Edges, k: int, r: Rect, radii: raster.Radii, border: [4]f32, opacity, scale: f32, default_origin: Bg_Box, out: ^[dynamic]Draw_Cmd) {
	im := bg_images(ui, s.bg_image)[k]
	if im.kind == .None do return
	origin_box := list_at(bg_boxes(ui, s.bg_origin, default_origin), k)
	area, _ := bg_box(ui, lr, s, e, origin_box)
	painted, _ := paint_box(r, radii, border, e[PADDING], scale, origin_box) // `area` as painted: on whole px
	// (Under a transform `fixed` is `scroll`: CSS Transforms 1, section 3.)
	if list_at(bg_attachments(ui, s.bg_attachment), k) == .Fixed && ui.paint_ps.xf == raster.IDENTITY {
		area = Rect{0, 0, ui.size.x, ui.size.y}
		painted = scaled(area, scale)
	}
	clip, clip_radii := paint_box(r, radii, border, e[PADDING], scale, list_at(bg_boxes(ui, s.bg_clip, .Border_Box), k))
	if clip.w <= 0 || clip.h <= 0 do return
	img: ^raster.Image
	natural: [2]f32
	if im.kind == .Url {
		img = lookup_image(ui, im.url)
		if img.w == 0 do return
		size := image_natural(img)
		natural = {f32(size.x), f32(size.y)}
	}
	tile := bg_tile_size(ui, s, list_at(bg_sizes(ui, s.bg_size), k), area, natural)
	if tile.x <= 0 || tile.y <= 0 do return
	rep := list_at(bg_repeats(ui, s.bg_repeat), k)
	// round: a whole number of tiles fits; an auto other side keeps the ratio.
	sz := list_at(bg_sizes(ui, s.bg_size), k)
	for axis in 0 ..< 2 {
		if rep[axis] != .Round do continue
		span := area.w if axis == 0 else area.h
		n := max(1, math.round(span / tile[axis]))
		if math.is_inf(n) do continue // a tile too small to count
		f := span / n / tile[axis]
		tile[axis] *= f
		other := 1 - axis
		other_auto := sz.kind == .Lengths && (sz.h if axis == 0 else sz.w).unit == .Auto
		if rep[other] != .Round && other_auto do tile[other] *= f
	}
	if tile.x <= 0 || tile.y <= 0 do return // rounded down to nothing (an empty area)
	pos := list_at(bg_positions(ui, s.bg_position), k)
	origin := [2]f32{
		area.x + (area.w - tile.x) * pos[0].pct / 100 + bg_px(ui, pos[0].len, s.font_size, area.w - tile.x),
		area.y + (area.h - tile.y) * pos[1].pct / 100 + bg_px(ui, pos[1].len, s.font_size, area.h - tile.y),
	}
	// space: as many whole tiles as fit, evenly spread (one: positioned).
	step := tile
	repeats := [2]bool{rep[0] == .Repeat || rep[0] == .Round, rep[1] == .Repeat || rep[1] == .Round}
	counts := [2]int{1, 1}
	fit := [2]f32{1, 1}
	for axis in 0 ..< 2 do if rep[axis] == .Space do fit[axis] = max(math.floor((area.w if axis == 0 else area.h) / tile[axis]), 1)
	for axis in 0 ..< 2 {
		n := fit[axis]
		if n < 2 do continue
		span := area.w if axis == 0 else area.h
		if !math.is_inf(n) do step[axis] = tile[axis] + (span - n * tile[axis]) / (n - 1)
		origin[axis] = area.x if axis == 0 else area.y
		if n > SPACED_SIDE && fit.x * fit.y > SPACED_SIDE * SPACED_SIDE {
			tile[axis], repeats[axis] = step[axis], true
		} else {
			counts[axis] = int(n)
		}
	}
	for ty in 0 ..< counts[1] do for tx in 0 ..< counts[0] {
		t := scaled(Rect{origin.x + f32(tx) * step.x, origin.y + f32(ty) * step.y, tile.x, tile.y}, scale)
		// A tile as large as its box is painted as the box is: where that
		// was rounded up, the next tile's start would show at its edge.
		if tile.x == area.w && origin.x == area.x do t.x, t.w = painted.x, painted.w
		if tile.y == area.h && origin.y == area.y do t.y, t.h = painted.y, painted.h
		// One that does not repeat lies on whole px, as an image's box does
		// (paint_image); a pattern keeps its period.
		px := snap(t)
		if !repeats.x do t.x, t.w = px.x, max(px.w, 1)
		if !repeats.y do t.y, t.h = px.y, max(px.h, 1)
		if im.kind == .Url {
			append(out, Draw_Image{image = drawn_image(ui, img, t, s), dest = t, mask = clip, radii = clip_radii, opacity = opacity, repeat = repeats})
		} else {
			paint_gradient(ui, s, im, t, clip, clip_radii, repeats, opacity, scale, out)
		}
	}
}

// `background-repeat: space` draws tile by tile up to this many squared. Past
// it an axis with more than this many repeats one tile as wide as the step to
// the next: what is left over is less than a tile, shared by so many gaps that
// none is a 60th of one.
@(private = "file")
SPACED_SIDE :: 64

// Tile size in logical px for a layer: background-size against the
// positioning area, with the image's natural size (none for gradients).
@(private)
bg_tile_size :: proc(ui: ^UI, s: ^Style, sz: Bg_Size, area: Rect, natural: [2]f32) -> [2]f32 {
	has_ratio := natural.x > 0 && natural.y > 0
	switch sz.kind {
	case .Cover, .Contain:
		if !has_ratio do return {area.w, area.h}
		f := max(area.w / natural.x, area.h / natural.y) if sz.kind == .Cover else min(area.w / natural.x, area.h / natural.y)
		return natural * f
	case .Lengths:
		w_auto, h_auto := sz.w.unit == .Auto, sz.h.unit == .Auto
		w, h := bg_px(ui, sz.w, s.font_size, area.w), bg_px(ui, sz.h, s.font_size, area.h)
		switch {
		case w_auto && h_auto: return natural if has_ratio else {area.w, area.h}
		case w_auto:           return {h * natural.x / natural.y if has_ratio else area.w, h}
		case h_auto:           return {w, w * natural.y / natural.x if has_ratio else area.h}
		}
		return {w, h}
	}
	return {}
}

// The radius (px) a radial gradient of no size is drawn with.
@(private)
TINY_RADIUS :: 1.0 / 65536

// A gradient in tile `t` (physical px): geometry and stops resolved.
@(private)
paint_gradient :: proc(ui: ^UI, s: ^Style, im: Bg_Image, t, area: Rect, radii: raster.Radii, repeat: [2]bool, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	w, h := t.w, t.h
	center := [2]f32{im.at[0].pct / 100 * w + bg_px(ui, im.at[0].len, s.font_size, w / scale) * scale, im.at[1].pct / 100 * h + bg_px(ui, im.at[1].len, s.font_size, h / scale) * scale}
	geom: [4]f32
	length: f32 // the gradient line's length in px, for stop lengths
	switch im.kind {
	case .Linear:
		dir: [2]f32
		if im.corner != {} {
			// The 50% line runs through the other two corners.
			v := [2]f32{f32(im.corner.x) * h, f32(im.corner.y) * w}
			dir = v / math.sqrt(v.x * v.x + v.y * v.y)
		} else {
			a := im.angle * f32(math.PI) / 180
			dir = {math.sin(a), -math.cos(a)}
		}
		length = abs(w * dir.x) + abs(h * dir.y)
		if length <= 0 do return
		geom = {w / 2, h / 2, dir.x / length, dir.y / length}
	case .Radial:
		r: [2]f32
		dx := [2]f32{center.x, w - center.x}
		dy := [2]f32{center.y, h - center.y}
		switch im.extent {
		case .Explicit:
			r = {bg_px(ui, im.radii[0], s.font_size, w / scale) * scale, bg_px(ui, im.radii[1], s.font_size, h / scale) * scale}
		case .Closest_Side, .Closest_Corner:
			r = {min(abs(dx[0]), abs(dx[1])), min(abs(dy[0]), abs(dy[1]))}
		case .Farthest_Side, .Farthest_Corner:
			r = {max(abs(dx[0]), abs(dx[1])), max(abs(dy[0]), abs(dy[1]))}
		}
		if im.extent != .Explicit && im.circle {
			if im.extent == .Closest_Side || im.extent == .Farthest_Side {
				side := min(r.x, r.y) if im.extent == .Closest_Side else max(r.x, r.y)
				r = {side, side}
			} else {
				corner := math.sqrt(r.x * r.x + r.y * r.y)
				r = {corner, corner}
			}
		} else if im.extent == .Closest_Corner || im.extent == .Farthest_Corner {
			r *= math.SQRT_TWO // an ellipse through the corner, the sides' ratio
		}
		// A shape of no width or height is a tiny one, as tall or wide as can
		// be when only one side is nothing (CSS Images 3): the last color all
		// over, but for stops at lengths. (The center moves a hair off any
		// pixel's, where the first color would show.)
		if !(r.x > 0) || !(r.y > 0) {
			switch {
			case r.x <= 0 && (r.y <= 0 || im.circle): r = {TINY_RADIUS, TINY_RADIUS}
			case r.x <= 0:                            r = {TINY_RADIUS, 1e30}
			case:                                     r = {1e30, TINY_RADIUS}
			}
			center += 1.0 / 4096
		}
		length = r.x
		geom = {center.x, center.y, 1 / r.x, 1 / r.y}
	case .Conic:
		length = 1
		geom = {center.x, center.y, im.angle / 360, 0}
	case .None, .Url:
		return
	}
	stops := resolve_stops(ui, s, im, length, scale)
	if len(stops) < 2 do return
	repeating := im.repeating
	first, last := stops[0], stops[len(stops) - 1]
	if period := last.pos - first.pos; repeating && (period <= 0 || (im.kind != .Conic && period * length < 1.0 / 16)) {
		// Nothing to repeat is the last color all over; a period too fine to
		// draw is the average (CSS Images 3).
		repeating = false
		color := last.color
		if period > 0 {
			color = 0
			for st, k in stops[1:] do color += (st.color + stops[k].color) / 2 * ((st.pos - stops[k].pos) / period)
		}
		for &st in stops do st.color = color
	}
	kinds := [Bg_Image_Kind]raster.Gradient_Kind{.None = .Linear, .Url = .Linear, .Linear = .Linear, .Radial = .Radial, .Conic = .Conic}
	append(out, Draw_Gradient{area = raster.Rect(area), radii = radii, tile = raster.Rect(t), repeat = repeat, kind = kinds[im.kind], geom = geom, stops = stops, repeating = repeating, opacity = opacity, space = im.space})
}

// The color spaces (color.odin) of raster.Gradient_Space.
@(private)
GRADIENT_SPACES :: [raster.Gradient_Space]Color_Space {
	.Srgb        = .Srgb,
	.Srgb_Linear = .Srgb_Linear,
	.Display_P3  = .Display_P3,
	.Xyz_D65     = .Xyz_D65,
	.Xyz_D50     = .Xyz_D50,
	.Lab         = .Lab,
	.Lch         = .Lch,
	.Oklab       = .Oklab,
	.Oklch       = .Oklch,
	.Hsl         = .Hsl,
	.Hwb         = .Hwb,
}

// CSS's color stop fix-up: missing first/last positions are 0 and 100%,
// positions never go back, unpositioned runs spread evenly; hints become
// extra stops along their curve. Positions are fractions of the line.
@(private)
resolve_stops :: proc(ui: ^UI, s: ^Style, im: Bg_Image, length, scale: f32) -> []raster.Gradient_Stop {
	if ui.paint_arena.block_allocator.procedure == nil do mem.dynamic_arena_init(&ui.paint_arena, ui.allocator, ui.allocator)
	n := len(im.stops)
	pos := make([]f32, n, context.temp_allocator)
	known := make([]bool, n, context.temp_allocator)
	for st, k in im.stops {
		if st.pos.unit == .Auto do continue
		known[k] = true
		pos[k] = st.pos.value / 100 if st.pos.unit == .Percent else bg_px(ui, st.pos, s.font_size, length / scale) * scale / length
	}
	if !known[0] do pos[0], known[0] = 0, true
	if !known[n - 1] do pos[n - 1], known[n - 1] = 1, true
	high := pos[0]
	for k in 0 ..< n do if known[k] {
		pos[k] = max(pos[k], high)
		high = pos[k]
	}
	for k := 0; k < n; {
		if known[k] {
			k += 1
			continue
		}
		j := k
		for !known[j] do j += 1
		a, b := pos[k - 1], pos[j]
		for m in k ..< j do pos[m] = a + (b - a) * f32(m - k + 1) / f32(j - k + 1)
		k = j
	}
	// Each color stop in the space: its components, alpha and whether its
	// hue is powerless (as color-mix() takes them: convert_for_mix).
	Coded :: struct {
		v:       [3]f64,
		alpha:   f64,
		missing: bool,
	}
	spaces := GRADIENT_SPACES
	space := spaces[im.space]
	h := hue_index(space)
	coded := make([]Coded, n, context.temp_allocator)
	for st, k in im.stops do if !st.hint {
		c := s.color if st.current else st.color
		v := [3]f64{f64(c.r) / 255, f64(c.g) / 255, f64(c.b) / 255}
		if space != .Srgb do v = srgb_to_space(v, space)
		missing := h >= 0 && hue_powerless(v, space)
		if missing {
			v[h] = 0
			if h == 2 do v[1] = 0 // lch, oklch: no chroma either
		}
		coded[k] = {v, f64(c.a) / 255, missing}
	}
	// The colors at the ends of the part from color stop a to b, as the
	// stops hold them (premultiplied but for the hue): a powerless hue takes
	// the other's, the hue method picks the way around (as color_mix).
	ends :: proc(a, b: Coded, h: int, method: Hue_Method) -> (x, y: [4]f32) {
		a, b := a, b
		if h >= 0 {
			if a.missing && !b.missing do a.v[h] = b.v[h]
			if b.missing && !a.missing do b.v[h] = a.v[h]
			h0, h1 := a.v[h], b.v[h]
			d := h1 - h0
			switch method {
			case .Shorter:
				if d > 180 do h0 += 360
				else if d < -180 do h1 += 360
			case .Longer:
				if d > 0 && d < 180 do h0 += 360
				else if d > -180 && d <= 0 do h1 += 360
			case .Increasing:
				if d < 0 do h1 += 360
			case .Decreasing:
				if d > 0 do h0 += 360
			}
			a.v[h], b.v[h] = h0, h1
		}
		held :: proc(c: Coded, h: int) -> (o: [4]f32) {
			for k in 0 ..< 3 do o[k] = f32(c.v[k] if k == h else c.v[k] * c.alpha)
			o[3] = f32(c.alpha)
			return
		}
		return held(a, h), held(b, h)
	}
	// Each part between two color stops from its start to its end: where a
	// part starts with another color than the last one ended with (a hue
	// taken from another stop, or moved by a turn), both are at the stop's
	// position, so nothing is drawn between them.
	out := make([dynamic]raster.Gradient_Stop, 0, MAX_STOPS, mem.dynamic_arena_allocator(&ui.paint_arena))
	prev := 0
	for k in 1 ..< n {
		if im.stops[k].hint do continue
		x, y := ends(coded[prev], coded[k], h, im.hue)
		p0, p1 := pos[prev], pos[k]
		if len(out) == 0 || out[len(out) - 1] != {x, p0} do append(&out, raster.Gradient_Stop{x, p0})
		if k - prev == 2 && p1 > p0 {
			// A hint between them: the color is halfway at it, on the curve
			// t^(log 0.5 / log hint). Nine inner stops, closer together on
			// the longer side, where the curve turns; at an end, a sharp edge.
			to_hint := clamp((pos[k - 1] - p0) / (p1 - p0), 0, 1)
			if to_hint == 0 || to_hint == 1 {
				append(&out, raster.Gradient_Stop{y if to_hint == 0 else x, p0 if to_hint == 0 else p1})
			} else {
				e := math.ln(f32(0.5)) / math.ln(to_hint)
				for m in 0 ..< 9 {
					t: f32
					if to_hint > 0.5 {
						t = to_hint * f32(7 + m) / 13 if m < 7 else to_hint + (1 - to_hint) * f32(m - 6) / 3
					} else {
						t = to_hint * f32(m + 1) / 3 if m < 2 else to_hint + (1 - to_hint) * f32(m - 2) / 13
					}
					append(&out, raster.Gradient_Stop{x + (y - x) * math.pow(t, e), p0 + (p1 - p0) * t})
				}
			}
		}
		append(&out, raster.Gradient_Stop{y, p1})
		prev = k
	}
	return out[:]
}
