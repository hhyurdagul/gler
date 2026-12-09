package skald

import "core:mem"
import "core:os"

Config :: struct {
	title:         string,
	size:          [2]int, // logical pixels; zero means 800x600
	listen:        string, // accept commands on this socket path; "" = not listening
	playbook:      string, // commands to run without a window; the app stops when they end
	playbook_name: string, // shown in playbook errors; "" = "playbook"
	out_dir:       string, // where `snap` writes; "" = "snaps"
	quiet:         bool,   // don't print stylesheet errors and status lines to stderr
	ignore_args:   bool,   // don't read Skald's options (headless, play, send, --listen) from os.args
}

Dirty :: enum u8 {
	Style,
	Layout,
	Paint,
}
Dirty_Set :: bit_set[Dirty; u8]

DIRTY_ALL :: Dirty_Set{.Style, .Layout, .Paint}

UI :: struct {
	allocator:    mem.Allocator,
	config:       Config,
	size:         [2]f32,

	// Node store. Index 0 is a sentinel meaning "no node".
	nodes:        #soa[dynamic]Node_Data,
	free_list:    [dynamic]u32,
	ids:          map[string]u32,
	root:         u32,

	sheets:       [dynamic]Sheet,
	var_errors:   [dynamic]Style_Error, // errors found while resolving var(); cleared when sheets change
	var_reported: map[rawptr]struct{},

	fonts:        Fonts,

	dirty:        Dirty_Set,
	frame:        u64,
	draw:         [dynamic]Draw_Cmd,

	pointer:      [2]f32,
	pressed:      u32, // node under the pointer when the button went down
	events:       [dynamic]Event,

	listener:        Listener,
	pending:         [dynamic]Pending,
	playbook:        Playbook,
	exit_on_failure: bool, // `APP play`: a failed playbook sets the exit status
	quit:            bool,
}

create :: proc(config: Config, allocator := context.allocator) -> ^UI {
	context.allocator = allocator
	cfg := config
	mode := Tool_Mode.None
	if !cfg.ignore_args do mode = apply_tool_args(&cfg) // `APP send` exits here
	exit_on_failure := mode == .Play

	ui := new(UI)
	ui.allocator = allocator
	ui.exit_on_failure = exit_on_failure
	ui.config = cfg
	ui.config.title = clone(cfg.title, allocator)
	ui.config.listen = clone(cfg.listen, allocator)
	ui.config.playbook = clone(cfg.playbook, allocator)
	ui.config.playbook_name = clone(cfg.playbook_name, allocator)
	ui.config.out_dir = clone(cfg.out_dir, allocator)
	w, h := cfg.size.x, cfg.size.y
	if w <= 0 do w = 800
	if h <= 0 do h = 600
	ui.size = {f32(w), f32(h)}

	ui.nodes = make_soa(#soa[dynamic]Node_Data, 0, 64)
	ui.free_list = make([dynamic]u32)
	ui.ids = make(map[string]u32)
	ui.sheets = make([dynamic]Sheet)
	ui.var_errors = make([dynamic]Style_Error)
	ui.draw = make([dynamic]Draw_Cmd)
	ui.events = make([dynamic]Event)
	ui.pending = make([dynamic]Pending)
	ui.var_reported = make(map[rawptr]struct{})

	append_soa(&ui.nodes, Node_Data{}) // sentinel
	ui.root = alloc_node(ui, .Root)

	fonts_init(ui)
	add_stylesheet(ui, UA_SHEET_NAME, UA_STYLESHEET)

	ui.dirty = DIRTY_ALL
	if ui.config.listen != "" && !listener_open(ui, ui.config.listen) && mode != .None {
		os.exit(1) // `headless` / `--listen` asked for a socket it cannot have
	}
	if ui.config.playbook != "" do playbook_begin(ui)
	return ui
}

destroy :: proc(ui: ^UI) {
	context.allocator = ui.allocator
	listener_close(ui)
	for &p in ui.pending do free_pending(ui, &p)
	delete(ui.pending)
	failed := ui.exit_on_failure && ui.playbook.failed
	delete(ui.playbook.message)
	for i in 1 ..< len(ui.nodes) {
		if .Alive in ui.nodes[i].flags do free_node_data(ui, u32(i))
	}
	for &s in ui.sheets do sheet_destroy(&s)
	clear_var_errors(ui)
	fonts_destroy(ui)
	delete(ui.nodes)
	delete(ui.free_list)
	delete(ui.ids)
	delete(ui.sheets)
	delete(ui.var_errors)
	delete(ui.var_reported)
	delete(ui.draw)
	delete(ui.events)
	delete(ui.config.title)
	delete(ui.config.listen)
	delete(ui.config.playbook)
	delete(ui.config.playbook_name)
	delete(ui.config.out_dir)
	free(ui)
	if failed do os.exit(1)
}

// Recomputes every dirty stage. Returns true when anything changed, in which
// case the frame counter advanced.
update :: proc(ui: ^UI) -> bool {
	if ui.dirty == {} do return false
	if .Style in ui.dirty do style_tree(ui)
	if .Layout in ui.dirty || .Style in ui.dirty do layout_tree(ui)
	paint_tree(ui)
	ui.dirty = {}
	ui.frame += 1
	return true
}

// Logical size of the window.
window_size :: proc(ui: ^UI) -> [2]f32 {
	return ui.size
}

set_window_size :: proc(ui: ^UI, size: [2]f32) {
	if size == ui.size do return
	ui.size = size
	ui.dirty += {.Layout, .Paint}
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
