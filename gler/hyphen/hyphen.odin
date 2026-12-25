// Hyphenation patterns an app opts into: each procedure adds one language's
// TeX patterns (hyph-utf8's, in assets/hyphen) to a UI with
// `add_hyphenation`, so `hyphens: auto` breaks words of text in that
// language (`lang` on the node or an ancestor, the root's for the
// document). Only the languages an app adds are linked into it; US English
// is in the core.
//
//	import "gler/hyphen"
//	hyphen.german(ui)
//	gler.set_lang(ui, gler.root(ui), "de")
//
// The tag defaults to the language's; pass another to name a variant
// (`hyphen.german(ui, "de-CH")`). Each returns what add_hyphenation does: "", or why not.
package hyphen

import gler ".."

// German in the reformed spelling (1996, 2006): hyph-de-1996, MIT.
@(require_results)
german :: proc(ui: ^gler.UI, tag := "de") -> string {
	return gler.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-de-1996.pat.txt", string), left = 2, right = 2)
}

// French: hyph-fr, MIT. Its apostrophes (' and ’) are part of words.
@(require_results)
french :: proc(ui: ^gler.UI, tag := "fr") -> string {
	return gler.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-fr.pat.txt", string), left = 2, right = 2)
}

// Spanish: hyph-es, MIT.
@(require_results)
spanish :: proc(ui: ^gler.UI, tag := "es") -> string {
	return gler.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-es.pat.txt", string), left = 2, right = 2)
}

// Turkish: hyph-tr, LPPL 1.0 or later (distributed unmodified). I
// lowercases to ı and İ to i in its words.
@(require_results)
turkish :: proc(ui: ^gler.UI, tag := "tr") -> string {
	return gler.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-tr.pat.txt", string), left = 2, right = 2)
}
