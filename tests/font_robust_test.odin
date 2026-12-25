package gler_tests

import "core:fmt"
import "core:log"
import "core:os"
import "core:sync"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Font parsing details that damaged or unusual fonts reach, against tiny
// fonts built here (fallback_test.odin's builders): which 'cmap' subtable is
// read, how far a charstring may draw, what the line metrics tables may say.

@(private = "file")
BLACK3 :: [3]u8{0, 0, 0}

// "A" then `text` set in Inter then `family` (`font` added first): whether
// the font's square (fallback_test.odin: 20×28 px at 40px, 2px right of its
// pen) is drawn solid in the text color.
@(private = "file")
square_drawn :: proc(t: ^testing.T, family: string, font: []byte, text: string, system_fonts := false) -> bool {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = !system_fonts})
	defer gler.destroy(ui)
	if font != nil do testing.expectf(t, gler.add_font(ui, family, font) == "", "add_font %s", family)
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
#t { position: absolute; left: 20px; top: 20px; font-size: 40px; line-height: 50px; color: #000000; font-family: Inter, Sq }
`)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text(text, id = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "t"))
	sx0, sx1 := int(r.x + r.w) - 22, int(r.x + r.w) - 2
	base := int(r.y) + 39
	for y in base - 25 ..< base - 3 do for x in sx0 + 3 ..< sx1 - 3 {
		if raster.pixel(&c, x, y).rgb != BLACK3 do return false
	}
	return true
}

// 'cmap' builders: `cmap_of` takes (platform, encoding, subtable) records.

@(private = "file")
Cmap_Record :: struct {
	platform, encoding: int,
	sub:                []byte,
}

@(private = "file")
cmap_of :: proc(records: []Cmap_Record) -> []byte {
	b := synthetic_buf(128)
	synthetic_put16(&b, 0)
	synthetic_put16(&b, len(records))
	at := 4 + 8 * len(records)
	for r in records {
		synthetic_put16(&b, r.platform)
		synthetic_put16(&b, r.encoding)
		synthetic_put32(&b, at)
		at += len(r.sub)
	}
	for r in records do append(&b, ..r.sub)
	return b[:]
}

// Format 12: (first, last, glyph of first) groups.
@(private = "file")
cmap12 :: proc(groups: [][3]int) -> []byte {
	b := synthetic_buf(64)
	synthetic_put16(&b, 12)
	synthetic_put16(&b, 0)
	synthetic_put32(&b, 16 + 12 * len(groups))
	synthetic_put32(&b, 0)
	synthetic_put32(&b, len(groups))
	for g in groups do for v in g do synthetic_put32(&b, v)
	return b[:]
}

// Format 4 over (start, end, idDelta) segments sorted by end, closed by 0xFFFF.
@(private = "file")
cmap4 :: proc(segs: [][3]int) -> []byte {
	n := len(segs) + 1
	b := synthetic_buf(64)
	synthetic_put16(&b, 4)
	synthetic_put16(&b, 16 + 8 * n)
	synthetic_put16(&b, 0)
	synthetic_put16(&b, 2 * n)
	for _ in 0 ..< 3 do synthetic_put16(&b, 0) // searchRange, entrySelector, rangeShift (unused)
	for s in segs do synthetic_put16(&b, s[1])
	synthetic_put16(&b, 0xFFFF)
	synthetic_put16(&b, 0) // reservedPad
	for s in segs do synthetic_put16(&b, s[0])
	synthetic_put16(&b, 0xFFFF)
	for s in segs do synthetic_put16(&b, s[2] & 0xFFFF)
	synthetic_put16(&b, 1)
	for _ in 0 ..< n do synthetic_put16(&b, 0) // idRangeOffset
	return b[:]
}

// Format 14 (variation selectors) with no records: a subtable nothing can look codepoints up in.
@(private = "file")
cmap14 :: proc() -> []byte {
	b := synthetic_buf(16)
	synthetic_put16(&b, 14)
	synthetic_put32(&b, 10)
	synthetic_put32(&b, 0)
	return b[:]
}

// A format 14 (variation selectors) subtable never shadows the Unicode one
// before it: it maps no codepoint, and kb_text_shape (which picks the glyphs
// drawn) skips it. Fonts list it last, so its record used to win.
@(test)
cmap_skips_variation_selector_subtables :: proc(t: ^testing.T) {
	wide := cmap12({{0xF0100, 0xF0100, 1}})
	bmp := cmap4({{0xE100, 0xE100, 1 - 0xE100}})
	cases := [?]struct {
		name:    string,
		cp:      rune,
		text:    string,
		records: []Cmap_Record,
	} {
		{"format 4, then 14", 0xE100, "A\uE100", {{0, 3, bmp}, {0, 5, cmap14()}}},
		{"format 12, then 14", 0xF0100, "A\U000F0100", {{0, 4, wide}, {0, 5, cmap14()}}},
		{"format 4, 12, then 14", 0xF0100, "A\U000F0100", {{3, 1, bmp}, {3, 10, wide}, {0, 5, cmap14()}}},
		{"format 4 alone", 0xE100, "A\uE100", {{3, 1, bmp}}},
		{"format 4, then 12", 0xF0100, "A\U000F0100", {{3, 1, bmp}, {3, 10, wide}}},
	}
	for c in cases {
		font := synthetic_glyf_font_with(c.cp, {"cmap"}, {cmap_of(c.records)})
		testing.expectf(t, square_drawn(t, "Sq", font, c.text), "%s: the character is not drawn from the font", c.name)
	}
}

// A CFF2 charstring of `calls` calls of a global subroutine that draws 513
// zero-length lines, then the square the other builders draw. Past the vertex
// cap the glyph is refused as a whole.
@(private = "file")
cff2_vertex_bomb_table :: proc(calls: int) -> []byte {
	num :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 28)
		synthetic_put16(b, v)
	}
	dict_int :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 29)
		synthetic_put32(b, v)
	}
	sub := synthetic_buf(520)
	for _ in 0 ..< 513 do append(&sub, 139) // operand 0, the most the stack holds
	append(&sub, 6) // hlineto: a vertex for each
	cs := synthetic_buf(512)
	num(&cs, 50)
	num(&cs, 0)
	append(&cs, 21) // rmoveto
	for _ in 0 ..< calls do append(&cs, 32, 29) // -107 + bias 107: subroutine 0; callgsubr
	for v in ([6]int{500, 0, 0, 700, -500, 0}) do num(&cs, v)
	append(&cs, 5) // rlineto

	TOP_LEN :: 13
	FD_LEN :: 11
	gsubrs := 5 + TOP_LEN
	charstrings := gsubrs + 4 + 1 + 2 * 2 + len(sub)
	fd_array := charstrings + 4 + 1 + 3 * 2 + len(cs)
	private_at := fd_array + 4 + 1 + 2 + FD_LEN

	b := synthetic_buf(1024)
	append(&b, 2, 0, 5) // major, minor, headerSize
	synthetic_put16(&b, TOP_LEN)
	dict_int(&b, charstrings)
	append(&b, 17) // CharStrings
	dict_int(&b, fd_array)
	append(&b, 12, 36) // FDArray
	synthetic_put32(&b, 1) // Global Subr INDEX: one subroutine
	append(&b, 2)
	synthetic_put16(&b, 1)
	synthetic_put16(&b, 1 + len(sub))
	append(&b, ..sub[:])
	synthetic_put32(&b, 2) // CharStrings INDEX: glyph 0 empty, glyph 1
	append(&b, 2)
	synthetic_put16(&b, 1)
	synthetic_put16(&b, 1)
	synthetic_put16(&b, 1 + len(cs))
	append(&b, ..cs[:])
	synthetic_put32(&b, 1) // FDArray INDEX
	append(&b, 1, 1, 1 + FD_LEN)
	dict_int(&b, 0) // Private: size 0
	dict_int(&b, private_at)
	append(&b, 18)
	assert(len(b) == private_at)
	return b[:]
}

@(private = "file")
cff2_vertex_bomb :: proc(calls: int) -> []byte {
	return synthetic_font_with(0x4F54544F, 0xE001, "CFF2", cff2_vertex_bomb_table(calls))
}

// One hlineto draws up to 513 vertices, so the op cap alone lets a glyph of a
// few hundred bytes draw tens of millions: a glyph with more than 65536
// vertices draws nothing, one within the cap still draws.
@(test)
charstring_vertex_cap :: proc(t: ^testing.T) {
	testing.expect(t, square_drawn(t, "Sq", cff2_vertex_bomb(100), "A\uE001"), "51,300 vertices: the glyph draws")
	testing.expect(t, !square_drawn(t, "Sq", cff2_vertex_bomb(150), "A\uE001"), "76,950 vertices: the glyph is refused")
}

// 'post' shorter than its fields: the underline keeps its default instead of
// reading the bytes of whatever table follows ('post' is not last in the
// file here: the 'zzzz' table behind it holds a thick underline at -200).
@(test)
line_metrics_stay_inside_their_table :: proc(t: ^testing.T) {
	post := []byte{0, 3, 0, 0}
	after := []byte{0, 0, 0, 0, 0xFF, 0x38, 0, 200, 0, 0, 0, 0} // underlinePosition -200, thickness 200, were it 'post'
	font := synthetic_glyf_font_with(0xE100, {"post", "zzzz"}, {post, after})
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Sq", font) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
#t { position: absolute; left: 20px; top: 20px; font-size: 100px; line-height: 150px; color: #000000; font-family: Sq; text-decoration: underline; text-decoration-thickness: from-font }
`)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("\uE100", id = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "t"))
	rows := 0
	for y in int(r.y) ..< int(r.y + r.h) {
		if raster.pixel(&c, int(r.x) + 30, y).r < 128 do rows += 1
	}
	// The square is 70 rows; the default underline (1/14 em) 7 more, where the
	// bytes of the table behind 'post' would make it 20.
	testing.expectf(t, rows == 77, "%d dark rows in the glyph's column", rows)
}

// A strike of ppem 0 is not a strike: its glyphs are not drawn (not scaled by
// an infinite factor).
@(test)
color_strike_of_size_zero_is_unusable :: proc(t: ^testing.T) {
	font := synthetic_cbdt_font(0x1F600, {255, 0, 0, 255})
	// BitmapSize.ppemY: byte 45 of the first record, at 8 in CBLC.
	for k in 0 ..< int(font[4]) << 8 | int(font[5]) {
		rec := 12 + 16 * k
		if string(font[rec:][:4]) != "CBLC" do continue
		at := int(font[rec + 8]) << 24 | int(font[rec + 9]) << 16 | int(font[rec + 10]) << 8 | int(font[rec + 11])
		font[at + 8 + 45] = 0
	}
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Emo", font) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
#t { position: absolute; left: 20px; top: 20px; font-size: 40px; line-height: 50px; color: #0000ff; font-family: Inter, Emo }
`)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("\U0001F600", id = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	red := 0
	for p in c.pixels do if p.r == 255 && p.g == 0 && p.b == 0 do red += 1
	testing.expect_value(t, red, 0)
}

// Color emoji: the keycap sequence 1 U+FE0F U+20E3 is one glyph of a color
// font ('GSUB' joins the three), which has no bitmap for the digit alone.

@(private = "file")
RED4 :: [4]u8{255, 0, 0, 255}
@(private = "file")
GREEN4 :: [4]u8{0, 255, 0, 255}

// Glyphs: 0 .notdef, 1 the digit (no bitmap), 2 the keycap (the bitmap), 3
// U+FE0F and 4 U+20E3 (no bitmaps); a 'liga' lookup makes 1 3 4 into 2.
@(private = "file")
keycap_font :: proc(color: [4]u8) -> []byte {
	cmap := cmap_of({{3, 10, cmap12({{0x31, 0x31, 1}, {0x20E3, 0x20E3, 4}, {0xFE0F, 0xFE0F, 3}})}})
	g := synthetic_buf(96)
	p := proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	p(&g, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	p(&g, 1) // ScriptList: DFLT, its Script table 8 on
	append(&g, 'D', 'F', 'L', 'T')
	p(&g, 8, 4, 0) // Script: default LangSys 4 on, no others
	p(&g, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	p(&g, 1) // FeatureList: liga, its table 8 on
	append(&g, 'l', 'i', 'g', 'a')
	p(&g, 8, 0, 1, 0) // Feature: no params, lookup 0
	p(&g, 1, 4) // LookupList: lookup at 4
	p(&g, 4, 0, 1, 8) // Lookup: ligature substitution, subtable 8 on
	p(&g, 1, 8, 1, 14) // LigatureSubstFormat1: coverage at 8, one set at 14
	p(&g, 1, 1, 1) // Coverage: glyph 1
	p(&g, 1, 4) // LigatureSet: one ligature at 4
	p(&g, 2, 3, 3, 4) // Ligature: glyph 2 from 1 + 3 4
	assert(len(g) == 44 + 4 + 8 + 8 + 6 + 4 + 8)
	return synthetic_cbdt_font_with(color, 2, 5, cmap, g[:])
}

@(private = "file")
count_color :: proc(c: ^raster.Canvas, x0, y0, x1, y1: int, want: [4]u8) -> (hit, total: int) {
	for y in y0 ..< y1 do for x in x0 ..< x1 {
		if raster.pixel(c, x, y).rgb == want.rgb do hit += 1
		total += 1
	}
	return
}

// The keycap draws the font's bitmap, whole, where the digit alone has none.
@(test)
keycap_sequence_uses_color_font_ligature :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Emo", keycap_font(RED4)) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
#t { position: absolute; left: 20px; top: 20px; font-size: 40px; line-height: 50px; color: #0000ff; font-family: Inter, Emo }
`)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("1\uFE0F\u20E3", id = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "t"))
	testing.expect_value(t, r.w, 40)
	base := int(r.y) + 39
	hit, total := count_color(&c, 24, base - 28, 56, base + 4, RED4)
	testing.expectf(t, hit == total, "%d of %d bitmap pixels red", hit, total)
}

// System fonts: found through the directories of the environment, the files
// that are not fonts or lie about their tables skipped.

@(private = "file")
Env_Var :: struct {
	name, value: string, // "" unsets
	had:         bool,
}

@(private = "file")
env_lock: sync.Mutex

// Sets `vars` and returns what to put back.
@(private = "file")
env_set :: proc(vars: []Env_Var) -> []Env_Var {
	saved := make([]Env_Var, len(vars), context.temp_allocator)
	for v, k in vars {
		old, had := os.lookup_env(v.name, context.temp_allocator)
		saved[k] = {v.name, old, had}
		if v.value == "" {
			_ = os.unset_env(v.name)
		} else {
			_ = os.set_env(v.name, v.value)
		}
	}
	return saved
}

@(private = "file")
env_restore :: proc(saved: []Env_Var) {
	for v in saved {
		if v.had {
			_ = os.set_env(v.name, v.value)
		} else {
			_ = os.unset_env(v.name)
		}
	}
}

// Where the system looks for fonts under `root`, and the variables that make
// it look there and nowhere else: a fonts.conf of its own on Linux, the
// user's font directory on Windows and macOS (whose own fonts are read too).
@(private = "file")
system_fonts_in :: proc(root: string) -> (dir: string, vars: []Env_Var) {
	list := make([dynamic]Env_Var, context.temp_allocator)
	when ODIN_OS == .Windows {
		dir = fmt.tprintf("%s/Microsoft/Windows/Fonts", root)
		append(&list, Env_Var{name = "LOCALAPPDATA", value = root}, Env_Var{name = "WINDIR", value = fmt.tprintf("%s/none", root)})
	} else when ODIN_OS == .Darwin {
		dir = fmt.tprintf("%s/Library/Fonts", root)
		append(&list, Env_Var{name = "HOME", value = root})
	} else {
		dir = fmt.tprintf("%s/fonts", root)
		conf := fmt.tprintf("%s/fonts.conf", root)
		put_file(conf, transmute([]byte)fmt.tprintf("<fontconfig><dir>%s</dir></fontconfig>", dir))
		append(&list, Env_Var{name = "FONTCONFIG_FILE", value = conf}, Env_Var{name = "XDG_DATA_HOME", value = fmt.tprintf("%s/nodata", root)}, Env_Var{name = "XDG_CONFIG_HOME"}, Env_Var{name = "FONTCONFIG_PATH"})
	}
	return dir, list[:]
}

// macOS's own fonts cannot be left out: tests that need to know every system
// font say so and stop there.
@(private = "file")
only_known_system_fonts :: proc(test: string) -> bool {
	if ODIN_OS != .Darwin do return true
	log.warnf("%s: macOS always reads its own fonts too; this test did NOT run", test)
	return false
}

@(private = "file")
put_file :: proc(path: string, data: []byte) {
	for k := len(path) - 1; k > 0; k -= 1 do if path[k] == '/' {
		_ = os.make_directory_all(path[:k])
		break
	}
	assert(os.write_entire_file(path, data) == nil)
}

// `font` with its 'cmap' directory record claiming `size` bytes.
@(private = "file")
with_cmap_length :: proc(font: []byte, size: int) -> []byte {
	f := make([]byte, len(font), context.temp_allocator)
	copy(f, font)
	for k in 0 ..< int(f[4]) << 8 | int(f[5]) {
		rec := 12 + 16 * k
		if string(f[rec:][:4]) != "cmap" do continue
		f[rec + 12], f[rec + 13], f[rec + 14], f[rec + 15] = byte(size >> 24), byte(size >> 16), byte(size >> 8), byte(size)
	}
	return f
}

// Every scenario sets the environment fontconfig's lookup reads, makes its
// fonts under `root`, and checks which characters the system supplies.
@(test)
system_fonts_are_found_and_damaged_ones_skipped :: proc(t: ^testing.T) {
	if !only_known_system_fonts("system_fonts_are_found_and_damaged_ones_skipped") do return
	sync.mutex_guard(&env_lock)
	root := tmp_path("gler-sysfont-%d", os.get_pid())
	defer os.remove_all(root)
	good :: proc(cp: rune) -> []byte {return synthetic_glyf_font(cp)}
	scenario :: proc(t: ^testing.T, name, root: string, vars: []Env_Var, drawn, absent: []rune) {
		saved := env_set(vars)
		defer env_restore(saved)
		for cp in drawn do testing.expectf(t, square_drawn(t, "", nil, fmt.tprintf("A%c", cp), true), "%s: U+%X is not drawn from a system font", name, cp)
		for cp in absent do testing.expectf(t, !square_drawn(t, "", nil, fmt.tprintf("A%c", cp), true), "%s: U+%X is drawn from a font it should not come from", name, cp)
	}

	// A table length no file holds, a file that is not a font, and a good font.
	dir, vars := system_fonts_in(fmt.tprintf("%s/a", root))
	put_file(fmt.tprintf("%s/huge.ttf", dir), with_cmap_length(good(0xF0101), 0xFFFFFFFF))
	put_file(fmt.tprintf("%s/noise.ttf", dir), transmute([]byte)string("not a font, but with a name that looks like one and bytes enough to be read"))
	put_file(fmt.tprintf("%s/ok.ttf", dir), good(0xF0100))
	scenario(t, "damaged files", root, vars, {0xF0100}, {})

	// Nested 'cmap' segments (a font's own oddity) still count as coverage: the
	// outer segment holds U+E110, past the inner one that ends first.
	nested := cmap_of({{3, 1, cmap4({{0xE105, 0xE106, 0}, {0xE100, 0xE120, 1 - 0xE110}})}})
	dir, vars = system_fonts_in(fmt.tprintf("%s/e", root))
	put_file(fmt.tprintf("%s/nested.ttf", dir), synthetic_glyf_font_with(0xE110, {"cmap"}, {nested}))
	scenario(t, "nested segments", root, vars, {0xE110}, {})

	// Every font of a collection is a system font, not only its first.
	dir, vars = system_fonts_in(fmt.tprintf("%s/f", root))
	put_file(fmt.tprintf("%s/pair.ttc", dir), synthetic_collection({good(0xF0106), good(0xF0107)}))
	scenario(t, "collection", root, vars, {0xF0106, 0xF0107}, {})

	when ODIN_OS != .Windows { // links need a privilege there
		// A symlink to a directory is followed (even to its own directory).
		dir, vars = system_fonts_in(fmt.tprintf("%s/b", root))
		put_file(fmt.tprintf("%s/b/real/ok.ttf", root), good(0xF0102))
		_ = os.make_directory_all(dir)
		_ = os.symlink(fmt.tprintf("%s/b/real", root), fmt.tprintf("%s/link", dir))
		_ = os.symlink(fmt.tprintf("%s/b/real", root), fmt.tprintf("%s/b/real/loop", root))
		scenario(t, "symlinked directory", root, vars, {0xF0102}, {})
	}

	when ODIN_OS == .Linux {
		none := fmt.tprintf("%s/none", root)
		// Without a configuration: $XDG_DATA_HOME/fonts.
		put_file(fmt.tprintf("%s/g/data/fonts/ok.ttf", root), good(0xF0108))
		scenario(t, "no configuration", root, {{name = "XDG_DATA_HOME", value = fmt.tprintf("%s/g/data", root)}, {name = "FONTCONFIG_FILE", value = none}, {name = "XDG_CONFIG_HOME"}, {name = "FONTCONFIG_PATH"}}, {0xF0108}, {})

		// <include prefix="xdg"> counts from XDG_CONFIG_HOME; a commented <dir> is not one.
		put_file(fmt.tprintf("%s/c/included/ok.ttf", root), good(0xF0103))
		put_file(fmt.tprintf("%s/c/commented/no.ttf", root), good(0xF0104))
		put_file(fmt.tprintf("%s/c/main.conf", root), transmute([]byte)fmt.tprintf("<fontconfig><!-- <dir>%s/c/commented</dir> -->\n<include ignore_missing=\"yes\" prefix=\"xdg\">fontconfig/fonts.conf</include></fontconfig>", root))
		put_file(fmt.tprintf("%s/c/cfg/fontconfig/fonts.conf", root), transmute([]byte)fmt.tprintf("<fontconfig><dir>%s/c/included</dir></fontconfig>", root))
		scenario(t, "xdg include and comment", root, {{name = "FONTCONFIG_FILE", value = fmt.tprintf("%s/c/main.conf", root)}, {name = "XDG_CONFIG_HOME", value = fmt.tprintf("%s/c/cfg", root)}, {name = "XDG_DATA_HOME", value = fmt.tprintf("%s/c/nodata", root)}, {name = "FONTCONFIG_PATH"}}, {0xF0103}, {0xF0104})

		// A relative FONTCONFIG_FILE is looked up in FONTCONFIG_PATH.
		put_file(fmt.tprintf("%s/d/etc/my.conf", root), transmute([]byte)fmt.tprintf("<fontconfig><dir>%s/d/fonts</dir></fontconfig>", root))
		put_file(fmt.tprintf("%s/d/fonts/ok.ttf", root), good(0xF0105))
		scenario(t, "FONTCONFIG_PATH", root, {{name = "FONTCONFIG_FILE", value = "my.conf"}, {name = "FONTCONFIG_PATH", value = fmt.tprintf("%s/d/missing:%s/d/etc", root, root)}, {name = "XDG_CONFIG_HOME"}, {name = "XDG_DATA_HOME", value = fmt.tprintf("%s/d/nodata", root)}}, {0xF0105}, {})
	}
}

// System fonts are read a rank tier at a time, the first fallback reading
// only the files whose names rank first, yet the first font in rank order
// draws: a collection named "Serif" whose font is a "Sans" ranks with the
// regular faces (before the narrower plain font), its "Serif" font with the
// serif tier (before the narrower serif font), and a bold font's characters
// come from the last tier. Each font's advance tells which one drew.
@(test)
system_fonts_keep_their_rank_order :: proc(t: ^testing.T) {
	if !only_known_system_fonts("system_fonts_keep_their_rank_order") do return
	sync.mutex_guard(&env_lock)
	root := tmp_path("gler-sysrank-%d", os.get_pid())
	defer os.remove_all(root)
	// The square font mapping `groups` (cmap12's), its full name 'name' 4 and
	// glyph 1's advance.
	font :: proc(groups: [][3]int, full_name: string, advance: int) -> []byte {
		name := synthetic_buf(64)
		for v in ([?]int{0, 1, 18, 3, 1, 0x409, 4, 2 * len(full_name), 0}) do synthetic_put16(&name, v)
		for c in full_name do synthetic_put16(&name, int(c))
		hmtx := synthetic_buf(8)
		for v in ([?]int{advance, 0, advance, 50}) do synthetic_put16(&hmtx, v)
		return synthetic_glyf_font_with(0xF0120, {"cmap", "name", "hmtx"}, {cmap_of({{3, 10, cmap12(groups)}}), name[:], hmtx[:]})
	}
	dir, vars := system_fonts_in(root)
	put_file(fmt.tprintf("%s/plain.ttf", dir), font({{0xF0120, 0xF0120, 1}}, "Plain", 600))
	put_file(fmt.tprintf("%s/familyserif.ttc", dir), synthetic_collection({
		font({{0xF0120, 0xF0120, 1}, {0xF0140, 0xF0150, 1}}, "Family Sans", 900),
		font({{0xF0130, 0xF0130, 1}, {0xF0170, 0xF017F, 1}}, "Family Serif", 700),
	}))
	put_file(fmt.tprintf("%s/other-serif.ttf", dir), font({{0xF0130, 0xF0130, 1}}, "Other Serif", 500))
	put_file(fmt.tprintf("%s/heavy-bold.ttf", dir), font({{0xF0120, 0xF0120, 1}, {0xF0131, 0xF0131, 1}, {0xF0160, 0xF01FF, 1}}, "Heavy Bold", 300))
	saved := env_set(vars)
	defer env_restore(saved)

	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", "text { position: absolute; font-family: Inter; font-size: 100px; line-height: 100px }")
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\U000F0120", id = "sans"),
		gler.text("\U000F0130", id = "serif"),
		gler.text("\U000F0131", id = "bold"),
	}))
	gler.update(ui)
	for c in ([?]struct {id: string, w: f32}{{"sans", 90}, {"serif", 70}, {"bold", 30}}) {
		w := gler.rect(ui, gler.find(ui, c.id)).w
		testing.expectf(t, abs(w - c.w) < 0.5, "%s: %v px wide, want %v", c.id, w, c.w)
	}
}

// An author's color font wins over the system's for an emoji, whichever the
// system has; the keycap of a system color font is found through its ligature.
// A fonts.conf of its own names the only font directory, so the machine's
// emoji font (in /usr/share/fonts on most distributions) is not scanned.
@(test)
color_font_in_the_family_list_beats_system_fonts :: proc(t: ^testing.T) {
	if !only_known_system_fonts("color_font_in_the_family_list_beats_system_fonts") do return
	sync.mutex_guard(&env_lock)
	root := tmp_path("gler-sysemoji-%d", os.get_pid())
	defer os.remove_all(root)
	dir, vars := system_fonts_in(root)
	put_file(fmt.tprintf("%s/green.ttf", dir), synthetic_cbdt_font(0x1F600, GREEN4))
	put_file(fmt.tprintf("%s/keycap.ttf", dir), keycap_font(GREEN4))
	saved := env_set(vars)
	defer env_restore(saved)

	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Emo", synthetic_cbdt_font(0x1F600, RED4)) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
.t { position: absolute; left: 20px; font-size: 40px; line-height: 50px; color: #0000ff }
#own { top: 20px; font-family: Emo }
#key { top: 100px; font-family: Inter }
`)
	root_node := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root_node, gler.text("\U0001F600", id = "own", class = "t"))
	gler.add(ui, root_node, gler.text("1\uFE0F\u20E3", id = "key", class = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	own := int(gler.rect(ui, gler.find(ui, "own")).y) + 39
	hit, total := count_color(&c, 24, own - 28, 56, own + 4, RED4)
	testing.expectf(t, hit == total, "own font: %d of %d bitmap pixels red", hit, total)
	green, _ := count_color(&c, 0, 0, 400, 80, GREEN4)
	testing.expect_value(t, green, 0)
	key := int(gler.rect(ui, gler.find(ui, "key")).y) + 39
	hit, total = count_color(&c, 24, key - 28, 56, key + 4, GREEN4)
	testing.expectf(t, hit == total, "system keycap: %d of %d bitmap pixels green", hit, total)
}

// A system font with COLR layers is a color font for emoji fallback, as a CBDT
// one is: Inter has no U+1F600, the system's color font draws it in its own
// colors (a 40 px red square at 100px), not the text color.
@(test)
system_colr_font_draws_emoji_fallback :: proc(t: ^testing.T) {
	if !only_known_system_fonts("system_colr_font_draws_emoji_fallback") do return
	sync.mutex_guard(&env_lock)
	root := tmp_path("gler-syscolr-%d", os.get_pid())
	defer os.remove_all(root)
	dir, vars := system_fonts_in(root)
	put_file(fmt.tprintf("%s/colr.ttf", dir), synthetic_colr_emoji_font(0x1F600))
	saved := env_set(vars)
	defer env_restore(saved)
	ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { position: absolute; left: 20px; top: 20px; font-size: 100px; line-height: 100px; color: #0000ff }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\U0001F600", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	red, _ := count_color(&c, 0, 0, 400, 200, RED4)
	blue, _ := count_color(&c, 0, 0, 400, 200, [4]u8{0, 0, 255, 255})
	testing.expect_value(t, red, 1600)
	testing.expect_value(t, blue, 0)
}

// A variable CFF2 font: 'wght' 400..900 (default 400), the square of glyph 1
// (advance 600) and an 'HVAR' that adds `delta` to glyph 1's advance at wght
// 900, in a 16-bit delta, or a 32-bit one (`long`, LONG_WORDS).
@(private = "file")
cff2_variable_font :: proc(delta := 200, long := false) -> []byte {
	p := proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	fvar := synthetic_buf(40)
	p(&fvar, 1, 0, 16, 2, 1, 20, 0, 0)
	append(&fvar, 'w', 'g', 'h', 't')
	for v in ([3]int{400, 400, 900}) do synthetic_put32(&fvar, v << 16)
	p(&fvar, 0, 256)
	hvar := synthetic_buf(64)
	p(&hvar, 1, 0)
	synthetic_put32(&hvar, 20) // ItemVariationStore
	synthetic_put32(&hvar, 0) // advance mapping: none, glyph = inner index
	synthetic_put32(&hvar, 0)
	synthetic_put32(&hvar, 0)
	p(&hvar, 1) // store format
	synthetic_put32(&hvar, 12) // region list
	p(&hvar, 1) // one data set
	synthetic_put32(&hvar, 22)
	p(&hvar, 1, 1, 0, 0x4000, 0x4000) // regions: 1 axis, 1 region: 0, 1, 1
	p(&hvar, 2, 1 | (0x8000 if long else 0), 1, 0) // two items, one word delta, one region, region 0
	if long {
		synthetic_put32(&hvar, 0) // glyph 0
		synthetic_put32(&hvar, delta & 0xFFFF_FFFF) // glyph 1
	} else {
		p(&hvar, 0, delta & 0xFFFF)
	}
	return synthetic_truetype_with(0xE001, {"CFF2", "fvar", "HVAR"}, {cff2_vertex_bomb_table(0), fvar[:], hvar[:]})
}

// A CFF2 face's advances follow 'HVAR': glyph 1 is 24 px wide at 40px at the
// default weight and 32 at wght 900.
@(test)
cff2_advance_follows_hvar :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	font := cff2_variable_font()
	testing.expect(t, gler.add_font(ui, "V", font, 400) == "")
	testing.expect(t, gler.add_font(ui, "V", font, 900) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start }
text { font-family: V; font-size: 40px }
#bold { font-weight: 900 }
`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE001", id = "regular"), gler.text("\uE001", id = "bold")}))
	gler.update(ui)
	regular, bold := gler.rect(ui, gler.find(ui, "regular")).w, gler.rect(ui, gler.find(ui, "bold")).w
	testing.expectf(t, abs(regular - 24) < 0.01, "regular advance %v", regular)
	testing.expectf(t, abs(bold - 32) < 0.01, "bold advance %v", bold)
}

// 'HVAR' deltas in long words (32 bits) are signed: -200 narrows glyph 1
// at weight 900 (600 - 200 units at 40px: 16px); one read as unsigned (past
// 2^31) was lost.
@(test)
cff2_advance_follows_negative_long_hvar_delta :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "V", cff2_variable_font(-200, long = true), 900) == "")
	gler.add_stylesheet(ui, "t.css", `#root { align-items: start } text { font-family: V; font-size: 40px; font-weight: 900 }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE001", id = "bold")}))
	gler.update(ui)
	bold := gler.rect(ui, gler.find(ui, "bold")).w
	testing.expectf(t, abs(bold - 16) < 0.01, "bold advance %v", bold)
}

// A font whose GSUB names a feature table outside where its features are
// (found by `make fuzz`: kb_text_shape wrote past its buffer for it) loads
// and shapes without that table; one whose layout tables hold together
// keeps them (the same text measures alike).
@(test)
font_with_broken_layout_tables_shapes_without_them :: proc(t: ^testing.T) {
	good := #load("../assets/fonts/Inter-Regular.ttf")
	bad := make([]u8, len(good))
	defer delete(bad)
	copy(bad, good)
	// The GSUB of Inter-Regular starts at 268244: zero the tag and the
	// offset's high byte of feature record 33 (`make fuzz`'s input).
	for k in 268244 + 585 ..< 268244 + 589 do bad[k] = 0
	ui := new_ui(`#t { font-family: Bad; font-size: 20px } #u { font-family: Good; font-size: 20px }`)
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Bad", bad) == "", "the font is refused")
	testing.expect(t, gler.add_font(ui, "Good", good) == "")
	gler.mount(ui, gler.col(children = {gler.text("Hello fi ffl 123", id = "t"), gler.text("Hello fi ffl 123", id = "u")}))
	gler.update(ui)
	c := gler.render(ui)
	raster.destroy_canvas(&c)
	testing.expect(t, gler.rect(ui, gler.find(ui, "t")).w > 50)
}

// A font whose 'GDEF' mark glyph sets are not format 1 (kb_text_shape
// byte-swaps the format 1 ones and reads the others' coverage offsets as
// they lie: 240 << 24, a pointer 4 GB out of the font) shapes without that
// table: glyph 1, a mark by that 'GDEF', goes through a 'GPOS' lookup that
// filters by mark glyph set 0, and is drawn. The process segfaults
// without the check.
@(test)
font_with_damaged_gdef_shapes_without_it :: proc(t: ^testing.T) {
	put :: proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	gdef := synthetic_buf(30)
	put(&gdef, 1, 2, 14, 0, 0, 0, 22) // version 1.2: glyph classes at 14, mark glyph sets at 22
	put(&gdef, 1, 1, 1, 3) // ClassDef format 1 from glyph 1: a mark
	put(&gdef, 2, 1) // mark glyph sets of format 2 (the shaper knows 1), one set
	synthetic_put32(&gdef, 240) // its coverage
	gpos := synthetic_buf(70)
	put(&gpos, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	put(&gpos, 1)
	append(&gpos, 'D', 'F', 'L', 'T')
	put(&gpos, 8, 4, 0) // Script: default LangSys 4 on
	put(&gpos, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	put(&gpos, 1)
	append(&gpos, 'm', 'a', 'r', 'k')
	put(&gpos, 8, 0, 1, 0) // Feature: lookup 0
	put(&gpos, 1, 4) // LookupList: lookup at 4
	put(&gpos, 1, 0x10, 1, 10, 0) // Lookup: single adjustment, mark filtering set 0 (after the subtable offsets), subtable at 10
	put(&gpos, 1, 6, 0) // SinglePos format 1: coverage at 6, no values
	put(&gpos, 1, 1, 1) // coverage: glyph 1
	assert(len(gpos) == 70)
	font := synthetic_glyf_font_with(0x41, {"GDEF", "GPOS"}, {gdef[:], gpos[:]})

	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "G", font) == "")
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { font-family: G; font-size: 100px; line-height: 100px; color: #000000 }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("A", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "t"))
	dark := 0
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
		if raster.pixel(&c, x, y).rgb == BLACK3 do dark += 1
	}
	testing.expect(t, dark > 0, "no glyph drawn")
}

// A steep edge that ends inside a scanline just right of a pixel's edge:
// stb_truetype's rasterizer rounded its last crossing past the edge's end
// and failed an assertion, aborting the app (nix/stb-truetype-steep-edge.patch).
// The outline is a damaged Inter's .notdef that `make fuzz` found, cut to
// that edge (from (511, -15105) to (512, 836)) and specks that keep its
// mask's bounds, at 17px, a quarter pixel left of the pixel grid. It draws.
@(test)
steep_edge_ending_by_a_pixel_edge_draws :: proc(t: ^testing.T) {
	CP :: 0xE001
	contours := [?][][2]int {
		{{-32768, 18303}, {-32768, 18304}, {-32767, 18304}},
		{{0, 0}, {0, 1}, {1, 1}}, // keeps the coordinate deltas within 16 bits
		{{512, 836}, {512, 831}, {512, -15329}, {512, -15265}, {511, -15265}, {511, -15105}},
		{{1016, -16385}, {1016, -16384}, {1015, -16384}},
	}
	g := synthetic_buf(256)
	synthetic_put16(&g, len(contours))
	for v in ([4]int{-32768, -16385, 1016, 18304}) do synthetic_put16(&g, v & 0xFFFF) // bounding box
	n := 0
	for c in contours {
		n += len(c)
		synthetic_put16(&g, n - 1) // endPtsOfContours
	}
	synthetic_put16(&g, 0) // no instructions
	for _ in 0 ..< n do append(&g, 1) // on curve, 16-bit deltas
	for axis in 0 ..< 2 {
		last := 0
		for c in contours do for p in c {
			synthetic_put16(&g, (p[axis] - last) & 0xFFFF)
			last = p[axis]
		}
	}
	for len(g) % 4 != 0 do append(&g, 0)
	loca := synthetic_buf(6)
	for v in ([3]int{0, 0, len(g) / 2}) do synthetic_put16(&loca, v)
	font := synthetic_glyf_font_with(CP, {"glyf", "loca"}, {g[:], loca[:]})
	// unitsPerEm 2048, as Inter's: the scale the edge was drawn at.
	for k in 0 ..< int(font[4]) << 8 | int(font[5]) {
		rec := font[12 + 16 * k:]
		if string(rec[:4]) != "head" do continue
		at := int(rec[8]) << 24 | int(rec[9]) << 16 | int(rec[10]) << 8 | int(rec[11])
		font[at + 18], font[at + 19] = 0x08, 0x00
	}

	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Steep", font) == "")
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { position: absolute; left: 300.75px; top: 200px; font-family: Steep; font-size: 17px; color: #000000 }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE001", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// The edge's column, about 4 px right of the pen.
	r := gler.rect(ui, gler.find(ui, "t"))
	ink := 0
	for y in 0 ..< c.h do for x in int(r.x) + 2 ..< int(r.x) + 8 do if raster.pixel(&c, x, y).r < 255 do ink += 1
	testing.expectf(t, ink > 0, "the edge drew no ink near x %v", r.x)
}

// Generic font families on the desktop: found by file name and family in the
// system font directories (font_generic.odin). A system font here is the
// square font mapping 'A' and 'B' with a 'name' of `family` and an advance
// of its own, which shows which font drew "A".

@(private = "file")
generic_font :: proc(family: string, advance: int, weight := 400, italic := false) -> []byte {
	hmtx := synthetic_buf(8)
	for v in ([?]int{advance, 0, advance, 50}) do synthetic_put16(&hmtx, v)
	f := synthetic_glyf_font_with(0x41, {"cmap", "name", "hmtx"}, {cmap_of({{3, 10, cmap12({{0x41, 0x42, 1}})}}), synthetic_name_table(family), hmtx[:]})
	// 'OS/2': usWeightClass at 4, fsSelection at 62.
	for k in 0 ..< int(f[4]) << 8 | int(f[5]) {
		rec := 12 + 16 * k
		if string(f[rec:][:4]) != "OS/2" do continue
		at := int(f[rec + 8]) << 24 | int(f[rec + 9]) << 16 | int(f[rec + 10]) << 8 | int(f[rec + 11])
		f[at + 4], f[at + 5] = byte(weight >> 8), byte(weight)
		f[at + 63] = 1 if italic else 0
	}
	return f
}

// The width of "A" at 100px in `family` (a font-family list), in a UI whose
// system fonts are the ones under `dir` (system_fonts_in), or Inter's
// only with `system` false.
@(private = "file")
width_of_a :: proc(t: ^testing.T, dir, family: string, extra: proc(ui: ^gler.UI) = nil, system := true, style := "") -> f32 {
	_, vars := system_fonts_in(dir)
	saved := env_set(vars)
	defer env_restore(saved)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = !system})
	defer gler.destroy(ui)
	if extra != nil do extra(ui)
	errs := gler.add_stylesheet(ui, "t.css", fmt.tprintf("text {{ position: absolute; font-family: %s; font-size: 100px; %s }}", family, style))
	testing.expectf(t, len(errs) == 0, "font-family: %s: %v", family, errs)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("A", id = "a")}))
	gler.update(ui)
	return gler.rect(ui, gler.find(ui, "a")).w
}

@(test)
generic_families_resolve_through_system_fonts :: proc(t: ^testing.T) {
	if !only_known_system_fonts("generic_families_resolve_through_system_fonts") do return
	sync.mutex_guard(&env_lock)
	root := tmp_path("gler-generic-%d", os.get_pid())
	defer os.remove_all(root)
	// Monospace: the first family of the preference list the system has, not
	// the first file (Liberation Mono sorts before it); its styles are faces of
	// the family: the italic and bold ones have advances of their own.
	fonts, _ := system_fonts_in(fmt.tprintf("%s/a", root))
	put_file(fmt.tprintf("%s/LiberationMono-Regular.ttf", fonts), generic_font("Liberation Mono", 400))
	put_file(fmt.tprintf("%s/DejaVuSansMono.ttf", fonts), generic_font("DejaVu Sans Mono", 300))
	put_file(fmt.tprintf("%s/DejaVuSansMono-Bold.ttf", fonts), generic_font("DejaVu Sans Mono", 350, 700))
	put_file(fmt.tprintf("%s/DejaVuSansMono-Oblique.ttf", fonts), generic_font("DejaVu Sans Mono", 320, 400, true))
	put_file(fmt.tprintf("%s/DejaVuSerif.ttf", fonts), generic_font("DejaVu Serif", 500))
	// Not a family the lists name: found by the word in its file name.
	more, _ := system_fonts_in(fmt.tprintf("%s/b", root))
	put_file(fmt.tprintf("%s/FreeMono.ttf", more), generic_font("Free Monospaced", 450))
	a := fmt.tprintf("%s/a", root)
	inter := width_of_a(t, a, "Inter", system = false)
	testing.expect_value(t, width_of_a(t, a, "monospace"), 30)
	testing.expect_value(t, width_of_a(t, a, "ui-monospace, Inter"), 30)
	testing.expect_value(t, width_of_a(t, a, "monospace", style = "font-weight: bold"), 35)
	testing.expect_value(t, width_of_a(t, a, "monospace", style = "font-style: italic"), 32)
	testing.expect_value(t, width_of_a(t, a, "serif"), 50)
	testing.expect_value(t, width_of_a(t, a, "ui-serif"), 50)
	// Inter stays what sans-serif, system-ui and ui-sans-serif are.
	for generic in ([?]string{"sans-serif", "system-ui", "ui-sans-serif"}) {
		testing.expect_value(t, width_of_a(t, a, generic), inter)
	}
	// Nothing for it in the system: Inter, no style error.
	for generic in ([?]string{"cursive", "fantasy", "ui-rounded", "emoji", "math", "fangsong"}) {
		testing.expect_value(t, width_of_a(t, a, generic), inter)
	}
	// By the word in the name when no listed family is there.
	testing.expect_value(t, width_of_a(t, fmt.tprintf("%s/b", root), "monospace"), 45)
	// A quoted name is a family name, not the generic: no such family.
	{
		ui := gler.create({size = {100, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		defer gler.destroy(ui)
		testing.expect_value(t, len(gler.add_stylesheet(ui, "t.css", `text { font-family: "monospace" }`)), 1)
		testing.expect_value(t, len(gler.add_stylesheet(ui, "t.css", `text { font-family: monospace }`)), 0)
	}
	// An app's own family of the generic's name beats the system's, and is the
	// way to give a web build (no system fonts) a font for it.
	own :: proc(ui: ^gler.UI) {
		_ = gler.add_font(ui, "monospace", generic_font("Mine", 900))
	}
	testing.expect_value(t, width_of_a(t, a, "monospace", own), 90)
	testing.expect_value(t, width_of_a(t, a, "monospace", own, system = false), 90)
	// Without system fonts a generic is Inter.
	testing.expect_value(t, width_of_a(t, a, "monospace", system = false), inter)
}
