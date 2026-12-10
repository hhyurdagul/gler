#+build js
package music

// The browser build has no miniaudio: the player runs silently, its
// progress driven by the UI clock as on the desktop.

audio_open :: proc() -> bool {return false}
audio_close :: proc() {}
audio_load :: proc(seed: u64, secs: int, pos_ms: i64) {}
audio_set_playing :: proc(on: bool) {}
audio_set_volume :: proc(v: f32) {}
audio_position_ms :: proc() -> (i64, bool) {return 0, false}
