package music

import "core:fmt"
import "core:slice"
import "core:strings"
import sk "../../skald"

// A music player in the spirit of Spotify and Apple Music, made of Skald
// widgets and CSS only: a sidebar, a home page with an album grid, album and
// playlist pages, a 2000-track library in a virtual list, live search, and a
// now-playing bar. Covers are CSS gradients and icons are clip-paths. Each
// track is synthesized from its seed (synth.odin) and really plays: through
// miniaudio on the desktop (audio.odin), Web Audio in the browser
// (audio_web.odin). The position comes from the UI clock (a 250 ms timer), so command
// runs that `clock step` are deterministic.

STYLE :: #load("music.css", string)

// What a click reports. Messages that stand for many nodes (every card, row
// or tile) carry an index as `ev.action.data`, noted per message.
Msg :: enum {
	Tick,          // the progress timer
	Audio_Rest,    // a pause has faded out: the audio device may stop
	Nav_Home,
	Nav_Library,
	Nav_Search,
	Open_Playlist, // a sidebar playlist or a home quick pick (#playlist-N, #quick-N): data is N
	Open_Album,    // an album card (#album-N, #found-N): data is N
	Play_Album,    // the play button on a card's cover: data is the album
	Play_View,     // the big Play button of an album or playlist page
	Play_Row,      // a track row of the album or playlist page (#row-K; its data is K)
	Play_Result,   // a track row of the search results (#result-T): data is its position in the list
	Play_Library,  // a library row: data is its track (the row's index)
	Browse_Tag,    // a search category tile (#tag-K): data is K
	Show_Playing,  // the cover and title in the player: open its album
	Toggle_Play,
	Prev,
	Next,
	Shuffle,
	Repeat,
	Mute,
}

Page :: enum {
	Home,
	Library,
	Search,
	View, // an album or a playlist
}

Repeat_Mode :: enum {
	Off,
	All,
	One,
}

TAGS := []string{"Night", "Neon", "Ocean", "Summer", "Echo", "Golden", "River", "Static"}

REPEAT_LABELS := [Repeat_Mode]string{.Off = "Repeat", .All = "Repeat: all", .One = "Repeat: one"}

SEEK_STEP_MS :: 5000
TICK_MS :: 250
AUDIO_REST_MS :: 500 // from a pause to stopping the audio device (the fade is shorter)

// Actions that Space does not trigger: a focused track row, card or nav item
// hears Space as play/pause, as in desktop players (Enter still opens or
// plays it). The player's own buttons keep Space.
SPACE_PLAYS :: bit_set[Msg]{.Nav_Home, .Nav_Library, .Nav_Search, .Open_Playlist, .Open_Album, .Play_Row, .Play_Result, .Play_Library, .Browse_Tag, .Show_Playing}

App :: struct {
	ui:          ^sk.UI,
	view_list:   int, // the playlist the view page shows, -1 for an album
	view_tracks: [dynamic]int, // its rows' tracks, in order
	found:       [dynamic]int, // the tracks the search results list, in order

	// Playback. The queue is what Next walks through, in `order` (shuffled
	// or not); `qpos` indexes `order`.
	queue:       [dynamic]int,
	order:       [dynamic]int,
	qpos:        int,
	track:       int,
	playing:     bool,
	pos_ms:      i64, // position at `anchor` (clock ms) while playing, else the position
	anchor:      i64,
	timer:       sk.Timer,
	rest:        sk.Timer, // stops the audio device some time after a pause; 0 = none
	shuffle:     bool,
	repeat:      Repeat_Mode,
	volume:      f64, // 0..100, what the slider shows when not muted
	muted:       bool,
	rng:         Rng,
	np_classes:  string, // the player cover's palette and art classes

	// Nodes.
	root:        sk.Node,
	content:     sk.Node,
	pages:       [Page]sk.Node,
	nav:         [3]sk.Node,
	np_cover:    sk.Node,
	np_title:    sk.Node,
	np_artist:   sk.Node,
	play:        sk.Node,
	shuffle_btn: sk.Node,
	repeat_btn:  sk.Node,
	mute:        sk.Node,
	volume_ctl:  sk.Node,
	seek:        sk.Node,
	elapsed:     sk.Node,
	remaining:   sk.Node,
	search:      sk.Node,
	search_body: sk.Node,
	library:     sk.Node,
}

main :: proc() {
	ui := sk.create({title = "Skald Music", size = {1100, 720}})
	sk.add_stylesheet(ui, "music.css", STYLE)
	make_catalog()

	sk.mount(ui, sk.col(id = "app", children = {
		sk.row(id = "main", children = {
			sidebar(),
			sk.col(id = "content", children = {home_page(), library_page(), search_page()}),
		}),
		player_bar(),
	}))

	app := App {
		ui          = ui,
		view_list   = -1,
		volume      = 70,
		rng         = Rng{state = 0xB0A710},
		root        = sk.find(ui, "app"),
		content     = sk.find(ui, "content"),
		pages       = {.Home = sk.find(ui, "home"), .Library = sk.find(ui, "library"), .Search = sk.find(ui, "search"), .View = {}},
		nav         = {sk.find(ui, "nav-home"), sk.find(ui, "nav-library"), sk.find(ui, "nav-search")},
		np_cover    = sk.find(ui, "np-cover"),
		np_title    = sk.find(ui, "np-title"),
		np_artist   = sk.find(ui, "np-artist"),
		play        = sk.find(ui, "play"),
		shuffle_btn = sk.find(ui, "shuffle"),
		repeat_btn  = sk.find(ui, "repeat"),
		mute        = sk.find(ui, "mute"),
		volume_ctl  = sk.find(ui, "volume"),
		seek        = sk.find(ui, "seek"),
		elapsed     = sk.find(ui, "elapsed"),
		remaining   = sk.find(ui, "remaining"),
		search      = sk.find(ui, "search-input"),
		search_body = sk.find(ui, "search-body"),
		library     = sk.find(ui, "library-list"),
	}
	show_page(&app, .Home)
	refresh_search(&app)

	// The first album is queued, paused, so the player is never empty.
	start_queue(&app, album_tracks(0), 0, play = false)

	// Real sound only for a window: command runs and headless apps stay
	// silent (their clock is paused anyway). The first play opens the device.
	if sk.is_window_open(ui) do audio_enable()
	audio_set_volume(f32(app.volume / 100))

	// The audio goes down when the app ends (in a browser `main` returns at
	// once: the page calls on_quit when the app quits or is destroyed).
	sk.loop(ui, app, handle, proc(ui: ^sk.UI, app: ^App) {
		audio_close()
	})
}

icon :: proc(name: string) -> sk.Desc {
	return sk.col(class = fmt.tprintf("icon i-%s", name))
}

cover_class :: proc(palette, art: int, size: string) -> string {
	return fmt.tprintf("cover %s p%d a%d", size, palette, art)
}

album_tracks :: proc(a: int) -> []int {
	al := catalog.albums[a]
	ids := make([]int, al.count, context.temp_allocator)
	for &t, k in ids do t = al.first + k
	return ids
}

// --- Building the UI --------------------------------------------------------

sidebar :: proc() -> sk.Desc {
	lists := make([]sk.Desc, len(catalog.playlists), context.temp_allocator)
	for p, k in catalog.playlists {
		lists[k] = sk.clickable(sk.row(id = fmt.tprintf("playlist-%d", k), class = "side-list", children = {
			sk.col(class = cover_class(p.palette, p.art, "tiny")),
			sk.col(class = "side-list-text", children = {
				sk.text(p.title, class = "side-list-title"),
				sk.text(fmt.tprintf("Playlist • %s", songs_text(len(p.tracks))), class = "side-list-sub"),
			}),
		}), Msg.Open_Playlist, data = k)
	}
	return sk.col(id = "sidebar", children = {
		sk.row(id = "brand", children = {sk.col(id = "logo"), sk.text("Skald Music", id = "brand-name")}),
		sk.col(id = "nav", children = {
			nav_item("home", "Home", Msg.Nav_Home),
			nav_item("search", "Search", Msg.Nav_Search),
			nav_item("library", "Your Library", Msg.Nav_Library),
		}),
		sk.row(class = "side-head", children = {sk.text("Playlists", class = "side-title")}),
		sk.col(id = "playlists", children = lists),
	})
}

nav_item :: proc(name, label: string, msg: Msg) -> sk.Desc {
	return sk.clickable(sk.row(id = fmt.tprintf("nav-%s", name), class = "nav-item", children = {icon(name), sk.text(label)}), msg)
}

home_page :: proc() -> sk.Desc {
	quick := make([]sk.Desc, len(catalog.playlists), context.temp_allocator)
	for p, k in catalog.playlists {
		quick[k] = sk.clickable(sk.row(id = fmt.tprintf("quick-%d", k), class = "quick", children = {
			sk.col(class = cover_class(p.palette, p.art, "small")),
			sk.text(p.title, class = "quick-title"),
		}), Msg.Open_Playlist, data = k)
	}
	cards := make([]sk.Desc, HOME_ALBUMS, context.temp_allocator)
	for &c, a in cards do c = album_card(a, "album")
	return sk.col(id = "home", class = "page", children = {
		sk.text("Good evening", class = "page-title"),
		sk.col(id = "quick-grid", children = quick),
		sk.row(class = "section-head", children = {
			sk.text("Made for you", class = "section-title"),
			sk.text(fmt.tprintf("%d albums", HOME_ALBUMS), class = "section-sub"),
		}),
		sk.col(id = "home-grid", class = "album-grid", children = cards),
	})
}

// An album card: opens the album; the play button on its cover (shown on
// hover) plays it. `prefix` keeps ids unique between home and search.
album_card :: proc(a: int, prefix: string) -> sk.Desc {
	al := catalog.albums[a]
	return sk.clickable(sk.col(id = fmt.tprintf("%s-%d", prefix, a), class = "card", children = {
		sk.col(class = cover_class(al.palette, al.art, "card-cover"), children = {
			sk.text(cover_word(al.title), class = "mark"),
			sk.clickable(sk.col(id = fmt.tprintf("%s-play-%d", prefix, a), class = "cover-play", children = {icon("play")}), Msg.Play_Album, data = a, label = fmt.tprintf("Play %s", al.title)),
		}),
		sk.text(al.title, class = "card-title"),
		sk.text(fmt.tprintf("%d • %s", al.year, al.artist), class = "card-sub"),
	}), Msg.Open_Album, data = a, label = fmt.tprintf("%s by %s", al.title, al.artist))
}

// The word printed on a cover: the title's longest word, in capitals (CSS).
cover_word :: proc(title: string) -> string {
	best := ""
	for w in strings.split(title, " ", context.temp_allocator) do if len(w) > len(best) do best = w
	return best
}

library_page :: proc() -> sk.Desc {
	return sk.col(id = "library", class = "page", children = {
		sk.row(class = "page-head", children = {
			sk.text("Your Library", class = "page-title"),
			sk.text(fmt.tprintf("%s, %s", songs_text(TRACK_COUNT), length_text(library_secs())), class = "section-sub"),
		}),
		track_head(true),
		sk.clickable(sk.list(TRACK_COUNT, 56, id = "library-list"), Msg.Play_Library), // rows report their index
	})
}

library_secs :: proc() -> int {
	s := 0
	for t in catalog.tracks do s += t.secs
	return s
}

search_page :: proc() -> sk.Desc {
	return sk.col(id = "search", class = "page", children = {
		sk.row(id = "search-box", children = {
			icon("search"),
			sk.input(id = "search-input", placeholder = "What do you want to listen to?", label = "Search"),
		}),
		sk.col(id = "search-body"),
	})
}

// The header above track rows.
track_head :: proc(with_album: bool) -> sk.Desc {
	cells := make([dynamic]sk.Desc, context.temp_allocator)
	append(&cells, sk.text("#", class = "num-cell head-num"))
	append(&cells, sk.text("Title", class = "t-main"))
	if with_album do append(&cells, sk.text("Album", class = "t-album"))
	append(&cells, sk.text("Time", class = "t-time"))
	return sk.row(class = "track-head", children = cells[:])
}

// The cells of a track row: number (an equalizer while it plays), title and
// artist, album (for mixed lists), length.
track_cells :: proc(num, t: int, with_album: bool) -> []sk.Desc {
	tr := catalog.tracks[t]
	al := catalog.albums[tr.album]
	cells := make([dynamic]sk.Desc, context.temp_allocator)
	append(&cells, sk.col(class = "num-cell", children = {
		sk.text(fmt.tprint(num), class = "num"),
		sk.row(class = "eq", children = {sk.col(class = "bar"), sk.col(class = "bar"), sk.col(class = "bar")}),
	}))
	if with_album do append(&cells, sk.col(class = cover_class(al.palette, al.art, "tiny")))
	append(&cells, sk.col(class = "t-main", children = {sk.text(tr.title, class = "t-title"), sk.text(al.artist, class = "t-artist")}))
	if with_album do append(&cells, sk.text(al.title, class = "t-album"))
	append(&cells, sk.text(clock_text(tr.secs), class = "t-time"))
	return cells[:]
}

// What assistive technology calls a track row.
track_label :: proc(t: int) -> string {
	tr := catalog.tracks[t]
	return fmt.tprintf("%s by %s", tr.title, catalog.albums[tr.album].artist)
}

// A clickable track row that reports `msg` with its position `data`.
track_row :: proc(id: string, num, t: int, with_album: bool, msg: Msg, data: int) -> sk.Desc {
	return sk.clickable(sk.row(id = id, class = "track", children = track_cells(num, t, with_album)), msg, data = data, label = track_label(t))
}

player_bar :: proc() -> sk.Desc {
	return sk.row(id = "player", children = {
		sk.clickable(sk.row(id = "np", children = {
			sk.col(id = "np-cover", class = "cover small"),
			sk.col(id = "np-text", children = {sk.text("", id = "np-title"), sk.text("", id = "np-artist")}),
		}), Msg.Show_Playing, label = "Show the playing album"),
		sk.col(id = "transport", children = {
			sk.row(id = "controls", children = {
				control("shuffle", "Shuffle", Msg.Shuffle),
				control("prev", "Previous", Msg.Prev),
				control("play", "Play", Msg.Toggle_Play),
				control("next", "Next", Msg.Next),
				control("repeat", "Repeat", Msg.Repeat),
			}),
			sk.row(id = "progress", children = {
				sk.text("0:00", id = "elapsed", class = "time"),
				sk.slider(0, 0, 100, 1, id = "seek", label = "Seek"),
				sk.text("-0:00", id = "remaining", class = "time"),
			}),
		}),
		sk.row(id = "side-controls", children = {
			control("mute", "Mute", Msg.Mute),
			sk.slider(70, 0, 100, 1, id = "volume", label = "Volume"),
		}),
	})
}

control :: proc(name, label: string, msg: Msg) -> sk.Desc {
	return sk.clickable(sk.col(id = name, class = "ctl", children = {icon(name)}), msg, label = label)
}

// --- Events -----------------------------------------------------------------

handle :: proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
	for ev in events {
		#partial switch ev.kind {
		case .Action:
			msg := sk.action(ev, Msg) or_continue
			if ev.key == .Space && msg in SPACE_PLAYS {
				set_playing(app, !app.playing)
			} else {
				on_action(app, msg, ev.action.data)
			}
		case .Change:
			switch ev.node {
			case app.seek:
				seek_to(app, i64(sk.slider_value(ui, app.seek) * 1000))
			case app.volume_ctl:
				app.volume = sk.slider_value(ui, app.volume_ctl)
				app.muted = app.volume == 0
				apply_volume(app)
			case app.search:
				refresh_search(app)
			}
		case .Key:
			// Keys nothing in the UI used: a text field keeps its own
			// Space and arrows, so these never fire while typing.
			if sk.is_key(ev, .Space) do set_playing(app, !app.playing)
			if sk.is_key(ev, .Left) do seek_to(app, position(app) - SEEK_STEP_MS)
			if sk.is_key(ev, .Right) do seek_to(app, position(app) + SEEK_STEP_MS)
		case .Fill:
			if !sk.is_valid(ui, ev.node) do continue
			// The row Skald built is the clickable track row: it only
			// takes its look, its cells and a class naming its track (so a
			// commands file can find row N: `.lib-N`).
			sk.set_class(ui, ev.node, "track", true)
			sk.set_class(ui, ev.node, fmt.tprintf("lib-%d", ev.index), true)
			sk.set_class(ui, ev.node, "current", ev.index == app.track)
			sk.set_label(ui, ev.node, track_label(ev.index))
			for cell in track_cells(ev.index + 1, ev.index, true) do sk.add(ui, ev.node, cell)
		case .Submit, .Close:
		}
	}
}

// `data` is the integer the clicked node carries: a playlist, album, track or
// row index, as its message says.
on_action :: proc(app: ^App, msg: Msg, data: int) {
	ui := app.ui
	switch msg {
	case .Tick:
		tick(app)
	case .Audio_Rest:
		app.rest = 0
		audio_rest()
	case .Nav_Home:
		show_page(app, .Home)
	case .Nav_Library:
		show_page(app, .Library)
	case .Nav_Search:
		show_page(app, .Search)
		sk.focus(ui, app.search)
	case .Open_Playlist:
		open_view(app, -1, data)
	case .Open_Album:
		open_view(app, data, -1)
	case .Play_Album:
		start_queue(app, album_tracks(data), 0)
	case .Play_View:
		if len(app.view_tracks) > 0 && is_view_queued(app) {
			set_playing(app, !app.playing)
		} else if len(app.view_tracks) > 0 {
			start_queue(app, app.view_tracks[:], 0)
		}
	case .Play_Row:
		start_queue(app, app.view_tracks[:], data)
	case .Play_Result:
		// The queue is the songs the search shows.
		start_queue(app, app.found[:], data)
	case .Play_Library:
		all := make([]int, TRACK_COUNT, context.temp_allocator)
		for &t, k in all do t = k
		start_queue(app, all, data)
	case .Browse_Tag:
		sk.set_text(ui, app.search, TAGS[data])
		refresh_search(app)
	case .Show_Playing:
		open_view(app, catalog.tracks[app.track].album, -1)
	case .Toggle_Play:
		set_playing(app, !app.playing)
	case .Prev:
		if position(app) > 3000 || app.qpos == 0 && app.repeat != .All {
			seek_to(app, 0)
		} else {
			play_at(app, (app.qpos - 1 + len(app.order)) % len(app.order))
		}
	case .Next:
		play_at(app, (app.qpos + 1) % len(app.order))
	case .Shuffle:
		app.shuffle = !app.shuffle
		sk.set_class(ui, app.shuffle_btn, "on", app.shuffle)
		sk.set_label(ui, app.shuffle_btn, "Shuffle: on" if app.shuffle else "Shuffle")
		build_order(app, app.order[app.qpos])
	case .Repeat:
		app.repeat = Repeat_Mode((int(app.repeat) + 1) % len(Repeat_Mode))
		sk.set_class(ui, app.repeat_btn, "on", app.repeat != .Off)
		sk.set_class(ui, app.repeat_btn, "one", app.repeat == .One)
		sk.set_label(ui, app.repeat_btn, REPEAT_LABELS[app.repeat])
	case .Mute:
		app.muted = !app.muted
		if !app.muted && app.volume == 0 do app.volume = 50
		apply_volume(app)
	}
}

// --- Pages ------------------------------------------------------------------

show_page :: proc(app: ^App, page: Page) {
	for p, k in app.pages do if p != {} do sk.set_class(app.ui, p, "hidden", Page(k) != page)
	sk.set_class(app.ui, app.nav[0], "active", page == .Home)
	sk.set_class(app.ui, app.nav[1], "active", page == .Library)
	sk.set_class(app.ui, app.nav[2], "active", page == .Search)
	for k in 0 ..< len(catalog.playlists) {
		n, ok := sk.try_find(app.ui, fmt.tprintf("playlist-%d", k))
		if ok do sk.set_class(app.ui, n, "active", page == .View && app.view_list == k)
	}
}

// Opens album `album`, or playlist `list`, as a fresh page (so it starts
// scrolled to the top).
open_view :: proc(app: ^App, album, list: int) {
	ui := app.ui
	app.view_list = list
	clear(&app.view_tracks)
	kicker, title, by, meta: string
	palette, art: int
	if album >= 0 {
		al := catalog.albums[album]
		append(&app.view_tracks, ..album_tracks(album))
		kicker, title, by = "Album", al.title, al.artist
		meta = fmt.tprintf("%d • %s, %s", al.year, songs_text(al.count), length_text(al.secs))
		palette, art = al.palette, al.art
	} else {
		p := catalog.playlists[list]
		append(&app.view_tracks, ..p.tracks)
		kicker, title, by = "Playlist", p.title, "Skald"
		meta = fmt.tprintf("%s • %s, %s", p.blurb, songs_text(len(p.tracks)), length_text(p.secs))
		palette, art = p.palette, p.art
	}
	rows := make([]sk.Desc, len(app.view_tracks), context.temp_allocator)
	for t, k in app.view_tracks do rows[k] = track_row(fmt.tprintf("row-%d", k), k + 1, t, album < 0, .Play_Row, k)

	if app.pages[.View] != {} do sk.remove(ui, app.pages[.View])
	app.pages[.View] = sk.add(ui, app.content, sk.col(id = "view", class = fmt.tprintf("page p%d", palette), children = {
		sk.row(id = "hero", children = {
			sk.col(class = cover_class(palette, art, "big"), children = {sk.text(cover_word(title), class = "mark")}),
			sk.col(id = "hero-text", children = {
				sk.text(kicker, class = "kicker"),
				sk.text(title, id = "view-title"),
				sk.row(id = "hero-meta", children = {sk.text(by, id = "view-by"), sk.text(meta, id = "view-meta")}),
			}),
		}),
		sk.row(id = "view-actions", children = {
			sk.clickable(sk.col(id = "view-play", children = {icon("play")}), Msg.Play_View, label = fmt.tprintf("Play %s", title)),
		}),
		sk.col(id = "view-tracks", children = {track_head(album < 0), sk.col(id = "view-rows", children = rows)}),
	}))
	show_page(app, .View)
	mark_current(app)
	show_view_play(app, title)
}

refresh_search :: proc(app: ^App) {
	ui := app.ui
	query := strings.to_lower(strings.trim_space(sk.get_text(ui, app.search)), context.temp_allocator)
	sk.clear_children(ui, app.search_body)
	clear(&app.found)
	sk.scroll_to(ui, app.pages[.Search], {0, 0})
	if query == "" {
		tiles := make([]sk.Desc, len(TAGS), context.temp_allocator)
		for tag, k in TAGS {
			tiles[k] = sk.clickable(sk.col(id = fmt.tprintf("tag-%d", k), class = fmt.tprintf("tag p%d", (k * 7 + 2) % PALETTES), children = {
				sk.text(tag, class = "tag-title"),
				sk.col(class = cover_class((k * 7 + 2) % PALETTES, k % ARTS, "tag-cover")),
			}), Msg.Browse_Tag, data = k)
		}
		sk.add(ui, app.search_body, sk.text("Browse all", class = "section-title"))
		sk.add(ui, app.search_body, sk.col(id = "tags", children = tiles))
		return
	}
	cards := make([dynamic]sk.Desc, context.temp_allocator)
	for al, a in catalog.albums {
		if !strings.contains(al.key, query) do continue
		append(&cards, album_card(a, "found"))
		if len(cards) == 10 do break
	}
	rows := make([dynamic]sk.Desc, context.temp_allocator)
	found := 0
	for tr, t in catalog.tracks {
		if !strings.contains(tr.key, query) do continue
		found += 1
		if len(rows) < 30 {
			append(&rows, track_row(fmt.tprintf("result-%d", t), len(rows) + 1, t, true, .Play_Result, len(rows)))
			append(&app.found, t)
		}
	}
	if len(cards) == 0 && len(rows) == 0 {
		sk.add(ui, app.search_body, sk.col(id = "no-results", children = {
			sk.text(fmt.tprintf("No results found for “%s”", sk.get_text(ui, app.search)), class = "section-title"),
			sk.text("Check the spelling, or try fewer or different words.", class = "section-sub"),
		}))
		return
	}
	if len(cards) > 0 {
		sk.add(ui, app.search_body, sk.text("Albums", class = "section-title"))
		sk.add(ui, app.search_body, sk.col(id = "found-grid", class = "album-grid", children = cards[:]))
	}
	if len(rows) > 0 {
		sk.add(ui, app.search_body, sk.row(class = "section-head", children = {
			sk.text("Songs", class = "section-title"),
			sk.text(fmt.tprintf("%d of %s", len(rows), songs_text(found)), id = "found-count", class = "section-sub"),
		}))
		sk.add(ui, app.search_body, sk.col(id = "found-songs", children = {track_head(true), sk.col(id = "found-rows", children = rows[:])}))
	}
	mark_current(app)
}

// Highlights the playing track's rows wherever they show.
mark_current :: proc(app: ^App) {
	ui := app.ui
	if rows, ok := sk.try_find(ui, "view-rows"); ok {
		for n, k in sk.children(ui, rows) do sk.set_class(ui, n, "current", app.view_tracks[k] == app.track)
	}
	if rows, ok := sk.try_find(ui, "found-rows"); ok {
		for n, k in sk.children(ui, rows) do sk.set_class(ui, n, "current", app.found[k] == app.track)
	}
	for row in sk.children(ui, app.library) {
		k, _ := sk.list_row(ui, row)
		sk.set_class(ui, row, "current", k == app.track)
	}
}

// --- Playback ---------------------------------------------------------------

// Plays (or with `play = false`, cues) `tracks` from index `at`.
start_queue :: proc(app: ^App, tracks: []int, at: int, play := true) {
	clear(&app.queue)
	append(&app.queue, ..tracks)
	build_order(app, at)
	load_track(app, play)
}

// The play order with queue index `first` at `qpos`: shuffled (`first`
// leads), else the queue's own.
build_order :: proc(app: ^App, first: int) {
	resize(&app.order, len(app.queue))
	for &o, k in app.order do o = k
	if !app.shuffle {
		app.qpos = first
		return
	}
	for k := len(app.order) - 1; k > 0; k -= 1 {
		j := rng_range(&app.rng, 0, k + 1)
		app.order[k], app.order[j] = app.order[j], app.order[k]
	}
	j, _ := slice.linear_search(app.order[:], first)
	app.order[0], app.order[j] = app.order[j], app.order[0]
	app.qpos = 0
}

play_at :: proc(app: ^App, qpos: int) {
	app.qpos = qpos
	load_track(app, true)
}

// Shows `order[qpos]` in the player, from its start.
load_track :: proc(app: ^App, play: bool) {
	ui := app.ui
	app.track = app.queue[app.order[app.qpos]]
	tr := catalog.tracks[app.track]
	al := catalog.albums[tr.album]
	sk.set_text(ui, app.np_title, tr.title)
	sk.set_text(ui, app.np_artist, al.artist)
	for c in strings.fields(app.np_classes, context.temp_allocator) do sk.set_class(ui, app.np_cover, c, false)
	delete(app.np_classes)
	app.np_classes = fmt.aprintf("p%d a%d", al.palette, al.art)
	for c in strings.fields(app.np_classes, context.temp_allocator) do sk.set_class(ui, app.np_cover, c, true)
	app.pos_ms = 0
	app.anchor = sk.clock_ms(ui)
	audio_load(tr.seed, tr.secs, 0)
	sk.set_slider_range(ui, app.seek, 0, f64(tr.secs))
	set_playing(app, play)
	mark_current(app)
}

position :: proc(app: ^App) -> i64 {
	if !app.playing do return app.pos_ms
	return app.pos_ms + sk.clock_ms(app.ui) - app.anchor
}

seek_to :: proc(app: ^App, ms: i64) {
	tr := catalog.tracks[app.track]
	app.pos_ms = clamp(ms, 0, i64(tr.secs) * 1000)
	app.anchor = sk.clock_ms(app.ui)
	audio_load(tr.seed, tr.secs, app.pos_ms)
	show_progress(app)
}

set_playing :: proc(app: ^App, on: bool) {
	ui := app.ui
	if on && !app.playing {
		app.anchor = sk.clock_ms(ui)
		tr := catalog.tracks[app.track]
		audio_load(tr.seed, tr.secs, app.pos_ms)
		app.timer = sk.every(ui, TICK_MS, Msg.Tick)
		sk.stop_timer(ui, app.rest)
		app.rest = 0
	} else if !on && app.playing {
		app.pos_ms = position(app)
		sk.stop_timer(ui, app.timer)
		app.timer = 0
		if audio_running() do app.rest = sk.after(ui, AUDIO_REST_MS, Msg.Audio_Rest)
	}
	app.playing = on
	audio_set_playing(on)
	sk.set_class(ui, app.play, "playing", on)
	sk.set_label(ui, app.play, "Pause" if on else "Play")
	sk.set_class(ui, app.root, "playing", on)
	if title, ok := sk.try_find(ui, "view-title"); ok do show_view_play(app, sk.get_text(ui, title))
	show_progress(app)
}

// The view page's big button: a pause icon named "Pause <title>" while the
// page's queue plays, else a play icon named "Play <title>".
show_view_play :: proc(app: ^App, title: string) {
	ui := app.ui
	view_play, ok := sk.try_find(ui, "view-play")
	if !ok do return
	pausing := app.playing && is_view_queued(app)
	sk.set_class(ui, view_play, "playing", pausing)
	sk.set_label(ui, view_play, fmt.tprintf("%s %s", "Pause" if pausing else "Play", title))
}

// Whether the queue is the album or playlist the view page shows.
is_view_queued :: proc(app: ^App) -> bool {
	return slice.equal(app.queue[:], app.view_tracks[:])
}

tick :: proc(app: ^App) {
	if !app.playing do return
	tr := catalog.tracks[app.track]
	pos := position(app)
	if pos >= i64(tr.secs) * 1000 {
		track_ended(app)
		return
	}
	show_progress(app)
	// The device keeps its own time; bring it back when it drifts away.
	if at, ok := audio_position_ms(); ok && abs(at - pos) > 400 do audio_load(tr.seed, tr.secs, pos)
}

track_ended :: proc(app: ^App) {
	switch {
	case app.repeat == .One:
		seek_to(app, 0)
	case app.qpos + 1 < len(app.order):
		play_at(app, app.qpos + 1)
	case app.repeat == .All:
		play_at(app, 0)
	case:
		// The end of the queue: back to its start, paused.
		app.qpos = 0
		load_track(app, false)
	}
}

show_progress :: proc(app: ^App) {
	ui := app.ui
	pos := int(position(app) / 1000)
	sk.set_slider_value(ui, app.seek, f64(pos))
	sk.set_text(ui, app.elapsed, clock_text(pos))
	sk.set_text(ui, app.remaining, fmt.tprintf("-%s", clock_text(catalog.tracks[app.track].secs - pos)))
}

apply_volume :: proc(app: ^App) {
	ui := app.ui
	sk.set_slider_value(ui, app.volume_ctl, 0 if app.muted else app.volume)
	sk.set_class(ui, app.mute, "muted", app.muted)
	sk.set_class(ui, app.mute, "low", !app.muted && app.volume < 40)
	sk.set_label(ui, app.mute, "Unmute" if app.muted else "Mute")
	audio_set_volume(0 if app.muted else f32(app.volume / 100))
}
