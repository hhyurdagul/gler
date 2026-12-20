package music

import "core:sync"

// What the audio output renders, on every platform: the current track
// (synth.odin) sample by sample, with the pause, resume, seek and track-change
// fades and the volume. The desktop calls `renderer_fill` from miniaudio's
// callback thread (audio.odin), the browser from a Web Audio node's callback
// (audio_web.odin, through skald.js). The app owns the position (the UI clock);
// the renderer follows it. Everything the app tells it goes through atomics,
// and `renderer_fill` never allocates or locks.

SAMPLE_RATE :: 48_000
FADE_SILENT :: 0.0005 // below this a fade counts as silent

Renderer :: struct {
	// Written by the app (a seqlock): `gen` is odd while renderer_load
	// writes the rest and even when they agree; the callback reloads when
	// it differs from what it saw, and only from an even, unchanged `gen`.
	seed:       u64,
	secs:       i64,
	seek:       i64, // frame to continue from
	gen:        u64,
	playing:    b32,
	volume:     u32, // f32 bits, 0..1 (mute included)

	// Written by the callback.
	frame:      i64, // where it is now
	callbacks:  u64,
	frames_out: u64,
	audible:    u64, // frames that were not silent

	// The callback's own.
	seen_gen:   u64,
	song:       Song,
	pos:        i64,
	fade:       f32, // 0..1: pause, resume, seeks and track changes ramp to avoid clicks
	gain:       f32, // follows `volume` smoothly
}

// Loads a track (or seeks in the current one) at `pos_ms`. `running`: the
// callback runs; one that rests keeps its last frame, so where it will
// continue is what a resume must see, not the position it rested at.
renderer_load :: proc "contextless" (r: ^Renderer, seed: u64, secs: int, pos_ms: i64, running: bool) {
	seek := pos_ms * SAMPLE_RATE / 1000
	sync.atomic_add(&r.gen, 1) // odd: being written
	sync.atomic_store(&r.seed, seed)
	sync.atomic_store(&r.secs, i64(secs))
	sync.atomic_store(&r.seek, seek)
	sync.atomic_add(&r.gen, 1)
	if !running do sync.atomic_store(&r.frame, seek)
}

renderer_set_playing :: proc "contextless" (r: ^Renderer, on: bool) {
	sync.atomic_store(&r.playing, b32(on))
}

renderer_playing :: proc "contextless" (r: ^Renderer) -> bool {
	return bool(sync.atomic_load(&r.playing))
}

renderer_set_volume :: proc "contextless" (r: ^Renderer, v: f32) {
	sync.atomic_store(&r.volume, transmute(u32)v)
}

// Where the renderer is, in ms.
renderer_position_ms :: proc "contextless" (r: ^Renderer) -> i64 {
	return sync.atomic_load(&r.frame) * 1000 / SAMPLE_RATE
}

// Renders `frame_count` stereo frames, interleaved, into `out`.
renderer_fill :: proc "contextless" (a: ^Renderer, out: [^]f32, frame_count: int) {
	playing := bool(sync.atomic_load(&a.playing))
	volume := transmute(f32)sync.atomic_load(&a.volume)
	audible: u64
	for i in 0 ..< frame_count {
		// A new position, track or seek waits until the old one has faded out
		// (it keeps playing meanwhile), so the switch never cuts the signal.
		pending := sync.atomic_load(&a.gen) != a.seen_gen
		if pending && a.fade <= FADE_SILENT {
			// Seqlock read: an odd `gen`, or one that moved meanwhile, means
			// renderer_load is mid-write; try again on the next frame.
			g := sync.atomic_load(&a.gen)
			seed := sync.atomic_load(&a.seed)
			secs := sync.atomic_load(&a.secs)
			seek := sync.atomic_load(&a.seek)
			if g & 1 == 0 && g == sync.atomic_load(&a.gen) {
				a.seen_gen = g
				if seed != a.song.seed || secs != a.song.frames / SAMPLE_RATE do song_init(&a.song, seed, secs, SAMPLE_RATE)
				a.pos = seek
				a.fade = 0
				pending = false
			}
		}
		target: f32 = 1 if playing && !pending else 0
		a.fade += (target - a.fade) * 0.002 // ~10 ms
		a.gain += (volume - a.gain) * 0.001
		l, r: f32
		if (playing && !pending) || a.fade > FADE_SILENT {
			l, r = song_sample(&a.song, a.pos)
			a.pos += 1
		}
		g := a.fade * a.gain * a.gain // a perceptual curve
		out[2 * i] = l * g
		out[2 * i + 1] = r * g
		if abs(l * g) > 1e-4 do audible += 1
	}
	sync.atomic_store(&a.frame, a.pos)
	sync.atomic_add(&a.callbacks, 1)
	sync.atomic_add(&a.frames_out, u64(frame_count))
	sync.atomic_add(&a.audible, audible)
}
