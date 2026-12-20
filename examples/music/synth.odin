package music

import "core:math"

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
