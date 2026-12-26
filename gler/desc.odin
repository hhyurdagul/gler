package gler

import "base:intrinsics"
@(require) import "core:reflect" // used by the polymorphic `make_action`

// Plain description of a subtree; `mount` and `add` turn it into nodes, which
// copy every string and slice they need: nothing in a Desc is retained after
// that call.
//
// Until then a Desc points at nothing in its maker's stack frame: the
// constructors copy the slices they are given (`children`, `options`, the
// labels and panels of `tabs`) to the temp allocator, so a helper can return
// `gler.row(children = {a, b})` as it is. That memory, like a temp string
// (`fmt.tprintf`) given as a text or an id, lasts for the rest of the event
// handler: pass the Desc to `mount` or `add` there, do not keep it.
//
//	track :: proc(t: Track) -> gler.Desc {
//		return gler.row(class = "track", children = {gler.text(t.title), gler.text(t.length)})
//	}
Desc :: struct {
	kind:        Kind,
	id:          string,
	class:       string, // space-separated
	text:        string, // inputs: the initial value
	placeholder: string, // fields, dropdowns
	tooltip:     string, // shown when the pointer rests on it
	label:       string, // the accessible name, when its text does not give one (a11y.odin)
	labelled_by: string, // id of the node whose shown text names it (set_labelled_by), in the UI or the subtree being mounted
	described_by: string, // id of the node whose shown text describes it (set_described_by), as labelled_by
	lang:        string, // its language and its subtree's, a BCP 47 tag (set_lang)
	light_dismiss: bool, // dialogs: a press outside closes them
	editable:    bool,   // paras: edited as rich text (set_editable)
	disabled:    bool,
	password:    bool, // inputs: masked (set_password)
	read_only:   bool, // inputs, textareas: not editable (set_read_only)
	max_length:  int,  // inputs, textareas: graphemes the user can make it hold, 0 = any (set_max_length)
	purpose:     Input_Purpose, // inputs: the keyboard a phone shows (set_input_purpose)
	role:        Role, // cols, rows, texts, paragraphs, lists: one of SEMANTIC_ROLES; .None = by kind (set_role)
	level:       int,  // headings: 1 and up, 0 = 2; tree items: 1 and up, 0 = none given (set_role)
	live:        Live, // a live region: its changes are announced (set_live)
	invalid:     bool, // its value is not acceptable (set_invalid)
	required:    bool, // it must be filled in or chosen (set_required)
	checked:     bool, // checkboxes and toggles
	options:     []string, // dropdowns
	selected:    int,      // dropdowns, radio groups, tabs: index of the current option
	value:       f64,      // sliders
	min, max:    f64,      // sliders: the range
	step:        f64,      // sliders: values are min + a multiple of step; 0 = any value
	count:       int,      // lists: how many rows
	row_height:  f32,      // lists: every row's height in px (the estimate with .Variable)
	list_options: List_Options, // lists: row recycling, variable row heights
	action:      Action,
	children:    []Desc,
	ref:         ^Node, // `mount`, `add` and `insert_*` store the built node's handle here
	widget:      ^Widget_Desc, // what makes it a widget (`widget`), nil for a plain node
}

// Every constructor takes `ref`: a place for the handle of the node it
// becomes, filled in by `mount`, `add` or `insert_*` as they build it. An
// app gets its handles while it describes the tree, with no `find` by id
// after it (an id is then only for CSS and agents):
//
//	app: App
//	gler.mount(ui, gler.col(children = {
//		gler.text("0", ref = &app.count),
//		gler.button("+", Msg.Inc, ref = &app.inc),
//	}))
//	gler.loop(ui, app, handle) // the handles go with the copy

// A slice a Desc holds until it is mounted: a copy in temp memory.
@(private)
desc_slice :: proc(items: []$T) -> []T {
	return clone_slice(items, context.temp_allocator)
}

// A column of `children`. `label` names it for assistive technology (a
// group's name; a clickable one's, see `clickable`). `role` makes it a
// landmark (`gler.col(role = .Navigation, label = "Main menu")`), a heading, an
// alert or a status for assistive technology (`set_role`), `live` a live
// region (`set_live`).
col :: proc(id := "", class := "", children: []Desc = nil, tooltip := "", label := "", lang := "", role := Role.None, live := Live.Off, ref: ^Node = nil) -> Desc {
	return Desc{kind = .Col, id = id, class = class, children = desc_slice(children), tooltip = tooltip, label = label, lang = lang, role = role, live = live, ref = ref}
}

// A row of `children`; as `col`.
row :: proc(id := "", class := "", children: []Desc = nil, tooltip := "", label := "", lang := "", role := Role.None, live := Live.Off, ref: ^Node = nil) -> Desc {
	return Desc{kind = .Row, id = id, class = class, children = desc_slice(children), tooltip = tooltip, label = label, lang = lang, role = role, live = live, ref = ref}
}

// A text. `role` and `live` as for `col`: `gler.text("Saved", role = .Status)`
// is a status message, announced when its text changes.
text :: proc(text: string, id := "", class := "", tooltip := "", lang := "", role := Role.None, live := Live.Off, ref: ^Node = nil) -> Desc {
	return Desc{kind = .Text, id = id, class = class, text = text, tooltip = tooltip, lang = lang, role = role, live = live, ref = ref}
}

// A heading of the given `level` (1 and up) for assistive technology, which
// lists the headings of a window and jumps between them. CSS selects it as
// `h1` to `h6` (and as `text`).
heading :: proc(text: string, level := 1, id := "", class := "", tooltip := "", lang := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Text, id = id, class = class, text = text, tooltip = tooltip, lang = lang, role = .Heading, level = level, ref = ref}
}

// A paragraph of spans: a text node whose text is its spans' (`span`,
// `link`) in order, laid out and wrapped as one inline text (lines break
// across them, on one baseline), each span in its own style. `editable`
// makes it a rich text field (set_editable, rich_edit.odin), which shows
// `placeholder` while it is empty and is `label` to assistive technology;
// `role = .Heading` and `level` a heading.
//
//	gler.para(children = {gler.span("Some "), gler.span("bold", class = "b"), gler.span(" and "), gler.link("a link", Msg.Open, data = 3)})
para :: proc(id := "", class := "", children: []Desc = nil, tooltip := "", label := "", lang := "", editable := false, placeholder := "", role := Role.None, level := 0, live := Live.Off, ref: ^Node = nil) -> Desc {
	return Desc{kind = .Text, id = id, class = class, tooltip = tooltip, label = label, children = desc_slice(children), lang = lang, editable = editable, placeholder = placeholder, role = role, level = level, live = live, ref = ref}
}

// A run of a paragraph's text (a child of a `para` or `text`) in its own
// style: CSS selects it as `span`, its id and classes. `lang` gives its
// words their own language's hyphenation (set_lang).
span :: proc(text: string, id := "", class := "", tooltip := "", lang := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Span, id = id, class = class, text = text, tooltip = tooltip, lang = lang, ref = ref}
}

// A span that reports `on_click` (an enum value, as for `button`, with the
// integer `data` readable as `ev.action.data`) when clicked, or when Enter
// is pressed while it has focus. It is a tab stop, matches :hover, :active
// and :focus-visible, and is a link to assistive technology, named `label`,
// else by its text.
link :: proc(text: string, on_click: $T, data := 0, id := "", class := "", disabled := false, tooltip := "", label := "", ref: ^Node = nil) -> Desc where intrinsics.type_is_enum(T) {
	return Desc{kind = .Link, id = id, class = class, text = text, disabled = disabled, tooltip = tooltip, label = label, action = make_action(on_click, data), ref = ref}
}

// A button that reports `on_click` (any enum value) when clicked, with the
// integer `data` (an index, say) readable as `ev.action.data`. `label`
// names it for assistive technology when its text does not (an icon's
// glyph, "×").
button :: proc(text: string, on_click: $T, data := 0, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil) -> Desc where intrinsics.type_is_enum(T) {
	return Desc {
		kind = .Button,
		id = id,
		class = class,
		text = text,
		disabled = disabled,
		tooltip = tooltip,
		label = label,
		labelled_by = labelled_by,
		action = make_action(on_click, data),
		ref = ref,
	}
}

// Makes the col or row `desc` clickable, like an HTML <button> holding other
// content: a click on it, or Enter/Space while it has focus, reports
// `on_click` (an enum value, as for `button`, with the integer `data` readable
// as `ev.action.data`). It is a tab stop, matches :hover, :active and
// :focus-visible, shows the pointer cursor (unless CSS sets `cursor`), and is
// a button to assistive technology, named `label`, else by its shown
// descendants' text. A control inside it (a button, an input, ...) keeps its
// own clicks; `disabled` (or `set_disabled`) stops it. `tooltip` and
// `label`, when given, replace the box's own.
//
// For a `list`, every row it builds is clickable: the event's node is the
// row and `ev.action.data` is the row's index (`data` is not used).
//
//	gler.clickable(gler.row(class = "track", children = {gler.text("Song"), gler.text("3:12")}), Msg.Play, data = 3)
//	gler.clickable(gler.list(2000, 56, id = "songs"), Msg.Play) // ev.action.data: the row
clickable :: proc(desc: Desc, on_click: $T, data := 0, disabled := false, tooltip := "", label := "", loc := #caller_location) -> Desc where intrinsics.type_is_enum(T) {
	assert(desc.kind == .Col || desc.kind == .Row || desc.kind == .List, "gler: clickable takes a col, a row or a list", loc)
	d := desc
	d.action = make_action(on_click, data)
	if disabled do d.disabled = true
	if tooltip != "" do d.tooltip = tooltip
	if label != "" do d.label = label
	return d
}

// The Action reporting enum value `v` with payload `data`: what `button` and
// the others make of their `on_click`, and what a widget keeps of the enum
// value it was given to `raise` it later.
make_action :: proc(v: $T, data := 0) -> Action where intrinsics.type_is_enum(T) {
	name, _ := reflect.enum_name_from_value(v)
	return Action{type = T, value = i64(v), name = name, data = data}
}

// A single-line text field. The app reads its value with `get_text` and hears
// about edits through Change and Submit events (Enter) carrying the node.
// A field needs a name for assistive technology: `label`, or `labelled_by`
// the id of the text that shows one. `password` masks it (set_password),
// `read_only` keeps the user from changing it (set_read_only), `max_length`
// limits it to that many graphemes (set_max_length). `required` and `invalid`
// tell assistive technology that it must be filled in and that its value is
// not acceptable (set_required, set_invalid; they do not stop the app from
// reading it). `described_by` is the id of its help or error text
// (set_described_by); `role = .Spin_Button` makes it a number field. `purpose`
// says what it is for (a number, an address, ...): the keyboard a phone shows.
input :: proc(value := "", placeholder := "", id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, password := false, read_only := false, max_length := 0, required := false, invalid := false, described_by := "", role := Role.None, data := 0, purpose := Input_Purpose.Text) -> Desc {
	return Desc{kind = .Input, purpose = purpose, id = id, class = class, text = value, placeholder = placeholder, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, password = password, read_only = read_only, max_length = max_length, required = required, invalid = invalid, described_by = described_by, role = role, action = {data = data}}
}

// A multi-line text field: its text wraps to its width and scrolls
// vertically. Enter inserts a line break; Primary+Enter reports Submit.
// `read_only`, `max_length` and `described_by` as for `input`.
textarea :: proc(value := "", placeholder := "", id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, read_only := false, max_length := 0, required := false, invalid := false, described_by := "", data := 0) -> Desc {
	return Desc{kind = .Textarea, id = id, class = class, text = value, placeholder = placeholder, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, read_only = read_only, max_length = max_length, required = required, invalid = invalid, described_by = described_by, action = {data = data}}
}

// A checkbox with its text beside it, which names it unless `label` or
// `labelled_by` does. A click or Space flips it and reports a Change event;
// read it with `is_checked`.
checkbox :: proc(text: string, checked := false, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, required := false, invalid := false, described_by := "", data := 0) -> Desc {
	return Desc{kind = .Checkbox, id = id, class = class, text = text, checked = checked, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, required = required, invalid = invalid, described_by = described_by, action = {data = data}}
}

// An on/off switch with its text; behaves like a checkbox.
toggle :: proc(text: string, on := false, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, required := false, invalid := false, described_by := "", data := 0) -> Desc {
	return Desc{kind = .Toggle, id = id, class = class, text = text, checked = on, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, required = required, invalid = invalid, described_by = described_by, action = {data = data}}
}

// A dropdown (a select) over `options`, showing option `selected`, or with -1
// `placeholder`, until the user chooses one. Choosing
// another reports a Change event; read it with `selected_index` or `get_text`.
dropdown :: proc(options: []string, selected := 0, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, required := false, invalid := false, described_by := "", data := 0, placeholder := "") -> Desc {
	return Desc{kind = .Dropdown, id = id, class = class, options = desc_slice(options), selected = selected, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, required = required, invalid = invalid, described_by = described_by, action = {data = data}, placeholder = placeholder}
}

// A slider over [min, max] at `value`, moving in multiples of `step` from
// `min` (0: any value). Dragging it or arrow keys report Change events; read
// it with `slider_value`.
slider :: proc(value: f64 = 0, min: f64 = 0, max: f64 = 100, step: f64 = 1, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, described_by := "", data := 0) -> Desc {
	return Desc{kind = .Slider, id = id, class = class, value = value, min = min, max = max, step = step, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, described_by = described_by, action = {data = data}}
}

// A column of radios, one per option, with option `selected` checked (-1:
// none yet). Choosing another reports a Change event on the group; read it
// with `selected_index` or `get_text`. `label` names the group for assistive
// technology.
radio_group :: proc(options: []string, selected := 0, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, required := false, invalid := false, described_by := "", data := 0) -> Desc {
	return Desc{kind = .Radio_Group, id = id, class = class, options = desc_slice(options), selected = selected, disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, required = required, invalid = invalid, described_by = described_by, action = {data = data}}
}

// Tabs: a tab per label over `panels`, panel k showing while tab k is
// chosen. Without panels the tabs only report choices (the app swaps
// content itself). Choosing another tab reports a Change event on the
// tabs node; read it with `selected_index` or `get_text`. `label` names the
// tab list for assistive technology; `disabled` stops the user choosing.
tabs :: proc(labels: []string, panels: []Desc = nil, selected := 0, id := "", class := "", disabled := false, tooltip := "", label := "", labelled_by := "", ref: ^Node = nil, data := 0) -> Desc {
	return Desc{kind = .Tabs, id = id, class = class, options = desc_slice(labels), selected = selected, children = desc_slice(panels), disabled = disabled, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref, action = {data = data}}
}

// A modal dialog: hidden until `open_dialog`, then centered over the
// window, which it makes inert until `close_dialog` or Escape (a Close
// event). `light_dismiss`: so does a press outside it, on its backdrop, for a
// dialog whose loss costs nothing (a command palette). `label` names it for
// assistive technology, or `labelled_by` its heading's id.
dialog :: proc(id := "", class := "", children: []Desc = nil, label := "", labelled_by := "", ref: ^Node = nil, light_dismiss := false) -> Desc {
	return Desc{kind = .Dialog, id = id, class = class, children = desc_slice(children), label = label, labelled_by = labelled_by, ref = ref, light_dismiss = light_dismiss}
}

// A popover: content hidden until `open_popover` shows it against a node
// (or `open_popover_at` at a point), not modal. Escape, a press outside it
// or focus leaving it close it (a Close event), as `close_popover` does.
// `label` names it for assistive technology (a dialog that is not modal),
// or `labelled_by` its heading's id.
popover :: proc(id := "", class := "", children: []Desc = nil, label := "", labelled_by := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Popover, id = id, class = class, children = desc_slice(children), label = label, labelled_by = labelled_by, ref = ref}
}

// A menu of `items` (`menu_item`, `submenu`, `separator`), hidden until
// `open_popover_at` opens it at a point (a context menu) or `open_popover`
// against a node (a menu button); a popover otherwise. Arrow keys, Home,
// End and type-ahead move through its items; choosing one reports its
// action and closes the menu.
menu :: proc(items: []Desc, id := "", class := "", label := "", labelled_by := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Menu, id = id, class = class, children = desc_slice(items), label = label, labelled_by = labelled_by, ref = ref}
}

// An item of a menu that reports `on_click` (any enum value, with the
// integer `data` readable as `ev.action.data`) when chosen: clicked, or
// Enter or Space while it has focus. The menus it is in close first.
menu_item :: proc(text: string, on_click: $T, data := 0, id := "", class := "", disabled := false, tooltip := "", label := "", ref: ^Node = nil) -> Desc where intrinsics.type_is_enum(T) {
	return Desc{kind = .Menu_Item, id = id, class = class, text = text, disabled = disabled, tooltip = tooltip, label = label, ref = ref, action = make_action(on_click, data)}
}

// An item of a menu that opens a menu of `items` beside it (at its end
// side): when the pointer comes to it, on a click, Enter, Space or Right.
// `ref` gets the item (its submenu is its child).
submenu :: proc(text: string, items: []Desc, id := "", class := "", disabled := false, tooltip := "", label := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Menu_Item, id = id, class = class, text = text, disabled = disabled, tooltip = tooltip, label = label, ref = ref, children = desc_slice([]Desc{{kind = .Menu, children = desc_slice(items)}})}
}

// A thin line between groups: of a menu's items, or of any boxes (1px
// across a column, down a row).
separator :: proc(id := "", class := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Separator, id = id, class = class, ref = ref}
}

// A virtual list of `count` rows, each `row_height` px tall, that holds
// nodes only for the rows in view: each row that comes into view is an
// empty `row` announced with a Fill event (`ev.node`, `ev.index`); add its
// content then. Style it as a scroll container (it is `overflow: auto`).
// `clickable(list(...), msg)` makes the rows clickable. `label` names it
// for assistive technology. `options`: `.Recycle` reuses the rows that leave
// the view (content included) for the ones that enter it, `.Variable` sizes
// rows by their content, `row_height` being the estimate until they are
// measured (list.odin).
list :: proc(count: int, row_height: f32, id := "", class := "", tooltip := "", label := "", labelled_by := "", options := List_Options{}, ref: ^Node = nil) -> Desc {
	return Desc{kind = .List, id = id, class = class, count = count, row_height = row_height, list_options = options, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref}
}

// An image: `src` names one given to `add_image`, else a PNG file (or one of
// a format a gler/formats package the app imports reads: JPEG, WebP, SVG)
// (loaded once). Its natural size is its pixel size (an SVG's: its width
// and height); set `width` or `height` in CSS to scale it (the other
// follows the aspect ratio). An SVG is drawn again at the size it shows
// at, `currentColor` the node's CSS `color`.
image :: proc(src: string, id := "", class := "", tooltip := "", label := "", labelled_by := "", ref: ^Node = nil) -> Desc {
	return Desc{kind = .Image, id = id, class = class, text = src, tooltip = tooltip, label = label, labelled_by = labelled_by, ref = ref}
}
