package skald

import "core:fmt"
import "core:strings"
import css "css"
import raster "raster"

// CSS `cursor: [url(src) [x y],]* keyword`: images tried in order (the
// first that loads shows, its hotspot at x y image pixels, default the
// top-left corner), else the keyword.

// One `url(src) [x y]` of a cursor.
Cursor_Image :: struct {
	src:     string,
	hotspot: [2]f32,
}

// Index + 1 into UI.cursor_lists; 0: no images.
Cursor_Ref :: distinct u16

// A `cursor` value with images (Value variant).
@(private)
Cursor_Value :: struct {
	keyword: Cursor,
	images:  Cursor_Ref,
}

// The address of `url(...)` (an unquoted url token or url("...")).
@(private)
url_of :: proc(c: Component) -> (src: string, is_url: bool, err: string) {
	t := c.tok
	if t.kind == .Url do return t.text, true, ""
	if t.kind != .Function || !strings.equal_fold(t.text, "url") do return "", false, ""
	args, e := split_components(c.args)
	if e != "" do return "", true, e
	if len(args) != 1 || args[0].tok.kind != .String do return "", true, "url() takes one address"
	return args[0].tok.text, true, ""
}

@(private)
parse_cursor :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	items, err := comma_items(comps, "cursor")
	if err != "" do return err
	last := items[len(items) - 1]
	if len(last) != 1 do return "'cursor' ends with a keyword (auto, default, pointer, ...)"
	kw, kerr := parse_keyword(last[0], "cursor", CURSOR_OPTIONS)
	if kerr != "" do return kerr
	if len(items) == 1 {
		append(out, Prop_Value{.Cursor, kw})
		return ""
	}
	images := make([]Cursor_Image, len(items) - 1, context.temp_allocator)
	for item, k in items[:len(items) - 1] {
		src, is_url, uerr := url_of(item[0])
		if uerr != "" do return uerr
		if !is_url do return fmt.tprintf("'cursor' takes url(...) images before its keyword, got %s", css.token_string(item[0].tok))
		images[k].src = src
		switch len(item) {
		case 1:
		case 3:
			for a in 0 ..< 2 {
				t := item[1 + a].tok
				if t.kind != .Number || t.num < 0 do return "a cursor hotspot is two non-negative numbers (image pixels): url(...) x y"
				images[k].hotspot[a] = clamp_length(f32(t.num))
			}
		case:
			return "a cursor image is url(...) or url(...) x y"
		}
	}
	if ui.cursor_lists == nil do ui.cursor_lists = make([dynamic][]Cursor_Image, ui.allocator)
	h := content_hash(&images)
	k, found := list_find(&ui.pools.lists.cursor, h, ui.cursor_lists[:], images, same_slice)
	if !found {
		if len(ui.cursor_lists) >= 65535 do return "too many 'cursor' image lists"
		list := make([]Cursor_Image, len(images), ui.allocator)
		for im, j in images do list[j] = Cursor_Image{clone(im.src, ui.allocator), im.hotspot}
		k = list_put(&ui.pools.lists.cursor, h, &ui.cursor_lists, list, ui.allocator)
	}
	append(out, Prop_Value{.Cursor, Cursor_Value{Cursor(kw.(Keyword)), Cursor_Ref(k + 1)}})
	return ""
}

@(private)
cursor_list_free :: proc(ui: ^UI, l: ^[]Cursor_Image) {
	for im in l do delete(im.src, ui.allocator)
	delete(l^, ui.allocator)
}

@(private)
cursor_destroy :: proc(ui: ^UI) {
	for &l in ui.cursor_lists do cursor_list_free(ui, &l)
	delete(ui.cursor_lists)
}

// The first of a cursor's images that loads, its source and its hotspot
// (whole pixels inside the image).
@(private)
cursor_image :: proc(ui: ^UI, ref: Cursor_Ref) -> (img: ^raster.Image, src: string, hot: [2]i32, ok: bool) {
	if ref == 0 do return
	for im in ui.cursor_lists[ref - 1] {
		p := lookup_image(ui, im.src)
		if p.w == 0 || p.drawn != nil do continue
		hot = {clamp(i32(im.hotspot.x), 0, i32(p.w - 1)), clamp(i32(im.hotspot.y), 0, i32(p.h - 1))}
		return p, im.src, hot, true
	}
	return
}

// The cursor keyword and images at window point `pos`: the hovered node's
// `cursor`, with auto resolved (text over enabled fields and selectable
// text, the pointer over an enabled clickable box and its content, the
// arrow elsewhere, over a disabled clickable box and over scrollbars).
@(private)
cursor_spec_at :: proc(ui: ^UI, pos: [2]f32) -> (Cursor, Cursor_Ref) {
	update(ui)
	if _, _, _, on_bar := scrollbar_at(ui, pos); on_bar do return .Default, 0
	if n := live(ui, ui.resizing.node); n != 0 do return resize_cursor(ui, n), 0
	if n := resizer_at(ui, pos); n != 0 do return resize_cursor(ui, n), 0
	i := hit_test(ui, pos)
	if i == 0 do return .Default, 0
	s := ui.nodes[i].style
	// A generated box shows its own cursor (it hits as its element).
	if g := node_ext(ui, i).gen_node; g != {} {
		if h := hit_tree(ui, pos); h == g[0] || h == g[1] do s = ui.nodes[h].style
	}
	if s.cursor != .Auto do return s.cursor, s.cursor_image
	if is_field(ui.nodes[i].kind) && .Disabled not_in ui.nodes[i].flags do return .Text, s.cursor_image
	if b := clickable_box_of(ui, i); b != 0 do return .Default if .Disabled in ui.nodes[b].flags else .Pointer, s.cursor_image
	if selectable(ui, text_owner(ui, i)) do return .Text, s.cursor_image // a span: its paragraph's text
	return .Default, s.cursor_image
}

// The mouse cursor at window point `pos` (CSS `cursor`, auto resolved); with
// images, the keyword shown when none of them loads (see cursor_image_at).
cursor_at :: proc(ui: ^UI, pos: [2]f32) -> Cursor {
	c, _ := cursor_spec_at(ui, pos)
	return c
}

// The image the mouse cursor shows at window point `pos` (`cursor:
// url(...)`): its source and hotspot; ok is false when a keyword shows.
cursor_image_at :: proc(ui: ^UI, pos: [2]f32) -> (src: string, hotspot: [2]i32, ok: bool) {
	_, ref := cursor_spec_at(ui, pos)
	_, src, hotspot, ok = cursor_image(ui, ref)
	return
}
