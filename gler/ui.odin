package gler

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:time"
import css "css"
import raster "raster"

// Gler's version, as a screen reader's driver and `APP help` see it.
VERSION :: "0.9.0"

// Compile everything that drives an app from outside in (default) or out:
// -define:GLER_TOOLING=false leaves no control socket (and no thread
// watching it), no `APP run` / `ctl` / `--headless` / `--control` command-line
// handling (Gler reads no arguments at all), no commands files (Config.commands
// is ignored, like Config.headless and Config.control), no recording and no
// browser bridge (`window.gler.run`): nothing can send the app a command.
// The procedures that only those use are not in the binary. `snapshot_text`,
// `take_snapshot`, `check_usability` and the other procedures an app calls
// itself stay. docs/DRIVING.md, "Building without tooling".
GLER_TOOLING :: #config(GLER_TOOLING, true)

// Compile the control socket in (default) or out: -define:GLER_CONTROL=false
// (commands files and the web bridge stay). Implied by GLER_TOOLING=false.
GLER_CONTROL :: #config(GLER_CONTROL, true)

// The wgpu-native library reports a device lost at submit, poll or
// surface-texture time instead of aborting (the flake patches it; the
// Makefile sets this from GLER_WGPU_REPORTS_LOSS). Only tests read it: the
// code handles both kinds of library.
GLER_WGPU_REPORTS_LOSS :: #config(GLER_WGPU_REPORTS_LOSS, false)

// Tests and -debug builds check what is kept up to date piecewise (a node's
// stacking flags, ink after a style moved it) against what computing it
// whole gives, as they go.
@(private)
CHECKED :: ODIN_DEBUG || ODIN_TEST

Config :: struct {
	title:         string,
	size:          [2]f32, // logical pixels; zero means 800x600
	min_size:      [2]f32, // logical pixels the window cannot shrink below, by the user or the `size` command (an axis at 0: no minimum); `size` grows to it. Web: the canvas's CSS min-width and min-height
	placement:     Placement, // where the window was (window_placement) and opens again: its size wins over `size`; {}: where the system puts it. Not used by `run FILE` and `--headless`
	app_id:        string, // Linux: the name of the app's .desktop file without its ending ("org.example.Notes"): the desktop shows that entry's name and icon; "" = none
	fixed_size:    bool,   // the user cannot resize the window (no resize edges, no maximize); the `size` command still does. Ignored on the web: the page sizes the canvas
	maximized:     bool,   // the window opens maximized (not with fixed_size). Ignored on the web
	headless:      bool,   // no window; driven through the control socket (cannot be combined with no_control)
	control:       string, // accept commands on a control socket at this path; "" = the default one (docs/DRIVING.md). `no_control` turns it off
	commands:      string, // commands to run without a window; the app stops when they end
	commands_name: string, // shown in command errors, usually the file name; "" = "commands"
	out_dir:       string, // where `screenshot` writes; "" = "screenshots"
	quiet:         bool,   // don't print stylesheet errors and status lines to stderr
	gpu:           Gpu_Preference, // GPU for the window; zero = integrated (Low_Power)
	titlebar:      Titlebar, // window decorations; zero = Gler draws the title bar
	canvas:        string, // web: id of the <canvas> the UI draws on; "" = "gler"
	name:          string, // what find_window and commands (`@name click #ok`) call the window; "" = "main" for the app's first, "w2", "w3", ... for others (open_window)
	data:          rawptr, // yours: what the window is about (`window_data`)
	attached:      bool,   // open_window: the window belongs to the one that opened it (settings, tools): it stays above it and closes with it
	no_window:     bool,   // never open a window and no default socket (tests); headless and commands imply no window
	no_control:    bool,   // no control socket (see GLER_CONTROL)
	no_system_fonts: bool, // fallback uses only the added and bundled fonts, never the system's (deterministic text metrics, tests)
	ignore_args:   bool,   // don't read Gler's options (--headless, run, --control, --no-control, ctl) from os.args
	a11y_bus:      string, // Linux: D-Bus address of the accessibility bus (AT-SPI), instead of AT_SPI_BUS_ADDRESS or the session bus's answer; joins it even without a window (GLER_A11Y=0 still keeps off); "" = as usual
}

Tool_Mode :: enum u8 {
	None,
	Headless, // --headless: no window, socket on
	Run,
	Control,  // --control PATH on a normal run
}

@(private)
Dirty :: enum u8 {
	Style,  // every node's style
	Nodes,  // the styles of marked subtrees (restyle)
	Layout, // the whole layout
	Layout_Nodes, // the layout of marked nodes (mark_layout)
	Scroll, // only scroll offsets moved: the layout stands, its shifts change
	Paint,
}
@(private)
Dirty_Set :: bit_set[Dirty; u8]

@(private)
DIRTY_ALL :: Dirty_Set{.Style, .Layout, .Paint}

// The UI's state, by what owns it. Its parts are embedded with `using`, so
// `ui.focused` is `ui.editing.focused`: they group fields, they do not
// rename them. What it keeps of a node across changes is a `Node` handle
// (`live` in node.odin), or an entry keyed by its index that goes with it
// (side tables, `free_node_data`); other bare `u32` indices are for a pass
// or a call only.
//
// An app holds a ^UI and calls procedures: the fields here are Gler's and
// change with any release.
UI :: struct {
	allocator:    mem.Allocator,
	config:       Config,
	size:         [2]f32,

	// The app's windows (windows.odin): each is a UI. What they share is the
	// main one's: the clock, the app and its loop, posts, the clipboard
	// without a window, and `Tooling_State` but for `pending`, `told`,
	// `last_diff` and `commands`.
	main:         ^UI,            // the app's first window (itself for that one)
	windows:      [dynamic]^UI,   // the main one's: every window, itself first
	opener:       ^UI,            // the window that opened this one, nil for the main one or once that is gone
	windows_made: u32,            // the main one's: how many were opened so far
	gen_base:     u32,            // the generation of this window's new nodes: a node of another window is a stale handle here
	batched:      bool,           // the main one's: `wait` handed out batches and the app is handling them (poll)

	// Node store. Index 0 is a sentinel meaning "no node".
	nodes:        #soa[dynamic]Node_Data,
	free_list:    [dynamic]u32,
	ids:          map[string]u32,
	root:         u32,
	exts:         [dynamic]Node_Ext, // what only some nodes have (Node_Data.ext); 0 is the zero one, never written
	widgets:      int,      // how many nodes are widgets (widget.odin): none, and events go straight to the app
	ext_free:     [dynamic]u32,
	mounting:     [dynamic]Node, // widgets built and not told yet (widgets_mounted)

	sheets:       [dynamic]Sheet,
	var_errors:   [dynamic]Style_Error, // errors found while resolving var(); cleared when sheets change
	var_reported: map[rawptr]struct{},

	fonts:        Fonts,
	word_lists:   [dynamic]Word_List, // words of scripts without spaces (add_word_list)
	hyph_langs:   [dynamic]Hyph_Lang, // hyphenation patterns the app added (add_hyphenation)
	lay_frame:    u32,        // the frame root laying out its subtree, 0 for the window's frame (vertical.odin)
	vertical_inner: u32,      // the same when its frame is vertical, else 0 (vertical.odin)
	lay_records:  ^map[u32]Ortho_Record, // orthogonal roots' sizes between the runs of a whole layout (layout_tree)
	lay_ratio_heights: ^map[u32]f32, // the heights ratio_heights_laid noted in the runs before
	lay_frames:   int,        // orthogonal roots laid out so far in this run (layout_ortho)
	lay_redo:     bool,       // the run's orthogonal roots ask for another run (layout_ortho)
	vframe:       ^V_Frame,   // the vertical text frame content paints in (paint_node)
	generated:    Generated_Lists, // content, counter and quotes values (generated.odin)
	has_generated: bool,           // some node has generated content
	a11y_backend: A11y_Backend,    // the platform's accessibility bridge (a11y_*.odin)
	a11y_due:           bool, // more than an animation changed since the backend last took the tree (a11y_waits)
	a11y_announcements: [dynamic]A11y_Announcement, // announce()d and not yet taken by the backend

	dirty:        Dirty_Set,
	frame:        u64,
	draw:         [dynamic]Draw_Cmd, // the window's last frame, in physical px
	window:       Window,

	using input:    Input_State,
	using editing:  Edit_State,
	using overlays: Overlay_State,
	using timing:   Timer_State,
	using app_loop: Loop_State,
	using tooling:  Tooling_State,

	images:         map[string]^raster.Image, // image.odin: by name or path
	gpu_canvases:   [dynamic]^Gpu_Canvas, // the images among them the app draws on the GPU (gpu_canvas.odin)
	drawing:      bool,         // a GPU canvas is being drawn: the app's code runs in the middle of a frame
	gpu_offscreen:  ^Gpu, // the main window's: draws them for what draws on the CPU; nil until needed
	gpu_offscreen_tried: bool,
	paint_scale:    f32, // physical px per logical px of the frame being painted
	paints:         u64, // draw lists built (paint_tree): when a vector image's raster was last drawn (raster.vector_raster)
	anim_lists:     [dynamic]Anim_List, // parsed transition-* lists (Anim_Ref - 1)
	transitions:    [dynamic]Running_Transition,
	styles:         map[u64]^Shared_Block, // the styles nodes share, by hash (style_share.odin)
	transition_at:  map[u64]int, // where each is in `transitions`, by transition_key
	animation_at:   map[[2]u32]int, // where each is in `animations`, by node index and slot
	animations:     [dynamic]Running_Animation, // animation.odin
	animation_names: map[string]bool, // those Animation_* events told of, kept while the UI is (animation_event_name)
	anim_base:      map[u32]Style, // cascaded styles of nodes with transitions or animations, by node (finish_style)
	bg_lists:       [dynamic]Bg_List, // parsed background-* lists (Bg_Ref - 1)
	pools:          Style_Pools, // large style values, interned (Style holds their indices: style_pool.odin)
	clip_shapes:    [dynamic]Clip_Shape, // parsed clip-path shapes (Clip_Ref - 1)
	paint_arena:    mem.Dynamic_Arena, // per-paint data the draw list points into (gradient stops)
	paint_ps:       ^Paint_State, // the clips and transform painting is in (set while paint_tree runs: huge glyphs paint only what shows)
	paint_window:   Rect,         // the window in physical px (same)
	leaving:        [dynamic]^Leaving, // pictures of what went, while they animate away (leave.odin)
	leave_ms:       i64,          // clock ms they were last moved at
	leave_full:     bool,         // more went since the last update than fade at once: no more pictures until the next (FADES_MAX)
	picturing:      bool,         // such a picture is being painted
	changes:        Changes,      // what animate_changes noted (animate_changes.odin)
	slid:           bool,         // one of its slides ended: the hover goes to what is under the pointer now (update)
	pseudo_elements: css.Pseudo_Elements, // the pseudo-elements some sheet styles
	selector_reach:  css.Selector_Reaches, // what the sheets' selectors read beyond ancestors (restyle widens to it)
	style_index:     Style_Index, // the sheets' selectors by what they need, what a change restyles, parsed var() values (style_index.odin)
	cursor_lists:    [dynamic][]Cursor_Image, // parsed cursor url() lists (Cursor_Ref - 1)
	grid_lists:      [dynamic]Grid_List, // grid templates and area maps (Grid_Ref - 1)
	grid_names:      [dynamic]string,    // grid line and area names (Grid_Line.name - 1); "" is a free slot
	grid_name_index: map[string]u16,     // name -> Grid_Line.name (keys are grid_names' strings)
	grid_name_free:  [dynamic]u16,       // free slots of grid_names (Grid_Line.name - 1)
	media_system:    Media_Prefs, // the system's preferences (window code keeps it current)
	media_override:  Media_Prefs, // emulate_media, for the features in media_overridden
	media_overridden: bit_set[Media_Pref],
	media_env:       Media_Env, // what @media rules were last evaluated against
	container_queries: Container_Queries, // container-name lists, containers measured for @container rules (container.odin)
	anim_ms:        i64, // clock ms transitions and animations were last advanced at (transition_tick)
	nodes_styled:   u64, // diagnostics: node styles computed so far, what the style stage cost (style_subtree); tests read it
	cascades:       u64, // diagnostics: cascade runs so far (cascade_matches: nodes, pseudo-elements some rule matches; ancestors' own custom properties); tests read it
	perf:           Perf, // the frame profiler (perf.odin), read with the `perf` command
	style_moved_layout: bool, // a style pass changed something layout reads
	ink_nodes:          [dynamic]u32, // ...or only how far these nodes paint (shadows, outlines, transforms: ink_moved, ink.odin)
	label_refs:     [dynamic]Label_Ref, // `labelled_by` ids of the subtree being built (build_desc)
	smooth:         [dynamic]Smooth_Scroll, // programmatic scrolls in motion (scroll-behavior: smooth)
	frame_ms:       i64,                    // the display's refresh interval (window.odin); 0 = FRAME_MS
	frame_len:      time.Duration,          // ...exactly; 0 = unknown
	highlights:     map[u32]^Highlights, // styled ranges of texts by node (highlight.odin)
	lists:          map[u32]List_State, // virtual lists by node (list.odin)
	units:          Unit_Base, // what rem and vw/vh resolve against (compute_style.odin)
	watched:        [dynamic]Watched_Sheet, // stylesheet files reloaded when saved (debug builds)
	reload_checked: time.Tick,
	titlebar:       Node, // the window's title bar node (see titlebar.odin), {} = none
	lines:          [dynamic]Line, // laid-out text lines of every node (wrap.odin): a node wrapped again appends its new ones
	line_boxes:     [dynamic]Line_Box, // ...and the boxes of those with runs, appended alike
	lines_kept:     int,           // how many of the lines the last whole layout or compaction kept (lines_compact)
	lay_epoch:      u32,   // the next layout: marks for it carry this (layout.odin, mark_layout)
	lay_all:        bool,  // the layout running lays out every node (layout_tree)
	lay_ortho:      bool,  // the last whole layout met a vertical box laying out its subtree alone: layouts stay whole
	lay_spans:      [dynamic][2]f32, // arrange's stack of children's spans before it placed them
	field_nodes:    [dynamic]Node,      // the inputs and textareas, some gone (scroll_inputs)
	building:       int,                // how deep `build` recursed (MAX_DEPTH)
	unbuilt:        [dynamic]Unbuilt,   // the children it left for that
	too_deep:       Node,               // the last node nested too deep, put beside its parent (nest_in)
	lay_marked:     [dynamic]u32,       // the nodes marked for the next layout (lay_set); past LAY_NOTED_MAX not all
	lay_moved:      [dynamic]Lay_Moved, // the boxes the layout running moved or resized (lay_note); likewise
	extents:        map[u32]Scroll_Extent, // per clipping box, what its content reaches (scroll_limit)
	has_marked:     bool,               // what the sheets' :has()s can style is marked for this update (restyle_has)
	scroll_whole:   bool,               // something changed what clips or holds what: the next scroll pass is whole
	lay_overlay:    u32,             // the popover or tooltip being placed (place_overlay)
	lay_regrids:    [dynamic]Node,   // grids whose rows arrange counted otherwise than measure: measured again in every layout
	lay_ratios:     [dynamic]Ratio_Note, // boxes whose width a height gives through their ratio: likewise
	lay_paras:      [dynamic]u32,    // text nodes with spans arrange reached, whose spans are placed after it (place_spans)
	layer_cache:    Layer_Cache,      // each stacking context's layers (scope_layers, position.odin)
	tree_gen:       u64,              // bumped by every change of the tree's links (append_child, detach)
	positions:      Child_Positions,  // where children stand among their siblings, for :nth-child (cascade.odin)
	memo:           Match_Memo,       // what matching found in the style pass now (cascade.odin)
	rows:           Row_Indexes,      // long flows' children, culled by bisection (paint.odin)
	rescrolled:     [dynamic]Node,    // scroll containers whose offset moved since the scroll pass (scroll_moved)
	scroll_input:   Scroll_Input,     // fingers, flicks, held scrollbar tracks, fading bars (fling.odin)
}

// The pointer: where it is, what its buttons hold and drag (input.odin,
// slider.odin, scrollbar.odin, resize.odin).
@(private)
Input_State :: struct {
	pointer:      [2]f32,
	pressed:      Node,         // node under the pointer when the button went down
	by_pointer:   bool,         // the last input was a press, not a key: focus the app gives shows no ring (focus)
	left_field:   Node,         // the field the focus went from to the control that has it now (selected_text)
	drag_out:     Drag_Out,     // something dragged out of the window (drag_out.odin)
	drags_out:    bool,         // some node was made draggable
	window_handles: bool, // some node was given a press that moves the window (set_window_handle)
	press_unit:   [2]i32,       // what a press on text selected at once (select_at): a drag keeps it in (drag_range)
	press_clicks: int,          // ...and its count of clicks in a row (its release is a double click at 2)
	aux_pressed:  Node,         // node another button went down on (event_target), {} = none
	aux_button:   Mouse_Button, // ...that button
	selecting:    Node,         // input or text node whose text the held mouse button is selecting
	selected:     Node,         // text node the (non-input) text selection begins in, {} = none
	spread:       Text_Spread,  // ...and the others it runs over (text_select.odin)
	part_told:    Document_Selection, // the selection within a part of a document that a Select event told of last
	sliding:      Node,         // slider whose thumb the held mouse button drags, {} = none
	slide_grab:   f32,          // px between the pointer and the thumb's center while sliding
	tracking:     Node,         // node that tracks the pointer and holds it while the button is held (set_track_pointer), {} = none
	resizing:     Resize_Drag,  // box whose resizer the held mouse button drags
	scroll_drag:  Scroll_Drag,  // scrollbar thumb being dragged
	scroll_rest:  map[u32][2]f32,   // what a scroll offset could not hold of the wheel turns, by node (scroll_taking)
	state_chains: [2][dynamic]Node, // the nodes holding :hover, :active (set_state_chain)
}

// Keyboard focus and the focused field's editing: IME composition, undo,
// the caret (focus.odin, edit.odin, clock.odin).
@(private)
Edit_State :: struct {
	focused:        Node,      // node with keyboard focus, {} = none
	focus_place:    Focus_Place, // where Tab, and the keys that scroll, go on from while nothing has it
	preedit:        string,    // IME composition shown in the focused input, not yet in its value
	preedit_cursor: i32,       // byte offset of the IME cursor in `preedit`
	preedit_clause: [2]i32,    // ...and of the part being converted, from and to
	composing:      bool,      // a composition began (begin_composition) and has not been committed
	compose_field:  Node,      // ...in this field; none once it ended before its commit (commit_preedit: that types nothing)
	late_commit:    string,    // what commit_preedit typed: the IME's own commit of it, if it comes next, is not typed again
	edit_system:    Edit_System, // whose editing keys fields have (edit_command)
	clipboard:      string,    // used when no window is open (deterministic runs)
	clip_png:       []byte,    // ...an image on it instead (clipboard_image.odin)
	clip_html:      string,    // ...the text's formatting (clipboard_html.odin)
	primary:        string,    // ...the primary selection (PRIMARY_SELECTION)
	histories:      [dynamic]Undo_History, // the fields' undo and redo steps, the last edited one's last (history_push)
	last_edit:      Edit_Kind,
	altgr:          bool,      // the last Key event may be AltGr's: the text that follows takes it back (take_back_altgr)
	caret_key:      Caret_Key, // what the caret blink last restarted for
	caret_since:    i64,       // clock ms when it restarted
	caret_on:       bool,      // the caret is in its visible phase
	caret_goal:     f32,       // textarea: x the caret keeps on Up/Down, -1 = none
	caret_line_end: bool,      // the caret is at the end of the line that wrapped at its offset, not at the start of the next (wrapped_at)
	caret_followed: Caret_Key, // textarea caret the scroll last followed
	caret_input:    Node,      // input whose caret it last followed: it shows its start again after (scroll_inputs)
	fields:         map[u32]Field_Opts, // password, read-only and length-limited fields, editable paragraphs, by node (edit.odin); nil until one is
	typing:         Typing_Style, // the style typing at an editable paragraph's caret takes next (rich_set_class)
	preedit_span:   Node,         // ...an empty span in that style, made for an IME composition to show in (preedit_span_sync)
	rich_clip:      Rich_Clip,    // the styled text the last copy from a paragraph with spans put on the clipboard
}

// What opens over the tree: the dropdown's popup, dialogs, popovers and
// menus, the tooltip (dropdown.odin, dialog.odin, popover.odin, tooltip.odin).
@(private)
Overlay_State :: struct {
	open_dropdown:      Node, // the dropdown whose popup is open, {} = none
	dropdown_highlight: int,  // the open popup's keyboard highlight
	typeahead:          Typeahead, // what was typed into a dropdown or menu to find an item by (typeahead_find)
	modals:             [dynamic]Modal, // open dialogs, top last (dialog.odin)
	popovers:           [dynamic]Open_Popover, // open popovers and menus, top last; each holds or anchors the next (popover.odin)
	menu_owner:         Node,
	menu_from:          [2]f32, // where the pointer last was on an item whose submenu is open...
	menu_aim:           Menu_Aim, // ...and the item it crosses on its way there (menu_hover)
	tooltip:            Node, // the shown tooltip node, {} = none (tooltip.odin)
	tip_owner:          Node, // node under the pointer whose tooltip is pending or shown
	tip_since:          i64,  // clock ms when the pointer came to tip_owner
	tip_dismissed:      bool, // a press, key or wheel hid it until the pointer moves on
	tip_focus:          bool, // tip_owner has keyboard focus: its tooltip is the focus's (tooltip_focus)
}

// The UI clock and the app's timers (clock.odin, timer.odin).
@(private)
Timer_State :: struct {
	clock:      Clock,
	timers:     [dynamic]Running_Timer, // `every` / `after` timers, in start order (timer.odin)
	last_timer: Timer, // the id the last timer got
	reveal:     Node, // the field whose caret the next update brings into view (reveal_caret)
	scroll_watch: [dynamic]Scroll_Watch, // the nodes that report how they scroll (set_track_scroll)
}

// The app and its events (loop.odin).
@(private)
Loop_State :: struct {
	app:         rawptr, // `loop`'s copy of the app value
	app_size:    int,
	app_handle:  App_Handler,
	app_quit:    App_Quit, // `loop`'s `on_quit`, nil for none
	app_args:    []string, // its own command-line arguments (app_args)
	events:      [dynamic]Event, // raised, not handed to the app yet (loop.odin)
	posts:       Posts,          // what threads posted, not in `events` yet (post.odin)
	file_request: File_Request,  // the file dialog the app waits for (file_dialog.odin)
	batch:       [dynamic]Event, // what `wait` handed the app and it is handling: `poll` returns it, nothing appends to it
	quit:        bool,
	closing:     ^UI,  // the window whose closing this one was asked about by a Close_Request (itself, its opener, the main one) and has not refused; nil: none (close_settle)
	close_answer: Close_Answer, // ...and what it said
	early_batches: int,      // how many `wait`s in a row returned events `update` raised, before servicing the loop
	serviced:    time.Tick, // when the loop was serviced last (next_events)
}

// What drives the app from outside: the control socket, commands files and
// their pending replies, recording, the web bridge (tooling.odin,
// commands.odin, command_reply.odin, record.odin, web.odin).
@(private)
Tooling_State :: struct {
	control:         Control,
	pending:         [dynamic]Pending,
	told:            Told,
	last_diff:       string, // every change the last reply told of, as a JSON array (`diff`)
	waiting:         [dynamic]Waiting, // `wait` commands not met yet (expect.odin)
	commands:        [dynamic]App_Command, // the app's own (add_command)
	run:             Run,
	recording:       ^Recording, // `record FILE` in progress, nil when not recording
	recorded_size:   [2]f32,     // the window's size as the recording has it (each window's own)
	in_command:      bool,       // a command is running: its input is recorded as the command
	exit_on_failure: bool,       // `APP run FILE`: a failed command sets the exit status
	bridge_reply:    strings.Builder, // web: the reply to the JS bridge's command (web.odin)
}

// Makes a UI, with its window unless `config` (or Gler's command-line
// options, unless `ignore_args`) says not to. When it cannot (no display, no
// GPU, a socket `--control` asked for), it prints why and exits; use
// `try_create` to handle that.
create :: proc(config: Config, allocator := context.allocator) -> ^UI {
	ui, err, status := create_ui(config, allocator)
	if err != "" {
		fmt.eprintfln("gler: %s", err)
		sys_exit(status)
	}
	return ui
}

// `create` that returns what went wrong instead of exiting: the window
// cannot open (no display, no GPU: "cannot open a window: ..."), `headless`
// with `no_control`, or a control socket that `--control` or `--headless`
// asked for cannot open. Then `ui` is nil and `err` (in the temp allocator)
// says why, so the app can tell the user its own way or carry on without a
// window (`no_window`). Gler's command-line modes that end the process
// (`ctl`, `--help`, bad options) still exit as with `create`.
//
//	ui, err := gler.try_create({title = "Notes"})
//	if err != "" {
//		fmt.eprintln("notes needs a display:", err)
//		os.exit(1)
//	}
try_create :: proc(config: Config, allocator := context.allocator) -> (ui: ^UI, err: string) {
	ui, err, _ = create_ui(config, allocator)
	return
}

// The app's own command-line arguments, in order: those `create` did not take
// as Gler's options (all of them with `Config.ignore_args`). What follows
// `--` is the app's whatever it looks like, and with `run` and `--headless`
// it goes there: `notes ~/notes`, `notes run check.txt -- ~/notes`. They stay
// valid while the UI does. None in a browser.
app_args :: proc(ui: ^UI) -> []string {
	return ui.app_args
}

// `create` and `try_create` (`opener` nil), and `open_window`: the UI, or what
// went wrong and the exit status `create` exits with for it.
@(private)
create_ui :: proc(config: Config, allocator := context.allocator, opener: ^UI = nil) -> (^UI, string, int) {
	context.allocator = allocator
	cfg := config
	mode := Tool_Mode.None
	args := sys_args()
	if len(args) > 0 do args = args[1:]
	if opener != nil {
		args = nil
		window_config(&cfg, opener.main)
	} else {
		when GLER_TOOLING {
			if !cfg.ignore_args do mode, args = apply_tool_args(&cfg)
			if cfg.headless && cfg.no_control {
				return nil, "headless needs the control socket: it is the only way to drive a windowless app (use commands / run FILE without one)", 2
			}
		} else {
			cfg.headless, cfg.control, cfg.commands = false, "", "" // nothing drives the app: these have no meaning
			if !cfg.ignore_args && len(args) > 0 && args[0] == "--" do args = args[1:]
		}
	}
	when MOBILE {
		cfg.titlebar = .None
		cfg.no_control ||= !PHONE_CONTROL
	}
	exit_on_failure := mode == .Run
	// Driven without a window (`run FILE`, `--headless`): the same on every
	// machine, wherever its user left the window.
	if mode == .Run || cfg.headless || cfg.commands != "" do cfg.placement = {}

	ui := new(UI)
	ui.allocator = allocator
	ui.main, ui.opener = ui, opener
	ui.edit_system = EDIT_SYSTEM
	if opener != nil {
		ui.main = opener.main
		ui.gen_base = ((ui.main.windows_made - 1) % 255 + 1) << 24 // (window_config counted it)
	} else {
		ui.windows_made = 1
	}
	ui.exit_on_failure = exit_on_failure
	ui.app_args = clone_slice(args, allocator)
	ui.config = cfg
	ui.config.title = clone(cfg.title, allocator)
	ui.config.control = clone(cfg.control, allocator)
	ui.config.commands = clone(cfg.commands, allocator)
	ui.config.commands_name = clone(cfg.commands_name, allocator)
	ui.config.out_dir = clone(cfg.out_dir, allocator)
	ui.config.canvas = clone(cfg.canvas, allocator)
	ui.config.app_id = clone(cfg.app_id, allocator)
	ui.config.name = clone(cfg.name if cfg.name != "" else "main", allocator)
	ui.config.a11y_bus = clone(cfg.a11y_bus, allocator)
	w, h := cfg.size.x, cfg.size.y
	if p := cfg.placement; p.size.x > 0 && p.size.y > 0 && !cfg.fixed_size do w, h = p.size.x, p.size.y
	if w <= 0 do w = 800
	if h <= 0 do h = 600
	ui.size = {clamp(max(w, cfg.min_size.x), 1, MAX_WINDOW_SIDE), clamp(max(h, cfg.min_size.y), 1, MAX_WINDOW_SIDE)}
	ui.media_system = DEFAULT_MEDIA_PREFS
	if opener != nil do ui.media_system, ui.media_override, ui.media_overridden = opener.media_system, opener.media_override, opener.media_overridden
	ui.perf.since = time.tick_now()
	ui.perf.startup.start = ui.perf.since

	ui.nodes = make_soa(#soa[dynamic]Node_Data, 0, 64)
	ui.free_list = make([dynamic]u32)
	ui.ids = make(map[string]u32)
	ui.histories = make([dynamic]Undo_History)
	ui.sheets = make([dynamic]Sheet)
	ui.var_errors = make([dynamic]Style_Error)
	ui.draw = make([dynamic]Draw_Cmd)
	ui.events = make([dynamic]Event)
	ui.batch = make([dynamic]Event)
	ui.lines = make([dynamic]Line)
	ui.line_boxes = make([dynamic]Line_Box)
	ui.lay_spans = make([dynamic][2]f32)
	ui.lay_paras = make([dynamic]u32)
	ui.lay_regrids = make([dynamic]Node)
	ui.lay_ratios = make([dynamic]Ratio_Note)
	ui.unbuilt = make([dynamic]Unbuilt)
	ui.field_nodes = make([dynamic]Node)
	ui.lay_marked = make([dynamic]u32)
	ui.lay_moved = make([dynamic]Lay_Moved)
	ui.extents = make(map[u32]Scroll_Extent)
	ui.lay_epoch = 1
	ui.ink_nodes = make([dynamic]u32)
	ui.lists = make(map[u32]List_State)
	ui.modals = make([dynamic]Modal)
	ui.popovers = make([dynamic]Open_Popover)
	ui.pending = make([dynamic]Pending)
	if ui.main == ui do ui.waiting = make([dynamic]Waiting)
	ui.var_reported = make(map[rawptr]struct{})
	ui.watched = make([dynamic]Watched_Sheet) // what the UI keeps lives on its allocator, whoever calls later
	ui.bridge_reply = strings.builder_make()
	pools_init(ui)

	append_soa(&ui.nodes, Node_Data{style = &NO_STYLE.style}) // sentinel
	ui.exts = make([dynamic]Node_Ext)
	append(&ui.exts, Node_Ext{}) // the zero one, for nodes without
	ui.ext_free = make([dynamic]u32)
	ui.root = alloc_node(ui, .Root)
	if opener == nil do ui.windows = make([dynamic]^UI, 0, MAX_WINDOWS) // (never moved: `windows`)
	append(&ui.main.windows, ui)

	mark := time.tick_now()
	fonts_init(ui)
	ui.perf.startup.fonts = time.tick_since(mark)
	mark = time.tick_now()
	add_stylesheet_source(ui, UA_SHEET_NAME, UA_STYLESHEET)
	ui.perf.startup.stylesheet = time.tick_since(mark)

	ui.dirty = DIRTY_ALL
	// `APP run` never opens a window, even when its commands are empty (an
	// empty file or stdin: it ends at once).
	if !ui.config.no_window && !ui.config.headless && mode != .Run && ui.config.commands == "" {
		mark = time.tick_now()
		if err := window_open(ui); err != "" {
			err = fmt.tprintf("cannot open a window: %s", err)
			free_ui(ui)
			return nil, err, 1
		}
		ui.perf.startup.window = time.tick_since(mark)
		if ui.config.titlebar == .Gler do titlebar_build(ui)
	}
	when GLER_TOOLING {
		// Window and headless apps listen on their own socket by default, so agents
		// can drive an app they did not start (like Tern). Command runs and tests
		// (no_window) open none.
		when GLER_CONTROL {
			default_socket := ui.config.control == "" && (is_window_open(ui) || ui.config.headless) && !ui.config.no_control && CONTROL_SUPPORTED
			if default_socket do ui.config.control = clone(default_control_path(), ui.allocator)
			if ui.config.control != "" && !ui.config.no_control { // (`--no-control` wins over a Config.control)
				if control_open(ui, ui.config.control) {
					if mode != .None && !ui.config.quiet do fmt.eprintfln("gler: control socket %s", ui.config.control)
					// (Only the app somebody started so: one that sets Config.headless has its signals to itself.)
					if mode == .Headless do end_on_signals(ui)
				} else if mode != .None {
					// `--control PATH` / `--headless` asked for a socket it cannot have
					// (control_open said why).
					err := fmt.tprintf("cannot open the control socket %s", ui.config.control)
					free_ui(ui)
					return nil, err, 1
				}
			}
			watcher_sync(ui) // with a window, its watcher waits on the socket
		} else {
			if ui.config.control != "" && !ui.config.no_control {
				fmt.eprintln("gler: this app was built without the control socket (-define:GLER_CONTROL=false)")
			}
		}
	}
	if ui.main == ui do clock_init(ui, is_window_open(ui)) // no window: paused at 0, deterministic
	if !is_window_open(ui) {
		p := ui.config.placement
		window_state_changed(ui, p.fullscreen, (p.maximized || ui.config.maximized) && !ui.config.fixed_size)
	}
	scroll_input_init(ui)
	ui.recorded_size = ui.size // (a recording in progress replays what opens the window)
	ui.caret_on = true
	ui.caret_goal = -1
	when GLER_TOOLING {
		if ui.config.commands != "" || mode == .Run do run_begin(ui)
	}
	return ui, "", 0
}

// Frees the UI: its window, control socket, threads and nodes; the app's
// main one (`create`) takes every other window with it. Under
// `APP run FILE` (Gler's command line, not `ignore_args`) it then ends the
// process with status 1 when a command failed: that mode's result, as `ctl`
// and `--help` end in `create`. Nothing else exits. Another window only closes
// (`close_window`), as its events may be in the app's hands.
destroy :: proc(ui: ^UI) {
	if ui.main != ui do close_window(ui)
	else do free_ui(ui)
}

@(private)
free_ui :: proc(ui: ^UI) {
	windows_drop(ui)
	widgets_destroy(ui) // with the caller's allocator, as `remove` does
	if ui.main != ui do posts_drop(ui) // (the widgets' threads have ended: nothing posts to it any more)
	context.allocator = ui.allocator
	watcher_stop(ui) // it wakes the window (window_wake): gone before it is
	when GLER_TOOLING do if ui.main == ui do stop_recording(ui)
	perf_frames_off(ui)
	watch_destroy(ui)
	a11y_backend_destroy(ui)
	file_request_free(ui)
	window_close(ui)
	when GLER_TOOLING {
		when GLER_CONTROL do control_close(ui)
		for &p in ui.pending do free_pending(ui, &p)
		for &w in ui.waiting do free_waiting(ui, &w)
	}
	delete(ui.pending)
	delete(ui.last_diff, ui.allocator)
	delete(ui.waiting)
	for c in ui.commands do free_app_command(ui, c)
	delete(ui.commands)
	exit_failed := ui.exit_on_failure && ui.run.failed
	delete(ui.run.message)
	for i in 1 ..< len(ui.nodes) {
		if .Alive in ui.nodes[i].flags do free_node_data(ui, u32(i))
	}
	delete(ui.histories) // empty: each went with its field
	delete(ui.preedit)
	delete(ui.late_commit)
	for a in ui.a11y_announcements do delete(a.text)
	delete(ui.a11y_announcements)
	delete(ui.clipboard)
	delete(ui.clip_png)
	delete(ui.clip_html)
	delete(ui.primary)
	ui.preedit_span = {} // its nodes are gone
	typing_clear(ui)
	rich_clip_clear(ui)
	for &s in ui.sheets do sheet_destroy(&s)
	style_index_destroy(ui)
	clear_var_errors(ui)
	fonts_destroy(ui)
	hyph_free_langs(ui)
	generated_destroy(ui)
	container_destroy(ui)
	images_destroy(ui)
	drag_out_free(ui)
	word_lists_free(ui)
	if g := ui.gpu_offscreen; g != nil {
		gpu_destroy(g)
		free(g)
	}
	anim_destroy(ui)
	leave_clear(ui)
	delete(ui.leaving)
	changes_destroy(ui)
	bg_destroy(ui)
	clip_destroy(ui)
	cursor_destroy(ui)
	grid_destroy(ui)
	pools_destroy(ui)
	walk_caches_destroy(ui)
	delete(ui.nodes)
	delete(ui.styles)
	delete(ui.free_list)
	delete(ui.exts)
	delete(ui.ext_free)
	delete(ui.mounting)
	delete(ui.ids)
	delete(ui.sheets)
	delete(ui.var_errors)
	delete(ui.var_reported)
	delete(ui.draw)
	if ui.paint_arena.block_allocator.procedure != nil do mem.dynamic_arena_destroy(&ui.paint_arena)
	clear_events(ui, &ui.events)
	clear_events(ui, &ui.batch)
	delete(ui.events)
	delete(ui.batch)
	delete(ui.posts.queue)
	delete(ui.windows)
	delete(ui.fields)
	delete(ui.highlights)
	delete(ui.lines)
	delete(ui.line_boxes)
	delete(ui.lay_spans)
	delete(ui.lay_paras)
	delete(ui.lay_regrids)
	delete(ui.lay_ratios)
	delete(ui.unbuilt)
	delete(ui.field_nodes)
	delete(ui.lay_marked)
	delete(ui.lay_moved)
	delete(ui.extents)
	delete(ui.ink_nodes)
	delete(ui.modals)
	delete(ui.popovers)
	delete(ui.spread.parts)
	delete(ui.lists)
	scroll_input_destroy(ui)
	delete(ui.timers)
	delete(ui.scroll_watch)
	delete(ui.label_refs)
	delete(ui.app_args)
	delete(ui.config.title)
	delete(ui.config.control)
	delete(ui.config.commands)
	delete(ui.config.commands_name)
	delete(ui.config.out_dir)
	delete(ui.config.canvas)
	delete(ui.config.name)
	delete(ui.config.app_id)
	delete(ui.config.a11y_bus)
	if ui.app != nil do mem.free_with_size(ui.app, ui.app_size, ui.allocator)
	strings.builder_destroy(&ui.bridge_reply)
	free(ui)
	if exit_failed do sys_exit(1)
}

// Recomputes every dirty stage. Returns true when anything changed, in which
// case the frame counter advanced. Styles are recomputed for the whole tree
// (`.Style`) or only for marked subtrees (`.Nodes`, see `restyle`); layout
// runs for the whole tree (`.Layout`) or for what changed (`.Layout_Nodes`:
// content, children, sizes, a new style that changed something layout reads;
// see `mark_layout`).
update :: proc(ui: ^UI) -> bool {
	start := time.tick_now()
	calm := ui.dirty == {}
	clocked := ui.dirty - {.Paint} == {} // what there is to lay out, the clock's moves alone made
	transition_tick(ui)
	leave_tick(ui)
	gpu_canvas_tick(ui)
	smooth_scroll_tick(ui)
	scroll_tick(ui)
	tooltip_tick(ui)
	menu_aim_tick(ui)
	timers_tick(ui)
	posts_take(ui)
	if ui.file_request.shown do window_file_poll(ui)
	if ui.drag_out.phase == .Going && !ui.drag_out.simulated do window_drag_poll(ui)
	shape_cache_trim(ui)
	if ui.dirty == {} {
		changes_clear(ui) // (nothing changed)
		return false
	}
	assert(!ui.drawing || ui.dirty == {.Paint}, "the UI was changed while a GPU canvas is drawn")
	if ui.drawing do return false // (a redraw asked for: the next frame's)
	// (.Paint alone, on a tree that was up to date, is what animations do.)
	if !(calm && ui.dirty == {.Paint} && anim_next_ms(ui) >= 0) do ui.a11y_due = true
	scrolled := .Scroll in ui.dirty
	moved := update_stages(ui) && (scrolled || !clocked) || ui.slid
	ui.slid = false
	// Content moved under a still pointer (scrolled, laid out again, slid to
	// its place): the hover (and with it the tooltip's owner) follows what is
	// there now. Not at each step of a transition or an animation: a box that
	// its `:hover` moves away would go and come back without end.
	if moved {
		refresh_hover(ui, still = !scrolled)
		if ui.dirty != {} do update_stages(ui)
	}
	// Focus fixup, as browsers do it: a node that the new styles hide (or a
	// dialog now covers) cannot keep keyboard focus. Blurring restyles it and
	// its ancestors (:focus, :focus-within), so the stages run once more.
	if focus_fixup(ui) do update_stages(ui)
	// Likewise a tooltip whose owner the new styles hide (or a dialog now
	// covers) stops waiting, or goes when it shows.
	if tooltip_fixup(ui) do update_stages(ui)
	if len(ui.changes.was) > 0 {
		changes_start(ui)
		if ui.dirty != {} do update_stages(ui)
	}
	if i := live(ui, ui.reveal); i != 0 {
		ui.reveal = {}
		bring_into_view(ui, i, caret = true)
	}
	scroll_watch_sync(ui)
	document_part_told(ui)
	ui.frame += 1
	pools_collect(ui)
	perf_updated(ui, start)
	return true
}

// Style, content, layout and scroll stages for what is dirty; clears the
// dirty bits. True when boxes may have moved (a layout or a scroll).
@(private)
update_stages :: proc(ui: ^UI) -> (laid_out: bool) {
	ui.units.viewport = ui.size
	t := time.tick_now()
	restyled := true
	if .Style in ui.dirty {
		style_tree(ui)
	} else if .Nodes in ui.dirty {
		restyle_nodes(ui)
	} else {
		restyled = false
	}
	if ui.dirty & {.Style, .Nodes, .Layout, .Layout_Nodes} != {} do generate_content(ui)
	if restyled {
		perf_add(&ui.perf, .Style, t)
		t = time.tick_now()
	}
	laid_out = ui.dirty & {.Layout, .Layout_Nodes, .Scroll} != {} || ui.style_moved_layout
	if laid_out {
		stage := Perf_Stage.Layout
		if ui.dirty & {.Layout, .Layout_Nodes} != {} || ui.style_moved_layout {
			relayout(ui)
		} else {
			rescroll(ui)
			stage = .Scroll
		}
		if build_rows(ui) do stage = .Layout
		// @container rules read the sizes layout gave: what reads them
		// otherwise now is styled and laid out again (container.odin).
		for _ in 0 ..< CONTAINER_ROUNDS {
			if !container_sync(ui) do break
			restyle_nodes(ui)
			generate_content(ui)
			relayout(ui)
			build_rows(ui) // a list may show more now
			stage = .Layout
		}
		perf_add(&ui.perf, stage, t)
	} else if len(ui.ink_nodes) > 0 {
		ink_update(ui)
		ui.rows.gen += 1 // inks moved
	}
	spread_sync(ui)
	ui.style_moved_layout = false
	clear(&ui.ink_nodes)
	// Without a layout no field's text or box changed: only the focused
	// field's caret can have moved.
	scroll_inputs(ui, all = laid_out)
	ui.dirty = {}
	return
}

// Virtual lists build the rows that came into view: styles and lays them out
// too (again if that moved the view, a few times at most). Returns whether
// any did.
@(private)
build_rows :: proc(ui: ^UI) -> (built: bool) {
	for _ in 0 ..< 4 {
		if !realize_lists(ui) do break
		restyle_nodes(ui)
		generate_content(ui)
		relayout(ui)
		built = true
	}
	return
}

// The largest logical window size a side: past any display, and as large a
// texture as a GPU takes (the `size` command refuses more).
MAX_WINDOW_SIDE :: 16384

// Logical size of the window.
window_size :: proc(ui: ^UI) -> [2]f32 {
	return ui.size
}

// Resizes the window to `logical` px (the system may give it another size). A
// size that is not positive and finite is ignored; one past MAX_WINDOW_SIDE
// takes that much.
set_window_size :: proc(ui: ^UI, logical: [2]f32) {
	if is_window_open(ui) {
		if !(logical.x > 0 && logical.y > 0) || math.is_inf(logical.x) || math.is_inf(logical.y) do return
		window_resize(ui, {min(logical.x, MAX_WINDOW_SIDE), min(logical.y, MAX_WINDOW_SIDE)})
	} else {
		window_sized(ui, logical)
	}
}

// The window has the logical size `logical`. One that is not positive and
// finite (a minimized window reports 0x0) is ignored: the layout keeps the
// last one.
@(private)
window_sized :: proc(ui: ^UI, logical: [2]f32) {
	if !(logical.x > 0 && logical.y > 0) || math.is_inf(logical.x) || math.is_inf(logical.y) do return
	size := [2]f32{min(logical.x, MAX_WINDOW_SIDE), min(logical.y, MAX_WINDOW_SIDE)}
	if size == ui.size do return
	ui.size = size
	leave_clear(ui)
	mark_layout(ui, ui.root) // the root's box: what its size reaches is laid out again
	ui.dirty += {.Paint}
	if ui.units.used_viewport do ui.dirty += {.Style} // vw/vh values change
	media_sync(ui)
}

// Current frame number. Increases each time `update` recomputes something.
frame :: proc(ui: ^UI) -> u64 {
	return ui.frame
}

@(private)
clone :: proc(s: string, allocator: mem.Allocator) -> string {
	if s == "" do return ""
	b := make([]byte, len(s), allocator)
	copy(b, s)
	return string(b)
}
