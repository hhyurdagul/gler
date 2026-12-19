// Hyphenation patterns an app opts into: each procedure adds one language's
// TeX patterns (hyph-utf8's, in assets/hyphen) to a UI with
// `add_hyphenation`, so `hyphens: auto` breaks words of text in that
// language (`lang` on the node or an ancestor, the root's for the
// document). Only the languages an app adds are linked into it; US English
// is in the core.
//
//	import "skald/hyphen"
//	hyphen.german(ui)
//	sk.set_lang(ui, sk.root(ui), "de")
//
// The tag defaults to the language's; pass another to name a variant
// (`hyphen.german(ui, "de-CH")`). Each returns add_hyphenation's result.
package hyphen

import sk ".."

// German in the reformed spelling (1996, 2006): hyph-de-1996, MIT.
german :: proc(ui: ^sk.UI, tag := "de") -> bool {
	return sk.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-de-1996.pat.txt", string), left = 2, right = 2)
}

// French: hyph-fr, MIT. Its apostrophes (' and ’) are part of words.
french :: proc(ui: ^sk.UI, tag := "fr") -> bool {
	return sk.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-fr.pat.txt", string), left = 2, right = 2)
}

// Spanish: hyph-es, MIT.
spanish :: proc(ui: ^sk.UI, tag := "es") -> bool {
	return sk.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-es.pat.txt", string), left = 2, right = 2)
}

// Turkish: hyph-tr, LPPL 1.0 or later (distributed unmodified). I
// lowercases to ı and İ to i in its words.
turkish :: proc(ui: ^sk.UI, tag := "tr") -> bool {
	return sk.add_hyphenation(ui, tag, #load("../../assets/hyphen/hyph-tr.pat.txt", string), left = 2, right = 2)
}
