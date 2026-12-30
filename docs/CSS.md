# Gler CSS reference

Gler styles nodes with real CSS syntax and a deliberate subset of CSS
semantics. Anything not listed here is reported as an error with its
`sheet:line:col`; nothing is silently ignored.

## Sheets

- `gler.add_stylesheet(ui, name, source)` adds a sheet, or replaces the sheet
  with the same name in place (it keeps its cascade position). It returns the
  sheet's errors and prints them to stderr unless `Config.quiet` is set.
- `gler.remove_stylesheet(ui, name)`, `gler.style_errors(ui)`.
- The built-in sheet `gler:ua` comes first (see `UA_STYLESHEET` in
  `gler/cascade.odin`): Inter 14px on white, a default button and input
  look, a blue focus ring for buttons focused from the keyboard, and the
  window's title bar (`#titlebar`, `#window-title`, `#window-minimize`,
  `#window-maximize`, `#window-close`; transparent, in the inherited text
  color). Its rules, but the title bar's, are in an anonymous cascade layer
  of their own, the first one, so any app rule overrides them, whatever its
  specificity or layer (as author styles override a browser's): a `button
  { background: … }` also replaces the built-in `button:hover` look. The
  title bar's rules are in no layer: restyle the bar with id selectors in no
  layer, `#titlebar { background: … }`, `#titlebar button:hover { … }`.
- Fonts must be added (`gler.add_font`) before sheets that name them.
- **Hot reload** (debug builds, `-define:GLER_HOT_RELOAD=true|false` to
  override): when the file `name` sits next to the source file that calls
  `add_stylesheet` (`gler.add_stylesheet(ui, "todo.css", #load("todo.css",
  string))` in `examples/todo/main.odin`), a window or headless app re-reads
  it within 250 ms of a save and replaces the sheet in place, and at the
  start when it was saved after the app was built; errors go to
  stderr and `errors`, as on the first load. `gler.reload_stylesheets(ui)`
  checks right away. Release builds, `run FILE` and apps without a loop use
  only the embedded source.

Syntax is read as in CSS: a leading byte order mark is ignored, CRLF and LF
lines both count, and the escapes in a string (`"\2022"`, `"\""`, `"\\"`,
a backslash before a newline) are decoded. Element type selectors, property
names, units, function names (`VAR()`, `RGB()`) and at-rule names are ASCII
case-insensitive, as are the pseudo-class and media names below; class names, ids and custom property
names are not.

## Selectors

| Selector | Matches |
|---|---|
| `window`, `col`, `row`, `text`, `button`, `input`, `textarea`, `checkbox`, `toggle`, `dropdown`, `image`, `option`, `slider`, `radio-group`, `radio`, `tabs`, `tab-list`, `tab`, `tab-panel`, `dialog`, `popover`, `menu`, `menu-item`, `separator`, `tooltip`, `list`, `span`, `link` | Element kinds (type selectors) |
| `h1` to `h6` | A text that is a heading (`gler.heading`, `set_role`) of that level; deeper ones are `h6`. `text` selects it too |
| `*` | Any node |
| `#id` | The node with that id |
| `.class` | Nodes with that class |
| `:root` | The window node |
| `:hover`, `:active` | Pointer state; also apply to ancestors |
| `:focus` | The node with keyboard focus |
| `:focus-visible` | The focused node when focus came from the keyboard (Tab, the `focus` command, `gler.focus`) or it is an input; a clicked button is focused but not focus-visible |
| `:focus-within` | The focused node and its ancestors |
| `:disabled`, `:enabled` | Disabled controls (also in a box the app disabled, as in a `<fieldset>`) and such boxes; enabled buttons, inputs and clickable boxes (`gler.clickable`) |
| `:placeholder-shown` | An empty input, textarea or editable paragraph showing its placeholder (style the placeholder text with `::placeholder`), a dropdown with no option chosen showing its own (it is its text) |
| `:read-write`, `:read-only` | An enabled input, textarea or editable paragraph (`para(editable = true)`) the user can edit (not built `read_only`, `gler.set_read_only`); every other node, read-only and disabled fields included |
| `:invalid` | A field or other control the app said is not acceptable (`invalid = true`, `gler.set_invalid`) |
| `:checked` | A checked checkbox or toggle; the chosen radio, tab and tab panel |
| `:indeterminate` | A checkbox neither checked nor not (`gler.set_indeterminate`) |
| `:first-child`, `:last-child`, `:only-child` | Position among siblings (the window is an only child) |
| `:first-of-type`, `:last-of-type`, `:only-of-type` | Position among siblings of the same kind |
| `:nth-child(An+B [of S])`, `:nth-last-child(An+B [of S])` | The n-th sibling (from the end), counting only those matching `S` when given; `odd`, `even`, `3`, `-n+3` |
| `:nth-of-type(An+B)`, `:nth-last-of-type(An+B)` | The n-th sibling of the same kind |
| `:empty` | No children, and no text (inputs, textareas and images always count as empty) |
| `:open` | An open dialog, dropdown, popover or menu, and a menu item whose submenu is open |
| `:not(S)`, `:is(S)`, `:where(S)` | Matches none / any of the selector list `S`. Specificity: the most specific selector in `S`; `:where()` adds none |
| `:has(R)` | Some node reached by the relative selectors `R` matches: `:has(.x)` a descendant, `:has(> .x)` a child, `:has(+ .x)` the next sibling, `:has(~ .x)` a later one |
| `a b`, `a > b`, `a + b`, `a ~ b` | Descendant, child, next sibling, later sibling |
| `a, b` | Selector list |
| `a::before`, `a::after`, `a::placeholder`, `a::selection`, `dialog::backdrop` | Pseudo-elements, last in a selector (see below); `:before` and `:after` with one colon too |

Pseudo-class and pseudo-element names are case-insensitive. Restyling
follows what selectors read: a class or state change restyles the node when
a selector tests it on the node itself, the descendants a selector like
`.card:hover .play` reaches (those that can match its last part), and the
node's later siblings when a sibling selector (`+`, `~`, `:nth-child(of S)`)
read it; a class no selector tests restyles nothing. Adding or removing a
node restyles its siblings only when a selector read their positions
(`:nth-*`, `:*-of-type`, `:first-child`...) or used `+` or `~` on them.
Children are restyled when what they inherit from a restyled node changed.
When a sheet uses `:has()`, adding or removing a node, and a change of a class
or state that a `:has()` argument tests, also restyle the node's ancestors
and what selectors with `:has()` reach from them. An argument that starts
with `+` or `~`, or holds another `:has()` or a function of more than one
compound, makes that the whole tree (costly on large ones: prefer classes set
by the app). Other class and state changes restyle as without it.

Not supported (errors): attribute selectors (nodes have no attributes),
other pseudo-elements (`::first-line`, `::first-letter`, `::marker`...),
other pseudo-classes (`:dir()`, `:lang()`, `:nth-col()`...).

Nesting depth is limited: `:not()`, `:is()`, `:where()`, `:has()` and
`:nth-child(... of ...)` may be nested 128 levels deep, past that the
selector is an error (this also holds for selectors sent to the app by
commands). So is one that stands for more than 16 384 compound selectors
with every nested `&` written out (each level of `& & {` doubles them). A
rule with nothing before its `{` is an "empty selector" error.

### Pseudo-elements

A pseudo-element's style inherits from its node's; it counts as a type
selector for specificity, and does not transition or animate. `find_all`
and the driving commands that take a selector refuse selectors with one.

| Pseudo-element | Of | Properties used |
|---|---|---|
| `::placeholder` | `input`, `textarea`, an editable paragraph | The placeholder text: `color`, `opacity`, `font-*`, `letter-spacing`, `text-decoration*`. It sits on the field's line box; the field's own `color` styles only its value. UA sheet: `color: #6b7079` |
| `::selection` | `text` and other text nodes, `input`, `textarea` | `background-color` (else the node's `accent-color` highlights) and `color` (selected glyphs repaint in it; decorations keep theirs) |
| `::highlight(NAME)` | `text` and other text nodes, `input`, `textarea` | The ranges the app gave that name (`gler.set_highlights`): `color`, `background-color` (under the selection) and `text-decoration*`, which move no letter. Where ranges overlap, the later one's win. A `::highlight()` rule without a match, or a name without a rule, shows nothing |
| `::backdrop` | `dialog` | Its backgrounds (`background-color`, `background-image`...) and `opacity`, over the window under an open dialog; while an animation moves the dialog's `opacity` it comes and goes with it. UA sheet: `background-color: rgba(0, 0, 0, 0.4)` |
| `::before`, `::after` | `col`, `row`, `tab-panel`, `dialog`; `text`, `button`, `tab`, `tooltip`, `option`, `checkbox`, `toggle`, `radio` | Generated content: exists when `content` is neither `none` nor `normal` (and `display` is not `none`). In a box whose children are items (`col`, `row`, a tab panel, a dialog) it is a box of its own, its first or last child, styled by every property (a flex or grid item, as in CSS; `content: url(...)` alone makes it an image). In a node showing text it is an inline box: its text runs before or after the node's own and wraps with it, in its own font, size, weight, spacing, color, decorations and shadows; its inline-start and inline-end margin, border and padding take room where it starts and ends (in vertical text its top and bottom are its inline sides), and its background and borders paint around its text (block-side padding and borders do not move lines); lines grow to the tallest run's line box. A hyphenated line's hyphen shows in its last run's style; line-clamp's and `text-overflow`'s "…" in the style of the run it cuts. Bidi orders a line whole, across its boxes: one that holds text of both directions can show in several places on it. Positioned `absolute` or `fixed`, it is a box of its own in either case. Generated boxes are not children to the node API (`children`, `select`), selectors (`:first-child`, `+`, `:empty`...) or snapshots, and hit as their element (showing their own `cursor`; over an inline one, its node's shows); selections stay in the node's own text. Fields, dropdowns, images, sliders, lists, radio groups and tabs generate nothing (as replaced elements). No inline `url()` images |

## Cascade

`!important` first, then cascade layer (`@layer`, below), then specificity
(ids, classes + pseudo-classes, types), then sheet order, then rule order.
Normal declarations in no layer beat every layer's, and of two layers the
later one in layer order wins; `!important` declarations take the reverse:
an important declaration in the first layer beats one in a later layer or
in no layer. Inherited properties: `color`,
`font-family`, `font-size`, `font-weight`, `font-style`, `font-stretch`,
`font-variant-ligatures`, `font-variant-caps`, `font-variant-east-asian`,
`font-variant-position`, `font-variant-numeric`, `font-feature-settings`,
`line-height`, `letter-spacing`, `word-spacing`, `tab-size`, `text-align`,
`text-align-last`, `text-indent`, `text-transform`, `text-shadow`,
`white-space`, `overflow-wrap`, `word-break`, `hyphens`, `direction`,
`writing-mode`, `text-orientation`, `quotes`, `accent-color`, `user-select`,
`cursor`, `scrollbar-color`, `pointer-events`, `visibility`.
Every property accepts `inherit`, `initial` and `unset` (`inherit` for the
inherited ones, `initial` for the others). `initial` on `border-color`,
`outline-color`, `caret-color` and `text-decoration-color` is `currentcolor`.
Those colors (and current-colored text shadows), when `currentcolor`, follow
`color` while it transitions or animates: they show what the text shows.

Custom properties (`--name: value`) inherit down the tree and are read with
`var(--name)` or `var(--name, fallback)`. An undefined variable without a
fallback is reported once and the declaration is skipped. A custom property
set to `initial` is unset (its `var()` takes the fallback, whatever an
ancestor set); `inherit` and `unset` take the parent's value. One set to
nothing (`--name: ;`) is set: its `var()` stands for nothing.

A custom property is computed on the element that declares it: `var()`
references in its value are substituted there (against the properties the
element inherits and its own, in any order), and descendants inherit the
result. So `:root { --accent: var(--base) }` keeps the `--base` of `:root`
even where a descendant sets its own `--base`; that descendant gets a new
alias by declaring `--accent` itself. Properties that refer to each other in a
cycle (`--a: var(--b); --b: var(--a)`, or `--a: var(--a)`) are invalid, all of
them, whatever fallbacks they have: a `var()` of one uses its fallback, or
is an error without one, and the cycle is reported once. A substitution
may produce at most 65 536 tokens (as in Chromium); a custom property or a
declaration that expands past it is invalid and reported, so a chain where
each level repeats the last cannot grow without bound.

The app gives a single node a custom property with
`set_var(ui, node, "--value", "40%")`, the equivalent of an inline
`style="--value: 40%"` restricted to custom properties: it wins over the
sheets' normal declarations of `--value` on that node (not their
`!important` ones) and its descendants inherit it, so data the app holds
drives a node's geometry or colors without a stylesheet per value:

```css
.track { width: 200px; height: 6px; }
.fill  { width: var(--value, 0%); background: var(--swatch, #2f6fed); }
.thumb { position: absolute; left: var(--pos, 0px); }
```

`set_var(ui, fill, "--value", "")` removes it again (the sheets' value, or
the fallback, shows). The value is CSS tokens, as after the colon of a
declaration (`initial`, `inherit` and `unset` work as there); one that
cannot be a value (unbalanced brackets, a top-level `;` or `!`, braces, an
unclosed string, or a `var()`, which a node's value may not hold: set what
it stands for) is refused, returned as an error and printed unless
`quiet`, and the node keeps its last value; one that does not fit where a
`var()` puts it is a `var()` error like any other. The next `update`
styles that node and its subtree again, nothing else, and lays out only
when a property that moves boxes changed (a color alone repaints).
Replacing or reloading a stylesheet keeps the nodes' values; they go with
their node.

## Nesting

Style rules nest as in CSS Nesting. In a nested rule `&` is the parent's
selectors (as `:is(...)`, with its specificity: the most specific of them);
a nested selector without `&` is relative to the parent (`> text` is
`& > text`, `.title` is `& .title`; one that starts with a combinator is
always relative, even with `&` after it: `> &` is `& > &`). An `&` anywhere in
the selector, inside `:is()`, `:not()`, `:where()` or `:has()` too, makes it
a plain selector. Declarations after nested rules apply
to the parent, in order. `@media`, `@supports`, `@container` and `@layer`
nest too; declarations directly inside them apply to the parent rule (in
that layer, under that condition). Rules cannot nest inside a
pseudo-element rule (`input::placeholder { &:hover {} }`).

Style rules and `@media` / `@supports` / `@container` / `@layer` blocks nest at most 128 levels deep
(the limit browsers use); a block past it is an error and is skipped, and so
is a layer name (`@layer a.b.c`) that nests deeper.
Parenthesized `@media` / `@supports` / `@container` conditions are limited
to 128 levels too.

```css
.card {
  padding: 12px;
  &:hover { background: #f4f5f7; }
  > .title { font-weight: 600; }
  @media (max-width: 600px) { padding: 6px; }
}
```

## At-rules

- `@media <query list> { rules }`: types `all`, `screen` (match) and
  `print` (does not); `not`, `only`, `and`, `or`, nested parentheses;
  features with `:` (`(min-width: 600px)`), in boolean context (`(hover)`)
  or as ranges (`(400px <= width < 800px)`). Range features: `width`,
  `height` (the window, logical px; `device-*` the same), `aspect-ratio`,
  `resolution` (the window's device px per CSS px: its pixel density on
  Wayland and macOS, the display scale on X11 and Windows;
  `dppx`/`x`/`dpi`/`dpcm`),
  `color` (8), `color-index`, `monochrome`, `grid` (0). Discrete:
  `orientation`, `prefers-color-scheme`, `prefers-reduced-motion`,
  `prefers-reduced-transparency`, `prefers-contrast`, `forced-colors`,
  `hover`/`any-hover`, `pointer`/`any-pointer` (the system's on the web,
  where the browser tells; natively the theme, reduced motion, more contrast
  and, on Apple's systems, reduced transparency are the system's, with a window
  open; `forced-colors` is `none`, and the pointer `fine` and `hover`, or
  `coarse` and `none` on a phone),
  `prefers-reduced-data` (no-preference), `inverted-colors` (none),
  `color-gamut` (srgb), `dynamic-range` (standard), `update` (fast),
  `overflow-block`/`-inline` (scroll), `scripting` (enabled), `scan`
  (progressive), `display-mode` (`fullscreen` while the window is, else `standalone`;
  `browser` on the web).
  Lengths in queries: `px`, `em`/`rem` (16px), `in`, `cm`, `mm`, `Q`, `pt`, `pc`. An
  unknown or invalid query is reported and counts as `not all`; the rest
  of its list still applies. An unknown feature or an unreadable value inside
  a condition is neither true nor false (as in CSS): `((unknown) or
  (min-width: 100px))` holds where the second part does, and `not
  ((unknown) and (min-width: 99999px))` holds; it is still reported. Values
  are compared at the precision of the window's size and density (`f32`):
  `1.8dppx` matches a 1.8 scale. Negative ratios and resolutions are invalid. Rules follow the window as it changes;
  `gler.emulate_media(ui, feature, value)` (the `media` command) overrides a
  preference, for an app's own light, dark or system switch too, and `gler.media_matches(ui, query)` evaluates a query.
- `@supports <condition> { rules }`: `(property: value)` holds when Gler
  parses that declaration, `selector(...)` when it parses that selector
  (with known element kinds; a selector Gler cannot parse makes it false
  instead of an error, so `not selector(:unknown)` holds); `not`, `and`,
  `or`. Decided when the sheet is added; rules in a false block are not
  checked or reported, syntax errors in it included.
- `@font-face { font-family; src; font-weight; font-style; font-stretch; unicode-range; font-display }`:
  adds the first `src: url(path)` that reads as a font file (like
  `gler.add_font`; `local()` and `format()` hints are skipped). A file that is
  empty, cut off or damaged (a table outside the file, `unitsPerEm` outside
  16 to 16384, a bad `loca`, no usable `cmap`...) does not load: the next
  `src` is tried, and when none does the rule is a style error that says why
  for each. Supported: TrueType (`glyf`, variable with `gvar`), CFF and CFF2
  outlines and CBDT or `sbix` (PNG, `dupe`, and JPEG in an app that imports
  `gler/formats/jpeg`) color bitmaps in an sfnt
  file, and `COLR`/`CPAL` color glyphs beside outlines (below); of a collection (`.ttc`,
  `.otc`) the font whose `name` table gives the rule's `font-family` as its
  family (ignoring case; the nearest in style, then weight, when several
  do), else its first. WOFF and WOFF2 files load in an app that imports
  `gler/formats/woff` or `gler/formats/woff2` (`import _
  "gler/formats/woff2"`), as the sfnt they hold; without it the rule's
  error says "format not enabled: import gler/formats/woff2". `font-weight`
  takes `auto`, a weight or a range of two (`100 900`; `normal`, `bold` or 1 to
  1000 each, in either order), `font-style` `auto`, `normal`, `italic`,
  `left` or `right` (an italic face that leans clockwise or counter-clockwise;
  `italic` takes the lean from the font's `post` italicAngle) or
  `oblique` with no angle (14deg), one or a range of two (`oblique 10deg
  20deg`, -90deg to 90deg each), `font-stretch` `auto`, a keyword or
  percentage, or a range of two. `auto` (the initial value of all three) is
  the font's own: a variable font's range of its `wght`, `wdth` or `slnt`
  axis (oblique angles are `slnt` values negated), else normal (400, 100%,
  upright). A face matches every weight, stretch and oblique angle in its
  ranges (an upright face is oblique 0deg); among a family's faces the
  style is matched as CSS Fonts 4 does: for `oblique` 11deg or more the
  angles from the asked one up, then those below it down to 0, then italic
  faces, then upright ones and negative angles; under 11deg the angles below
  it down to 0 first, then those above; `italic` takes italic faces, then
  angles from 11deg up; `normal` is `oblique 0deg`; a negative angle mirrors
  the order; `left` and `right` take italic faces of that lean, then the
  obliques of that sign (a face that leans the other way after them). A
  variable font is instanced at the asked weight, stretch and
  matched angle (its `slnt` axis; clamped to the ranges; a weight rounded to
  a multiple of 10, a stretch to a whole percent, an angle to a whole
  degree, so a transition instances it some dozen times), a static one
  draws as it is. A variable font with an `ital` axis is the italic of
  itself: registered `font-style: auto` (the initial value) it serves
  upright and italic styles, an `italic` style instanced at `ital` 1 (no
  synthesized slant on top); registered `italic` it is at `ital` 1 always.
  Its `opsz` axis follows `font-optical-sizing` and any axis
  `font-variation-settings` names is set last (both below). Only an upright face (no italic or oblique one matched,
  or a variable one at 0deg) is slanted by `font-style` (`font-style`
  below). `unicode-range` takes
  comma-separated `U+26`, `U+0-7F` or
  `U+4??` (`?`: any hex digit), at most `U+10FFFF`: the face draws only
  those characters; the others fall through to the next family of the
  `font-family` list (or another face of its own family with the same
  weight, style and stretch descriptors whose ranges have them: several
  `@font-face` rules can share one family between files, the last rule
  checked first). Without it a face takes every character it has.
  `font-display` has no effect. Adding a sheet again (a reload, `css NAME PATH`,
  a replacing `add_stylesheet`) reuses the face a family already has of the
  same file contents and descriptors, so reloads do not pile up
  faces (at most 65,535 are kept). Top level only.
- Color fonts: a glyph with color draws as an image in its own colors instead
  of as a mask in the text color: `COLR`/`CPAL` version 0 (layers) and 1 (the
  paint graph: solid colors, linear, radial and sweep gradients with pad,
  repeat and reflect, `PaintGlyph` clips, translate/scale/rotate/skew/affine
  transforms, the Porter-Duff and blend composite modes, clip boxes, `PaintColrGlyph`
  reuse, and the variable `Var*` formats at the face's `font-variation-settings`
  instance), `sbix` and CBDT bitmaps. Gler rasterizes a COLR glyph on the CPU
  at its size (once per face, glyph and size; a glyph that paints with the
  text color, palette entry `0xFFFF`, once per text color) into the same
  premultiplied image both renderers draw, so they agree; it is placed on whole
  pixels. The first palette is used (no `font-palette`). A clip box applies to
  the glyph drawn, not to one `PaintColrGlyph` reuses; a linear gradient whose
  points are collinear draws nothing; a glyph whose canvas would pass 2 million
  px or the glyph size limit, or whose graph has more than 16,384 paints, is
  deeper than 64 or nests more than 12 composites, draws as its outline. Bitmap
  glyphs use the font's largest strike, scaled; `sbix` origin offsets place the
  bitmap's lower left corner from the pen. A `text-shadow` of a color glyph is
  its silhouette. Color glyphs are not slanted by synthesized `font-style`.
- `@keyframes`: see Animations. Top level only.
- `@layer name { rules }`, `@layer { rules }` (an anonymous layer, which no
  other mention reaches) and `@layer a, b.c;` (declares the order): cascade
  layers, as in CSS Cascade 5 and Chromium.
  Layers are ordered where they are first named, in a block that applies
  now: an `@layer` inside an `@media` block that does not match (or a false
  `@supports`) names nothing until it does. Names are shared by all sheets,
  which are read in order: a sheet added first can fix the order with
  `@layer reset, base, theme;` for the sheets after it. A name may be
  dotted, `a.b` (no spaces), and inside `@layer a { ... }` a nested `@layer
  b` is `a.b`: a sublayer, ordered among `a`'s sublayers, all of which come
  before `a`'s own rules. Layer names are case-sensitive; a CSS-wide keyword
  (`initial`, `inherit`, `unset`, `revert`, `revert-layer`, `default`) is not
  a name (Chromium takes them). `@layer` blocks nest in style rules too.
  At most 127 layers have an order of their own (with the built-in sheet's);
  past that, the later ones share the last one's and it is reported.
  `@keyframes` and `@font-face` inside a layer are as at the top level (a
  later `@keyframes` of the same name wins, whatever its layer).
- `@container [name] [query] { rules }`: the rules apply to a node when its
  nearest query container (an ancestor with `container-type`, see
  Properties, whose `container-name` has `name` when one is given, and that
  is contained along the axes the query reads: an `inline-size` container
  answers `width` but not `height` in horizontal text; any ancestor for a
  query of custom properties alone) satisfies the query.
  A `::before`, `::after` or other pseudo-element may take its own node as
  the container. With only a name, any container with that name (whatever
  its type) is enough; with no container to answer, the rules do not apply.
  Queries: size features in parentheses with `not`, `and`, `or` and nested
  parentheses, as in `@media`: `width`, `height`, `inline-size`,
  `block-size` (logical, the container's writing mode), `aspect-ratio`,
  `orientation`, with `:` and `min-`/`max-`, or as ranges (`(400px <= width
  < 800px)`), measured on the container's content box. Lengths: `px`, `em`
  (the container's font size), `rem` (the root's), `vw`, `vh`, `vmin`,
  `vmax`, the container units (of the size containers around the
  container, not of the container itself: `(width > 50cqw)` holds when the
  container is wider than half its own container), `in`, `cm`, `mm`, `Q`, `pt`, `pc`.
  An unknown feature or an unreadable value is reported and is neither true
  nor false, as in `@media`.
  Style queries, `style(--name: value)`, test a custom property of the
  container, and `style(--name)` whether it has a value; inside `style()`
  they combine with `not`, `and`, `or` and parentheses
  (`style((--a: 1) or (--b: 2))`), and `style()` combines with size features
  in a query (`style(--theme: dark) and (width > 400px)`). Every element is
  a container for style queries: a query that reads only custom properties
  is answered by the nearest ancestor (the nearest with the name, if it
  gives one: `container: card / normal` names one that is no size
  container), one that also reads a size by the nearest size container.
  The value computes on the container (its `var()` references are
  substituted with the container's custom properties, `initial` is no
  value, `inherit` and `unset` the container's parent's) and matches when
  its tokens are the property's, whitespace around them left out; no value
  matches no value (`--x: initial`, or a `var()` cycle). Gler compares
  tokens where Chromium compares text: `1` and `1.0`, or `a b` and `a  b`,
  match in Gler and not in Chromium. Not supported (reported): style
  queries of other properties (`style(color: red)`: neither true nor false,
  as in Chromium) and `scroll-state()` queries.
  Layout decides a container's size and its queries decide styles, so after
  each layout Gler compares every container a query or a container unit
  measured with its new size, restyles the subtrees of those where some
  query reads otherwise or whose units read a size that changed, and lays
  out again, at most 8 times in one update; size containment
  (`container-type`) keeps a container's own queries and units from
  changing its size, so this settles in as many rounds as containers nest.
  A size that still moves after that (a container whose queries or units
  change what sizes it from outside, through a wrapping column or an aspect
  ratio) keeps the styles of the last round until the next layout. A
  change of a container's custom properties restyles its whole subtree.

`@charset "utf-8";` says what every sheet is; another one is an error.

Not supported (errors): `@import`, `@property`, `@scope`, `@page`,
`@namespace`, `@counter-style`, `@starting-style`.

## Values

- Lengths: `px`, `em` (relative to the node's font size; for `font-size`, the
  parent's), `rem` (the root's font size; the root's own `font-size` takes the initial 16px, its other properties its computed font size), `vw`, `vh`, `vmin`, `vmax` (1% of
  the window's width, height, smaller or larger side; a resize recomputes
  them), `cqw`, `cqh`, `cqi`, `cqb`, `cqmin`, `cqmax` (container units: 1%
  of the content box of the nearest ancestor size container that contains
  the axis, `container-type: size` both, `inline-size` its inline one;
  `cqw` and `cqh` along x and y, `cqi` and `cqb` along the element's own
  inline and block axes, `cqmin` and `cqmax` the smaller and the larger of
  the two; a pseudo-element's own element counts; without such a container,
  the window's along that axis; see `@container` for how they follow
  layout), `in` (96px), `cm`, `mm`, `Q`, `pt`, `pc`, `%` where noted, unitless `0`. Container units resolve to px
  when the style is computed, in every property that takes a length, in
  backgrounds, masks, gradients, `clip-path`, `object-position` and grid
  tracks too; an inherited value is the parent's px.
- Math functions: `calc()`, `min()`, `max()` and `clamp()` (`clamp(MIN, VAL,
  MAX)`, where `MIN` or `MAX` may be `none`), nested and mixed, wherever a
  number, a length, a percentage, an angle or a time goes (also in
  `var()` values, which can hold a whole expression or part of one): `px`,
  `em`, `rem`, `vw`, `vh`, `vmin`, `vmax`, the container units and `%` in
  one length (`height:
  calc(100vh - 34px)`, `width: min(100%, 40em)`, `padding: clamp(8px, 2vw,
  24px)`), numbers, `deg`/`rad`/`grad`/`turn` and `s`/`ms`, and the constants
  `pi` and `e`. The types are checked as CSS Values 4 does and an invalid
  expression is a style error that drops the declaration: `+` and `-` take
  the same type on both sides and whitespace around them (`1px + 2` is
  invalid, as is `1px+2px`), `*` needs a number on one side and `/` on the
  right, and a length-percentage needs a property that takes a percentage
  (`border-width: calc(100% - 1px)` is invalid). What ends in one unit folds when the
  stylesheet is compiled (`calc(2 * (3px + 1px))` is `8px`, `calc(100% / 4)`
  is `25%`), so every property that takes the value takes the expression,
  and `em`, `rem`, the viewport and the container units resolve when styles
  are computed.
  An expression that still mixes a percentage with other units (`calc(100% -
  20px)`, `min(50%, 300px)`) resolves at layout against the percentage's
  basis, as the plain percentage would: in `width`, `height` and their
  minimums and maximums, `flex-basis`, `top`/`right`/`bottom`/`left`,
  `padding` and `margin`, `border-radius`, `text-indent`, `translate`,
  `transform` translations, `transform-origin`, `border-image-width`,
  `object-position`, `background-position` and `-size`, gradients, `clip-path`
  and grid track sizes. A result below 0 in a property that takes no
  negative length (a size, a padding) is 0, and an integer property rounds a
  number result (`order: calc(1.5)` is 2), as browsers do; `calc(1px / 0)` is
  the largest length. `abs()`, `round()`, `sin()` and the other CSS math
  functions are not supported. Expressions have at most 48 terms and
  nest 16 deep.
- Limits: lengths and numbers are clamped to ±33554431 (2^25 - 1; px, or
  the factor of `em`/`rem`/`%`/`vw`...), the size Chromium's layout saturates
  at, so a huge or infinite value (a very long digit string) lays out as that
  size instead of failing; angles (as degrees), percentages in positions and
  filters, `tab-size` and border-image numbers are clamped the same. Font sizes top out at 10000px (as in Blink),
  whatever the unit. A glyph whose bitmap would be wider or taller than 2048px
  (text from about 2000px up, the size of the GPU's glyph atlas) is drawn as
  tiles of its mask instead, only those in view (a text shadow's too, still
  blurred), so its cost follows the area it covers on screen.
  Blur sigmas are limited where noted (`filter`, `backdrop-filter`,
  `text-shadow`).
- Colors: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `currentcolor`,
  `transparent`, all 148 CSS named colors (any case: `RebeccaPurple`), and
  the CSS Color 4 functions: `rgb()`/`rgba()` and `hsl()`/`hsla()` (comma or
  space syntax), `hwb()`, `lab()`, `lch()`, `oklab()`, `oklch()`,
  `color()` (`srgb`, `srgb-linear`, `display-p3`, `xyz`, `xyz-d50`,
  `xyz-d65`) and `color-mix()` (in `srgb`, `srgb-linear`, `lab`, `lch`,
  `oklab`, `oklch`, `hsl`, `hwb`, `display-p3`, `xyz*`; hue methods only in
  `hsl`, `hwb`, `lch`, `oklch`; a gray, white, black or `transparent` has no
  hue there, so the mix takes the other color's), with optional
  `/ alpha` and `none`. A `none` component counts as 0, but in a
  `color-mix()` it takes the other color's value, also from the matching
  component of another space (`hsl(none 100% 50%)` mixed in `oklch` keeps
  the other color's hue), as CSS Color 4 interpolates. Colors are sRGB with
  8 bits per channel: out-of-gamut colors are clipped per channel. A
  `color-mix()` mixes its colors as written, unclipped and unrounded (also a
  `color-mix()` inside it), and only its result is clipped and rounded. As
  CSS parses them, `rgb()`, `hsl()` and `hwb()` components are clamped to
  their range, the lightness of `lab()`, `lch()`, `oklab()` and `oklch()` to
  0..100%, and a negative chroma is 0; a component past ±1e12 counts as that.
  Relative colors, `rgb(from <color> r g b / alpha)` and the same with
  `hsl()`, `hwb()`, `lab()`, `lch()`, `oklab()`, `oklch()` and `color()`
  (`color(from <color> display-p3 r g b)`, `xyz x y z`), convert the
  origin color to the function's space and name its channels: `r g b` as
  0 to 255 in `rgb()`, `h` in degrees, `s l w b` as 0 to 100 in `hsl()` and
  `hwb()`, `l a b` and `l c h` as in `lab()`, `lch()`, `oklab()` and
  `oklch()` (`oklch(from var(--accent) calc(l + 0.1) c h)` is a lighter
  accent), and `alpha` as 0 to 1. A component is a keyword, a number, a
  percentage, an angle, `none` or a `calc()`, `min()`, `max()` or `clamp()`
  over the keywords; an omitted alpha is the origin's. The origin is any
  color, also a variable. Color functions nest at most 32 deep. An
  out-of-gamut origin converts to `hsl()` and `hwb()` keeping the values past their range (no clipping before the
  components are read, as in CSS Color 4's conversions and Chromium), so
  `hsl(from lch(40 50 250) h s l)` is the origin back, clipped only at the
  end. `currentcolor` may be the origin or inside `color-mix()` and
  relative colors anywhere in `color`, `background-color`, the border,
  outline, caret, accent, scrollbar and text-decoration colors: it is the
  element's own `color` (the parent's for `color` itself), found when the
  style is computed (a derived color follows the `color` it was computed
  with, not one that is mid-transition). Elsewhere (shadows, gradients,
  filters) it is a style error.

## Properties

| Property | Values | Notes |
|---|---|---|
| `display` | `flex` \| `grid` \| `none` (`inline-flex`, `inline-grid` as `flex`, `grid`) | Every container is a flex container, or a grid container with `grid` (see Grid). Leaf kinds (text, button, ...) ignore `grid` |
| `flex-direction` | `row` \| `column` \| `row-reverse` \| `column-reverse` | Default: `row` for `row`, `column` otherwise. The reversed ones run their items from the main end (the right, or the left in `direction: rtl`; the bottom), auto margins and `flex-start`/`flex-end` with them, while `start`/`end` stay the writing mode's; their scroll origin is that end too (the overflow lies before the start, as in browsers) |
| `flex-wrap` | `nowrap` \| `wrap` \| `wrap-reverse` | Items break into lines where the next would overflow; each line flexes and justifies alone, items align within their line. A column wraps only against a definite `height` or `max-height` (in px), as in CSS, and its lines come from the items' heights at their preferred widths (within its own `width` or `max-width` in px) |
| `flex-flow` | direction and wrap, either order | Shorthand for the two above |
| `align-content` | `normal` `stretch` `flex-start` `start` `center` `flex-end` `end` `space-between` `space-around` `space-evenly` | Spreads a wrapping container's lines across; `normal` = `stretch` (lines share the free space); in `wrap-reverse`, `flex-start` and `flex-end` swap with the lines while `start` and `end` stay the writing mode's. No effect without `flex-wrap`. In a grid: distributes the rows (`normal`/`stretch` grow `auto` rows) |
| `width`, `height` | length \| % \| `auto` \| `min-content` \| `max-content` \| `fit-content` | Border-box unless `box-sizing: content-box`. The keywords size the box by its content, never stretched: along the inline axis (`width` in horizontal writing) `min-content` is its narrowest (the longest word), `max-content` its widest (no wrapping), `fit-content` the widest within the room, down to the narrowest; along the block axis each is the content's height. In a flex line the item still shrinks down to its automatic minimum, as in CSS. `fit-content(<length>)` is not supported. A percentage height (or minimum, maximum, `row-gap`) needs a definite height around it, as in CSS (a height in px, a stretched or flexed one in a definite column, the window's); without one it is `auto` (a gap 0) |
| `box-sizing` | `border-box` \| `content-box` | Whether `width`/`height`, `min-*`, `max-*` and `flex-basis` size the border box or the content box. Initial `border-box` (CSS: `content-box`) |
| `min-width`, `min-height` | length \| % \| `auto` | `auto` = content size. A percentage counts 0 where what it is of is not known yet (a parent sized by its content): `max(100px, 20%)` is 100px there |
| `max-width`, `max-height` | length \| % \| `none` | |
| `flex` | `none` \| `auto` \| grow [shrink] [basis] \| basis | `flex: 1` = `1 1 0%`, as in browsers: in a column of auto height the item is as tall as its content |
| `flex-grow`, `flex-shrink` | number | Factors that sum to less than 1 hand out only that fraction of the free space (`flex-grow: 0.5` on the only item takes half of it), as in CSS Flexbox 9.7 |
| `flex-basis` | length \| % \| `auto` \| `content` \| `min-content` \| `max-content` \| `fit-content` | `content` = `max-content`: the item's content size, whatever its `width`/`height` (with `auto` a definite width or height is the basis). A percentage of a height that is not definite is `content` |
| `gap`, `row-gap`, `column-gap` | length \| % | `gap: row column`. A percentage is of the content box's width (`column-gap`) or height (`row-gap`) as laid out, and counts as 0 in the box's own intrinsic size (as in Chromium: a box sized by its content then makes room for the gaps out of its items) |
| `order` | integer | Flex items and grid auto-placement go by `order`, then tree order. Painting, hit testing, focus order and the snapshot stay in tree order (CSS paints in `order` order) |
| `aspect-ratio` | `auto` \| ratio (`w [/ h]`) \| `auto` and a ratio | A box with one size definite gets the other through the ratio: the width from a definite height (its own, one it stretches to across a row or between `top` and `bottom`, or one it flexes to: `flex: 1` in a column of definite height), the height from the width layout gave it. Visible content can make it bigger, and that size is its automatic minimum (with `overflow` other than visible, or a `min-height`, the ratio holds). Stretching across a flex line wins over the ratio; `box-sizing` picks the boxes it relates (`auto` and a ratio: always the content boxes). On images, a ratio without `auto` replaces the natural one |
| `justify-content` | `normal` `stretch` `flex-start` `start` `left` `center` `flex-end` `end` `right` `space-between` `space-around` `space-evenly` | Flex: `normal` and `stretch` are `flex-start`; `flex-start`/`flex-end` follow a reversed direction, `start`/`end` do not; `left` and `right` are the window's sides whatever the `direction`, and `start` in a column. Grid: distributes the columns (`normal`/`stretch` grow `auto` columns) |
| `align-items` | `normal` `flex-start` `start` `self-start` `center` `flex-end` `end` `self-end` `stretch` `baseline` | Default `stretch` (`normal`). In `wrap-reverse`, `flex-start` is the line's end and `flex-end` its start; `self-start` and `self-end` are of the item's own `direction`. `baseline` (first baseline): across a flex row, or along a grid's rows (items starting in the same row), items sit so their first baselines line up, and the line or row grows to hold what reaches above and below it. A box's first baseline is its first line of text's (a button's, an input's or a checkbox label's where its text paints), a flex row's baseline-aligned items' (else its first item's), a column's or a grid's first item's; a box without text takes its bottom edge. Along a column's items, and in vertical writing, `baseline` is `start`. `first`/`last baseline` are not supported |
| `align-self` | `auto` or an `align-items` value | |
| `justify-items`, `justify-self` | as `align-items` (`justify-self`: also `auto`), plus `left`, `right`, `legacy` | Grid items along the row; default `stretch`. With `align-self`, also an absolute box between both insets (see Positioning) |
| `place-items`, `place-self`, `place-content` | align [justify] | Shorthands: the align-*, then the justify-* value (the same when one) |
| `grid-template-columns`, `grid-template-rows` | `none` \| track list | See Grid |
| `grid-template-areas` | `none` \| strings | See Grid |
| `grid-auto-columns`, `grid-auto-rows` | track sizes | Implicit tracks (default `auto`); several repeat in turn |
| `grid-auto-flow` | `row` \| `column`, and `dense` | |
| `grid-row-start`, `-end`, `grid-column-start`, `-end` | `auto` \| integer [name] \| name [integer] \| `span` [integer] [name] | Negative numbers count from the end of the explicit grid |
| `grid-row`, `grid-column`, `grid-area` | start [/ end], `grid-area` row-start / column-start / row-end / column-end | A missing end copies a name, else `auto` |
| `grid-template`, `grid` | `none` \| rows / columns \| areas with row sizes [/ columns]; `grid` also `rows / auto-flow [dense] [auto-columns]` and `auto-flow [dense] [auto-rows] / columns` | Shorthands |
| `padding`, `padding-*` | 1–4 lengths \| % | % of the containing block's width (a grid item's: its area's), on every side (as CSS). They count as 0 in the sizes of the boxes around it; the box itself grows by them |
| `margin`, `margin-*` | 1–4 lengths \| % \| `auto`, may be negative | % as `padding`. `auto` margins of flex items take the line's positive free space first (equally, before `justify-content`) and, across, center or push the item and keep it from stretching; the same in grid areas. On an absolutely positioned box between both insets (`left` and `right`, or `top` and `bottom`) they share the space its size leaves: both center it, one takes it all (an overflowing box centers vertically but keeps to its containing block's start side horizontally, as CSS 2.1); otherwise `auto` is 0 |
| `border` | width style color, any order | All four sides. Style defaults to `none` as in CSS, so `border: 1px red` draws nothing |
| `border-top`, `border-right`, `border-bottom`, `border-left` | width style color, any order | One side |
| `border-width`, `border-*-width` | 1–4 lengths \| `thin` `medium` `thick` | Initial `0` (CSS: `medium`): a `border-style` alone draws nothing. Layout keeps a fraction (`1.5px`), which browsers round down to a whole px |
| `border-style`, `border-*-style` | 1–4 of `none` `hidden` `solid` `dotted` `dashed` `double` `groove` `ridge` `inset` `outset` | `none`/`hidden` make the side's width 0. Sides meet on the line from the outer to the inner corner. Dashes are 2× the width with 1× gaps (3× and 2× under 3px), dots as wide as the line (round from 4px) with equal gaps, both stretched so a side starts and ends on one, as Chromium fits them; a dot's position can differ from a browser's by a pixel on thin borders, and dashes run straight along rounded corners. `double`: lines of a third of the width (rounded), solid under 3px. `groove`/`ridge`/`inset`/`outset` shade with Chromium's dark and lit faces (very dark colors lighten both, very light ones keep the lit face) |
| `border-color`, `border-*-color` | 1–4 colors | Default `currentcolor` |
| `border-radius`, `border-*-*-radius` | 1–4 lengths \| % [`/` 1–4 lengths \| %]; a corner: x [y] | Elliptical corners; % of the box's width (x) and height (y), so `50%` makes an ellipse. Overlapping radii scale down together (CSS). The corners outside them take no pointer: clicks and hover go to what is behind. Content and clips inside the border use the radii less the border, per axis |
| `border-image` | `source \|\| slice [/ width \| / width? / outset]? \|\| repeat` | Shorthand for the five below; `border` resets them (CSS) |
| `border-image-source` | `none` \| an image (`url()` or a gradient) | Drawn instead of the border's styles once it loads (a missing image leaves the styles); not clipped by `border-radius`. A gradient's own size is the border image area |
| `border-image-slice` | 1–4 numbers (image px) \| %, and `fill` | Where the image is cut into corners, edges and the middle (drawn with `fill` only). Default `100%` |
| `border-image-width` | 1–4 numbers (times the border width) \| lengths \| % (of the area) \| `auto` (the slice) | The corners' and edges' size; scaled down together when they overlap. Default `1` |
| `border-image-outset` | 1–4 numbers (times the border width) \| lengths | How far the image reaches past the border box (ink, not layout). Default `0` |
| `border-image-repeat` | 1–2 of `stretch` `repeat` `round` `space` | How edges (and the middle) fill their side: stretched, repeated from the center out, a whole number scaled to fit, or whole tiles spread with even gaps (a spaced tile can sit a sub-pixel off a browser's). Slices are sampled on their own (no bleeding from neighbors); a conic gradient scaled unevenly keeps its angles |
| `background` | layers, comma-separated: `[image] [position [/ size]] [repeat] [attachment] [box [box]]`, a color in the last | Shorthand for all the `background-*` below (see Backgrounds); `none` clears them |
| `background-color` | color | Paints under all image layers, clipped like the last layer (`background-clip`) |
| `color` | color | |
| `opacity` | number \| % | Applies to the box and everything in it as one image (a stacking context composited as a group), so overlapping children do not show through each other. Below 1 makes a stacking context; 0 paints nothing but still hits |
| `mix-blend-mode` | `normal` `multiply` `screen` `overlay` `darken` `lighten` `color-dodge` `color-burn` `hard-light` `soft-light` `difference` `exclusion` `hue` `saturation` `color` `luminosity` `plus-lighter` | Blends the box (as a group) with what its stacking context painted under it. Makes a stacking context |
| `isolation` | `auto` \| `isolate` | `isolate` makes a stacking context, so blending inside it sees only its content |
| `will-change` | `auto` \| property names, comma-separated | Naming a property that can make a stacking context (`opacity`, `transform`, `translate`, `rotate`, `scale`, `filter`, `backdrop-filter`, `isolation`, `mix-blend-mode`, `clip-path`, `mask`, `z-index`, `position`) makes one now; transform-like and filter names also make a containing block for absolute and fixed descendants. Other names do nothing |
| `filter` | `none` \| functions, space-separated: `blur(length)` `brightness()` `contrast()` `grayscale()` `invert()` `opacity()` `saturate()` `sepia()` (number \| %) `hue-rotate(angle)` `drop-shadow(x y [blur] [color])` | The box and everything in it as one image, run through the functions in order (color functions on sRGB values, as Chromium does); blurs and shadows reach past the box, but not past its clipping ancestors (`overflow` other than `visible`, rounded or not), which cut the filtered result as they cut the box. Under a `transform` offsets and blurs turn and scale with the box (a blur by the smaller of the scales along x and y). `blur()` and drop-shadow's blur are standard deviations, at most 532 device px (Skia's limit for blur filters; a larger value blurs by 532px, the same on the CPU and the GPU); from about 6px up the blur is computed on a downsampled pyramid, within 2/255 of the exact Gaussian on each channel). Makes a stacking context and a containing block for absolute and fixed descendants. Animatable when both lists have the same functions. `url()` (SVG filters) is an error; up to 8 functions |
| `backdrop-filter` | as `filter` | What is painted under the box, within its rounded border box, run through the functions (blurs mirror the edges of the box; a drop-shadow's outside is transparent, as in `filter`) and drawn under its background; the box's opacity applies to it too. Makes a stacking context and a containing block |
| `clip-path` | `none` \| basic shape \[box\] \| box. Shapes: `inset(t [r b l] [round radii])` `rect(t r b l [round radii])` (`auto` sides) `xywh(x y w h [round radii])` `circle([r] [at position])` `ellipse([rx ry] [at position])` (radii: length \| % \| `closest-side` \| `farthest-side`) `polygon([nonzero \| evenodd,] x y, …)` `path([nonzero \| evenodd,] "svg path data")`. Box: `border-box` (default) `padding-box` `content-box` `margin-box` (`fill-box` `stroke-box` `view-box` are the border box) | The box and everything in it, as one image, cut to the shape (anti-aliased). Lengths are in the reference box: % of its width for x, of its height for y; a circle's % of its diagonal / √2; `round` % of the reference box. Path data takes every command (`M L H V C S Q T A Z`, relative too), each subpath closed, its curves drawn within 1/8 of a device px at any size and transform; after `Z` only a command may follow (a number is an error, as in CSS, where an invalid path makes the declaration invalid). A bare box clips to its rounded shape. The pointer passes through where it clips. Makes a stacking context. `url()` (SVG clip paths) is an error |
| `mask` | layers, comma-separated: `[image] [position [/ size]] [repeat] [box [box \| no-clip]] [composite] [mode]` | Shorthand for all the `mask-*` below; a layer without a box is positioned and clipped in the border box. The keywords (composite, mode, `no-clip`, boxes) stand between the parts, not inside a position or a repeat pair; `scroll` and `fixed` are errors |
| `mask-image` | `none` \| image (as `background-image`), comma-separated | The box and everything in it, as one image, is multiplied by the mask: its layers composited bottom to top (`mask-composite`), each by its alpha or luminance (`mask-mode`). Layers place and repeat like background layers. Masks do not affect hit testing. Makes a stacking context unless every layer is `none` |
| `mask-mode` | `match-source` \| `alpha` \| `luminance`, per layer | `match-source` is `alpha` for images and gradients; `luminance` uses the layer's luminance times its alpha |
| `mask-repeat` `mask-position` `mask-size` | as `background-repeat`, `-position`, `-size`, per layer | |
| `mask-origin` | `border-box` (default) `padding-box` `content-box` (`fill-box` `stroke-box` `view-box`: border box), per layer | The box a layer is positioned in |
| `mask-clip` | as `mask-origin` \| `no-clip`, per layer | The box a layer paints within (`border-box` by default) |
| `mask-composite` | `add` (default) \| `subtract` \| `intersect` \| `exclude`, per layer | How a layer combines with the layers under it: over them, cut out of them (source-out), where both are (source-in), or either but not both (xor). The bottom layer's is unused |
| `font` | `[style] [small-caps] [weight] [stretch keyword] size[/line-height] family` \| `caption` `icon` `menu` `message-box` `small-caption` `status-bar` | Shorthand: sets `font-style`, `font-variant-caps`, `font-weight`, `font-stretch`, `font-size`, `line-height`, `font-family` and resets the other `font-variant-*` longhands, `font-variation-settings` and `font-optical-sizing`; `normal` resets one of the first three. The system keywords set the initial font (Inter). `bolder`/`lighter` are rejected |
| `font-family` | list of names | Generic families (bare identifiers; a quoted `"serif"` is a family name): `sans-serif`, `system-ui` and `ui-sans-serif` are Inter. The others, `serif` (`ui-serif`), `monospace` (`ui-monospace`), `cursive`, `fantasy`, `ui-rounded`, `emoji`, `math` and `fangsong`, are, in this order: a family the app registered under that name (`add_font(ui, "monospace", ...)`, `@font-face { font-family: monospace }`: the way a web build, which has only the fonts it is given, gets one); on the desktop a system font: the first family of the generic's preference list that the system has (found by its file name under the font directories, then its `name` table; all its weights and styles; `monospace`: DejaVu Sans Mono, Liberation Mono, Noto Sans Mono, Cousine, Inconsolata, Ubuntu Mono, Source Code Pro, Fira Mono and Code, JetBrains Mono, Hack, Menlo, SF Mono, Monaco, Consolas, Andale Mono, Courier New, Nimbus Mono, Courier; `serif`: DejaVu Serif, Liberation Serif, Noto Serif, Tinos, Times New Roman, Nimbus Roman, Source Serif, Georgia, Times, New York; `cursive`: Z003, Comic Neue, Comic Sans MS, URW Chancery, Zapf Chancery, Apple Chancery, Zapfino, Segoe Script, Brush Script; `fantasy`: Impact, Copperplate, Papyrus, Herculanum, Haettenschweiler, Chalkduster, Luminari; the lists of `ui-rounded`, `emoji`, `math` and `fangsong` are in `font_generic.odin`), else the first font whose file name holds a word the generic stands for (`mono`, `serif`, `script`...); else Inter, so a generic never leaves a list without a font. With `no_system_fonts` and on the web they are Inter unless registered. The first available family draws the text; characters it lacks come from the next listed family that has them, then (desktop) from the system's fonts (fontconfig's directories: CJK, emoji, other scripts), color emoji (CBDT, sbix, COLR) included; emoji presentation sequences prefer a color font. With `line-height: normal` a line grows to the tallest font it uses. In the browser only listed families (`@font-face`, `add_font`) are used |
| `font-size` | length \| % | At most 10000px (see Limits under Values) |
| `font-weight` | `normal` \| `bold` \| 1–1000 | Picks the family's face as CSS Fonts 4 does: one registered for the weight (or a range holding it), else for 400 to 500 the heavier faces up to 500 (nearest first), then the lighter ones, then those over 500; below 400 the lighter ones first, over 500 the heavier ones first. A variable font registered for a range is instanced at the weight |
| `font-stretch` | `normal` \| `ultra-condensed` … `ultra-expanded` \| % | Inherited. Picks the family's face registered for that width (`gler.add_font(..., stretch = 75)`, `@font-face { font-stretch }`, or a range holding it), else for 100% or less the narrower faces first (nearest first), over 100% the wider ones first; before matching style and weight. A variable font registered with a stretch is instanced at that `wdth`. Nothing is synthesized |
| `font-style` | `normal` \| `italic` \| `left` \| `right` \| `oblique [angle]` | Inherited. `left` and `right` (CSS Fonts 4) are italic of one lean: an italic face that leans clockwise (`left`) or counter-clockwise (`right`), else an oblique of +14deg or -14deg. Uses a face registered with `gler.add_font(..., italic = true)` or an `@font-face` italic or oblique face (matched by angle: `@font-face` above); without one (the bundled Inter has none) the upright glyphs are slanted, 14deg for `italic` and bare `oblique` (as browsers synthesize), the given angle (-90deg to 90deg) for `oblique <angle>`. Advances do not change |
| `font-variation-settings` | `normal` \| `"tag" <number>`, comma-separated, at most 8 | Inherited, animatable (lists of the same axes interpolate axis by axis, values to 1/32). Sets the axes of a variable font (`gvar` and CFF2) over those `font-weight`, `font-stretch`, `font-style` and `font-optical-sizing` give, each clamped to the axis's range; a tag the font lacks is ignored, an axis named twice takes the last value. Text and its line metrics follow the instance (`HVAR`, `gvar`, `MVAR`). A variable face is instanced per distinct list (with the weight, stretch and angle roundings above), at most 192 instances per UI, past which the nearest one made serves. Not applied to system fallback fonts |
| `font-optical-sizing` | `auto` \| `none` | Inherited. `auto` (initial) sets an `opsz` axis to the font size in CSS px (rounded to a whole px for instancing); `none` leaves it at the default. `font-variation-settings: "opsz" n` overrides either |
| `font-variant` | `normal` \| `none` \| values of the longhands below and `font-variant-numeric`, any order | Shorthand for `font-variant-ligatures`, `-caps`, `-numeric`, `-east-asian` and `-position`; `none` turns ligatures off. `font-variant-alternates` is not supported |
| `font-variant-ligatures` | `normal` \| `none` \| `[no-]common-ligatures` `[no-]discretionary-ligatures` `[no-]historical-ligatures` `[no-]contextual` | Inherited. OpenType `liga`/`clig`, `dlig`, `hlig`, `calt`; letter-spacing turns common ligatures off anyway |
| `font-variant-caps` | `normal` \| `small-caps` `all-small-caps` `petite-caps` `all-petite-caps` `unicase` `titling-caps` | Inherited. OpenType `smcp`, `c2sc`, `pcap`, `c2pc`, `unic`, `titl`: only from a font that has them (Inter does not; browsers synthesize small caps, Gler does not) |
| `font-variant-east-asian` | `normal` \| `jp78` `jp83` `jp90` `jp04` `simplified` `traditional` (one), `full-width` `proportional-width` (one), `ruby` | Inherited. The OpenType feature of the same name (`smpl`, `trad`, `fwid`, `pwid`) |
| `font-variant-position` | `normal` \| `sub` \| `super` | Inherited. OpenType `subs`/`sups` (Inter has both); no synthesized smaller glyphs for fonts without them |
| `font-variant-numeric` | `normal` \| `lining-nums` `oldstyle-nums` `proportional-nums` `tabular-nums` `diagonal-fractions` `stacked-fractions` `ordinal` `slashed-zero`, one per group | Inherited. Turns on the OpenType features (`lnum` `onum` `pnum` `tnum` `frac` `afrc` `ordn` `zero`); a font without one ignores it. Inter has `tnum`, `zero`, `frac` and `ordn` |
| `font-feature-settings` | `normal` \| `"tag" [on \| off \| integer]`, comma-separated (8 at most) | Inherited. OpenType features by tag, applied after (and overriding) the ones `font-variant-*` turns on. Inter's include `ss01`–`ss08`, `cv01`–`cv14`, `case`, `dlig` |
| `letter-spacing` | `normal` \| length, may be negative | Inherited (as px). Added after every grapheme, the last one too, as browsers do (in right-to-left text on its left, a ligature's for all its graphemes); carets, selection and wrapping follow it. Turns optional ligatures and contextual alternates off (Inter's `->` arrow too) |
| `line-height` | `normal` \| number \| length \| % | Numbers inherit as factors |
| `text-align` | `left` `start` `center` `right` `end` `justify` | `start` and `end` follow `direction`; `left` and `right` do not. `justify` widens a wrapped line's spaces and no-break spaces (not the hanging ones) to fill it, as does line-clamp's last line with its "…" (CSS Overflow 4); a paragraph's last line aligns by `text-align-last`. Carets, selections and hit testing follow the widened spaces. Inherited |
| `text-align-last` | `auto` \| `start` `center` `end` `left` `right` `justify` | The alignment of a paragraph's last line (before a `\n` or the end); `auto` is `text-align`, `start` for `justify`. Inherited |
| `text-indent` | length \| % (of the content width), may be negative | The first line starts this far in from its start side and wraps that much narrower; counts in min- and max-content. Inherited |
| `text-transform` | `none` \| `uppercase` \| `lowercase` \| `capitalize` | Changes how a text node shows (not fields' values, not copied text). Applied character by character: a mapping that would change a character's byte length keeps the character (so `ß` stays `ß`, where browsers write `SS`). `capitalize` uppercases the first letter of each word (an apostrophe does not start one). Inherited |
| `word-spacing` | `normal` \| length, may be negative | Added after every space (U+0020, U+00A0; not one a combining mark is on, a symbol showing the mark); carets, selection and wrapping follow it. Inherited |
| `tab-size` | number (of spaces) \| length | A tab advances to the next multiple of it from its line's start (a space's width includes letter- and word-spacing); default 8; `0` makes a tab zero-wide. Control characters other than a tab paint nothing and take no room. Inherited |
| `word-break` | `normal` \| `break-all` \| `keep-all` \| `break-word` | `break-all` lets lines break between any two letters or digits (no-break spaces, punctuation and soft hyphens keep their rules); `keep-all` keeps letters together (CJK words break only at spaces and punctuation); `break-word` is `normal` with `overflow-wrap: anywhere`. Inherited |
| `hyphens` | `manual` (initial) \| `none` \| `auto` | Soft hyphens (U+00AD) never show, except as the hyphen (U+2010, or `-`) ending a line broken there; `none` never breaks there. `auto` also hyphenates words by the TeX patterns of the text's language (its node's `lang`, a span's own too, else its nearest ancestor's, the root's for the document; `set_lang`): US English where none is set or it is English (at least 2 letters before and 3 after a break); others the app adds (`add_hyphenation`, or `gler/hyphen`'s German, French, Spanish and Turkish, 2 and 2), and text in a language without patterns is not hyphenated. A word with a soft hyphen, or a letter the patterns lack (an accented letter in English), is left as written (curly quotes, dashes, an ellipsis or a no-break space beside it do not count). A hyphenation point is used only when no other break fits; it counts in min-content. Inherited |
| `line-clamp` | `none` \| integer | Shows at most that many lines; the last one ends in "…" (after its hanging spaces), aligned by `text-align` within its box: justified, it is cut to leave room for the "…" and then justified with it (its spaces before the "…" all widen), as CSS Overflow 4 has alignment and justification measure the ellipsis with the line's content. The box is as tall as the lines shown. Not inherited |
| `direction` | `ltr` \| `rtl` | The paragraph direction for bidi text (Unicode bidi: right-to-left runs show reversed, numbers stay left to right), the side `text-align: start` aligns to, and the order of a flex row's or a grid's items and a column's start side (`rtl`: from the right; margins keep their physical sides, and an overflowing box scrolls leftward from its right edge). An input's right-to-left text that fits sits at its right end; longer, it shows its start while it is not edited. In fields Left and Right go through the text in this direction, also over words of the other one, as in Chromium. Inherited |
| `writing-mode` | `horizontal-tb` \| `vertical-rl` \| `vertical-lr` \| `sideways-rl` \| `sideways-lr` | Inherited. In a vertical mode lines run top to bottom (bottom to top in `sideways-lr`) and stack right to left (`-rl`) or left to right (`-lr`), and the box lays out its subtree with logical axes: `width`/`height`, margins, paddings, borders and insets stay physical, while flex rows, columns, grids, `text-align` and line wrapping follow the inline (vertical) and block (horizontal) axes. A vertical box of another direction inside a vertical one (`vertical-lr` or `sideways-lr` in `vertical-rl`, `vertical-rl` in `vertical-lr`) lays out its subtree in its own direction, in its parent's axes, as Chromium (`sideways-rl` in `vertical-rl` lays out as `vertical-rl`; only its glyphs turn). A box whose writing mode is orthogonal to its parent's, a vertical one in horizontal layout or a `horizontal-tb` one in a vertical box, nested to any depth (CSS Writing Modes 4 §7, orthogonal flows), lays out its subtree on its own, in its own mode, and sits in its parent's flow by its physical size: with an auto inline size (a vertical box's `height`, a horizontal one's `width`) it fits its content's inline size, up to its containing block's definite size along that axis (a definite or % size, or a flex line's definite size it stretches across); as an item of a flex column, it takes its max-content inline size (its flex base size, unless a `flex-basis` gives one); else it fits the window's size along that axis (as Chromium), capped by its parent's px max-size there, within its own min-/max- size. Laid out in the available space, its block size is its contribution to its parent's size along its parent's inline axis; at its own inline size, its minimum there. A parent that gives it another inline size than it fitted (a flex container shrinking, growing or stretching it) lays it out again at that size, as Chromium (up to two more layout runs), so its lines wrap within its final box; as a flex column's item it shrinks no smaller than its min-content inline size; its own % paddings and margins are of its parent's inline size; its % width and height of its containing block's. Images keep their natural width and height. Carets, selections, hit testing, decorations, text shadows (offsets in window directions) and the IME's caret area follow the text. In a vertical field Up/Down move the caret along the line and Left/Right across lines (`vertical-rl`: Left goes to the next line). Scroll containers whose content starts at the right (`-rl` blocks) or bottom (`sideways-lr` lines) scroll toward the left or top, a virtual `list` builds and scrolls its rows along the block axis (horizontally) and a textarea's text and scrollbar scroll across; the wheel's horizontal delta scrolls them. Limits: a box laying out its subtree on its own (orthogonal, or of another direction) contains its absolutely positioned descendants; content overflowing a vertical box's start side (the right of `vertical-rl`) does not scroll; PageUp/PageDown and selection autoscroll stay vertical outside textareas; dropdown popups, dialogs and tooltips inside a vertical box are placed as in horizontal layout; no `text-combine-upright` |
| `text-orientation` | `mixed` \| `upright` \| `sideways` | Inherited. In `vertical-rl`/`-lr`: `mixed` stands CJK, kana, Hangul, fullwidth forms, emoji and other pictographs upright (Unicode Vertical_Orientation, by block) and turns the rest a quarter turn clockwise; `upright` stands every glyph up; `sideways` turns every glyph. Upright glyphs advance by the font's vertical metrics (`vmtx`, a variable font's at its instance through `VVAR` or `gvar`; else its ascent plus descent, a variable font's at its instance by `MVAR`, rounded to whole px, as browsers) and use its `vert` forms (vertical punctuation); they center on the primary font's central baseline. Runs of different sizes on a line share that baseline too (with `sideways` the usual one). `sideways-*` modes turn every glyph |
| `content` | `normal` \| `none` \| strings, `attr(name)`, `counter(name[, style])`, `counters(name, "sep"[, style])`, `open-quote`, `close-quote`, `no-open-quote`, `no-close-quote`, `url(...)`, in sequence | `::before`/`::after` only (see Pseudo-elements). `attr()` reads `id`, `class`, `placeholder`, `title` (the tooltip) and `value` (the text); others are empty. Counter styles: `decimal`, `decimal-leading-zero`, `lower-roman`, `upper-roman`, `lower-alpha`/`-latin`, `upper-alpha`/`-latin`, `lower-greek`, `disc`, `circle`, `square`, `none`. Alternative text after `/` is accepted and not shown. Not inherited |
| `quotes` | `auto` \| `none` \| pairs of strings | The marks `open-quote`/`close-quote` write, by nesting depth (the last pair beyond it); `auto` is English (“ ” then ‘ ’). Inherited |
| `counter-reset` | `none` \| names, each with an optional integer (0) | Starts a new counter for the box, its descendants and later siblings (CSS 2.1 scoping; a reset on a sibling replaces the counter). Counters run in document order: a box, its `::before`, its children, its `::after`; `display: none` boxes take no part |
| `counter-increment` | `none` \| names, each with an optional integer (1) | Adds to the innermost counter of that name (one starts at 0 when there is none). Applied after `counter-reset`, before `counter-set` |
| `counter-set` | `none` \| names, each with an optional integer (0) | Sets the innermost counter of that name |
| `container-type` | `normal` \| `size` \| `inline-size` | `size` and `inline-size` make the box a size container for `@container` size queries and container units (see At-rules); `normal` (every element) is a container for style queries only, found by name with a `container-name`. A size container is size-contained along those axes (`size`: both; `inline-size`: its inline axis, the width in horizontal text): its content adds nothing to its size there, so without a `width`/`height` or a flex or grid size it is as big as its padding and border. Its block size still follows its content with `inline-size`. Style containment is not applied: counters and quotes inside it continue those outside. Not inherited |
| `container-name` | `none` \| names | The names `@container name (...)` finds it by (also with `container-type: normal`, for style queries and queries giving only a name). Not inherited |
| `container` | `name [/ type]` \| `none [/ type]` | Shorthand for `container-name`, then `container-type` (`normal` when left out) |
| `text-decoration` | lines, style, color and thickness, any order | Shorthand for the four below |
| `text-decoration-line` | `none` \| `underline` `overline` `line-through`, combined | Not inherited, but propagated as in CSS: in-flow descendants draw their ancestors' decorations, each in its own color and style (up to 4), under their own; absolute and fixed boxes do not get them, and a field's value shows only the field's own. Underlines and overlines paint under the glyphs, line-through over them, from the trailing edge of hanging spaces. `blink` is rejected |
| `text-decoration-style` | `solid` `double` `dotted` `dashed` `wavy` | Dots are round, a thickness apart; dashes 3 thicknesses long, 2 apart; waves 6 thicknesses + 2px long |
| `text-decoration-color` | color | Defaults to `currentcolor` |
| `text-decoration-thickness` | `auto` \| `from-font` \| length \| % (of 1em) | `auto`: a tenth of the font size; `from-font`: the font's underline (`post`) or strikeout (`OS/2`) thickness; drawn in whole device pixels, at least 1. Placed as Chromium does: an underline half its thickness (at least 1px) below the baseline, a line-through centered on the font's strikeout position (it can sit a pixel off Chromium's), an overline resting on the text's top. Underlines do not skip descenders (no `text-decoration-skip-ink`) |
| `text-shadow` | `none` \| comma-separated `x y [blur] [color]` (color first or last; at most 4) | Inherited and animatable. Painted under all of the text and its decorations (a span's, `::before`'s or `::after`'s under its line's text: a paragraph of spans paints a line at a time), the first shadow on top; the blur radius is 2 sigma, at most 128px (sigma 64; larger values blur by that: a blurred glyph's mask grows by 3 sigma on every side, so it is bounded, and past text size the blur is nearly flat anyway). Sigmas share cached glyph masks in steps (1/8 px up to 8px, then 6%), so a transition costs a bounded number of masks. Each glyph blurs on its own, so where two glyphs' blurs overlap the shadow is a little lighter than a browser's; decorations' shadows are sharp. The color defaults to `currentcolor`, an inheriting element's own |
| `outline` | width style color, any order | Drawn outside the border box (not part of layout), over the node's content, following its rounded corners |
| `outline-width` | length \| `thin` `medium` `thick` | |
| `outline-style` | `none` \| `auto` \| a `border-style` but `hidden` | Default `none`; `auto` draws solid |
| `outline-color` | color | Defaults to `currentcolor` |
| `outline-offset` | length, may be negative | Gap between the border box and the outline |
| `caret-color` | color \| `auto` | Inputs: the caret; `auto` = `currentcolor`. Not inherited (CSS inherits it). The caret blinks (500 ms on, 500 ms off) and stays on after 10 s without changes |
| `accent-color` | color | Inputs and text nodes: the selection highlight, drawn under the text; use a translucent color. Default `rgba(47, 111, 237, 0.35)` |
| `color-scheme` | `normal` \| `light` \| `dark` \| `light dark` | Inherited. Which schemes the element is made for: `light dark` takes the user's (`prefers-color-scheme`), `normal` is light. `light-dark()` follows it, and with it Gler's built-in styles: `:root { color-scheme: light dark }` gives an app that sets no colors of its own a dark theme. An app with dark colors of its own says `dark`: buttons, fields and popups bring their own text color with their background, as in browsers, and would be light in it (`check` reports what cannot be read). `only` is accepted and does nothing. Not in `@keyframes` |
| `user-select` | `auto` \| `text` \| `none` \| `all` | Text nodes: whether the mouse can select their text (`auto` = yes); `all` selects the whole text on one click. Buttons never, inputs always. Inherited (CSS gives the same result through `auto`) |
| `overflow`, `overflow-x`, `overflow-y` | `visible` \| `hidden` \| `clip` \| `auto` \| `scroll` | Not `visible`: the box clips its children (and its own text) to its padding box, rounded by its `border-radius` (less its borders, as CSS), for painting and hit testing alike, and becomes a scroll container. `auto`/`scroll` scroll with the wheel, PageUp/PageDown and an overlay scrollbar (`scroll`: always shown; `auto`: while the box is hovered); `hidden`/`clip` only scroll into view (focus, `click`, `scroll SEL`). `visible` next to a non-visible axis computes to `auto`. Layers (positioned boxes, opacity, transform, z-index, filter) are cut like the flow, by every clipping ancestor in their clip chain. Nested rounded or rotated clips cut by all their shapes (their intersection), in painting and hit testing |
| `scrollbar-width` | `auto` \| `thin` \| `none` | Overlay scrollbar of a scroll container or textarea: 8px, 5px, or none (it still scrolls). Of `overflow: auto` it shows while the box is hovered and for 0.7s after the pointer left or the box last scrolled, fading out over 0.25s; a press on it is grabbed up to 12px from the box's edge; holding the track keeps paging. A finger scrolls the content instead: it presses no scrollbar, and a tap shows none |
| `scrollbar-color` | `auto` \| thumb track | Thumb, then track colors; `auto`: a translucent grey thumb, no track. Inherited |
| `cursor` | `[url(src) [x y],]* keyword`; keywords: all of CSS (`auto` `default` `none` `context-menu` `help` `pointer` `progress` `wait` `cell` `crosshair` `text` `vertical-text` `alias` `copy` `move` `no-drop` `not-allowed` `grab` `grabbing` `all-scroll` `col-resize` `row-resize`, the eight `*-resize` directions, `ew-resize` `ns-resize` `nesw-resize` `nwse-resize`, `zoom-in` `zoom-out`) | The mouse cursor over the node. `auto`: text over enabled fields and selectable text, `pointer` over an enabled clickable box (`gler.clickable`) and its content (but a field or control inside it), the arrow elsewhere. Images (names given to `gler.add_image`, else file paths) are tried in order, the first that loads shows with its hotspot at `x y` image pixels (default 0 0), at 1 image pixel per logical px (native: also a copy scaled to the display's whole scale factor); else the keyword. Native windows show the nearest system cursor for keywords the system lacks (`help`, `copy`, `alias`, `zoom-*`, `context-menu`: the arrow; `grab`, `grabbing`, `all-scroll`: move; `cell`: crosshair; `vertical-text`: text; `no-drop`: not-allowed). Inherited |
| `position` | `static` \| `relative` \| `absolute` \| `fixed` \| `sticky` | See Positioning |
| `top`, `right`, `bottom`, `left`, `inset` | length \| % \| `auto`, may be negative; `inset` takes 1–4 values like `margin` | Offsets of positioned boxes; % of the containing block (relative: of the parent's content box; sticky: of the scroll container's content box) |
| `inline-size`, `block-size`, `min-inline-size`, `min-block-size`, `max-inline-size`, `max-block-size` | as `width`/`height`, `min-*`, `max-*` | Logical properties (CSS Logical Properties 1), as all the rows below: each sets the physical property the element's own `writing-mode` and `direction` map it to (horizontal writing: `inline-size` is `width`; vertical: `height`), and shares its value with it: of the two, the declaration that wins the cascade (the more specific, else the later) counts. `inherit` takes the parent's value of that physical property. A logical name in `transition-property` transitions the physical property it sets |
| `margin-block`, `margin-inline`, `margin-block-start`, `-end`, `margin-inline-start`, `-end` | as `margin-*`; the shorthands take 1–2 values (start, end) | Block start/end: top/bottom in horizontal writing, right/left in `vertical-rl`; inline start/end: left/right, or right/left with `direction: rtl`, top/bottom in vertical writing |
| `padding-block`, `padding-inline`, `padding-block-start`, `-end`, `padding-inline-start`, `-end` | as `padding-*`; shorthands 1–2 values | |
| `inset-block`, `inset-inline`, `inset-block-start`, `-end`, `inset-inline-start`, `-end` | as `top`...; shorthands 1–2 values | |
| `border-block`, `border-inline` | width style color, any order | Both sides of the axis |
| `border-block-start`, `-end`, `border-inline-start`, `-end` | width style color, any order | One side |
| `border-block-width`, `-style`, `-color`, `border-inline-width`, `-style`, `-color`, and each side's (`border-inline-start-color`...) | as `border-*-width`, `-style`, `-color`; shorthands 1–2 values | |
| `z-index` | `auto` \| integer | Stacking order (see Positioning). Every box is a flex or grid item, so it applies without `position` too, as in CSS |
| `white-space` | `pre-wrap` \| `pre` | Text shows as written: spaces and `\n` are kept. `pre-wrap` (Gler's initial value) also wraps long lines at Unicode line break opportunities (UAX #14, as Chromium: after spaces, which hang past the line's end, and hyphens, between CJK characters but not before closing punctuation, not after a slash before a letter nor inside `C++`, `a||b` or `100%%`; Thai, Lao, Khmer and Myanmar between words once the app adds a list of them, `gler/words` or `add_word_list`, and only at spaces without; a space a combining mark is on is a symbol, as CSS Text has it: it takes room instead of hanging, and a line breaks before it, never between it and its mark); `pre` never wraps. A `\n` that ends the text starts an empty last line (a browser shows none), and a tab after a space at a wrap does not hang. The collapsing values (`normal`, `nowrap`, `pre-line`) are errors: collapsing would make carets and selections disagree with the app's string. Inherited |
| `overflow-wrap` | `normal` \| `break-word` \| `anywhere` | A word longer than its line overflows (`normal`) or breaks between characters; `anywhere` also lowers the text's minimum width to one character. Inherited. `word-wrap` is its older name |
| `object-fit` | `fill` \| `contain` \| `cover` \| `none` \| `scale-down` | How an image fills its content box. An SVG image (an app that imports `gler/formats/svg`) is drawn again at the size it fills, its viewBox placed by its own `preserveAspectRatio`, and paints `currentColor` in the element's `color`. A JPEG shows the way up its Exif orientation says (`image-orientation: from-image`, the only one) |
| `object-position` | a position, as `background-position` | Where the fitted image sits in its content box (it may overflow and is cut there). Default `50% 50%` |
| `pointer-events` | `auto` \| `none` (the SVG values act as `auto`) | Inherited. `none`: the box is never hit (clicks, hover, cursor go to what is under it); a descendant with `auto` still is |
| `field-sizing` | `fixed` \| `content` | `content`: an input or textarea without a `width` or `height` of your own is as large as what it holds: an input as wide as its text (its placeholder while it is empty), a textarea as tall as its lines too. The built-in `200px` and `80px` give way to it; `min-` and `max-` sizes bound it, and past them it scrolls: a chat's composer is `textarea { field-sizing: content; width: 100%; max-height: 160px }`. A field stretched by its container is as wide as that. Not inherited |
| `resize` | `none` \| `both` \| `horizontal` \| `vertical` \| `block` \| `inline` | On boxes with `overflow` other than visible, and textareas (UA: `both`): a 12px grip in the padding box's bottom-right corner; dragging it sets the border box's width/height (not below the edges plus the grip; min-/max- still apply; on a flex item it replaces the `flex-basis` and stops its growing along the main axis). Scrollbars leave the grip's corner to it. Under a transform (the box's or an ancestor's) the grip stays under the pointer as the box grows. `block`/`inline` follow the box's writing mode: `block` is horizontal in vertical writing |
| `scroll-behavior` | `auto` \| `smooth` | Programmatic scrolls of the box (`scroll SEL`, `scroll_to_row`, `scroll_to`) ease over 300ms on the clock (`clock settle` finishes them), and so do the notches of a mouse wheel (ease-out over 140ms; each notch moves the target on, so notches add up; a touchpad's or a finger's steps move at once); focus and scrollbars scroll at once and stop a smooth scroll |
| `visibility` | `visible` \| `hidden` \| `collapse` | `hidden` (and `collapse`, the same here): the node keeps its space but paints nothing of its own, is not hit, focused or clicked (`click` replies `hidden`); children may set `visible` again. Inherited |
| `box-shadow` | `none` \| shadows, comma-separated: `[inset] x y [blur [spread]] [color]` | Up to 4. Outer shadows paint under the background and are cut out under the border box (they do not show through a translucent background); `inset` ones paint over the background, inside the padding box. Blur is a Gaussian with sigma = blur / 2, as browsers; spread grows (inset: shrinks) the shape and its radii (a radius smaller than the spread by less of it, and a sharp corner stays sharp). Color defaults to `currentcolor`. Not part of layout |
| `transform` | `none` \| functions: `translate(x[, y])` `translateX()` `translateY()` `scale(x[, y])` `scaleX()` `scaleY()` `rotate(a)` `skew(x[, y])` `skewX()` `skewY()` `matrix(a, b, c, d, e, f)` | 2D only (3D functions are rejected), up to 8 functions. Lengths may be % of the border box; scales numbers or %; angles in `deg` `rad` `grad` `turn`. Moves how the box and its subtree paint and hit, never layout; the box becomes the containing block of its absolute and fixed descendants (CSS). Transforms paint in tree order: they do not start a stacking context of their own (Gler's layers stay flat). Transitions interpolate function by function when the lists match (the shorter padded with identity functions, so `none` works), else through decomposed matrices (CSS's 2D decomposition); lists with % then jump. A translation's px and % parts interpolate apart (`translateX(-100%)` to `translateX(0)`) |
| `transform-origin` | 1–2 of `left` `center` `right` `top` `bottom`, length, % | Default `50% 50%`; 2D only |
| `translate`, `rotate`, `scale` | `none` \| `x [y]`; `none` \| angle; `none` \| `x [y]` | Applied before `transform`, in that order (CSS); 2D only |
| `text-overflow` | `clip` \| `ellipsis` | On a box with `overflow` other than `visible` (which also clips its own text): a line wider than the content box is cut at its edge, or with `ellipsis` at the last grapheme that leaves room for "…" (the line then starts at the left). Use with `white-space: pre` for one-line labels. `check` does not report ellipsized text as cut off |
| `transition` | items `[property \| all \| none] [duration] [easing] [delay]`, comma-separated | Shorthand for the four below (see Transitions) |
| `transition-property` | `all` \| `none` \| property names, comma-separated | Which properties animate; a shorthand name covers its longhands (initial `all`) |
| `transition-duration`, `transition-delay` | times (`200ms`, `0.2s`), comma-separated; a delay may be negative | Initial `0s`. Times are capped at about 9 hours (33554431 ms) |
| `transition-timing-function` | `linear` `ease` `ease-in` `ease-out` `ease-in-out` `step-start` `step-end` `cubic-bezier(x1, y1, x2, y2)` `steps(n[, jump-start \| jump-end \| jump-none \| jump-both \| start \| end])`, comma-separated | Initial `ease`. Arguments are separated by commas (`steps(2 end)` is an error); `cubic-bezier` y values and the step count are capped like lengths. An easing that overshoots never takes a size (`width`, `padding`, `gap`, `border-width`, ...) below 0 |

## Layout model

Single-line flexbox with CSS flexible-length resolution (grow/shrink with
min/max freezing), resolved one axis at a time: widths, then text wraps at
its width, then heights. The automatic minimum size of an item is its
minimum content size: the longest word of wrapping text (so text in a tight
row wraps instead of overflowing), all of text that does not wrap
(`white-space: pre`). An item that is not stretched gets its fit-content size
on the cross axis: its preferred size, but no more than the space there,
down to its minimum. A container sized by its content (`fit-content`, a
dialog, a toast) is as wide as its row items' contents, also of those that
flex from `0` (`flex: 1`): the flex basis counts there only as the most of an
item that cannot grow and the least of one that cannot shrink.

An `input` is one line tall and its value never widens it: the UA sheet gives
it `width: 200px`; use `width` or `flex` to size it. Its text is clipped to
the content box and scrolls to keep the caret in view. A `textarea` (UA:
`width: 200px; height: 80px; overflow-wrap: break-word`) wraps its text to its
width, a word longer than it too, and scrolls it
vertically, clipped to its padding box as in browsers; with `white-space: pre`
its lines do not wrap and scroll sideways too (a code editor). An editable
paragraph breaks long words the same way. Both can grow with their text
(`field-sizing: content`).

A scroll container's automatic minimum size is 0 (as in CSS), so in a flex
layout it shrinks to the space left and its content scrolls, instead of
pushing its parent past the window: `#list { flex: 1; overflow: auto }`.
Gler goes further than CSS: a box whose content scrolls (`overflow: auto`
or `scroll`) and has no definite size adds only its edges to the minimum of
every box around it, so no ancestor needs `min-height: 0`. As in CSS, a
box with a definite `width`/`height`, or one its `aspect-ratio` sizes,
counts that size there (a row holding a 220px clipped cover stays 220px
tall), and `overflow: hidden` alone (an ellipsized label, rounded
clipping) counts its content. A box that clips, or has an explicit
`min-width`/`min-height`, can itself shrink below its content, as in CSS (in
a flex line and in an `auto` grid track), but the boxes around it still
count that content in their own minimum: `min-width: 0` goes on each box
that may shrink below it.

A query container (`container-type: size` or `inline-size`) is sized as if
it were empty along the axes it contains, as CSS size containment has it:
its preferred and minimum sizes there are its padding and border (or its
`width`/`height`, flex basis and min/max sizes), and its content overflows
it when larger. (Unlike in CSS, the fixed tracks of a grid that is one do
not count either.)

## Grid

`display: grid` on a container lays its children out on a grid (CSS Grid
Level 1). Tracks: lengths (`em` of the grid container's font size, `rem` of
the root's, viewport units of the window, container units of the grid's containers, also in `calc()`), `%` (of the content box; as `auto` while that is
indefinite), `fr`, `auto`, `min-content`, `max-content`, `minmax(min,
max)`, `fit-content(limit)`, `repeat(n, ...)` and one `repeat(auto-fill |
auto-fit, ...)` of fixed sizes (as many as fit the definite size, else the
maximum size, else as few as fill the minimum size, else 1; `auto-fit`
collapses the empty ones and their gaps), with
`[line names]`. `grid-template-areas` names rectangles whose edges are the
lines `name-start`, `name-end`. Items are placed by line numbers, names,
spans and areas; the rest auto-placed in order (`grid-auto-flow`, sparse or
`dense`) into implicit tracks sized by `grid-auto-*`, also before line 1
for negative lines. A height is definite (for rows that repeat to fill it)
as in CSS: a height in px, or in % of a definite one; one a flex row or a
grid area stretches the grid to; a flex item's flexed height in a column of
definite height (`flex: 1` in the window); between top and bottom insets.
In a column-flow grid those rows decide which column each item goes to.
Track sizing follows the CSS algorithm: fixed sizes, then
intrinsic tracks from the items' minimum (min-content, or explicit sizes
and min sizes; an automatic minimum within the tracks' fixed maximums),
min-content and maximum (preferred) contributions, items by the number of
tracks they span, fewest first: what an item needs beyond the tracks it
spans goes equally to those it may grow, up to their limits
(`fit-content()` arguments included) and then past them, first into base
sizes, then into growth limits; items that span `fr` tracks grow only those,
by their flex factors (minmax(auto, 1fr): a single-track item's minimum
keeps its track from shrinking below it). Free space then grows the tracks
equally up to their limits, `fr` tracks share what remains (in an
indefinite size: the largest fr their items need), then `auto` tracks
stretched by `normal`/`stretch` content distribution. Items fill their area
(`stretch`; an image keeps its size) unless sized or aligned by `justify-self`/`align-self`.
Limits: a grid axis declares at most 10,000 tracks (`repeat()` counts,
`auto-fill`/`auto-fit` repetitions and `grid-template-areas` included): a
`repeat()` count past it is clamped, further tracks are dropped, and
`auto-fill` stops there however small the tracks. Explicit line numbers and
spans are clamped to 10,000 lines before line 1 and past the explicit grid
(the clamp CSS Grid allows and Firefox applies; Chromium allows 1,000,000
tracks). Auto-placed items still add as many implicit rows or columns as
they need. Tracks that `grid-template-areas` makes explicit but the template
does not define, and implicit tracks after the grid, take `grid-auto-*` in
turn from the end of the template; implicit tracks before line 1 take them
backwards from the last one.
Differences from CSS: baseline alignment is along rows only (`justify-*: baseline` is not supported), and a grid's own baseline ignores its rows' alignment; absolutely
positioned children use the container's padding box, not a grid area;
`subgrid` and `masonry` are not supported; grid properties do not animate.

## Positioning

- `relative`: laid out in the flow, then shifted (with its subtree) by `top`
  / `left` (or back by `bottom` / `right`). It becomes the containing block
  of absolute descendants.
- `absolute`: out of the flow (its parent's layout ignores it), placed in its
  containing block: the padding box of the nearest positioned ancestor, else
  the window. With both `left` and `right` (or `top` and `bottom`) it
  stretches between them, unless it has a size (then `margin: auto`
  centers it there), an `align-self` or `justify-self` that aligns it
  (`inset: 0; place-self: center`: its own size, in the middle), or is an
  image; otherwise it gets its fit-content size. Without
  either inset it sits where its parent would align it as its only item: at
  the content start, or in the middle of a box that centers its items.
  Only its containing block and that block's ancestors
  clip and scroll it.
- `fixed`: like absolute, in the window; nothing clips or scrolls it (menus,
  dropdowns, dialogs, toasts).
- `sticky`: laid out in the flow, then, as its nearest scroll container
  (else the window) scrolls, moved with its subtree to keep each inset it
  has (`top`, `bottom`, `left`, `right`) from the edges of that container's
  content box, as far as its parent's content box (less its margins) lets
  it: a header sticks while its section is in view and is pushed out with
  it; a child of the scroll container itself sticks throughout. Where there
  is too little room for both of two opposite insets, `top` and the start
  side hold. Scrolling
  moves it without a layout. It becomes the containing block of absolute
  descendants and a stacking context (CSS).
- Stacking follows CSS: a stacking context is the window, a box with a
  `z-index`, a fixed or sticky box, and boxes with opacity below 1, a transform,
  `isolation: isolate`, a blend mode or a `will-change` for one of those.
  Each paints (and hits, in reverse) its background and border, its
  negative `z-index` children, its flow, then its positioned descendants
  and child contexts by `z-index` (`auto` = 0), then tree order; contexts
  nest, so a child's `z-index` only orders it within its context. A
  positioned box (or a transformed or faded one) thus paints over later
  boxes in the flow, and a negative `z-index` child goes under its parent's
  box, which also takes the pointer there.

## Dropdowns

An open dropdown's popup is its child `col.options`, holding one `option`
node per option (its own kind, like HTML's `<option>`, so `button` rules do
not reach it); the current one has class `selected`, the one the pointer or
the keys went to last `highlight`. Style them like any nodes (`#lang option.highlight { ... }`).
Gler places the popup below the
dropdown (above when it fits only there or has more room there, then as tall as that room), at least as wide, in the window;
its `max-height` bounds it and the UA sheet makes it `position: fixed`
(keep it so: that is how it escapes scroll containers) with `z-index: 3000`
(above dialogs, so a dropdown in a dialog opens over it).
The chevron sits in the right padding (28px by default), in the text color
at 60% alpha.

## Sliders

A slider draws a track along its content box: `accent-color` (opaque) up
to the thumb (from the left, or the right in `direction: rtl`; one taller than
wide is vertical, from the bottom), the text color at 30% alpha after it; the thumb is an
`accent-color` disc with a white ring, about 1em across (`font-size`
scales it). Set its length with `width`; the UA sheet gives it `width:
160px` and `padding: 4px 0`, so it is 24px tall at 14px text; `width: 24px;
height: 160px` makes a vertical one.

## Radio groups and tabs

A `radio-group` is a column (`gap: 6px`) of `radio` nodes (`min-height: 24px`,
the label centered), each an indicator and its label; the chosen one is
`:checked`: a ring unchecked, an opaque `accent-color` disc with a white dot
checked. Lay the group out in a row with `flex-direction: row`.

`tabs` is a column holding a `tab-list` row of `tab` nodes, then one
`tab-panel` per tab around the app's panel. The chosen tab and its panel
are `:checked`; the UA sheet hides panels that are not (`tab-panel {
display: none }`, `tab-panel:checked { display: flex }`), underlines the
chosen tab with a 2px bottom border and puts a 1px line under the list.
Restyle any of them (`#settings tab:checked { ... }`).

## Dialogs

A `dialog` is `display: none` until the app opens it; open, it matches
`:open`, which the UA sheet styles as a card: `position: fixed`, `z-index:
2000`, `max-width` and `max-height` 90% (of the window), `overflow: auto`,
20px padding, a 12px gap, a border, 10px radius and a white background.
Gler centers it in the window (keep `position: fixed`; insets are not
used) and draws its `::backdrop` (black at 40%) under it. Set its size with
`width`/`height` (percentages are of the window).

## Clickable boxes

A `col` or `row` made clickable (`gler.clickable`) is still a `col` or `row`
to selectors, and stays unstyled: give it hover and pressed looks with
`:hover` and `:active`. It matches `:enabled` (or `:disabled`) like a
button, and the UA sheet gives a focused one an outline (`col:focus-visible,
row:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px }`).
There is no default `:disabled` look. `cursor: auto` over it and its content
shows `pointer` (a field inside keeps `text`).

## Spans and links

A paragraph (`gler.para`) shows its own text and
then its `span` and `link` children's (`gler.span`, `gler.link`) as one inline
text: lines break across span boundaries, bidi orders a line whole (a span
that holds text of both directions can show in several places on it), every span sits on one baseline
and a line is as tall as the tallest line box on it, its spans' and one of the
paragraph's own font and line height, as in CSS. A paragraph paints a
line at a time, as browsers paint line boxes: the line's span boxes, then
their text shadows, then their text. A span's shadow is under its line's
text (not under other lines': a line's box or shadow can cover an earlier
line's descenders where lines overlap). Spans are nodes for
selectors (`span.b`, `#p > span:first-child`, `link:hover`, `link:focus-visible`,
`:disabled`) and inherit from their paragraph. What applies to a span: the
font properties (`font-family`, `-size`, `-weight`, `-style`, `-stretch`,
variants and features), `color`, `opacity` (its text and box only),
`background-color`, `border-*` and `border-radius`, `padding` and `margin`
(the inline sides take room where the span starts and ends, also after
spaces that hang at a wrap, and stay on the line a `\n` next to them ends,
as browsers keep them; the block sides paint around its text without
moving lines; percentages count 0),
`text-decoration-*`, `text-shadow`, `letter-spacing`, `word-spacing`,
`text-transform`, `visibility`, `pointer-events`, `cursor`, `outline` (around
each of its boxes) and `display: none` (takes its text out). Everything
else computes to its initial value (`position`, `z-index`, `transform`,
`filter`, `backdrop-filter`, `clip-path`, `mask`, `mix-blend-mode`,
`isolation`, `box-shadow`, `border-image`, `overflow`) or is read from the
paragraph (`white-space`, `text-align`, `line-clamp`, `direction` for line
order, wrapping); `vertical-align` is always `baseline`. Spans have no
`::before`/`::after` (the paragraph's still show around them).

The UA sheet styles links: `link { color: #2f6fed; text-decoration:
underline; cursor: pointer }`, `link:disabled { opacity: 0.5; cursor:
default }`, `link:focus-visible { outline: 2px solid #2f6fed; outline-offset:
1px; border-radius: 2px }`. A plain span shows the text cursor where its
paragraph's text is selectable.

## Tooltips

A shown tooltip is a `tooltip` node, the window's last child. The UA sheet
makes it `position: fixed` with `z-index: 4000` (keep it fixed: Gler
places it), `max-width: 280px` (longer text wraps), 4px 8px padding, a 4px
radius, white 12px text on `#1b1d22`. Gler puts it 6px below its node,
centered on it (above when it fits only there or has more room there), at
least 6px from the window's sides. The pointer passes through it. It shows
for the node under the pointer, and for the node focused from the keyboard.

## Popovers and menus

A `popover` or `menu` is `display: none` until the app opens it; open, it
matches `:open`, which the UA sheet makes `position: fixed` with `z-index:
3000` (keep it fixed: Gler places it; above dialogs, as a dropdown's
popup), `overflow: auto`, a 1px `#c9ccd3` border, an 8px radius, a white
background and a shadow; a popover has 12px padding and an 8px gap, a menu
4px padding and `min-width: 160px`. Gler places it against its anchor:
on the side the app asked for (4px away), or on the other side when it
does not fit there and that side has more room, then no taller (or wider)
than the room, scrolling; lined up with the anchor's start, or with its end
when it only fits so; at a point (a context menu) right from the point, back
from it in right-to-left text. Moved back into the window it stays 4px off
its edge. Its `width`, `height` and min/max sizes
apply (percentages of the window); insets are not used.

A `menu-item` is a control (`:hover`, `:focus`, `:disabled`, and `:open`
while its submenu is open) with `padding: 6px 24px` and a 4px radius; the
UA sheet highlights it in `#e9ebef` on `:focus` (the pointer moving on an
item focuses it) and `:open` and
shows a disabled one at 50% opacity. (The UA sheet uses no `:focus-within`:
a sheet that does restyles the focused node's ancestors at every focus
change.) An item with a submenu holds it
as its `menu` child (`#more > menu`) and paints an arrow (▶, ◀ in
right-to-left text) in its end padding, in the text color at 60% alpha.

A `separator` is a line: `flex-shrink: 0`, `min-width` and `min-height`
1px and a `#e2e4e9` background, so it is 1px across a column and 1px wide
in a row; in a menu it has a `4px 0` margin.

## Virtual lists

A `list` is a scroll container (`overflow: auto` in the UA sheet; give it
a height or `flex: 1`). Its children are `row.list-row` nodes Gler
places at their index times the row height: their height is that row
height, whatever `height` says (a list made with the `.Variable` option
sizes its rows by their content instead: `height` and padding count, the row
height is only the estimate for rows not built yet); they stretch across
(`align-items: center` inside by default). Style them freely otherwise (`#log .list-row
{ padding: 0 12px }`); `:first-child`/`:last-child` match the first and
last rows that exist, not rows 0 and N-1.

## Images

An image's natural size is its pixel size (1 image pixel = 1 logical px).
With only `width` or only `height` set, the other follows the aspect ratio;
stretched by `align-items: stretch`, its main size follows from the cross
size the same way, and a `min-height` or `max-height` that holds sets the
width too. Like CSS replaced elements, flex never shrinks it below
its width, and one that is absolute keeps its natural size between both
insets. In a grid it keeps its natural size too, also with `stretch`
(which CSS stretches): give it `width: 100%`. One whose `width` or
`max-width` is a percentage adds nothing to the minimum of the boxes around
it, so it shrinks with a `1fr` track or a `flex: 1` column. The picture is cut to the content box with the corners rounded
by `border-radius` (less the border and padding): a radius of half the
size makes a circle.

## Backgrounds

Each `background-*` property takes a comma-separated list, one item per
layer; `background-image` sets the number of layers and the other lists
cycle (as CSS). The first layer paints on top, the color under them all,
the border over them.

| Property | Values | Notes |
|---|---|---|
| `background-image` | `none` \| `url(src)` \| `linear-gradient()` `radial-gradient()` `conic-gradient()` and their `repeating-` forms | `src` is a name given to `gler.add_image`, else a file path, as for `image(src)` (an SVG is drawn at the tile's size, `currentColor` the element's `color`). Gradients take the CSS syntax: an angle or `to` a side or corner; `circle`/`ellipse`, an extent keyword or radii, `at` a position; `from` an angle `at` a position; color stops with zero to two positions, color hints; a color interpolation method `in <space> [shorter \| longer \| increasing \| decreasing hue]` before or after the rest (`linear-gradient(to right in oklch longer hue, red, blue)`), in every space `color-mix()` takes (hue methods in `hsl`, `hwb`, `lch`, `oklch`). Without one, colors interpolate in Oklab when a stop is not a legacy sRGB color (`lab()`, `oklch()`, `color()`, `color-mix()`, a relative color), else in sRGB, as Chromium does. Interpolation is premultiplied; a stop without hue (gray, white, black, `transparent`) takes its neighbor's hue there, as `color-mix()` and CSS Color 4 do (Chromium 158 keeps the hue its conversion computes, so `in oklch, white, blue` passes through cyan in it); a result outside sRGB is clipped per channel. Hints are approximated with 7 extra stops (allowed by CSS). Up to 16 stops |
| `background-size` | `auto` \| length \| % (one or two) \| `cover` \| `contain` | % of the positioning area. A gradient has no natural size: `auto` is the area |
| `background-position` | 1–2 of keywords, lengths, %; or 3–4 with edge offsets (`right 10px bottom 20%`) | % aligns that point of the image with that point of the area |
| `background-repeat` | `repeat` `no-repeat` `space` `round`, one or two; `repeat-x` `repeat-y` | `space` spreads whole tiles (one tile is positioned instead); `round` stretches tiles to fit whole, an `auto` other side keeping the ratio. |
| `background-origin` | `border-box` `padding-box` `content-box` | The positioning area. Default `padding-box` |
| `background-clip` | `border-box` `padding-box` `content-box` | The painting area, rounded like that box. Default `border-box`; `text` is rejected |
| `background-attachment` | `scroll` \| `fixed` | `fixed` positions the layer in the window (it does not scroll; under a `transform` it is `scroll`). `local` is rejected |

`background-position`, `background-size` and the same of `mask-*` transition and animate: the
layer lists repeat to their least common multiple of layers (at most 8) and
interpolate layer by layer, a position by its % and px parts apart, a size when each
axis is a px length, a % or `auto` in both (`auto` against a length, `cover` and `contain`
change at once, and so do a px size against a % one). The other background properties,
and gradients and images, change at once (as in Chromium: gradients do not interpolate).

## Transitions

When a property's computed value changes (a class, `:hover`, a variable,
a stylesheet), it animates from the value on screen to the new one if
`transition-property` lists it (the last mention wins; the other lists
cycle to its length, as in CSS) and its duration plus delay is above 0.
Changing the target mid-way starts over from what shows; going back to
the value the running transition started from runs for the part of the
duration it had covered (CSS's reversing: a transition 50% through reverses
in half the duration, a second reversal in `|ease(progress) * factor + (1 -
factor)|` of it, and a negative delay shrinks by the same factor; a positive
delay and any other target take the whole time). Colors interpolate
premultiplied; numbers and lengths interpolate (`auto` never does), a length's
px and % parts apart: `0` to `100%`, or `20px` to `10%`, passes through a
mix of both, as `calc()` would, and so does a `calc()` of one px part and
one % part (`calc(100% - 20px)`). An expression with `min()`, `max()` or
`clamp()` of both changes at once, as do a `line-height` between a number
and a length and a `text-decoration-thickness` between units; `box-shadow` and `text-shadow` lists interpolate shadow by shadow, the
shorter one padded with transparent zero shadows that have the longer
one's `inset` (lists whose shared shadows differ in `inset` change at once);
`filter` and `backdrop-filter` lists interpolate function by function when
the functions match, the shorter one padded with neutral ones (`blur(0)`,
`brightness(1)`...); other properties change at once. `aspect-ratio`
interpolates by the logarithm of the ratio (`auto` must match; `auto` alone
does not); `object-position` by its % and px parts apart; `visibility` is
visible between two values when either is visible (CSS), so a box fades out
visible and hides at the end; `clip-path` basic shapes of one function and
reference box interpolate (`inset()`, `rect()`, `xywh()`, `circle()`,
`ellipse()` of lengths, `polygon()` of the same number of points, at most 16,
and the same fill rule, and `path()` of lines and curves with the same
commands, at most 16 segments; a `0` takes the unit of the length it meets,
other mixes of px and % change at once, and `closest-side` and the other
keywords, arcs and `none` change at once); `border-image-slice`, `-width` and
`-outset` interpolate when each side is of the same kind in both (a number, a
length, a % or `auto`; `fill` must match). Besides the lengths,
colors and numbers above, `letter-spacing`, `word-spacing`, `text-indent`,
`tab-size`, `font-stretch`, `text-decoration-color`,
`text-decoration-thickness`, `z-index` (not `auto`) and `order` transition
(integers round). Children inherit the
animated values. A node's first style, and `display: none` on the node or
any ancestor on either side of the change, never animate: a node inside a
`display: none` subtree has no before-change style, so showing the subtree
shows the new values at once, and hiding it ends running transitions. Time
is the UI clock: headless it is paused, so transitions wait at their start
until `clock step MS` or `clock settle` (see DRIVING.md). While a transition
waits out its delay nothing moves and no frame is drawn until it starts;
once it runs, a frame comes every display refresh. A `Transition_End` event
(`node`, `prop`: the longhand, `gler.prop_name(ev.prop)`) reaches the app once per
property and node when a transition has run to its end, in the update that
shows the end value; a transition that was cancelled (its target changed
again and a new transition started, an animation took the property,
`display: none` hid the node, the node was removed) raises none, and neither
does a change that does not run (no duration, an `auto` length). A property an
animation drives does not transition.

## Animations

`@keyframes name { from { ... } 50% { ... } to { ... } }` (a name may be an
identifier or a string; selectors `from`, `to`, percentages, comma lists) and
the `animation-*` properties, not inherited, comma-separated like
`transition-*`:

| Property | Values | Notes |
|---|---|---|
| `animation` | items `[name] [duration] [easing] [delay] [count] [direction] [fill-mode] [play-state]`, any order | Shorthand for the eight below; a keyword one of them takes is never a name |
| `animation-name` | `none` \| names | An animation starts when its name appears in the list and stops when it leaves (or the node or an ancestor gets `display: none`: nothing runs, and costs no frames, in a hidden subtree, and the animation starts over when it is shown); a slot whose name changes starts over |
| `animation-duration`, `animation-delay` | times | Delay may be negative (starts part way) |
| `animation-timing-function` | easing functions | Applies between each pair of keyframes; a keyframe's own `animation-timing-function` overrides it from that keyframe on |
| `animation-iteration-count` | `infinite` \| number ≥ 0 | Fractions stop part way. An endless animation with a zero duration is over at once (at its last keyframe with `forwards` or `both`) |
| `animation-direction` | `normal` `reverse` `alternate` `alternate-reverse` | |
| `animation-fill-mode` | `none` `forwards` `backwards` `both` | Whether the first keyframe holds during the delay, the last after the end |
| `animation-play-state` | `running` `paused` | Paused time does not count |

A `font-size` that transitions or animates does not move the `em` lengths of
the node's other properties (they take the font size it computes to
without); its children's follow it. Keyframes without a 0% or 100% use the
property's underlying value there;
the last keyframe at the same offset wins per property, and the last
`@keyframes` with a name wins; when the last one with a name goes (its
sheet is removed or reloaded without it), the animations naming it end, and
start over if it comes back. `rem`, viewport and container units in keyframes resolve as in rules. Properties that transition interpolate the
same way (transform lists included); the others flip half way between two
keyframes, but for `display`, which is `none` only at the keyframe that says
so (`to { opacity: 0; display: none }` fades the whole way). Later animations in the list override earlier ones; animated
values are inherited and lay out like any other (an animated width
relayouts). In keyframes, `!important` declarations are ignored and
`animation-*`/`transition-*` properties, custom properties and `var()` are
errors. Like transitions, animations run on the UI clock (`clock step`;
`clock settle` goes to the end of finite ones); an animation in its delay
draws no frames until it starts. An `Animation_Iteration` event (`node`, `text`: the
keyframes' name, `index`: the iteration begun, 1 for the second) reaches the
app as each iteration after the first begins (one event with the latest
when several went by in one update), and an `Animation_End` event when a
finite animation has run through its last iteration; neither for a paused
animation, nor `Animation_End` for an endless one or one cut short by
removing it, renaming it or `display: none`.

### What leaves

`leave-animation: name time easing` (any order; initial `none`, not inherited; Gler's own) animates
a node away when it closes (a popover, menu, dialog), gets `display: none` or is removed:

```css
@keyframes goes { to { opacity: 0; translate: 0 -4px; } }
menu, popover, dialog { leave-animation: goes 100ms ease-in; }
```

The node is gone at once: focus, the pointer, `find`, `expect` and screen readers have the tree as
it is after the change. What moves is a picture of how it showed last, cut by the
scroll containers it was in. It is painted where the node was: over its parent's other children and under
what was over them (a sticky header, an open menu), as faint as its ancestors' `opacity` makes it; what was a layer of
its own (a popover, a dialog, a positioned box) is over the whole window, those that closed together in their order. The keyframes start from how the node shows (one that still faded
in goes back from there); of them `opacity`, `translate`, `rotate`, `scale` and `transform` count. A dialog's
`::backdrop` fades with it. Put it on the closed state too (`menu`, not `menu:open`: either works for what
closes). Only the node that goes counts, not those in it. There is no picture of what no frame
showed yet, of what an open dialog covers (a dialog under it too), or when it shows an image that is removed; one
goes at once when its node shows again or the window's size changes. When more than 100 nodes go
in one update none of them has one: some fading and the others not would look like a fault. With
`prefers-reduced-motion: reduce` there are none at all, whatever the sheet says. Like all animations it runs on the UI clock.

Moves have no property: `gler.animate_changes(ui, node)` right before a change slides what is in `node`
to its new place, fades in what is new and fades out what is removed (of more than 100 new ones none, as above).

## Not yet supported

Pseudo-elements other than those above. These properties report "not
supported yet":
`vertical-align`,
`float`, `clear`, `columns`, `list-style`,
`scroll-snap-type`,
`appearance`.
