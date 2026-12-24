package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"

@(private = "file")
style_of :: proc(ui: ^sk.UI, id: string) -> sk.Style {return sk.computed_style(ui, sk.find(ui, id))}

// The cascade key once held a sheet's index in 8 bits: the 257th sheet
// lost to the first ones.
@(test)
review_later_sheets_win_past_256 :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	for k in 0 ..< 300 do sk.add_stylesheet(ui, fmt.tprintf("s%d", k), fmt.tprintf("#a {{ width: %dpx }}", k))
	sk.update(ui)
	testing.expect_value(t, style_of(ui, "a").width, sk.Length{299, .Px})
}

