#+build !js
package music

import "core:fmt"
import "core:sync"
import ma "vendor:miniaudio"

// Real audio on the desktop: a miniaudio playback device whose callback
// synthesizes the current track sample by sample (synth.odin). The app owns
// the position (the UI clock); the callback follows it. Everything the app
// tells the callback goes through atomics, and the callback never allocates
// or locks. The device opens at the first play, not at start (opening it
// takes 10-25 ms the window would wait for), and rests while the player is
// paused, so a paused player keeps neither a thread nor the sound server
// awake. Without a device (headless, CI, no sound server) the app plays
// silently: only `audio.running` differs.

Audio :: struct {
	device:   ma.device,
	wanted:   bool, // real sound was asked for (audio_enable) and no open failed
	open:     bool,
	running:  bool, // the device is started (its callback runs)
	renderer: Renderer, // what the callback plays (render.odin)
}

audio: Audio

// Asks for real sound: the first play opens the default playback device.
audio_enable :: proc() {
	audio.wanted = true
}

// Opens and starts the default playback device. Returns false (and the app
// stays silent) when there is none.
@(private = "file")
audio_open :: proc() -> bool {
	cfg := ma.device_config_init(.playback)
	cfg.playback.format = .f32
	cfg.playback.channels = 2
	cfg.sampleRate = SAMPLE_RATE
	cfg.dataCallback = audio_callback
	if r := ma.device_init(nil, &cfg, &audio.device); r != .SUCCESS {
		fmt.eprintfln("music: no audio device (%v), playing silently", r)
		return false
	}
	if r := ma.device_start(&audio.device); r != .SUCCESS {
		fmt.eprintfln("music: cannot start the audio device (%v), playing silently", r)
		ma.device_uninit(&audio.device)
		return false
	}
	name: [256]u8
	ma.device_get_name(&audio.device, .playback, raw_data(name[:]), len(name), nil)
	fmt.eprintfln("music: audio on %s (%s, %d Hz)", cstring(raw_data(name[:])), ma.get_backend_name(audio.device.pContext.backend), audio.device.sampleRate)
	audio.open = true
	audio.running = true
	return true
}

audio_close :: proc() {
	if !audio.open do return
	ma.device_uninit(&audio.device)
	audio.open = false
	audio.running = false
	fmt.eprintfln("music: audio closed after %d callbacks, %.1f s rendered, %.1f s of it audible",
		sync.atomic_load(&audio.renderer.callbacks), f64(sync.atomic_load(&audio.renderer.frames_out)) / SAMPLE_RATE,
		f64(sync.atomic_load(&audio.renderer.audible)) / SAMPLE_RATE)
}

// Loads a track (or seeks in the current one) at `pos_ms`.
audio_load :: proc(seed: u64, secs: int, pos_ms: i64) {
	renderer_load(&audio.renderer, seed, secs, pos_ms, audio.running)
}

// Playing starts the device when it is not running: opened at the first
// play, started again after a rest. A device that cannot be opened is not
// tried again.
audio_set_playing :: proc(on: bool) {
	renderer_set_playing(&audio.renderer, on)
	if !on || !audio.wanted || audio.running do return
	if !audio.open {
		audio.wanted = audio_open()
	} else if r := ma.device_start(&audio.device); r == .SUCCESS {
		audio.running = true
	} else {
		fmt.eprintfln("music: cannot start the audio device (%v), playing silently", r)
	}
}

// Whether the device's callback runs (the app then lets it rest some time
// after a pause: audio_rest).
audio_running :: proc() -> bool {
	return audio.running
}

// Stops the device while nothing plays; the next play starts it again. Call
// it once a pause has faded out (the callback ramps to silence first).
audio_rest :: proc() {
	if !audio.running || renderer_playing(&audio.renderer) do return
	ma.device_stop(&audio.device)
	audio.running = false
}

audio_set_volume :: proc(v: f32) {
	renderer_set_volume(&audio.renderer, v)
}

// Where the callback is, in ms; false when no device runs.
audio_position_ms :: proc() -> (i64, bool) {
	if !audio.running do return 0, false
	return renderer_position_ms(&audio.renderer), true
}

@(private = "file")
audio_callback :: proc "c" (device: ^ma.device, output, input: rawptr, frame_count: u32) {
	renderer_fill(&audio.renderer, ([^]f32)(output), int(frame_count))
}
