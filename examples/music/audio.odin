#+build !js
package music

import "core:fmt"
import "core:math"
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

SAMPLE_RATE :: 48_000
FADE_SILENT :: 0.0005 // below this a fade counts as silent

Audio :: struct {
	device:     ma.device,
	wanted:     bool, // real sound was asked for (audio_enable) and no open failed
	open:       bool,
	running:    bool, // the device is started (its callback runs)

	// Written by the app (a seqlock): `gen` is odd while audio_load writes
	// the rest and even when they agree; the callback reloads when it
	// differs from what it saw, and only from an even, unchanged `gen`.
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
		sync.atomic_load(&audio.callbacks), f64(sync.atomic_load(&audio.frames_out)) / SAMPLE_RATE,
		f64(sync.atomic_load(&audio.audible)) / SAMPLE_RATE)
}

// Loads a track (or seeks in the current one) at `pos_ms`.
audio_load :: proc(seed: u64, secs: int, pos_ms: i64) {
	seek := pos_ms * SAMPLE_RATE / 1000
	sync.atomic_add(&audio.gen, 1) // odd: being written
	sync.atomic_store(&audio.seed, seed)
	sync.atomic_store(&audio.secs, i64(secs))
	sync.atomic_store(&audio.seek, seek)
	sync.atomic_add(&audio.gen, 1)
	// A device at rest keeps its last frame: where the callback will
	// continue is what a resume must see, not the position it rested at.
	if !audio.running do sync.atomic_store(&audio.frame, seek)
}

// Playing starts the device when it is not running: opened at the first
// play, started again after a rest. A device that cannot be opened is not
// tried again.
audio_set_playing :: proc(on: bool) {
	sync.atomic_store(&audio.playing, b32(on))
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
	if !audio.running || sync.atomic_load(&audio.playing) do return
	ma.device_stop(&audio.device)
	audio.running = false
}

audio_set_volume :: proc(v: f32) {
	sync.atomic_store(&audio.volume, transmute(u32)v)
}

// Where the callback is, in ms; false when no device runs.
audio_position_ms :: proc() -> (i64, bool) {
	if !audio.running do return 0, false
	return sync.atomic_load(&audio.frame) * 1000 / SAMPLE_RATE, true
}

@(private = "file")
audio_callback :: proc "c" (device: ^ma.device, output, input: rawptr, frame_count: u32) {
	a := &audio
	playing := bool(sync.atomic_load(&a.playing))
	volume := transmute(f32)sync.atomic_load(&a.volume)
	out := ([^]f32)(output)
	audible: u64
	for i in 0 ..< int(frame_count) {
		// A new position, track or seek waits until the old one has faded out
		// (it keeps playing meanwhile), so the switch never cuts the signal.
		pending := sync.atomic_load(&a.gen) != a.seen_gen
		if pending && a.fade <= FADE_SILENT {
			// Seqlock read: an odd `gen`, or one that moved meanwhile, means
			// audio_load is mid-write; try again on the next frame.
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

// The synthesizer: a deterministic song per seed, computed from the frame
// index alone (so seeking costs nothing): a four-chord progression as a soft
// pad, a plucked triangle bass, a sine-ish lead melody in two phrases, and a
// light kick and hat. Everything is plain math; no state but the Song.

Song :: struct {
	seed:     u64,
	frames:   i64, // length
	rate:     f64,
	beat:     f64, // seconds per beat
	root:     int, // MIDI note of the key's tonic, in octave 3
	scale:    [7]int,
	prog:     [4]int, // scale degrees
	lead:     [2][16]i8, // eighth notes: -1 rest, -2 hold, 0..5 chord tones, 6..11 the step above tone v-6
	kick:     bool,
	bass_alt: bool, // bass also on the "and" of beat 2
}

@(private = "file")
MAJOR := [7]int{0, 2, 4, 5, 7, 9, 11}
@(private = "file")
MINOR := [7]int{0, 2, 3, 5, 7, 8, 10}
@(private = "file")
MAJOR_PROGS := [4][4]int{{0, 4, 5, 3}, {0, 5, 3, 4}, {0, 3, 4, 3}, {5, 3, 0, 4}}
@(private = "file")
MINOR_PROGS := [4][4]int{{0, 5, 2, 6}, {0, 3, 4, 0}, {0, 6, 5, 6}, {0, 5, 3, 4}}

song_init :: proc "contextless" (s: ^Song, seed: u64, secs: i64, rate: f64) {
	h := seed
	next :: proc "contextless" (h: ^u64) -> u64 {
		h^ += 0x9E3779B97F4A7C15
		return mix64(h^)
	}
	s^ = Song {
		seed   = seed,
		frames = secs * i64(rate),
		rate   = rate,
	}
	s.beat = 60.0 / f64(78 + next(&h) % 50)
	s.root = 48 + int(next(&h) % 12)
	minor := next(&h) % 2 == 0
	s.scale = MINOR if minor else MAJOR
	s.prog = (MINOR_PROGS if minor else MAJOR_PROGS)[next(&h) % 4]
	s.kick = 60 / s.beat > 92
	s.bass_alt = next(&h) % 2 == 0
	for &phrase in s.lead {
		v := int(next(&h) % 3) + 1
		for k in 0 ..< 16 {
			r := next(&h) % 100
			switch {
			case k % 8 == 7 && r < 60, r < 18:
				phrase[k] = -1
			case k % 2 == 1 && r < 45:
				phrase[k] = -2
			case:
				v = clamp(v + int(next(&h) % 5) - 2, 0, 5)
				phrase[k] = i8(v + 6) if k % 2 == 1 && r > 85 && v < 5 else i8(v)
			}
		}
		phrase[0] = 0 if phrase[0] < 0 else phrase[0] // phrases start on a note
	}
}

@(private = "file")
TAU :: 2 * math.PI

@(private = "file")
midi_hz_exact :: proc "contextless" (m: int) -> f64 {
	return 440 * math.pow(2, f64(m - 69) / 12)
}

// The pitches the song uses, computed once: no pow on the audio thread.
@(private = "file")
HZ: [128]f64

@(init, private = "file")
init_hz :: proc "contextless" () {
	for m in 0 ..< len(HZ) do HZ[m] = midi_hz_exact(m)
}

@(private = "file")
midi_hz :: proc "contextless" (m: int) -> f64 {
	return HZ[m] if uint(m) < len(HZ) else midi_hz_exact(m)
}

// MIDI note of scale degree `d` (any integer) in octave `octave` of the key.
@(private = "file")
degree_note :: proc "contextless" (s: ^Song, d: int, octave: int) -> int {
	o := d / 7 if d >= 0 else (d - 6) / 7
	return s.root + (octave - 3 + o) * 12 + s.scale[d - o * 7]
}

@(private = "file")
noise :: proc "contextless" (frame: i64) -> f64 {
	return f64(mix64(u64(frame)) >> 11) / f64(u64(1) << 52) - 1
}

song_sample :: proc "contextless" (s: ^Song, frame: i64) -> (l, r: f32) {
	if s.frames == 0 || frame >= s.frames do return 0, 0
	t := f64(frame) / s.rate
	b := t / s.beat
	bar := int(b / 4)
	chord := s.prog[bar % 4]
	in_bar := b - f64(bar * 4)
	intro := bar < 2
	breakdown := bar % 16 == 14 || bar % 16 == 15

	// Pad: the chord's three tones, swelling in and out with each bar.
	pad_env := math.smoothstep(0.0, 0.6, in_bar) * math.smoothstep(4.0, 3.6, in_bar)
	pad_l, pad_r: f64
	for v in 0 ..< 3 {
		f := midi_hz(degree_note(s, chord + 2 * v, 4))
		pad_l += math.sin(TAU * f * 0.998 * t) + 0.2 * math.sin(TAU * f * 2 * t)
		pad_r += math.sin(TAU * f * 1.002 * t) + 0.2 * math.sin(TAU * f * 2 * t)
	}
	pad_l *= 0.040 * pad_env
	pad_r *= 0.040 * pad_env

	// Bass: the chord's root, plucked on each beat (and the "and" of 2).
	beat_pos := in_bar - math.floor(in_bar)
	bass_tau := beat_pos * s.beat
	if s.bass_alt && in_bar >= 1.5 && in_bar < 2 do bass_tau = (in_bar - 1.5) * s.beat
	bf := midi_hz(degree_note(s, chord, 2))
	bass := 2 / math.PI * math.asin(math.sin(TAU * bf * bass_tau))
	bass *= 0.16 * math.exp(-bass_tau / (0.7 * s.beat)) * math.min(1.0, bass_tau / 0.006)

	// Kick on 1 and 3, hat on the off-beats.
	drums: f64
	if !intro && !breakdown {
		if s.kick && (int(in_bar) == 0 || int(in_bar) == 2) {
			k := beat_pos * s.beat
			phase := TAU * (45 * k + 75 * 0.03 * (1 - math.exp(-k / 0.03)))
			drums += 0.30 * math.sin(phase) * math.exp(-k / 0.13) * math.min(1.0, k / 0.002)
		}
		half := in_bar * 2
		if int(half) % 2 == 1 {
			k := (half - math.floor(half)) * s.beat / 2
			drums += 0.05 * (noise(frame) - noise(frame - 1)) * math.exp(-k / 0.018)
		}
	}

	// Lead: eighth notes from the song's two phrases (A A B A).
	lead: f64
	if !intro {
		step := int(b * 2)
		phrase := 1 if (step / 16) % 4 == 2 else 0
		k := step % 16
		onset := k
		for onset > 0 && s.lead[phrase][onset] == -2 do onset -= 1
		v := int(s.lead[phrase][onset])
		if v >= 0 {
			end := k + 1
			for end < 16 && s.lead[phrase][end] == -2 do end += 1
			tau := (b * 2 - f64(step - (k - onset))) * s.beat / 2
			dur := f64(end - onset) * s.beat / 2
			d := chord + 2 * (v % 6 % 3) + 7 * (v % 6 / 3) + (1 if v >= 6 else 0)
			// The chord of the onset's bar, so a held note keeps its pitch.
			f := midi_hz(degree_note(s, d, 5))
			env := math.min(1.0, tau / 0.01) * (0.35 + 0.65 * math.exp(-tau / (0.3 * s.beat))) * math.clamp((dur - tau) / 0.04, 0, 1)
			p := TAU * f * tau + 0.12 * math.sin(TAU * 5.5 * tau)
			lead = 0.10 * env * (math.sin(p) + 0.25 * env * math.sin(2 * p))
		}
	}

	// Mix, fade the song in and out, and keep it below clipping.
	fade := math.min(1.0, t / 0.8) * math.min(1.0, (f64(s.frames) / s.rate - t) / 2.5)
	ml := (pad_l + bass + drums * 0.9 + lead * 0.95) * fade
	mr := (pad_r + bass + drums * 1.1 + lead * 1.05) * fade
	return f32(ml / (1 + abs(ml) * 0.5)), f32(mr / (1 + abs(mr) * 0.5))
}
