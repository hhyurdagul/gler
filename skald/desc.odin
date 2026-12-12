package skald

import "base:intrinsics"
@(require) import "core:reflect" // used by the polymorphic `make_action`

// Plain description of a subtree; `mount` and `add` turn it into nodes, which
// copy every string and slice they need: nothing in a Desc is retained after
// that call.
//
// Until then a Desc points at nothing in its maker's stack frame: the
// constructors copy the slices they are given (`children`, `options`, the
// labels and panels of `tabs`) to the temp allocator, so a helper can return
// `sk.row(children = {a, b})` as it is. That memory, like a temp string
// (`fmt.tprintf`) given as a text or an id, lasts for the rest of the event
// handler: pass the Desc to `mount` or `add` there, do not keep it.
//
//	track :: proc(t: Track) -> sk.Desc {
//		return sk.row(class = "track", children = {sk.text(t.title), sk.text(t.length)})
//	}
Desc :: struct {
	kind:        Kind,
	id:          string,
	class:       string, // space-separated
	text:        string, // inputs: the initial value
	placeholder: string,
	tooltip:     string, // shown when the pointer rests on it
	label:       string, // the accessible name, when its text does not give one (a11y.odin)
	disabled:    bool,
	checked:     bool, // checkboxes and toggles
	options:     []string, // dropdowns
	selected:    int,      // dropdowns: index of the current option
	value:       f64,      // sliders
	min, max:    f64,      // sliders: the range
	step:        f64,      // sliders: values are min + a multiple of step; 0 = any value
	count:       int,      // lists: how many rows
	row_height:  f32,      // lists: every row's height in px
	action:      Action,
	children:    []Desc,
}

// A slice a Desc holds until it is mounted: a copy in temp memory.
@(private)
desc_slice :: proc(items: []$T) -> []T {
	return clone_slice(items, context.temp_allocator)
}

col :: proc(id := "", class := "", children: []Desc = nil) -> Desc {
	return Desc{kind = .Col, id = id, class = class, children = desc_slice(children)}
}

row :: proc(id := "", class := "", children: []Desc = nil) -> Desc {
	return Desc{kind = .Row, id = id, class = class, children = desc_slice(children)}
}

text :: proc(text: string, id := "", class := "", tooltip := "") -> Desc {
	return Desc{kind = .Text, id = id, class = class, text = text, tooltip = tooltip}
}

// A paragraph of spans: a text node whose text is its spans' (`span`,
// `link`) in order, laid out and wrapped as one inline text (lines break
// across them, on one baseline), each span in its own style.
//
//	sk.para(children = {sk.span("Some "), sk.span("bold", class = "b"), sk.span(" and "), sk.link("a link", Msg.Open, data = 3)})
para :: proc(id := "", class := "", children: []Desc = nil, tooltip := "") -> Desc {
	return Desc{kind = .Text, id = id, class = class, tooltip = tooltip, children = desc_slice(children)}
}

// A run of a paragraph's text (a child of a `para` or `text`) in its own
// style: CSS selects it as `span`, its id and classes.
span :: proc(text: string, id := "", class := "", tooltip := "") -> Desc {
	return Desc{kind = .Span, id = id, class = class, text = text, tooltip = tooltip}
}

// A span that reports `on_click` (an enum value, as for `button`, with the
// integer `data` readable as `ev.action.data`) when clicked, or when Enter
// is pressed while it has focus. It is a tab stop, matches :hover, :active
// and :focus-visible, and is a link to assistive technology.
link :: proc(text: string, on_click: $T, data := 0, id := "", class := "", disabled := false, tooltip := "") -> Desc where intrinsics.type_is_enum(T) {
	return Desc{kind = .Link, id = id, class = class, text = text, disabled = disabled, tooltip = tooltip, action = make_action(on_click, data)}
}

// A button that reports `on_click` (any enum value) when clicked, with the
// integer `data` (an index, say) readable as `ev.action.data`.
button :: proc(text: string, on_click: $T, data := 0, id := "", class := "", disabled := false, tooltip := "") -> Desc where intrinsics.type_is_enum(T) {
	return Desc {
		kind = .Button,
		id = id,
		class = class,
		text = text,
		disabled = disabled,
		tooltip = tooltip,
		action = make_action(on_click, data),
	}
}

// Makes the col or row `desc` clickable, like an HTML <button> holding other
// content: a click on it, or Enter/Space while it has focus, reports
// `on_click` (an enum value, as for `button`, with the integer `data` readable
// as `ev.action.data`). It is a tab stop, matches :hover, :active and
// :focus-visible, shows the pointer cursor (unless CSS sets `cursor`), and is
// a button to assistive technology, named `label`, else by its shown
// descendants' text. A control inside it (a button, an input, ...) keeps its
// own clicks; `set_disabled` stops it.
//
// For a `list`, every row it builds is clickable: the event's node is the
// row and `ev.action.data` is the row's index (`data` is not used).
//
//	sk.clickable(sk.row(class = "track", children = {sk.text("Song"), sk.text("3:12")}), Msg.Play, data = 3)
//	sk.clickable(sk.list(2000, 56, id = "songs"), Msg.Play) // ev.action.data: the row
clickable :: proc(desc: Desc, on_click: $T, data := 0, label := "", loc := #caller_location) -> Desc where intrinsics.type_is_enum(T) {
	assert(desc.kind == .Col || desc.kind == .Row || desc.kind == .List, "skald: clickable takes a col, a row or a list", loc)
	d := desc
	d.action = make_action(on_click, data)
	if label != "" do d.label = label
	return d
}

// The Action reporting enum value `v` with payload `data`.
@(private)
make_action :: proc(v: $T, data := 0) -> Action where intrinsics.type_is_enum(T) {
	name, _ := reflect.enum_name_from_value(v)
	return Action{type = T, value = i64(v), name = name, data = data}
}

// A single-line text field. The app reads its value with `get_text` and hears
// about edits through Change and Submit events (Enter) carrying the node.
input :: proc(value := "", placeholder := "", id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Input, id = id, class = class, text = value, placeholder = placeholder, disabled = disabled, tooltip = tooltip, label = label}
}

// A multi-line text field: its text wraps to its width and scrolls
// vertically. Enter inserts a line break; Primary+Enter reports Submit.
textarea :: proc(value := "", placeholder := "", id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Textarea, id = id, class = class, text = value, placeholder = placeholder, disabled = disabled, tooltip = tooltip, label = label}
}

// A checkbox with its label. A click or Space flips it and reports a Change
// event; read it with `checked`.
checkbox :: proc(label: string, checked := false, id := "", class := "", disabled := false, tooltip := "") -> Desc {
	return Desc{kind = .Checkbox, id = id, class = class, text = label, checked = checked, disabled = disabled, tooltip = tooltip}
}

// An on/off switch with its label; behaves like a checkbox.
toggle :: proc(label: string, on := false, id := "", class := "", disabled := false, tooltip := "") -> Desc {
	return Desc{kind = .Toggle, id = id, class = class, text = label, checked = on, disabled = disabled, tooltip = tooltip}
}

// A dropdown (a select) over `options`, showing option `selected`. Choosing
// another reports a Change event; read it with `selected_index` or `get_text`.
dropdown :: proc(options: []string, selected := 0, id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Dropdown, id = id, class = class, options = desc_slice(options), selected = selected, disabled = disabled, tooltip = tooltip, label = label}
}

// A slider over [min, max] at `value`, moving in multiples of `step` from
// `min` (0: any value). Dragging it or arrow keys report Change events; read
// it with `slider_value`.
slider :: proc(value: f64 = 0, min: f64 = 0, max: f64 = 100, step: f64 = 1, id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Slider, id = id, class = class, value = value, min = min, max = max, step = step, disabled = disabled, tooltip = tooltip, label = label}
}

// A column of radios, one per option, with option `selected` checked (-1:
// none yet). Choosing another reports a Change event on the group; read it
// with `selected_index` or `get_text`. `label` names the group for assistive
// technology.
radio_group :: proc(options: []string, selected := 0, id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Radio_Group, id = id, class = class, options = desc_slice(options), selected = selected, disabled = disabled, tooltip = tooltip, label = label}
}

// Tabs: a tab per label over `panels`, panel k showing while tab k is
// chosen. Without panels the tabs only report choices (the app swaps
// content itself). Choosing another tab reports a Change event on the
// tabs node; read it with `selected_index` or `get_text`. `label` names the
// tab list for assistive technology; `disabled` stops the user choosing.
tabs :: proc(labels: []string, panels: []Desc = nil, selected := 0, id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Tabs, id = id, class = class, options = desc_slice(labels), selected = selected, children = desc_slice(panels), disabled = disabled, tooltip = tooltip, label = label}
}

// A modal dialog: hidden until `open_dialog`, then centered over the
// window, which it makes inert until `close_dialog` or Escape (a Close
// event).
dialog :: proc(id := "", class := "", children: []Desc = nil) -> Desc {
	return Desc{kind = .Dialog, id = id, class = class, children = desc_slice(children)}
}

// A virtual list of `count` rows, each `row_height` px tall, that holds
// nodes only for the rows in view: each row that comes into view is an
// empty `row` announced with a Fill event (`ev.node`, `ev.index`); add its
// content then. Style it as a scroll container (it is `overflow: auto`).
// `clickable(list(...), msg)` makes the rows clickable.
list :: proc(count: int, row_height: f32, id := "", class := "") -> Desc {
	return Desc{kind = .List, id = id, class = class, count = count, row_height = row_height}
}

// An image: `src` names one given to `add_image`, else a PNG or JPEG file
// (loaded once). Its natural size is its pixel size; set `width` or
// `height` in CSS to scale it (the other follows the aspect ratio).
image :: proc(src: string, id := "", class := "", tooltip := "", label := "") -> Desc {
	return Desc{kind = .Image, id = id, class = class, text = src, tooltip = tooltip, label = label}
}
