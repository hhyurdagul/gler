#+build js
package music

// Sound in the browser: the same synthesizer as the desktop (render.odin),
// played through a Web Audio node that skald.js keeps (its "Audio output"
// section). The node's callback calls `skald_audio_fill`, which renders the
// frames it needs into a buffer of this module's memory, synchronously and
// with the state the app sets here, as miniaudio's callback does on the
// desktop. Browsers start audio only after a user gesture: the context is
// made at the first press or key after the first play, and until then the
// player runs silently, its progress driven by the UI clock. A paused
// player suspends the context after the fade, so it keeps no audio thread
// awake.

foreign import skald_js "skald"

@(default_calling_convention = "contextless")
foreign skald_js {
	// Sound is wanted at `rate` Hz (the context is made and started once the
	// page has had a gesture); false when the browser cannot give it.
	skald_audio_play :: proc(rate: i32) -> bool ---
	// Sound is not wanted for now: the context stops.
	skald_audio_suspend :: proc() ---
	// Whether the context runs (its callbacks come).
	skald_audio_running :: proc() -> bool ---
	// Takes the audio graph down; a later play makes a new one.
	skald_audio_close :: proc() ---
}

Audio :: struct {
	wanted:   bool, // real sound was asked for (audio_enable) and the browser can give it
	renderer: Renderer,
}

audio: Audio

// The most frames one callback renders (skald.js asks for 4096).
AUDIO_FRAMES :: 4096

@(private = "file")
audio_buffer: [AUDIO_FRAMES * 2]f32

// The node's callback (skald.js): `frames` rendered stereo frames,
// interleaved, at the returned address.
@(export)
skald_audio_fill :: proc "c" (frames: i32) -> [^]f32 {
	renderer_fill(&audio.renderer, raw_data(audio_buffer[:]), clamp(int(frames), 0, AUDIO_FRAMES))
	return raw_data(audio_buffer[:])
}

// Asks for real sound: the first play starts the context.
audio_enable :: proc() {
	audio.wanted = true
}

audio_close :: proc() {
	skald_audio_close()
}

// Loads a track (or seeks in the current one) at `pos_ms`.
audio_load :: proc(seed: u64, secs: int, pos_ms: i64) {
	renderer_load(&audio.renderer, seed, secs, pos_ms, skald_audio_running())
}

// Playing starts (or resumes) the context. A browser without Web Audio is
// not asked again.
audio_set_playing :: proc(on: bool) {
	renderer_set_playing(&audio.renderer, on)
	if on && audio.wanted do audio.wanted = skald_audio_play(SAMPLE_RATE)
}

// Whether the context's callbacks run (the app then lets it rest some time
// after a pause: audio_rest).
audio_running :: proc() -> bool {
	return skald_audio_running()
}

// Stops the context while nothing plays; the next play starts it again. Call
// it once a pause has faded out (the callback ramps to silence first).
audio_rest :: proc() {
	if !skald_audio_running() || renderer_playing(&audio.renderer) do return
	skald_audio_suspend()
}

audio_set_volume :: proc(v: f32) {
	renderer_set_volume(&audio.renderer, v)
}

// Where the callback is, in ms; false when the context does not run.
audio_position_ms :: proc() -> (i64, bool) {
	if !skald_audio_running() do return 0, false
	return renderer_position_ms(&audio.renderer), true
}
