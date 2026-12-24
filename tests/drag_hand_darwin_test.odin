#+build darwin
package skald_tests

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"

@(private)
hand :: proc(what: Hand, at: [2]f32) {
	types := [Hand]CG.EventType{.Move = .MouseMoved, .Down = .LeftMouseDown, .Drag = .LeftMouseDragged, .Up = .LeftMouseUp}
	e := CG.EventCreateMouseEvent(nil, types[what], {CG.Float(at.x), CG.Float(at.y)}, .Left)
	CG.EventPost(.HIDEventTap, e)
	CF.Release(CF.TypeRef(e))
}
