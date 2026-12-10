package music

import "core:fmt"
import "core:strings"

// The catalog: albums, their tracks and a few playlists, generated from a
// fixed seed so every run (and every smoke screenshot) shows the same music.

TRACK_COUNT :: 2000
HOME_ALBUMS :: 24
PALETTES :: 12 // cover classes p0..p11 in music.css
ARTS :: 6      // cover pattern classes a0..a5

Album :: struct {
	title:   string,
	artist:  string,
	year:    int,
	palette: int,
	art:     int,
	first:   int, // its tracks are tracks[first:first+count]
	count:   int,
	secs:    int, // total length
	key:     string, // lowercase "title artist", for search
}

Track :: struct {
	title: string,
	album: int,
	secs:  int,
	seed:  u64, // what the synthesizer plays
	key:   string, // lowercase "title artist album", for search
}

Playlist :: struct {
	title:   string,
	blurb:   string,
	palette: int,
	art:     int,
	tracks:  []int,
	secs:    int,
}

Catalog :: struct {
	albums:    [dynamic]Album,
	tracks:    [dynamic]Track,
	playlists: [dynamic]Playlist,
}

catalog: Catalog

ADJECTIVES := []string {
	"Neon", "Velvet", "Silver", "Golden", "Midnight", "Electric", "Hollow", "Crimson",
	"Paper", "Glass", "Quiet", "Wild", "Distant", "Burning", "Frozen", "Endless",
	"Broken", "Secret", "Lunar", "Solar", "Amber", "Violet", "Static", "Gentle",
	"Restless", "Sunken", "Northern", "Faded", "Bright", "Slow", "Tidal", "Hidden",
}

NOUNS := []string {
	"Horizon", "Echo", "River", "Garden", "Signal", "Harbor", "Mirror", "Ocean",
	"Satellite", "Highway", "Forest", "Window", "Summer", "Winter", "Machine", "Dream",
	"Lights", "Coast", "Desert", "Skyline", "Fever", "Season", "Orbit", "Avenue",
	"Island", "Cathedral", "Static", "Thunder", "Paradise", "Shadow", "Canyon", "Night",
}

VERBS := []string {
	"Falling", "Running", "Dancing", "Waiting", "Drifting", "Calling", "Chasing", "Fading",
	"Breathing", "Burning", "Floating", "Holding", "Leaving", "Sleeping", "Turning", "Walking",
}

FIRST_NAMES := []string {
	"Mira", "Jonas", "Ada", "Theo", "Lena", "Cass", "Noor", "Elio", "Saga", "Ravi",
	"Iris", "Felix", "Juno", "Marlo", "Nadia", "Otto", "Wren", "Kai", "Lior", "Esme",
}

LAST_NAMES := []string {
	"Solen", "Hart", "Vale", "Moreau", "Lindqvist", "Okafor", "Reyes", "Nakamura",
	"Brandt", "Castell", "Whitlock", "Ardent", "Sorensen", "Quill", "Delacroix", "Navarro",
}

BAND_NOUNS := []string {
	"Arcade", "Collective", "Brothers", "Parade", "Machines", "Orchestra", "Society",
	"Club", "Kids", "Engines", "Ghosts", "Satellites", "Tigers", "Lanterns",
}

PLAYLIST_NAMES := [][2]string {
	{"Liked Songs", "Everything you loved, in one place"},
	{"Late Night Drive", "Neon synths for empty highways"},
	{"Focus Flow", "Steady grooves to keep you in the zone"},
	{"Sunday Morning", "Soft chords and slow coffee"},
	{"Synthwave Essentials", "Retro-futurist anthems"},
	{"Deep Work", "Long, calm and unobtrusive"},
}

// splitmix64: small, fast, good enough for names and melodies.
Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.state += 0x9E3779B97F4A7C15
	return mix64(r.state)
}

mix64 :: proc "contextless" (x: u64) -> u64 {
	z := x
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

// A number in [lo, hi).
rng_range :: proc(r: ^Rng, lo, hi: int) -> int {
	return lo + int(rng_next(r) % u64(hi - lo))
}

rng_pick :: proc(r: ^Rng, list: []string) -> string {
	return list[rng_next(r) % u64(len(list))]
}

make_artist :: proc(r: ^Rng) -> string {
	switch rng_range(r, 0, 4) {
	case 0, 1:
		return fmt.aprintf("%s %s", rng_pick(r, FIRST_NAMES), rng_pick(r, LAST_NAMES))
	case 2:
		return fmt.aprintf("The %s %s", rng_pick(r, ADJECTIVES), rng_pick(r, BAND_NOUNS))
	}
	return fmt.aprintf("%s %s", rng_pick(r, NOUNS), rng_pick(r, BAND_NOUNS))
}

make_title :: proc(r: ^Rng) -> string {
	switch rng_range(r, 0, 6) {
	case 0, 1:
		return fmt.aprintf("%s %s", rng_pick(r, ADJECTIVES), rng_pick(r, NOUNS))
	case 2:
		return fmt.aprintf("%s of the %s", rng_pick(r, NOUNS), rng_pick(r, NOUNS))
	case 3:
		return fmt.aprintf("%s %s", rng_pick(r, VERBS), rng_pick(r, NOUNS))
	case 4:
		return fmt.aprintf("%s", rng_pick(r, NOUNS))
	}
	return fmt.aprintf("%s %s %s", rng_pick(r, ADJECTIVES), rng_pick(r, NOUNS), rng_pick(r, []string{"Pt. II", "(Reprise)", "Blues", "Song", "Theme"}))
}

make_catalog :: proc() {
	r := Rng{state = 0x5CA1D}
	artists: [48]string
	for &a in artists do a = make_artist(&r)

	for len(catalog.tracks) < TRACK_COUNT {
		album := Album {
			title   = make_title(&r),
			artist  = artists[rng_range(&r, 0, len(artists))],
			year    = rng_range(&r, 1972, 2027),
			palette = len(catalog.albums) % PALETTES,
			art     = rng_range(&r, 0, ARTS),
			first   = len(catalog.tracks),
			count   = min(rng_range(&r, 6, 15), TRACK_COUNT - len(catalog.tracks)),
		}
		album.key = strings.to_lower(fmt.tprintf("%s %s", album.title, album.artist))
		for _ in 0 ..< album.count {
			t := Track {
				title = make_title(&r),
				album = len(catalog.albums),
				secs  = rng_range(&r, 150, 331),
				seed  = rng_next(&r),
			}
			t.key = strings.to_lower(fmt.tprintf("%s %s %s", t.title, album.artist, album.title))
			album.secs += t.secs
			append(&catalog.tracks, t)
		}
		append(&catalog.albums, album)
	}

	for names, i in PLAYLIST_NAMES {
		n := rng_range(&r, 18, 41)
		p := Playlist {
			title   = names[0],
			blurb   = names[1],
			palette = (i * 5 + 3) % PALETTES,
			art     = i % ARTS,
			tracks  = make([]int, n),
		}
		for &t in p.tracks {
			t = rng_range(&r, 0, TRACK_COUNT)
			p.secs += catalog.tracks[t].secs
		}
		append(&catalog.playlists, p)
	}
}

// "3:07"
clock_text :: proc(secs: int) -> string {
	s := max(secs, 0)
	return fmt.tprintf("%d:%02d", s / 60, s % 60)
}

// "42 min", "1 hr 52 min"
length_text :: proc(secs: int) -> string {
	mins := (secs + 30) / 60
	if mins < 60 do return fmt.tprintf("%d min", mins)
	return fmt.tprintf("%d hr %d min", mins / 60, mins % 60)
}

songs_text :: proc(n: int) -> string {
	return fmt.tprintf("%d song%s", n, "" if n == 1 else "s")
}
