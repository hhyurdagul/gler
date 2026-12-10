package skald

import "base:intrinsics"
@(require) import "core:reflect" // used by the polymorphic `button`

// Plain description of a subtree; `mount` and `add` turn it into nodes.
// Nothing in a Desc is retained: strings and children are copied.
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

col :: proc(id := "", class := "", children: []Desc = nil) -> Desc {
	return Desc{kind = .Col, id = id, class = class, children = children}
}

row :: proc(id := "", class := "", children: []Desc = nil) -> Desc {
	return Desc{kind = .Row, id = id, class = class, children = children}
}

text :: proc(text: string, id := "", class := "", tooltip := "") -> Desc {
	return Desc{kind = .Text, id = id, class = class, text = text, tooltip = tooltip}
}

// A button that reports `on_click` (any enum value) when clicked.
button :: proc(text: string, on_click: $T, id := "", class := "", disabled := false, tooltip := "") -> Desc where intrinsics.type_is_enum(T) {
	name, _ := reflect.enum_name_from_value(on_click)
	return Desc {
		kind = .Button,
		id = id,
		class = class,
		text = text,
		disabled = disabled,
		tooltip = tooltip,
		action = Action{type = T, value = i64(on_click), name = name},
	}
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
	return Desc{kind = .Dropdown, id = id, class = class, options = options, selected = selected, disabled = disabled, tooltip = tooltip, label = label}
}

// A slider over [min, max] at `value`, moving in multiples of `step` from
// `min` (0: any value). Dragging it or arrow keys report Change events; read
// it with `slider_value`.
slider :: proc(value: f64 = 0, min: f64 = 0, max: f64 = 100, step: f64 = 1, id := "", class := "", disabled := false, tooltip := "", label := "") -> Desc {
	return Desc{kind = .Slider, id = id, class = class, value = value, min = min, max = max, step = step, disabled = disabled, tooltip = tooltip, label = label}
}

// A column of radios, one per option, with option `selected` checked (-1:
// none yet). Choosing another reports a Change event on the group; read it
// with `selected_index` or `get_text`.
radio_group :: proc(options: []string, selected := 0, id := "", class := "", disabled := false) -> Desc {
	return Desc{kind = .Radio_Group, id = id, class = class, options = options, selected = selected, disabled = disabled}
}

// Tabs: a tab per label over `panels`, panel k showing while tab k is
// chosen. Without panels the tabs only report choices (the app swaps
// content itself). Choosing another tab reports a Change event on the
// tabs node; read it with `selected_index` or `get_text`.
tabs :: proc(labels: []string, panels: []Desc = nil, selected := 0, id := "", class := "") -> Desc {
	return Desc{kind = .Tabs, id = id, class = class, options = labels, selected = selected, children = panels}
}

// A modal dialog: hidden until `open_dialog`, then centered over the
// window, which it makes inert until `close_dialog` or Escape (a Close
// event).
dialog :: proc(id := "", class := "", children: []Desc = nil) -> Desc {
	return Desc{kind = .Dialog, id = id, class = class, children = children}
}

// A virtual list of `count` rows, each `row_height` px tall, that holds
// nodes only for the rows in view: each row that comes into view is an
// empty `row` announced with a Fill event (`ev.node`, `ev.index`); add its
// content then. Style it as a scroll container (it is `overflow: auto`).
list :: proc(count: int, row_height: f32, id := "", class := "") -> Desc {
	return Desc{kind = .List, id = id, class = class, count = count, row_height = row_height}
}

// An image: `src` names one given to `add_image`, else a PNG or JPEG file
// (loaded once). Its natural size is its pixel size; set `width` or
// `height` in CSS to scale it (the other follows the aspect ratio).
image :: proc(src: string, id := "", class := "", tooltip := "", label := "") -> Desc {
	return Desc{kind = .Image, id = id, class = class, text = src, tooltip = tooltip, label = label}
}
