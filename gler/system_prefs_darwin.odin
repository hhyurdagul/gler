package gler

@(require) import "base:intrinsics"
@(require) import NS "core:sys/darwin/Foundation"
@(require) import objc "core:sys/darwin/ObjectiveC"

// What the user set for every app besides the theme: System Settings,
// Accessibility (Display on a Mac; Motion, and Display & Text Size on an iPhone).

when MOBILE {
	foreign import ui_kit "system:UIKit.framework"
	@(default_calling_convention = "c")
	foreign ui_kit {
		UIAccessibilityIsReduceMotionEnabled :: proc() -> bool ---
		UIAccessibilityIsReduceTransparencyEnabled :: proc() -> bool ---
		UIAccessibilityDarkerSystemColorsEnabled :: proc() -> bool ---
	}
}

@(private)
system_prefs :: proc(ui: ^UI, p: ^Media_Prefs) {
	when MOBILE {
		p.reduced_motion = UIAccessibilityIsReduceMotionEnabled()
		p.reduced_transparency = UIAccessibilityIsReduceTransparencyEnabled()
		p.contrast = .More if UIAccessibilityDarkerSystemColorsEnabled() else .No_Preference
	} else {
		space := intrinsics.objc_send(^NS.Object, (^NS.Object)(rawptr(objc.objc_lookUpClass("NSWorkspace"))), "sharedWorkspace")
		p.reduced_motion = bool(intrinsics.objc_send(NS.BOOL, space, "accessibilityDisplayShouldReduceMotion"))
		p.reduced_transparency = bool(intrinsics.objc_send(NS.BOOL, space, "accessibilityDisplayShouldReduceTransparency"))
		p.contrast = .More if intrinsics.objc_send(NS.BOOL, space, "accessibilityDisplayShouldIncreaseContrast") else .No_Preference
	}
}
