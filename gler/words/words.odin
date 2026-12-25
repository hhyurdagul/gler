// Words of the languages written without spaces between them, which an app opts
// into: each procedure adds one language's list to a UI with `add_word_list`, so
// its lines break between words instead of at its spaces alone, word moves stop
// at them and a double click selects one. They are ICU's lists, the ones
// browsers use (assets/words, with their licenses). Only those an app adds are
// linked into it: 0.5 MB for Thai, 0.7 for Lao, 1.2 for Myanmar, 2 for Khmer.
//
//	import "gler/words"
//	_ = words.thai(ui)
//
// Each returns what add_word_list does: "", or why not.
package words

import gler ".."

@(require_results)
thai :: proc(ui: ^gler.UI) -> string {
	return gler.add_word_list(ui, #load("../../assets/words/thai.txt", string))
}

@(require_results)
lao :: proc(ui: ^gler.UI) -> string {
	return gler.add_word_list(ui, #load("../../assets/words/lao.txt", string))
}

@(require_results)
khmer :: proc(ui: ^gler.UI) -> string {
	return gler.add_word_list(ui, #load("../../assets/words/khmer.txt", string))
}

// Myanmar (Burmese).
@(require_results)
myanmar :: proc(ui: ^gler.UI) -> string {
	return gler.add_word_list(ui, #load("../../assets/words/myanmar.txt", string))
}
