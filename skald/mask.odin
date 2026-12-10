package skald

import "core:fmt"
import raster "raster"

// CSS masks: mask-* layers are background-like (their lists share Bg_List
// and paint through paint_bg_layer), drawn into the box's group mask.

Mask_Mode :: enum u8 {
	Match_Source, // alpha for images and gradients
	Alpha,
	Luminance,
}

Mask_Op :: enum u8 {
	Add,
	Subtract,
	Intersect,
	Exclude,
}

@(private)
MASK_MODE_OPTIONS := []Keyword_Option{{"match-source", u8(Mask_Mode.Match_Source)}, {"alpha", u8(Mask_Mode.Alpha)}, {"luminance", u8(Mask_Mode.Luminance)}}
@(private)
MASK_OP_OPTIONS := []Keyword_Option{{"add", u8(Mask_Op.Add)}, {"subtract", u8(Mask_Op.Subtract)}, {"intersect", u8(Mask_Op.Intersect)}, {"exclude", u8(Mask_Op.Exclude)}}
// fill-box, stroke-box and view-box are the border box for boxes.
@(private)
MASK_BOX_OPTIONS := []Keyword_Option {
	{"border-box", u8(Bg_Box.Border_Box)},
	{"padding-box", u8(Bg_Box.Padding_Box)},
	{"content-box", u8(Bg_Box.Content_Box)},
	{"fill-box", u8(Bg_Box.Border_Box)},
	{"stroke-box", u8(Bg_Box.Border_Box)},
	{"view-box", u8(Bg_Box.Border_Box)},
}

// The mask-* longhands and the `mask` shorthand.
@(private)
parse_mask :: proc(ui: ^UI, name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	items, err := comma_items(comps, name)
	if err != "" do return err
	if len(items) > MAX_BG_LAYERS do return fmt.tprintf("'%s' takes at most %d layers", name, MAX_BG_LAYERS)
	images := make([dynamic]Bg_Image, context.temp_allocator)
	sizes := make([dynamic]Bg_Size, context.temp_allocator)
	positions := make([dynamic][2]Bg_Offset, context.temp_allocator)
	repeats := make([dynamic][2]Bg_Repeat, context.temp_allocator)
	origins := make([dynamic]Bg_Box, context.temp_allocator)
	clips := make([dynamic]Bg_Box, context.temp_allocator)
	modes := make([dynamic]u8, context.temp_allocator)
	ops := make([dynamic]u8, context.temp_allocator)
	keyword :: proc(item: []Component, name: string, options: []Keyword_Option) -> (u8, string) {
		if len(item) != 1 do return 0, fmt.tprintf("'%s' takes one value per comma-separated layer", name)
		v, err := parse_keyword(item[0], name, options)
		if err != "" do return 0, err
		return u8(v.(Keyword)), ""
	}
	for item in items {
		switch name {
		case "mask-image":
			if len(item) != 1 do return "'mask-image' takes one image per comma-separated layer"
			im, e := parse_bg_image(item[0])
			if e != "" do return e
			append(&images, im)
		case "mask-size":
			sz, e := parse_bg_size(item)
			if e != "" do return e
			append(&sizes, sz)
		case "mask-position":
			pos, e := parse_bg_position(item, name)
			if e != "" do return e
			append(&positions, pos)
		case "mask-repeat":
			rep, e := parse_bg_repeat(item)
			if e != "" do return e
			append(&repeats, rep)
		case "mask-origin":
			v, e := keyword(item, name, MASK_BOX_OPTIONS)
			if e != "" do return e
			append(&origins, Bg_Box(v))
		case "mask-clip":
			if len(item) == 1 && item[0].tok.kind == .Ident && item[0].tok.text == "no-clip" {
				append(&clips, Bg_Box.No_Clip)
				continue
			}
			v, e := keyword(item, name, MASK_BOX_OPTIONS)
			if e != "" do return e
			append(&clips, Bg_Box(v))
		case "mask-mode":
			v, e := keyword(item, name, MASK_MODE_OPTIONS)
			if e != "" do return e
			append(&modes, v)
		case "mask-composite":
			v, e := keyword(item, name, MASK_OP_OPTIONS)
			if e != "" do return e
			append(&ops, v)
		case "mask":
			// The mask-only keywords, then the rest as a background layer.
			rest := make([dynamic]Component, context.temp_allocator)
			mode, op := u8(Mask_Mode.Match_Source), u8(Mask_Op.Add)
			no_clip, boxes := false, 0
			for c in item {
				if c.tok.kind == .Ident {
					if v, e := parse_keyword(c, name, MASK_MODE_OPTIONS); e == "" {
						mode = u8(v.(Keyword))
						continue
					}
					if v, e := parse_keyword(c, name, MASK_OP_OPTIONS); e == "" {
						op = u8(v.(Keyword))
						continue
					}
					if c.tok.text == "no-clip" {
						no_clip = true
						continue
					}
					if v, e := parse_keyword(c, name, MASK_BOX_OPTIONS); e == "" {
						boxes += 1
						b := c
						b.tok.text = BG_BOX_OPTIONS[v.(Keyword)].name
						append(&rest, b)
						continue
					}
				}
				append(&rest, c)
			}
			layer, _, e := parse_bg_layer(rest[:], false)
			if e != "" do return e
			if boxes == 0 do layer.origin, layer.clip = .Border_Box, .Border_Box
			if no_clip do layer.clip = .No_Clip
			append(&images, layer.image)
			append(&sizes, layer.size)
			append(&positions, layer.position)
			append(&repeats, layer.repeat)
			append(&origins, layer.origin)
			append(&clips, layer.clip)
			append(&modes, mode)
			append(&ops, op)
		}
	}
	switch name {
	case "mask-image":     append(out, Prop_Value{.Mask_Image, new_bg_list(ui, {images = images[:]})})
	case "mask-size":      append(out, Prop_Value{.Mask_Size, new_bg_list(ui, {sizes = sizes[:]})})
	case "mask-position":  append(out, Prop_Value{.Mask_Position, new_bg_list(ui, {positions = positions[:]})})
	case "mask-repeat":    append(out, Prop_Value{.Mask_Repeat, new_bg_list(ui, {repeats = repeats[:]})})
	case "mask-origin":    append(out, Prop_Value{.Mask_Origin, new_bg_list(ui, {boxes = origins[:]})})
	case "mask-clip":      append(out, Prop_Value{.Mask_Clip, new_bg_list(ui, {boxes = clips[:]})})
	case "mask-mode":      append(out, Prop_Value{.Mask_Mode, new_bg_list(ui, {modes = modes[:]})})
	case "mask-composite": append(out, Prop_Value{.Mask_Composite, new_bg_list(ui, {modes = ops[:]})})
	case "mask":
		append(out, Prop_Value{.Mask_Image, new_bg_list(ui, {images = images[:]})})
		append(out, Prop_Value{.Mask_Size, new_bg_list(ui, {sizes = sizes[:]})})
		append(out, Prop_Value{.Mask_Position, new_bg_list(ui, {positions = positions[:]})})
		append(out, Prop_Value{.Mask_Repeat, new_bg_list(ui, {repeats = repeats[:]})})
		append(out, Prop_Value{.Mask_Origin, new_bg_list(ui, {boxes = origins[:]})})
		append(out, Prop_Value{.Mask_Clip, new_bg_list(ui, {boxes = clips[:]})})
		append(out, Prop_Value{.Mask_Mode, new_bg_list(ui, {modes = modes[:]})})
		append(out, Prop_Value{.Mask_Composite, new_bg_list(ui, {modes = ops[:]})})
	}
	return ""
}

// Node style `s` has a mask image (none-only lists do not mask).
@(private)
has_mask :: proc(ui: ^UI, s: ^Style) -> bool {
	if s.mask_image == 0 do return false
	for im in bg_images(ui, s.mask_image) do if im.kind != .None do return true
	return false
}

// Node `i`'s mask, into its group's mask (Draw_Mask already appended), in
// its local space: its mask layers bottom first, each composited onto those
// under it by its mask-composite (luminance layers through
// luminance-to-alpha), then its clip-path intersected.
@(private)
paint_mask :: proc(ui: ^UI, i: u32, s: ^Style, scale: f32, out: ^[dynamic]Draw_Cmd) {
	lr := ui.nodes[i].rect
	r := snap(scaled(lr, scale))
	radii := box_radii(s, lr.w, lr.h) * scale
	border := device_borders(s.border_width, scale)
	layered := has_mask(ui, s)
	if layered {
		// The mask lists through the background painter.
		ms := s^
		ms.bg_image, ms.bg_size, ms.bg_position, ms.bg_repeat = s.mask_image, s.mask_size, s.mask_position, s.mask_repeat
		ms.bg_origin, ms.bg_clip, ms.bg_attachment = s.mask_origin, s.mask_clip, 0
		luminance := raster.Filters{count = 1}
		luminance.ops[0].kind = .Luminance_To_Alpha
		n := len(bg_images(ui, s.mask_image))
		for k := n - 1; k >= 0; k -= 1 {
			mode := Mask_Mode(list_at(bg_modes(ui, s.mask_mode), k))
			blend := raster.Blend_Mode.Normal
			if k < n - 1 {
				switch Mask_Op(list_at(bg_modes(ui, s.mask_composite), k)) {
				case .Add:
				case .Subtract:  blend = .Mask_Subtract
				case .Intersect: blend = .Mask_Intersect
				case .Exclude:   blend = .Mask_Exclude
				}
			}
			grouped := mode == .Luminance || blend != .Normal
			at := len(out)
			if grouped do append(out, Draw_Group{opacity = 1, blend = blend, filters = paint_filters(ui, &luminance, 1) if mode == .Luminance else nil})
			paint_bg_layer(ui, lr, &ms, k, r, radii, border, 1, scale, .Border_Box, out)
			if grouped do end_group(out, at)
		}
	}
	if s.clip_path == 0 do return
	at := len(out)
	if layered do append(out, Draw_Group{opacity = 1, blend = .Mask_Intersect})
	paint_clip_path(ui, i, s, scale, out)
	if layered do end_group(out, at)
}
