#+build darwin:default
package gler

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"

// Adds `html` to the text that this app just put on the Mac's pasteboard. (SDL would hand it
// out when somebody asks, and it would be gone with the app.)
@(private)
window_clipboard_add_html :: proc(html: string) {
	NS.scoped_autoreleasepool()
	board := objc_send(Ns_Id, Ns_Id(intrinsics.objc_find_class("NSPasteboard")), "generalPasteboard")
	kinds := []string{"public.html"}
	objc_send(NS.Integer, board, "addTypes:owner:", ns_strings(kinds), Ns_Id(nil))
	objc_send(NS.BOOL, board, "setString:forType:", ns_string(html), ns_string(kinds[0]))
}
