#+build !js
package gler

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"
import raster "raster"
import SDL "vendor:sdl3"
import "vendor:wgpu"
@(require) import "vendor:wgpu/sdl3glue"

// The desktop platform's window (platform.odin has the contract): SDL3 for
// the window and input, wgpu for drawing. Frames are drawn only when
// something changed; when idle the app sleeps in SDL_WaitEvent (control
// socket and accessibility bus activity wake it through a user event).

// `gler.wait` drives the app: the platform does not own the loop (web.odin
// does).
@(private)
WINDOW_LOOP_HOSTED :: false

// A cursor made from a `cursor: url()` image, and what it was made from: it is
// made again when the image is replaced or the display scale changes.
@(private)
Image_Cursor :: struct {
	cursor:  ^SDL.Cursor,
	image:   ^raster.Image,
	version: u32,
	scale:   f32,
}

// What the desktop keeps of its window (`Window.os`).
@(private)
Platform_Window :: struct {
	handle:        ^SDL.Window,
	gone:          bool, // the compositor went away (window_server_gone): the app ends, whatever it answers
	shown:         bool,
	turn:          runtime.Context, // the app's, for what runs while SDL takes them (window_live)
	live:          bool, // ...it does
	points:        bool, // the last wheel event was a trackpad's, on macOS (window_live)
	pumping:       bool, // SDL takes the system's messages: what they call runs between the app's turns (window_next)
	wake_event:    u32,
	text_input:    Text_Input, // what SDL's text input was started for (Off: stopped)
	cursor:        Cursor, // shown now (Auto = not set yet)
	cursor_ref:    Cursor_Ref, // ...and its images (0: none loaded)
	cursors:       [Cursor]^SDL.Cursor, // system cursors, created on first use
	image_cursors: map[Cursor_Ref]Image_Cursor, // cursor url() images, created on first use
	pressed:       bool, // the left button is down (SDL reports its motion and release outside the window too)
	left:          bool, // the pointer left the window while it was down: it leaves the UI when released
	units:         f32,  // SDL's window coordinates per logical px (window_sync_size)
	dropping:      bool, // a drop began (SDL's DROP_BEGIN): its files and text come until DROP_COMPLETE
	drop_files:    [dynamic]User_File, // ...these (names owned, on the UI's allocator)
	file_call:     ^File_Call, // the file dialog that shows (file_dialog_sdl.odin)
	drop_text:     strings.Builder,
	drop_at:       [2]f32, // ...where they were dropped
	bars:          enum u8 {Unset, Light, Dark}, // the system bars' icons, on a phone (window_bars)
	drawn:         struct {window: rawptr, size, place: [2]u32, margin: [4]u8}, // what the CPU backend's last frame filled, on Android (android_blit)
	drag:          Drag_Window, // what is dragged out of it (drag_out.odin)
	shm:           Shm_Window, // the CPU backend's frames on Wayland
	frame:         Frame_Watch, // whether the compositor asks for more frames, on Wayland
	normal:        [2]Normal_Place, // where it is while neither maximized nor fullscreen, and before that (window_sync_state)
	asked_fullscreen, asked_maximized: Asked_State,
	finger:        SDL.FingerID, // the touch screen finger scrolling or tapping (0: none)
	second:        SDL.FingerID, // ...the one beside it, which may pinch with it (0: none; others are ignored)
	pinched:       bool,         // ...and did
	pinch:         f32,          // the scale of the touchpad pinch going on, as SDL told last
	wheel:         Wheel_Stream, // whether a touchpad scrolls
	purpose:       Input_Purpose, // what SDL's text input was started for, beside `text_input`
}

@(private)
Normal_Place :: struct {
	size:     [2]f32, // logical px
	position: [2]i32,
	since:    time.Tick,
}

@(private)
window_open :: proc(ui: ^UI) -> string {
	if ui.main != ui do return window_open_another(ui)
	w := &ui.window
	when ODIN_OS == .Windows {
		sys_console_let_go()
		window_watch_wheel()
	}
	// SDL picks X11 (Xwayland) over Wayland when the compositor lacks
	// wp_fifo_v1, to protect GL/Vulkan FIFO frame pacing; our wgpu surface
	// presents in Mailbox mode, so native Wayland is the better choice. A
	// user's SDL_VIDEO_DRIVER still wins (env beats a normal-priority hint).
	SDL.SetHint(SDL.HINT_VIDEO_DRIVER, "wayland,x11,cocoa,windows,android,uikit")
	// On a compositor without server-side decorations (niri, GNOME) SDL
	// manages every window through libdecor, and shows one by waiting for its
	// first configure inside libdecor's dispatch, without a timeout. With
	// libdecor's GTK plugin that wait sometimes never returned on niri, about
	// one launch in five (the main thread in poll() under
	// libdecor_plugin_gtk_dispatch: no window, no reply on the control
	// socket; why is not known), and starting GTK took over 100 ms. Without
	// GTK, SDL starts libdecor off the main thread, where the GTK plugin
	// refuses to run, and libdecor takes its Cairo plugin or its built-in one
	// (window_linux.odin): no hang in 80 launches. Gler uses nothing else of
	// SDL's GTK side. (SDL_VIDEO_WAYLAND_ALLOW_LIBDECOR only counts in SDL
	// builds that load libdecor at run time; one linked against it, as on
	// NixOS, ignores the hint.)
	SDL.SetHint("SDL_ENABLE_GTK", "0")
	// SDL is for games: it would keep the screen from turning off.
	SDL.SetHint(SDL.HINT_VIDEO_ALLOW_SCREENSAVER, "1")
	// The number pad's keys are what they do: digits with NumLock, else arrows,
	// Home and the like. (The other two are SDL's defaults.)
	SDL.SetHint(SDL.HINT_KEYCODE_OPTIONS, "hide_numpad,french_numbers,latin_letters")
	SDL.SetHint(SDL.HINT_MAC_CTRL_CLICK_EMULATE_RIGHT_CLICK, "1") // (as in every Mac app)
	when ODIN_PLATFORM_SUBTARGET == .Android do SDL.SetHint(SDL.HINT_ANDROID_TRAP_BACK_BUTTON, "1") // (back_pressed)
	// Else SDL follows a close request with a QUIT of its own: the app would
	// be asked twice, the second time after it refused.
	SDL.SetHint(SDL.HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0")
	// CPU frames (window_blit) go to the screen as they are: SDL would start
	// OpenGL to show them.
	// (A phone's screen takes them no other way.)
	when !MOBILE do SDL.SetHint(SDL.HINT_FRAMEBUFFER_ACCELERATION, "0")
	if id := ui.config.app_id; id != "" do SDL.SetHint(SDL.HINT_APP_ID, strings.clone_to_cstring(id, context.temp_allocator))
	// The GPU's instance and libdecor's setup come first, while the process
	// has one thread: both may change the environment for a moment
	// (gpu_linux.odin, window_linux.odin), and SDL starts threads of its own.
	when ODIN_PLATFORM_SUBTARGET == .Android do pipelines_load()
	gpu_mark := time.tick_now()
	first: Gpu_First
	if ui.config.gpu != .Off do first = gpu_first_instance(ui.config.gpu)
	instance_time := time.tick_since(gpu_mark)
	decor := window_decor_begin(ui.config.titlebar != .System)
	started := SDL.Init({.VIDEO})
	window_decor_end(decor)
	if !started {
		gpu_release_instance(first)
		return fmt.tprintf("SDL_Init: %s", SDL.GetError())
	}
	if err := window_make(ui); err != "" {
		gpu_release_instance(first)
		SDL.Quit()
		return err
	}
	w.os.wake_event = SDL.RegisterEvents(1)
	when MOBILE do _ = SDL.AddEventWatch(window_background, ui)
	else when ODIN_OS != .Linux do _ = SDL.AddEventWatch(window_live, ui)
	window_handshake(ui)

	gpu_mark = time.tick_now()
	if ui.config.gpu == .Off {
		window_use_cpu(ui)
	} else if err := window_gpu_start(ui, first); err != "" {
		if !ui.config.quiet do fmt.eprintfln("gler: %s; drawing on the CPU", err)
		window_use_cpu(ui)
	}
	ui.perf.startup.gpu = instance_time + time.tick_since(gpu_mark)
	window_sync_size(ui)
	window_sync_state(ui)
	window_sync_prefs(ui)
	w.needs_redraw = true
	return ""
}

// `window_open` for a further window: SDL runs already, and the main window
// says how the app draws (on its GPU device, or on the CPU).
@(private)
window_open_another :: proc(ui: ^UI) -> string {
	w := &ui.window
	if err := window_make(ui); err != "" do return err
	w.os.wake_event = ui.main.window.os.wake_event
	if img := ui.main.window.icon; img != nil do window_set_icon(ui, img)
	if ui.config.attached && ui.opener != nil do _ = SDL.SetWindowParent(w.os.handle, ui.opener.window.os.handle)
	window_handshake(ui)
	mark := time.tick_now()
	if ui.config.gpu == .Off || ui.main.window.backend == .Cpu {
		window_use_cpu(ui)
	} else if err := window_gpu_start(ui); err != "" {
		if !ui.config.quiet do fmt.eprintfln("gler: %s; drawing on the CPU", err)
		window_use_cpu(ui)
	}
	ui.perf.startup.gpu = time.tick_since(mark)
	window_sync_size(ui)
	window_sync_state(ui)
	window_sync_prefs(ui)
	w.needs_redraw = true
	return ""
}

// SDL's window for `ui.config`, hidden.
@(private)
window_make :: proc(ui: ^UI) -> string {
	w := &ui.window
	title := strings.clone_to_cstring(window_title(ui), context.temp_allocator)
	flags: SDL.WindowFlags = {.HIGH_PIXEL_DENSITY, .HIDDEN}
	if !ui.config.fixed_size do flags += {.RESIZABLE}
	place := ui.config.placement
	if (ui.config.maximized || place.maximized) && !ui.config.fixed_size do flags += {.MAXIMIZED}
	if ui.config.titlebar != .System && !MOBILE do flags += {.BORDERLESS} // (an iPhone's without borders has no status bar)
	w.os.handle = SDL.CreateWindow(title, i32(ui.size.x), i32(ui.size.y), flags)
	if w.os.handle == nil do return fmt.tprintf("SDL_CreateWindow: %s", SDL.GetError())
	w.open = true
	w.os.normal[0] = {size = ui.size, position = {i32(place.position.x), i32(place.position.y)}}
	if place.positioned && position_on_screen(place.position) do _ = SDL.SetWindowPosition(w.os.handle, i32(place.position.x), i32(place.position.y))
	// Where SDL's coordinates are pixels (window_sync_size), the size asked for
	// is that many times the scale of the display the window is on.
	if driver := SDL.GetCurrentVideoDriver(); driver == "x11" || driver == "windows" {
		if scale := SDL.GetWindowDisplayScale(w.os.handle); scale > 0 && scale != 1 {
			_ = SDL.SetWindowSize(w.os.handle, i32(math.round(ui.size.x * scale)), i32(math.round(ui.size.y * scale)))
			_ = SDL.SyncWindow(w.os.handle)
		}
	}
	if place.fullscreen do _ = SDL.SetWindowFullscreen(w.os.handle, true)
	window_min_size(ui, 1) // before it shows (Wayland); window_sync_size sets it again where coordinates are pixels
	// Borderless: our bar moves the window, our edges resize it.
	if ui.config.titlebar != .System && !MOBILE do SDL.SetWindowHitTest(w.os.handle, window_hit_test, ui)
	return ""
}

// Shows the window at once on Wayland, before the first layout.
@(private)
window_handshake :: proc(ui: ^UI) {
	w := &ui.window
	// On Wayland a window has nothing on screen before its first frame, and
	// the compositor says which size and scale it gets only once the window
	// asks to be shown (a tiling one rarely gives the size asked for). So the
	// handshake comes first: the app's first layout and frame are then the
	// final ones, and the swapchain is made once, at that size. (Drawing a
	// frame first cost a layout, a frame and a swapchain at the size asked
	// for, none of which was ever shown: SDL detaches the surface's buffer
	// before it gives the surface its role.) Elsewhere showing a window maps
	// it at once, empty, so there the first frame is drawn before it shows
	// (window_shown).
	if SDL.GetCurrentVideoDriver() == "wayland" {
		SDL.ShowWindow(w.os.handle)
		w.os.shown = true
	}
}

// Puts `parts` (x, y, w, h in px) of the CPU backend's frame on the window;
// false when that cannot be done now. On Wayland through shared memory
// (window_shm_linux.odin), elsewhere through SDL, which makes the window's
// surface again, empty, when its size changes: one without our mark gets the
// whole frame.
@(private)
window_blit :: proc(ui: ^UI, c: ^raster.Canvas, parts: [][4]int) -> bool {
	when ODIN_PLATFORM_SUBTARGET == .Android do return android_blit(ui, c, parts)
	else {
		MARK :: "gler.drawn"
		w := &ui.window
		if SDL.GetCurrentVideoDriver() == "wayland" {
			if shown, handled := shm_blit(ui, c, parts); handled do return shown
		}
		surface := SDL.GetWindowSurface(w.os.handle)
		at := [2]int{int(w.place.x), int(w.place.y)}
		if surface == nil || int(surface.w) < c.w + at.x || int(surface.h) < c.h + at.y do return false // resized meanwhile
		parts, whole := parts, [1][4]int{{0, 0, c.w, c.h}}
		margin := i64(transmute(u32)w.gpu.margin) + 1 if at != {} || c.h < int(surface.h) else 1
		fresh := false // its margins are to be shown too
		if props := SDL.GetSurfaceProperties(surface); SDL.GetNumberProperty(props, MARK, 0) != margin {
			_ = SDL.SetNumberProperty(props, MARK, margin)
			parts = whole[:]
			if margin != 1 {
				m := w.gpu.margin
				_ = SDL.FillSurfaceRect(surface, nil, SDL.MapSurfaceRGB(surface, m.r, m.g, m.b))
				fresh = true
			}
		}
		bytes := int(SDL.GetPixelFormatDetails(surface.format).bytes_per_pixel)
		rects: [MAX_DAMAGE_RECTS + 1]SDL.Rect
		for r, k in parts {
			to := ([^]u8)(surface.pixels)[(r[1] + at.y) * int(surface.pitch) + (r[0] + at.x) * bytes:]
			_ = SDL.ConvertPixels(i32(r[2]), i32(r[3]), .ABGR8888, &c.pixels[r[1] * c.w + r[0]], i32(c.w * 4), surface.format, to, surface.pitch)
			rects[k] = {i32(r[0] + at.x), i32(r[1] + at.y), i32(r[2]), i32(r[3])}
		}
		if fresh do return SDL.UpdateWindowSurface(w.os.handle)
		return SDL.UpdateWindowSurfaceRects(w.os.handle, &rects[0], i32(len(parts)))
	}
}

// Starts the GPU on the window, synchronously: the instance, adapter and
// device (gpu_native.odin), a surface on the window and the pipelines, the
// surface configured for the window's pixels; when another window of the app
// has a device that works, on that one (gpu_share). Also how a lost GPU starts
// again (window_gpu_recover). `first`: the instance to try first, made
// already (window_open); none: made here.
@(private)
window_gpu_start :: proc(ui: ^UI, first := Gpu_First{}) -> string {
	w := &ui.window
	if w.backend == .Gpu && intrinsics.atomic_load(&gpu_broken) { // found out while it drew (gpu_use)
		fmt.eprintln("gler: the GPU cannot build Gler's pipelines; drawing on the CPU")
		window_use_cpu(ui)
		return ""
	}
	surface_for_window :: proc(instance: wgpu.Instance, data: rawptr) -> wgpu.Surface {
		when ODIN_PLATFORM_SUBTARGET == .Android {
			window := SDL.GetPointerProperty(SDL.GetWindowProperties((^SDL.Window)(data)), SDL.PROP_WINDOW_ANDROID_WINDOW_POINTER, nil)
			if window == nil do return nil // (in the background)
			return wgpu.InstanceCreateSurface(instance, &{nextInChain = &wgpu.SurfaceSourceAndroidNativeWindow{chain = {sType = .SurfaceSourceAndroidNativeWindow}, window = window}})
		} else when ODIN_OS == .Darwin {
			// One view for the window's life: a GPU that starts again draws in it.
			VIEW :: "gler.metal_view"
			props := SDL.GetWindowProperties((^SDL.Window)(data))
			view := SDL.MetalView(SDL.GetPointerProperty(props, VIEW, nil))
			if view == nil {
				view = SDL.Metal_CreateView((^SDL.Window)(data))
				_ = SDL.SetPointerProperty(props, VIEW, rawptr(view))
			}
			return wgpu.InstanceCreateSurface(instance, &{nextInChain = &wgpu.SurfaceSourceMetalLayer{chain = {sType = .SurfaceSourceMetalLayer}, layer = SDL.Metal_GetLayer(view)}})
		} else {
			return sdl3glue.GetSurface(instance, (^SDL.Window)(data))
		}
	}
	for o in ui.main.windows {
		if o == ui || o.window.backend != .Gpu || !o.window.gpu.ready || gpu_lost(&o.window.gpu) do continue
		if !gpu_share(&w.gpu, &o.window.gpu, surface_for_window, w.os.handle, ui.allocator) do continue
		gpu_release_instance(first)
		w.backend = .Gpu
		gpu_configure(&w.gpu, w.surface_size)
		return ""
	}
	if err := gpu_start(&w.gpu, ui.config.gpu, surface_for_window, w.os.handle, ui.allocator, first); err != "" {
		return fmt.tprintf("wgpu: %s", err)
	}
	w.backend = .Gpu
	gpu_configure(&w.gpu, w.surface_size)
	return ""
}

@(private)
window_close :: proc(ui: ^UI) {
	w := &ui.window
	if !w.open do return
	window_backend_destroy(ui)
	window_drag_close(ui)
	shm_close(ui)
	frame_watch_close(ui)
	for c in w.os.cursors do if c != nil do SDL.DestroyCursor(c)
	for _, c in w.os.image_cursors do if c.cursor != nil do SDL.DestroyCursor(c.cursor)
	delete(w.os.image_cursors)
	window_drop_reset(ui)
	delete(w.os.drop_files)
	strings.builder_destroy(&w.os.drop_text)
	id := SDL.GetWindowID(w.os.handle)
	SDL.DestroyWindow(w.os.handle)
	if ui.main == ui {
		when MOBILE do SDL.RemoveEventWatch(window_background, ui)
		else when ODIN_OS != .Linux do SDL.RemoveEventWatch(window_live, ui)
		SDL.Quit() // the last one
	} else {
		SDL.FilterEvents(window_event_stays, rawptr(uintptr(id)))
	}
	w^ = {}
}

// Drops what is queued for a window that is gone (`data`: its id): it would
// be taken for the main one's.
@(private)
window_event_stays :: proc "c" (data: rawptr, e: ^SDL.Event) -> bool {
	#partial switch e.type {
	case .WINDOW_FIRST ..= .WINDOW_LAST, .KEY_DOWN, .KEY_UP, .TEXT_INPUT, .TEXT_EDITING, .MOUSE_MOTION, .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP, .MOUSE_WHEEL, .DROP_BEGIN, .DROP_FILE, .DROP_TEXT, .DROP_COMPLETE, .DROP_POSITION:
		return uintptr(e.window.windowID) != uintptr(data) // (at the same place in all of them)
	}
	return true
}

// Reads the window's logical size, pixel size and scale after a change.
//
// SDL scales a window for its display one of two ways (its
// README-highdpi): on Wayland and macOS the window's coordinates are logical
// and it has more pixels than coordinates (the pixel density is the scale);
// on X11 and Windows its coordinates are pixels, as many as it has, and the
// display scale alone says how much larger to draw (Xft.dpi, the Windows
// scale setting). The window's display scale is the scale either way, but
// where the density carries it, it is the compositor's fractional scale
// while the density is that of the whole pixels the window got, which is
// what one logical px covers there.
@(private)
window_sync_size :: proc(ui: ^UI) {
	w := &ui.window
	lw, lh, pw, ph: i32
	SDL.GetWindowSize(w.os.handle, &lw, &lh)
	SDL.GetWindowSizeInPixels(w.os.handle, &pw, &ph)
	scale := SDL.GetWindowDisplayScale(w.os.handle)
	if scale <= 0 do scale = 1 // (SDL could not tell)
	units := w.os.units
	w.os.units = 1
	if pw == lw && ph == lh {
		w.os.units = scale // coordinates are pixels
	} else {
		scale = SDL.GetWindowPixelDensity(w.os.handle)
	}
	if w.os.units != units do window_min_size(ui, w.os.units)
	surface := [2]u32{u32(pw), u32(ph)}
	pixels, place := surface, [2]u32{}
	when MOBILE do pixels, place = window_room(ui, surface, {f32(pw) / f32(max(lw, 1)), f32(ph) / f32(max(lh, 1))})
	if surface != w.surface_size {
		w.surface_size = surface
		gpu_configure(&w.gpu, surface)
	}
	// Animate at the display's refresh rate (a 120 Hz panel gets 8 ms frames).
	if mode := SDL.GetCurrentDisplayMode(SDL.GetDisplayForWindow(w.os.handle)); mode != nil && mode.refresh_rate > 0 {
		ui.frame_ms = clamp(i64(1000 / mode.refresh_rate), 4, FRAME_MS)
		ui.frame_len = clamp(time.Duration(f64(time.Second) / f64(mode.refresh_rate)), 4 * time.Millisecond, time.Second / 24)
	}
	// One change can come as several events (resized, pixel size, display
	// scale): only the first has anything to draw again.
	if pixels != w.pixel_size || place != w.place || scale != w.scale do w.needs_redraw = true
	if scale != w.scale do ui.dirty += {.Layout, .Paint} // (what is scrolled moved by whole px of the old one: scroll_px)
	w.scale, w.pixel_size, w.place = scale, pixels, place
	if pixels == surface do window_sized(ui, {f32(lw), f32(lh)} / w.os.units)
	else do window_sized(ui, {f32(pixels.x), f32(pixels.y)} / scale)
	media_sync(ui) // the scale may have changed alone
}

// The part of a window of `surface` px that is the app's: what the status bar,
// the camera and the on-screen keyboard leave. `density`: px to a window
// coordinate.
@(private)
window_room :: proc(ui: ^UI, surface: [2]u32, density: [2]f32) -> (size, place: [2]u32) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		// (SDL counts the edges that take the system's gestures too.)
		edges := window_edges(ui.window.os.wake_event)
	} else {
		safe: SDL.Rect
		if !SDL.GetWindowSafeArea(ui.window.os.handle, &safe) || safe.w <= 0 || safe.h <= 0 do return surface, {}
		x, y := i32(math.ceil(f32(safe.x) * density.x)), i32(math.ceil(f32(safe.y) * density.y))
		edges := [4]i32{x, y, i32(surface.x) - i32(f32(safe.x + safe.w) * density.x), i32(surface.y) - i32(f32(safe.y + safe.h) * density.y)}
		when ODIN_OS == .Darwin && MOBILE do edges[3] = max(edges[3], window_keyboard(ui, ui.window.os.wake_event, density.y))
	}
	w, h := i32(surface.x) - edges[0] - edges[2], i32(surface.y) - edges[1] - edges[3]
	if w < 1 || h < 1 do return surface, {}
	return {u32(w), u32(h)}, {u32(edges[0]), u32(edges[1])}
}

// Gives SDL `Config.min_size` in its window coordinates (`units` of them a
// logical px).
@(private)
window_min_size :: proc(ui: ^UI, units: f32) {
	m := ui.config.min_size
	if m.x <= 0 && m.y <= 0 do return
	_ = SDL.SetWindowMinimumSize(ui.window.os.handle, i32(math.round(max(m.x, 0) * units)), i32(math.round(max(m.y, 0) * units)))
}

// What a wheel event holds down beside the keyboard's keys: a Windows touchpad's
// pinch is a wheel with Ctrl held in its message alone, which SDL leaves out.
@(private = "file")
window_wheel_mods :: proc() -> Mods {
	when ODIN_OS == .Windows do return {.Ctrl} if window_wheel_ctrl() else {}
	else do return {}
}

// The factor of pinch step `e`; 0 when it is none. SDL says it is since the
// last step, but on Wayland and X11 passes on the one since the pinch began.
@(private = "file")
window_pinch :: proc(ui: ^UI, e: ^SDL.Event) -> f32 {
	scale := e.pinch.scale
	if !(scale > 0) do return 0
	when ODIN_OS == .Darwin do return scale
	else {
		w := &ui.window.os
		last := w.pinch if w.pinch > 0 else 1
		w.pinch = scale
		return scale / last
	}
}

// Where a finger event is, in logical px (SDL gives it relative to the window).
@(private)
finger_point :: proc(ui: ^UI, e: ^SDL.Event) -> [2]f32 {
	w := &ui.window
	return {e.tfinger.x * f32(w.surface_size.x) - f32(w.place.x), e.tfinger.y * f32(w.surface_size.y) - f32(w.place.y)} / w.scale
}

// A point in SDL's window coordinates, in logical px.
@(private)
window_point :: proc(ui: ^UI, x, y: f32) -> [2]f32 {
	return {x, y} / ui.window.os.units - {f32(ui.window.place.x), f32(ui.window.place.y)} / ui.window.scale
}

// Whether anybody can see the window.
@(private)
window_sight :: proc(ui: ^UI) -> Window_Sight {
	if SDL.GetWindowFlags(ui.window.os.handle) & {.MINIMIZED, .OCCLUDED} != {} do return .Hidden
	return .Doubtful if frame_watch_late(ui) else .Shown
}

// A frame is about to be drawn and shown.
@(private)
window_frame_begins :: proc(ui: ^UI) {
	frame_watch(ui)
}

// Reads what the user prefers of the system: light or dark, less motion, more
// contrast.
@(private)
window_sync_prefs :: proc(ui: ^UI) {
	ui.media_system.color_scheme = .Dark if SDL.GetSystemTheme() == .DARK else .Light
	system_prefs(ui, &ui.media_system)
	media_sync(ui)
}

// Resizes the window (the `size` command); the layout follows the window.
@(private)
window_resize :: proc(ui: ^UI, size: [2]f32) {
	units := ui.window.os.units
	SDL.SetWindowSize(ui.window.os.handle, i32(math.round(size.x * units)), i32(math.round(size.y * units)))
	SDL.SyncWindow(ui.window.os.handle)
	window_sync_size(ui)
}

// Shows cursor `c`, or the image cursor made from `img` (ref != 0), unless
// it shows already (CSS `cursor`, cursor_sync).
@(private)
window_set_cursor :: proc(ui: ^UI, c: Cursor, ref: Cursor_Ref, img: ^raster.Image, hot: [2]i32) {
	w := &ui.window
	cached: Image_Cursor
	made: bool
	if img != nil do cached, made = w.os.image_cursors[ref]
	stale := made && (cached.image != img || cached.version != img.version || cached.scale != w.scale)
	if c == w.os.cursor && ref == w.os.cursor_ref && !stale do return
	w.os.cursor, w.os.cursor_ref = c, ref
	if img != nil {
		if !made || stale {
			if w.os.image_cursors == nil do w.os.image_cursors = make(map[Cursor_Ref]Image_Cursor, ui.allocator)
			w.os.image_cursors[ref] = Image_Cursor{image_cursor(img, hot, w.scale), img, img.version, w.scale}
		}
		if cur := w.os.image_cursors[ref].cursor; cur != nil {
			_ = SDL.SetCursor(cur)
			_ = SDL.ShowCursor()
			// (SDL switches to the default cursor if the one it shows is destroyed.)
			if stale && cached.cursor != nil do SDL.DestroyCursor(cached.cursor)
			return
		}
		if stale && cached.cursor != nil do SDL.DestroyCursor(cached.cursor)
	}
	if c == .None {
		_ = SDL.HideCursor()
		return
	}
	if w.os.cursors[c] == nil do w.os.cursors[c] = SDL.CreateSystemCursor(SYSTEM_CURSORS[c])
	_ = SDL.SetCursor(w.os.cursors[c])
	_ = SDL.ShowCursor()
}

// The system cursor for each keyword (the closest one SDL has).
@(private)
SYSTEM_CURSORS := [Cursor]SDL.SystemCursor {
	.Auto          = .DEFAULT,
	.Default       = .DEFAULT,
	.None          = .DEFAULT,
	.Context_Menu  = .DEFAULT,
	.Help          = .DEFAULT,
	.Pointer       = .POINTER,
	.Progress      = .PROGRESS,
	.Wait          = .WAIT,
	.Cell          = .CROSSHAIR,
	.Crosshair     = .CROSSHAIR,
	.Text          = .TEXT,
	.Vertical_Text = .TEXT,
	.Alias         = .DEFAULT,
	.Copy          = .DEFAULT,
	.Move          = .MOVE,
	.No_Drop       = .NOT_ALLOWED,
	.Not_Allowed   = .NOT_ALLOWED,
	.Grab          = .MOVE,
	.Grabbing      = .MOVE,
	.All_Scroll    = .MOVE,
	.Col_Resize    = .EW_RESIZE,
	.Row_Resize    = .NS_RESIZE,
	.N_Resize      = .N_RESIZE,
	.E_Resize      = .E_RESIZE,
	.S_Resize      = .S_RESIZE,
	.W_Resize      = .W_RESIZE,
	.Ne_Resize     = .NE_RESIZE,
	.Nw_Resize     = .NW_RESIZE,
	.Se_Resize     = .SE_RESIZE,
	.Sw_Resize     = .SW_RESIZE,
	.Ew_Resize     = .EW_RESIZE,
	.Ns_Resize     = .NS_RESIZE,
	.Nesw_Resize   = .NESW_RESIZE,
	.Nwse_Resize   = .NWSE_RESIZE,
	.Zoom_In       = .DEFAULT,
	.Zoom_Out      = .DEFAULT,
}

// `img` as SDL takes it, each of its px `k` px wide.
@(private)
image_surface :: proc(img: ^raster.Image, k: int) -> ^SDL.Surface {
	s := SDL.CreateSurface(i32(img.w * k), i32(img.h * k), .RGBA32)
	if s == nil do return nil
	dst := ([^]u8)(s.pixels)
	for y in 0 ..< img.h * k do for x in 0 ..< img.w * k {
		p := raster.unpremultiply(img.pixels[(y / k) * img.w + x / k])
		o := int(s.pitch) * y + x * 4
		copy(dst[o:o + 4], p[:])
	}
	return s
}

// A color cursor from `img` (1 image px = 1 logical px), with a copy scaled
// up to the display's whole scale factor for SDL to pick on HiDPI screens.
@(private)
image_cursor :: proc(img: ^raster.Image, hot: [2]i32, scale: f32) -> ^SDL.Cursor {
	base := image_surface(img, 1)
	if base == nil do return nil
	defer SDL.DestroySurface(base)
	if k := int(math.round(scale)); k >= 2 {
		if alt := image_surface(img, k); alt != nil {
			_ = SDL.AddSurfaceAlternateImage(base, alt)
			SDL.DestroySurface(alt) // the base keeps a reference
		}
	}
	return SDL.CreateColorCursor(base, hot.x, hot.y)
}

// After each frame: a window that is not shown yet shows now, with its first
// frame (see window_open).
@(private)
window_shown :: proc(ui: ^UI) {
	w := &ui.window
	if w.os.shown do return
	SDL.ShowWindow(w.os.handle)
	w.os.shown = true
}

// Text input (and the IME) is on while an editable input has focus; the IME
// places its candidate window at the caret (text_input_sync calls this on a
// change). A password field's tells the system so (no IME, no suggestions:
// SDL's hidden-password input type); a read-only field's is off. `again`: what
// was typed so far is not the input method's any more (text_input_sync).
@(private)
window_set_text_input :: proc(ui: ^UI, mode: Text_Input, area: [5]i32, again: bool) {
	w := &ui.window
	want := mode if mode != .Read_Only else .Off
	purpose := input_purpose(ui) if want == .Text else .Text
	restart := again && want != .Off
	when ODIN_PLATFORM_SUBTARGET == .Android do if restart && want == w.os.text_input && purpose == w.os.purpose {
		restart = false
		activity_call("restartInput", "()V") // (stopping would take the keyboard off the screen for a moment)
	}
	if want != w.os.text_input || purpose != w.os.purpose || restart {
		if w.os.text_input != .Off do _ = SDL.StopTextInput(w.os.handle)
		w.os.text_input, w.os.purpose = want, purpose
		if want == .Off do return
		if want == .Text && purpose == .Text {
			_ = SDL.StartTextInput(w.os.handle)
		} else {
			props := SDL.CreateProperties()
			if want == .Password {
				_ = SDL.SetNumberProperty(props, SDL.PROP_TEXTINPUT_TYPE_NUMBER, SDL.Sint64(SDL.TextInputType.TEXT_PASSWORD_HIDDEN))
				_ = SDL.SetBooleanProperty(props, SDL.PROP_TEXTINPUT_AUTOCORRECT_BOOLEAN, false)
			} else {
				purpose_properties(props, purpose)
			}
			_ = SDL.StartTextInputWithProperties(w.os.handle, props)
			SDL.DestroyProperties(props)
		}
		when ODIN_OS == .Darwin && MOBILE do window_keyboard_kind(ui, purpose)
		// Turned on with no area yet: none is sent until the field has one.
		if area == {} do return
	}
	if want == .Off do return
	// (SDL takes window coordinates.)
	u := w.os.units
	at := [2]f32{f32(w.place.x), f32(w.place.y)} / w.scale
	rect := SDL.Rect{i32((f32(area[0]) + at.x) * u), i32((f32(area[1]) + at.y) * u), i32(f32(area[2]) * u), i32(f32(area[3]) * u)}
	_ = SDL.SetTextInputArea(w.os.handle, &rect, i32(f32(area[4]) * u))
}

// What the keyboard on the screen is to offer for `purpose`.
@(private = "file")
purpose_properties :: proc(props: SDL.PropertiesID, purpose: Input_Purpose) {
	#partial switch purpose {
	case .Number, .Decimal: _ = SDL.SetNumberProperty(props, SDL.PROP_TEXTINPUT_TYPE_NUMBER, SDL.Sint64(SDL.TextInputType.NUMBER))
	case .Email:            _ = SDL.SetNumberProperty(props, SDL.PROP_TEXTINPUT_TYPE_NUMBER, SDL.Sint64(SDL.TextInputType.TEXT_EMAIL))
	}
	if purpose == .Email || purpose == .Url {
		_ = SDL.SetNumberProperty(props, SDL.PROP_TEXTINPUT_CAPITALIZATION_NUMBER, SDL.Sint64(SDL.Capitalization.NONE))
		_ = SDL.SetBooleanProperty(props, SDL.PROP_TEXTINPUT_AUTOCORRECT_BOOLEAN, false)
	}
	when ODIN_PLATFORM_SUBTARGET == .Android {
		// (android.text.InputType: SDL has no name for these, nor gives a number its sign.)
		CLASS_NUMBER, SIGNED, DECIMAL, CLASS_PHONE, VARIATION_URI :: 2, 0x1000, 0x2000, 3, 0x11
		kind: SDL.Sint64
		#partial switch purpose {
		case .Number:  kind = CLASS_NUMBER | SIGNED
		case .Decimal: kind = CLASS_NUMBER | SIGNED | DECIMAL
		case .Phone:   kind = CLASS_PHONE
		case .Url:     kind = VARIATION_URI
		}
		if kind != 0 do _ = SDL.SetNumberProperty(props, SDL.PROP_TEXTINPUT_ANDROID_INPUTTYPE_NUMBER, kind)
	}
}

// A field was tapped: its keyboard comes back when the user had sent it away,
// which leaves the field focused (and SDL, on Android, without text input).
@(private)
window_keyboard_again :: proc(ui: ^UI) {
	w := &ui.window
	if w.os.text_input == .Off || (SDL.TextInputActive(w.os.handle) && SDL.ScreenKeyboardShown(w.os.handle)) do return
	if f := live(ui, ui.focused); f == 0 || f != event_target(ui, hit_test(ui, ui.pointer)) do return
	_ = SDL.StopTextInput(w.os.handle)
	w.os.text_input, w.text_input = .Off, .Off
	text_input_sync(ui)
}

// The parts of a notch a wheel turns by at least: Linux tells a
// high-resolution wheel's in 120ths; on Windows, which adds a touchpad's
// momentum itself, what is no whole notch is taken for one's. (macOS says it.)
@(private = "file")
WHEEL_PARTS :: 120 when ODIN_OS == .Linux else 1

// Whether the wheel input SDL tells is a touchpad's, and when that last was.
// Public only so tests can drive it without SDL.
Wheel_Stream :: struct {
	fine: bool,
	at:   i64, // ms
}

// Whether wheel input by `step` notches at `ms` is a touchpad's. SDL does not
// say; a wheel turns by whole `parts` of a notch, which a touchpad's step is
// only by chance: not when the one just before was none.
// Internal: may change in any release.
wheel_is_fine :: proc(s: ^Wheel_Stream, step: [2]f32, ms: i64, parts: f32) -> bool {
	whole :: proc(v: f32) -> bool {
		return abs(v - math.round(v)) < 0.01
	}
	s.fine = !whole(step.x * parts) || !whole(step.y * parts) || (s.fine && ms - s.at <= PAD_STREAM_MS)
	s.at = ms
	return s.fine
}

// Logical px for `step` notches as SDL tells them.
@(private = "file")
wheel_px :: proc(step: [2]f32, fine: bool) -> [2]f32 {
	when ODIN_OS == .Darwin {
		return step * 10 if fine else step * WHEEL_STEP // (SDL divides a trackpad's points by ten; a wheel counts faster the faster it turns)
	} else when ODIN_OS == .Windows {
		return step * {WHEEL_NOTCH, WHEEL_NOTCH * window_wheel_lines() / 3} // (three lines a notch unless the user set another number)
	} else {
		return step * WHEEL_STEP if fine else step * WHEEL_NOTCH
	}
}

// The pointer motion or wheel input `window_wait` holds back to merge with
// the input that follows. Public only so tests can drive it without SDL.
Pointer_Batch :: struct {
	pending: enum u8 {
		None,
		Move,
		Wheel,
		Zoom,
	},
	pos:     [2]f32, // Move: the pointer's last position; Wheel: where the wheel turned
	delta:   [2]f32, // Wheel: logical px, positive y scrolls down
	precise: bool,   // Wheel: a touchpad's steps (pointer_wheel)
	zoom:    f32,    // Zoom: the factor so far
}

// Takes pointer motion to `pos`. Moves in a row merge into the last one; a
// wheel input held back goes out first, so it scrolls what was under the
// pointer when it turned.
// Internal: may change in any release.
pointer_batch_move :: proc(ui: ^UI, b: ^Pointer_Batch, pos: [2]f32) {
	if b.pending == .Wheel || b.pending == .Zoom do pointer_batch_flush(ui, b)
	b.pending, b.pos = .Move, pos
}

// Takes a wheel turn of `delta` at `pos`, with modifiers `mods` held: with
// Shift alone, a turn that only goes up or down scrolls sideways instead (as
// browsers and toolkits do; a touchpad's sideways motion stays as it is).
// Turns in a row at the same position merge into their sum (they hit the
// same scroller, and turns in one direction add up: pointer_wheel); one that
// turns back, one anywhere else, or one after motion goes out after what
// came before it. `precise`: the steps are a touchpad's (pointer_wheel); a
// run merges only with turns of its own kind.
// Internal: may change in any release.
pointer_batch_wheel :: proc(ui: ^UI, b: ^Pointer_Batch, pos, delta: [2]f32, mods: Mods = {}, precise := false) {
	delta := delta
	if mods == {PRIMARY_MOD} && delta.y != 0 && zoomable_at(ui, pos) != 0 {
		// (A Windows touchpad's pinch comes as this, in small steps.)
		pointer_batch_zoom(ui, b, pos, math.pow(f32(ZOOM_NOTCH), -delta.y / WHEEL_NOTCH))
		return
	}
	if mods == {.Shift} && delta.x == 0 do delta = {delta.y, 0}
	if b.pending == .Wheel && b.pos == pos && b.precise == precise && wheel_turns_add(b.delta, delta) {
		b.delta += delta
		return
	}
	pointer_batch_flush(ui, b)
	b.pending, b.pos, b.delta, b.precise = .Wheel, pos, delta, precise
}

// Takes a touchpad's pinch step at `pos` (pointer_zoom); steps in a row at one
// place are one.
// Internal: may change in any release.
pointer_batch_zoom :: proc(ui: ^UI, b: ^Pointer_Batch, pos: [2]f32, factor: f32) {
	if b.pending == .Zoom && b.pos == pos {
		b.zoom *= factor
		return
	}
	pointer_batch_flush(ui, b)
	b.pending, b.pos, b.zoom = .Zoom, pos, factor
}

// Acts on the held-back input, if any.
// Internal: may change in any release.
pointer_batch_flush :: proc(ui: ^UI, b: ^Pointer_Batch) {
	switch b.pending {
	case .None:
	case .Move: pointer_move(ui, b.pos)
	case .Wheel: pointer_wheel(ui, b.pos, b.delta, b.precise)
	case .Zoom: pointer_zoom(ui, b.pos, b.zoom)
	}
	b^ = {}
}

// Waits up to `timeout_ms` (-1: until something happens; 0: only what is
// pending now; the core's `window_wait_ms` otherwise) for window input or a
// wake-up (`window_wake`), then handles every pending event. Returns true
// when the app has events to handle.
//
// Pointer motion and wheel events that arrive together are coalesced, as
// browsers do per frame (`Pointer_Batch`): a run of motion events moves the
// pointer once, to the last position, and a run of wheel events at one
// position scrolls once by their sum. A touchpad or a fast wheel sends many
// per frame, and each one costs an update (hover restyles, scrolling). They
// act in the order they came and before any other event, so a press or key
// sees the pointer where it is.
//
// An event that makes events for the app (a key that submits, a click that
// acts) ends the batch: the app handles them before the next event acts,
// as a browser runs each input event's handlers before the next (typing
// "a", Enter, "b" faster than frames come submits "a", not "ab"). The rest
// stays queued for the next call. A key that may be AltGr's goes on to the
// text it types, if that comes next (take_back_altgr).
@(private)
window_wait :: proc(main: ^UI, timeout_ms: i64) -> bool {
	if main.window.os.gone { // the app heard of it, and may have refused
		main.quit = true
		return any_events(main) // (SDL's wait would never end)
	}
	for w in main.windows do if w.drags_out && is_window_open(w) do window_drag_watch(w)
	e: SDL.Event
	if !window_next(main, &e, timeout_ms) do return any_events(main) // time to blink, animate or check
	ui := main // the window `batch` is of
	batch: Pointer_Batch
	drain: for {
		had := events_count(main) // (posts and timers held back for this turn, next_events)
		if to := window_of_event(main, &e); to != ui {
			pointer_batch_flush(ui, &batch)
			ui = to
		}
		#partial switch e.type {
		case .MOUSE_MOTION:
			// (A finger on a touch screen also comes as mouse events: its own are used.)
			if e.motion.which != SDL.TOUCH_MOUSEID do pointer_batch_move(ui, &batch, window_point(ui, e.motion.x, e.motion.y))
		case .MOUSE_WHEEL:
			// y > 0 is away from the user: scroll up. Natural scrolling is
			// already applied by the system (`direction` only reports it).
			step := [2]f32{e.wheel.x, -e.wheel.y}
			fine := main.window.os.points if ODIN_OS == .Darwin else wheel_is_fine(&ui.window.os.wheel, step, i64(e.wheel.timestamp / 1_000_000), WHEEL_PARTS)
			pointer_batch_wheel(ui, &batch, window_point(ui, e.wheel.mouse_x, e.wheel.mouse_y), wheel_px(step, fine), sdl_mods(SDL.GetModState()) + window_wheel_mods(), fine)
		case .PINCH_BEGIN:
			ui.window.os.pinch = 1
		case .PINCH_UPDATE:
			when MOBILE do break // (the two fingers come too, and pinch: zoom.odin)
			if factor := window_pinch(ui, &e); factor > 0 {
				x, y: f32
				_ = SDL.GetMouseState(&x, &y)
				pointer_batch_zoom(ui, &batch, window_point(ui, x, y), factor)
			}
		case:
			pointer_batch_flush(ui, &batch)
			window_handle_event(ui, &e)
			if events_count(main) > had { // the app handles them before the next event acts
				next: SDL.Event
				if !ui.altgr || SDL.PeepEvents(&next, 1, .PEEKEVENT, .FIRST, .LAST) != 1 || next.type != .TEXT_INPUT do break drain
			}
		}
		if !window_next(main, &e, 0) do break
	}
	pointer_batch_flush(ui, &batch)
	return any_events(main)
}

// The window an event is about; the main one for those about none.
@(private)
window_of_event :: proc(ui: ^UI, e: ^SDL.Event) -> ^UI {
	if len(ui.windows) == 1 do return ui
	handle := SDL.GetWindowFromEvent(e^)
	if handle == nil && (e.type == .PINCH_BEGIN || e.type == .PINCH_UPDATE) do handle = SDL.GetMouseFocus() // (macOS does not say)
	if handle != nil do for w in ui.windows do if w.window.os.handle == handle do return w
	return ui
}

@(private)
events_count :: proc(ui: ^UI) -> (n: int) {
	for w in ui.windows do n += len(w.events)
	return
}

// SDL's next event, waited for as `window_wait` says; false for none. The
// system calls into the app from here (assistive technology's requests on
// Windows: a11y_uia.odin).
@(private)
window_next :: proc(ui: ^UI, e: ^SDL.Event, timeout_ms: i64) -> bool {
	ui.window.os.turn = context
	for w in ui.windows do w.window.os.pumping = true
	defer for w in ui.windows do w.window.os.pumping = false
	switch {
	case timeout_ms == 0: return SDL.PollEvent(e)
	case timeout_ms > 0:  return SDL.WaitEventTimeout(e, i32(min(timeout_ms, i64(max(i32)))))
	}
	return SDL.WaitEvent(e)
}

@(private)
window_handle_event :: proc(ui: ^UI, e: ^SDL.Event) {
	w := &ui.window
	if u32(e.type) == w.os.wake_event {
		for o in ui.main.windows {
			watcher_woken(o)
			when ODIN_OS == .Linux && !MOBILE do if o.drag_out.phase == .Going do window_drag_woken(o)
		}
		when ODIN_OS == .Linux && !MOBILE do system_prefs_take(ui.main)
		when MOBILE { // (the on-screen keyboard)
			tall := ui.size.y
			window_sync_size(ui)
			if ui.size.y < tall do reveal_editor(ui)
			record_size(ui)
		}
		return
	}
	when ODIN_OS == .Linux && !MOBILE do if e.type >= .DROP_FILE && e.type <= .DROP_POSITION && window_drag_is_own(ui) do return
	#partial switch e.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED: // QUIT: the menu's Quit on macOS, SIGINT, SIGTERM
		close_request(ui, .Quit if e.type == .QUIT else .None)
		if e.type == .QUIT do w.os.gone = window_server_gone(ui)
	case .FINGER_DOWN:
		// One finger of a touch screen scrolls or taps (touch_down).
		if SDL.GetTouchDeviceType(e.tfinger.touchID) != .DIRECT do break
		if w.os.finger == 0 {
			if w.os.pinched do break // the first came back in a pinch: it begins nothing before the second lifts
			w.os.finger = e.tfinger.fingerID
			touch_down(ui, finger_point(ui, e))
		} else if w.os.second == 0 {
			w.os.second = e.tfinger.fingerID
			touch_second_down(ui, finger_point(ui, e))
			w.os.pinched = ui.scroll_input.pinch.on
		}
	case .FINGER_MOTION:
		if w.os.finger == e.tfinger.fingerID do touch_move(ui, finger_point(ui, e))
		else if w.os.second == e.tfinger.fingerID do touch_second_move(ui, finger_point(ui, e))
	case .FINGER_UP:
		if w.os.finger == e.tfinger.fingerID {
			w.os.finger = 0
			touch_up(ui, finger_point(ui, e))
		} else if w.os.second == e.tfinger.fingerID {
			w.os.second, w.os.pinched = 0, false
			touch_second_up(ui)
		}
	case .FINGER_CANCELED:
		if w.os.finger == e.tfinger.fingerID {
			w.os.finger = 0
			touch_cancel(ui)
		} else if w.os.second == e.tfinger.fingerID {
			w.os.second, w.os.pinched = 0, false
			touch_second_up(ui)
		}
	case .MOUSE_BUTTON_DOWN:
		if e.button.which == SDL.TOUCH_MOUSEID do break // a finger: its own events act
		// (SDL's button events carry no modifiers: the keyboard's now.)
		button, known := sdl_button(e.button.button)
		if !known do break
		if button == .Left do w.os.pressed = true
		pointer_down(ui, window_point(ui, e.button.x, e.button.y), button, sdl_mods(SDL.GetModState()), int(e.button.clicks))
	case .MOUSE_BUTTON_UP:
		if e.button.which == SDL.TOUCH_MOUSEID do break
		button, known := sdl_button(e.button.button)
		if !known do break
		if button != .Left {
			pointer_up(ui, window_point(ui, e.button.x, e.button.y), button, sdl_mods(SDL.GetModState()))
			break
		}
		w.os.pressed = false
		pointer_up(ui, window_point(ui, e.button.x, e.button.y), .Left, sdl_mods(SDL.GetModState()))
		if w.os.left {
			w.os.left = false
			pointer_move(ui, {-1, -1})
		}
	case .DROP_BEGIN:
		window_drop_reset(ui)
		w.os.dropping = true
	case .DROP_POSITION:
		// Dragged over the window: what it is over shows hovered.
		pointer_move(ui, window_point(ui, e.drop.x, e.drop.y))
	case .DROP_FILE, .DROP_TEXT:
		w.os.drop_at = window_point(ui, e.drop.x, e.drop.y)
		if w.os.drop_files == nil {
			w.os.drop_files = make([dynamic]User_File, 0, 4, ui.allocator) // (not nil from now on)
			w.os.drop_text = strings.builder_make(ui.allocator)
		}
		if e.drop.data != nil {
			if e.type == .DROP_FILE {
				path := string(e.drop.data)
				_, size, regular := sys_stat(path)
				append(&w.os.drop_files, User_File{name = strings.clone(path, ui.allocator), size = int(size) if regular else -1})
			} else {
				strings.write_string(&w.os.drop_text, string(e.drop.data))
			}
		}
		// A file the system opens with the app (no drop around it) is a
		// drop of its own.
		if !w.os.dropping do window_drop_end(ui)
	case .DROP_COMPLETE:
		// (Also how SDL tells that a drag left the window.)
		if w.os.dropping && len(w.os.drop_files) == 0 && strings.builder_len(w.os.drop_text) == 0 do pointer_move(ui, {-1, -1})
		window_drop_end(ui)
	case .WINDOW_MOUSE_ENTER:
		w.os.left = false
		w.os.cursor, w.os.cursor_ref = .Auto, 0 // the pointer may show another window's cursor
	case .WINDOW_MOUSE_LEAVE:
		// A drag (slider, scrollbar, selection, resize) goes on outside the
		// window while the button is held: the pointer leaves when it is let go.
		if w.os.pressed {
			w.os.left = true
		} else {
			pointer_move(ui, {-1, -1})
		}
	case .WINDOW_FOCUS_LOST:
		// The release will go to another window: end the press here without
		// acting (a drag keeps what it did).
		if w.os.pressed {
			w.os.pressed, w.os.left = false, false
			pointer_cancel(ui)
		}
		window_focus_moved(ui, false)
	case .WINDOW_FOCUS_GAINED:
		window_focus_moved(ui, true)
		when ODIN_OS != .Linux || MOBILE do window_sync_prefs(ui) // (they change in a program of the system's, which tells nobody)
	case .KEY_DOWN:
		if e.key.key == SDL.K_AC_BACK {
			back_pressed(ui)
			break
		}
		mods := sdl_mods(e.key.mod)
		key := sdl_key(e.key.key)
		// A shortcut on a layout without Latin letters (Cyrillic, Greek, ...)
		// has that alphabet's letter as its keycode; the key's place on the
		// keyboard still names the shortcut (Ctrl+C is where C is on a US one).
		if key == .None && mods & {.Ctrl, .Super} != {} do key = scancode_key(e.key.scancode)
		char := sdl_char(e)
		if key != .None || char_only(ui, char, mods) do key_down(ui, key, mods, e.key.repeat, char)
		when MOBILE do if key == .Backspace do ime_typed(ui) // (its keyboard corrects a word so)
	case .TEXT_INPUT:
		if ime_is_late(ui) do break
		text_input(ui, string(e.text.text))
		w.composing = false
		ime_typed(ui)
	case .TEXT_EDITING:
		if ime_is_late(ui) do break
		// (The selection in it is the clause the IME converts.)
		text := string(e.edit.text)
		from, n := int(e.edit.start), int(e.edit.length)
		at := rune_offset(text, from)
		set_preedit(ui, text, at, {at, rune_offset(text, from + n)} if from >= 0 && n > 0 else {})
		w.composing = text != ""
		ime_typed(ui)
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_DISPLAY_CHANGED, .WINDOW_SAFE_AREA_CHANGED:
		// SDL emptied the surface CPU frames go to, also when the window has
		// its old size again by now.
		if w.backend == .Cpu do w.needs_redraw = true
		window_sync_size(ui)
		window_sync_state(ui)
		record_size(ui)
	case .WINDOW_MOVED, .WINDOW_MAXIMIZED, .WINDOW_RESTORED, .WINDOW_ENTER_FULLSCREEN, .WINDOW_LEAVE_FULLSCREEN:
		window_sync_state(ui)
	case .SYSTEM_THEME_CHANGED:
		for o in ui.main.windows do window_sync_prefs(o)
	case .WINDOW_EXPOSED:
		frame_watch_anew(ui)
		window_exposed(ui)
	}
}

// While the user resizes a window, or on Windows moves it, macOS and Windows do
// not come back from SDL's wait: SDL asks for a frame now and then, from in there.
// The app has a turn then, or its windows would show the old size stretched and
// its timers would stand still until the button is let go.
@(private)
window_live :: proc "c" (data: rawptr, e: ^SDL.Event) -> bool {
	main := (^UI)(data)
	os := &main.window.os
	// (It is told of every event as it comes: AppKit's own is at hand then.)
	when ODIN_OS == .Darwin && !MOBILE do if e.type == .MOUSE_WHEEL do os.points = scrolls_by_points()
	if e.type != .WINDOW_EXPOSED || e.window.data1 != 1 || !os.pumping || os.live do return true
	context = os.turn
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	os.live = true
	defer os.live = false
	for k := 0; k < len(main.windows); k += 1 { // (a handler may open one)
		w := main.windows[k]
		window_sync_size(w)
		update(w)
		if main.app_handle != nil do app_events(w) // (an app with a loop of its own gets them after)
		window_present(w)
	}
	return true
}

// A phone's or tablet's app goes to the home screen, or comes back. (Told as it
// happens, on this thread: waiting for events stops until it is back, and its
// surface is gone by then.)
@(private)
window_background :: proc "c" (data: rawptr, e: ^SDL.Event) -> bool {
	context = runtime.default_context()
	main := (^UI)(data)
	#partial switch e.type {
	case .WILL_ENTER_BACKGROUND: for o in main.windows do window_suspend(o)
	case .DID_ENTER_FOREGROUND:  for o in main.windows do window_resume(o)
	}
	return true
}

// Android's back button or gesture closes what is open over the app, as Escape
// does; with nothing open it asks to close the app (Close_Request, which an app
// with pages refuses to go back a page: `refuse_close`).
@(private)
back_pressed :: proc(ui: ^UI) {
	if live(ui, ui.open_dropdown) != 0 || len(ui.popovers) > 0 || len(ui.modals) > 0 do key_down(ui, .Escape)
	else do close_request(ui)
}

// The drop that SDL finished: a Drop event with its files and text.
@(private)
window_drop_end :: proc(ui: ^UI) {
	w := &ui.window.os
	if len(w.drop_files) > 0 || strings.builder_len(w.drop_text) > 0 {
		pointer_drop(ui, w.drop_at, w.drop_files[:], strings.to_string(w.drop_text))
	}
	window_drop_reset(ui)
}

// Lets go of what a drop gathered.
@(private)
window_drop_reset :: proc(ui: ^UI) {
	w := &ui.window.os
	for f in w.drop_files do delete(f.name, ui.allocator)
	clear(&w.drop_files)
	strings.builder_reset(&w.drop_text)
	w.dropping = false
}

// SDL's mouse button numbers.
@(private)
sdl_button :: proc(b: u8) -> (Mouse_Button, bool) {
	switch b {
	case SDL.BUTTON_LEFT:   return .Left, true
	case SDL.BUTTON_RIGHT:  return .Right, true
	case SDL.BUTTON_MIDDLE: return .Middle, true
	case SDL.BUTTON_X1:     return .Back, true
	case SDL.BUTTON_X2:     return .Forward, true
	}
	return .Left, false
}

@(private)
sdl_mods :: proc(m: SDL.Keymod) -> Mods {
	mods: Mods
	if m & SDL.KMOD_CTRL != {} do mods += {.Ctrl}
	if m & SDL.KMOD_SHIFT != {} do mods += {.Shift}
	if m & SDL.KMOD_ALT != {} do mods += {.Alt}
	if m & SDL.KMOD_GUI != {} do mods += {.Super}
	return mods
}

@(private)
sdl_key :: proc(k: SDL.Keycode) -> Key {
	switch k {
	case SDL.K_A ..= SDL.K_Z: return Key(int(Key.A) + int(k - SDL.K_A))
	case SDL.K_0 ..= SDL.K_9: return Key(int(Key.Num_0) + int(k - SDL.K_0))
	case SDL.K_F1 ..= SDL.K_F12: return Key(int(Key.F1) + int(k - SDL.K_F1))
	case SDL.K_RETURN, SDL.K_KP_ENTER: return .Enter
	case SDL.K_ESCAPE:       return .Escape
	case SDL.K_BACKSPACE:    return .Backspace
	case SDL.K_TAB:          return .Tab
	case SDL.K_SPACE:        return .Space
	case SDL.K_DELETE:       return .Delete
	case SDL.K_INSERT:       return .Insert
	case SDL.K_HOME:         return .Home
	case SDL.K_END:          return .End
	case SDL.K_PAGEUP:       return .Page_Up
	case SDL.K_PAGEDOWN:     return .Page_Down
	case SDL.K_LEFT:         return .Left
	case SDL.K_RIGHT:        return .Right
	case SDL.K_UP:           return .Up
	case SDL.K_DOWN:         return .Down
	case SDL.K_MINUS:        return .Minus
	case SDL.K_EQUALS, SDL.K_PLUS: return .Equals // (a layout may have a key of its own for +)
	case SDL.K_COMMA:        return .Comma
	case SDL.K_PERIOD:       return .Period
	case SDL.K_SLASH:        return .Slash
	case SDL.K_SEMICOLON:    return .Semicolon
	case SDL.K_APOSTROPHE:   return .Quote
	case SDL.K_GRAVE:        return .Backquote
	case SDL.K_LEFTBRACKET:  return .Bracket_Left
	case SDL.K_RIGHTBRACKET: return .Bracket_Right
	case SDL.K_BACKSLASH:    return .Backslash
	case SDL.K_APPLICATION, SDL.K_MENU: return .Menu
	}
	return .None
}

// The character key press `e` types, 0 for none.
@(private)
sdl_char :: proc(e: ^SDL.Event) -> rune {
	k := SDL.GetKeyFromScancode(e.key.scancode, e.key.mod, false) // the layout's, Shift and AltGr applied
	if k & SDL.K_SCANCODE_MASK != 0 do k = e.key.key // (the number pad's digits)
	return rune(k) if k >= ' ' && k != SDL.K_DELETE && k <= 0x10FFFF else 0
}

// The letter or digit key at a physical place, named for a US keyboard.
@(private)
scancode_key :: proc(sc: SDL.Scancode) -> Key {
	switch n := int(sc); {
	case n >= int(SDL.Scancode.A) && n <= int(SDL.Scancode.Z):
		return Key(int(Key.A) + n - int(SDL.Scancode.A))
	case n >= int(SDL.Scancode._1) && n <= int(SDL.Scancode._9):
		return Key(int(Key.Num_0) + 1 + n - int(SDL.Scancode._1))
	case sc == ._0:
		return .Num_0
	}
	return .None
}

// The system clipboard's text, temp-allocated ("" when it has none).
@(private)
window_clipboard_get :: proc() -> string {
	p := SDL.GetClipboardText()
	if p == nil do return ""
	defer SDL.free(p)
	return strings.clone(string(cstring(rawptr(p))), context.temp_allocator)
}

@(private)
window_clipboard_set :: proc(text: string) {
	_ = SDL.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
}

when PRIMARY_SELECTION {
	@(private)
	window_primary_get :: proc() -> string {
		p := SDL.GetPrimarySelectionText()
		if p == nil do return ""
		defer SDL.free(p)
		return strings.clone(string(cstring(p)), context.temp_allocator)
	}

	@(private)
	window_primary_set :: proc(text: string) {
		_ = SDL.SetPrimarySelectionText(strings.clone_to_cstring(text, context.temp_allocator))
	}
}

@(private)
window_clipboard_html :: proc() -> string {
	when ODIN_OS == .Windows {
		return windows_html(window_clipboard_bytes("HTML Format")) // (SDL gives text and images only)
	} else {
		size: uint
		p := SDL.GetClipboardData("text/html", &size)
		if p == nil do return ""
		defer SDL.free(p)
		html := strings.trim_right_null(string(([^]byte)(p)[:size]))
		return strings.clone(html, context.temp_allocator)
	}
}

@(private)
window_clipboard_set_html :: proc(text, html: string) {
	when ODIN_OS == .Windows {
		window_clipboard_set(text)
		window_clipboard_add("HTML Format", windows_html_of(html))
	} else when ODIN_OS == .Darwin && !MOBILE {
		window_clipboard_set(text)
		window_clipboard_add_html(strings.concatenate({HTML_UTF8, html}, context.temp_allocator))
	} else when MOBILE {
		window_clipboard_set(text)
	} else {
		a := runtime.default_allocator()
		held := new(Clip_Html, a)
		held.text, held.html = strings.clone(text, a), strings.concatenate({HTML_UTF8, html}, a)
		give :: proc "c" (data: rawptr, type: cstring, size: ^uint) -> rawptr {
			h := (^Clip_Html)(data)
			if h == nil || type == nil do return nil
			s := h.html if type == "text/html" else h.text
			size^ = uint(len(s))
			return raw_data(s)
		}
		forget :: proc "c" (data: rawptr) {
			context = runtime.default_context()
			h := (^Clip_Html)(data)
			if h == nil do return
			delete(h.text)
			delete(h.html)
			free(h)
		}
		// (The text's names are those SDL gives it itself.)
		types := []cstring{"text/plain;charset=utf-8", "text/plain", "TEXT", "UTF8_STRING", "STRING", "text/html"}
		if !SDL.SetClipboardData(give, forget, held, raw_data(types), uint(len(types))) do window_clipboard_set(text)
	}
}

// Without it some programs read the HTML in the encoding of the system.
@(private = "file")
HTML_UTF8 :: `<meta charset="utf-8">`

// What SDL hands to who asks for it, until other data takes its place.
@(private = "file")
Clip_Html :: struct {
	text, html: string, // on the default allocator, as this
}

@(private)
window_clipboard_has_image :: proc() -> bool {
	return SDL.HasClipboardData("image/png") || SDL.HasClipboardData("image/bmp")
}

// The system clipboard's image as PNG: as it is there, or made from the BMP
// Windows has.
@(private)
window_clipboard_image :: proc(allocator: runtime.Allocator) -> (png: []byte, err: string) {
	for type in ([]cstring{"image/png", "image/bmp"}) {
		size: uint
		p := SDL.GetClipboardData(type, &size)
		if p == nil do continue
		defer SDL.free(p)
		data := ([^]byte)(p)[:size]
		if size == 0 do continue
		if type == "image/png" do return clone_slice(data, allocator), ""
		c, berr := decode_bmp(data, context.temp_allocator)
		if berr != "" do return nil, berr
		ok: bool
		if png, ok = raster.encode_png(&c, allocator); !ok do return nil, "the image on the clipboard cannot be written as PNG"
		return png, ""
	}
	return nil, NO_CLIPBOARD_IMAGE
}

// The image SDL hands to who asks for it, until other data takes its place.
@(private)
Clip_Image :: struct {
	png, bmp: []byte, // on the default allocator, as this
}

@(private)
window_clipboard_set_image :: proc(png: []byte, img: ^raster.Image) -> string {
	a := runtime.default_allocator()
	held := new(Clip_Image, a)
	held.png = clone_slice(png, a)
	types := []cstring{"image/png"}
	when ODIN_OS == .Windows {
		c := raster.Canvas{w = img.w, h = img.h, pixels = img.pixels[:img.w * img.h]}
		held.bmp = encode_bmp(&c, a)
		types = {"image/bmp", "image/png"}
	}
	give :: proc "c" (data: rawptr, type: cstring, size: ^uint) -> rawptr {
		h := (^Clip_Image)(data)
		if h == nil || type == nil do return nil
		bytes := h.bmp if type == "image/bmp" else h.png
		size^ = uint(len(bytes))
		return raw_data(bytes)
	}
	forget :: proc "c" (data: rawptr) {
		context = runtime.default_context()
		h := (^Clip_Image)(data)
		if h == nil do return
		delete(h.png)
		delete(h.bmp)
		free(h)
	}
	if !SDL.SetClipboardData(give, forget, held, raw_data(types), uint(len(types))) do return fmt.tprintf("the system did not take the image: %s", SDL.GetError())
	return ""
}

// Wakes `window_wait` from another thread (one that called `post`, or the
// window's watcher, which waits on the control socket and the accessibility
// bus; `data` is the UI). The event can fail to queue (SDL's queue is full):
// the watcher asks again until the main thread answers (`watcher_answer`),
// and what was posted is taken on the turns that empty the queue.
@(private)
window_wake :: proc "contextless" (data: rawptr) {
	ui := (^UI)(data)
	e: SDL.Event
	e.type = SDL.EventType(ui.window.os.wake_event)
	_ = SDL.PushEvent(&e)
}

// The window's top-left corner on the screen, logical px, where SDL knows it
// (not on Wayland): `ok` false otherwise.
@(private)
window_position :: proc(ui: ^UI) -> (pos: [2]f32, ok: bool) {
	if !is_window_open(ui) do return
	x, y: i32
	if !SDL.GetWindowPosition(ui.window.os.handle, &x, &y) do return
	return window_point(ui, f32(x), f32(y)), true
}

// Whether the window has the keyboard focus.
@(private)
window_focused :: proc(ui: ^UI) -> bool {
	return is_window_open(ui) && .INPUT_FOCUS in SDL.GetWindowFlags(ui.window.os.handle)
}

// Asks the system to bring the window to the front with the keyboard's focus.
@(private)
window_raise :: proc(ui: ^UI) {
	h := ui.window.os.handle
	if .MINIMIZED in SDL.GetWindowFlags(h) do SDL.RestoreWindow(h)
	SDL.RaiseWindow(h)
}

@(private)
window_set_title :: proc(ui: ^UI, title: string) {
	_ = SDL.SetWindowTitle(ui.window.os.handle, strings.clone_to_cstring(title, context.temp_allocator))
}

@(private)
window_minimize :: proc(ui: ^UI) {
	SDL.MinimizeWindow(ui.window.os.handle)
}

@(private)
window_set_maximized :: proc(ui: ^UI, on: bool) {
	window_asks(&ui.window.os.asked_maximized, ui.window.maximized, on)
	window_ask_maximized(ui, on)
}

@(private = "file")
window_ask_maximized :: proc(ui: ^UI, on: bool) {
	if on do SDL.MaximizeWindow(ui.window.os.handle)
	else do SDL.RestoreWindow(ui.window.os.handle)
}

@(private)
window_set_fullscreen :: proc(ui: ^UI, on: bool) {
	window_asks(&ui.window.os.asked_fullscreen, ui.window.fullscreen, on)
	_ = SDL.SetWindowFullscreen(ui.window.os.handle, on)
}

// A state the window was last asked for (fullscreen, maximized), with `at` set
// when the system had not answered the call before it, which asked for the
// opposite: on Wayland SDL then drops this one, so it is repeated as the
// answers come in (window_state_told).
@(private)
Asked_State :: struct {
	on: bool,
	at: time.Tick,
}

@(private = "file")
window_asks :: proc(a: ^Asked_State, now, on: bool) {
	if a.on == on do return // (said again: what is to be repeated still is)
	a.at = time.tick_now() if a.on != now else {}
	a.on = on
}

// The system told the state is `now`: whether to ask for `a.on` again. Not
// later than a second after the call: then the user did it.
@(private = "file")
window_state_told :: proc(a: ^Asked_State, now: bool) -> (again: bool) {
	return a.at != {} && a.on != now && time.tick_since(a.at) < time.Second
}

@(private)
window_set_hidden :: proc(ui: ^UI, hidden: bool) {
	h := ui.window.os.handle
	if hidden {
		SDL.HideWindow(h)
	} else {
		if _, at, known := window_normal(ui); known && !ui.window.fullscreen && !ui.window.maximized do _ = SDL.SetWindowPosition(h, i32(at.x), i32(at.y)) // (X11 would place it anew)
		SDL.ShowWindow(h)
		frame_watch_anew(ui)
	}
	ui.window.os.shown = true // (not by its next frame: window_shown)
}

// The window's icon from `img`, its pixels as they are.
@(private)
window_set_icon :: proc(ui: ^UI, img: ^raster.Image) {
	surface := image_surface(img, 1)
	if surface == nil do return
	_ = SDL.SetWindowIcon(ui.window.os.handle, surface) // (SDL copies it)
	SDL.DestroySurface(surface)
}

// The window's size and place when it is neither maximized nor fullscreen:
// now, or before it was.
@(private)
window_normal :: proc(ui: ^UI) -> (size: [2]f32, position: [2]int, positioned: bool) {
	n := ui.window.os.normal[0]
	return n.size, {int(n.position.x), int(n.position.y)}, SDL.GetCurrentVideoDriver() != "wayland"
}

// Keeps up with what the window manager did: fullscreen, maximized, and the
// size and place to come back to. Being maximized can be told after the size
// it brought (X11): the place noted just before is the one.
@(private)
window_sync_state :: proc(ui: ^UI) {
	w := &ui.window
	flags := SDL.GetWindowFlags(w.os.handle)
	large := flags & {.FULLSCREEN, .MAXIMIZED} != {}
	n := &w.os.normal
	if large {
		if !w.fullscreen && !w.maximized && n[1].size != {} && time.tick_since(n[0].since) < 300 * time.Millisecond do n[0] = n[1]
	} else if .MINIMIZED not_in flags && ui.size != {} {
		now := Normal_Place{size = ui.size, since = time.tick_now()}
		SDL.GetWindowPosition(w.os.handle, &now.position.x, &now.position.y)
		if now.size != n[0].size || now.position != n[0].position do n[0], n[1] = now, n[0]
	}
	window_state_changed(ui, .FULLSCREEN in flags, .MAXIMIZED in flags)
	if window_state_told(&w.os.asked_fullscreen, w.fullscreen) do _ = SDL.SetWindowFullscreen(w.os.handle, w.os.asked_fullscreen.on)
	if window_state_told(&w.os.asked_maximized, w.maximized) do window_ask_maximized(ui, w.os.asked_maximized.on)
}

// Whether a window whose top left corner is at `p` could be reached: its
// title bar's start is on a screen.
@(private)
position_on_screen :: proc(p: [2]int) -> bool {
	n: i32
	displays := SDL.GetDisplays(&n)
	if displays == nil do return false
	defer SDL.free(displays)
	for d in displays[:n] {
		r: SDL.Rect
		if !SDL.GetDisplayUsableBounds(d, &r) do continue
		if p.x + 60 >= int(r.x) && p.x + 60 < int(r.x + r.w) && p.y + 10 >= int(r.y) && p.y + 10 < int(r.y + r.h) do return true
	}
	return false
}

// SDL asks, for a point in the window, whether the platform should treat it as
// a window edge (resize) or the bar (move). Runs on the main thread while SDL
// handles events.
@(private)
window_hit_test :: proc "c" (win: ^SDL.Window, area: ^SDL.Point, data: rawptr) -> SDL.HitTestResult {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // hit tests allocate; nobody frees this turn's temp memory but us
	ui := (^UI)(data)
	p := window_point(ui, f32(area.x), f32(area.y))
	if SDL.GetWindowFlags(win) & {.MAXIMIZED, .FULLSCREEN} == {} && !ui.config.fixed_size {
		e := f32(RESIZE_EDGE)
		left, right := p.x < e, p.x >= ui.size.x - e
		top, bottom := p.y < e, p.y >= ui.size.y - e
		switch {
		case top && left:     return .RESIZE_TOPLEFT
		case top && right:    return .RESIZE_TOPRIGHT
		case bottom && left:  return .RESIZE_BOTTOMLEFT
		case bottom && right: return .RESIZE_BOTTOMRIGHT
		case top:             return .RESIZE_TOP
		case bottom:          return .RESIZE_BOTTOM
		case left:            return .RESIZE_LEFT
		case right:           return .RESIZE_RIGHT
		}
	}
	return .DRAGGABLE if moves_window_at(ui, p) else .NORMAL
}
