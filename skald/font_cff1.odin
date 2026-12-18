package skald

// Outlines from an OpenType 'CFF ' table (CFF version 1: OTF fonts such as
// Noto Sans CJK). Its Type 2 charstrings are the ones `cff2_run` interprets
// (a glyph's width operand, `endchar`, `return` and the arithmetic, storage
// and conditional operators included: `cff2_arith`); the table
// around them differs: INDEXes count with 16 bits, the Top DICT sits in an
// INDEX after the Name INDEX, and a font without FDArray keeps its Private
// DICT (local subroutines) in the Top DICT. Every read is bounds-checked, so
// a damaged table fails to load or draws nothing.

@(private)
cff1_init :: proc(table: []byte) -> (c: Cff2, ok: bool) {
	major := cff2_read(table, 0, 1) or_return
	header := cff2_read(table, 2, 1) or_return
	if major != 1 || header < 4 {
		return
	}
	c.data, c.count_size = table, 2
	names := cff2_index(table, header, 2) or_return
	tops := cff2_index(table, header + names.size, 2) or_return
	strings := cff2_index(table, header + names.size + tops.size, 2) or_return
	c.gsubrs = cff2_index(table, header + names.size + tops.size + strings.size, 2) or_return
	c.top = cff2_index_get(tops, 0) or_return

	v: [1]int
	if n, found := cff2_dict_get(&c, c.top, 1206, v[:]); found && (n != 1 || v[0] != 2) {
		return // CharstringType: only Type 2
	}
	if n, found := cff2_dict_get(&c, c.top, 17, v[:]); !found || n != 1 {
		return
	}
	c.charstrings = cff2_index(table, v[0], 2) or_return
	if c.charstrings.count == 0 {
		return
	}
	if n, found := cff2_dict_get(&c, c.top, 1236, v[:]); found && n == 1 {
		c.fd_array = cff2_index(table, v[0], 2) or_return
	}
	if n, found := cff2_dict_get(&c, c.top, 1237, v[:]); found && n == 1 && c.fd_array.count > 0 {
		c.fd_select = cff2_slice(table, v[0], len(table) - v[0]) or_return
	}
	return c, true
}
