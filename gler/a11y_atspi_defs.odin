#+build linux:default
package gler

import "core:strings"

@(private)
A11y_Iface :: enum u8 {
	Accessible,
	Application,
	Component,
	Action,
	Value,
	Text,
	Editable_Text,
}

@(private)
ATSPI_IFACES := [A11y_Iface]string {
	.Accessible    = "org.a11y.atspi.Accessible",
	.Application   = "org.a11y.atspi.Application",
	.Component     = "org.a11y.atspi.Component",
	.Action        = "org.a11y.atspi.Action",
	.Value         = "org.a11y.atspi.Value",
	.Text          = "org.a11y.atspi.Text",
	.Editable_Text = "org.a11y.atspi.EditableText",
}

@(private)
ATSPI_PROPS := [A11y_Iface][]string {
	.Accessible    = {"Name", "Description", "Parent", "ChildCount", "Locale", "AccessibleId", "HelpText"},
	.Application   = {"ToolkitName", "Version", "AtspiVersion", "Id"},
	.Component     = {},
	.Action        = {"NActions"},
	.Value         = {"MinimumValue", "MaximumValue", "MinimumIncrement", "CurrentValue", "Text"},
	.Text          = {"CharacterCount", "CaretOffset"},
	.Editable_Text = {},
}

// AT-SPI role numbers (AtspiRole) and names.
@(private)
ATSPI_ROLES := [Role]u32 {
	.None         = 0,
	.Window       = 23, // frame
	.Group        = 39, // panel
	.Label        = 29,
	.Button       = 43, // push button
	.Text_Field   = 79, // entry
	.Text_Area    = 61, // text
	.Check_Box    = 7,
	.Switch       = 62, // toggle button
	.Radio_Group  = 39, // panel
	.Radio_Button = 44,
	.Combo_Box    = 11,
	.Option       = 32, // list item
	.Tab_List     = 38, // page tab list
	.Tab          = 37, // page tab
	.Tab_Panel    = 39, // panel
	.Dialog       = 16,
	.List         = 31,
	.List_Item    = 32,
	.Image        = 27,
	.Slider       = 51,
	.Tooltip      = 64,
	.Link         = 88,
	.List_Box     = 98,
	.Menu         = 33,
	.Menu_Item    = 35,
	.Separator    = 50,
	.Password_Text = 40,
	.Heading       = 83,
	.Navigation    = 110, // landmark: its ARIA role is the object attribute xml-roles
	.Main          = 110,
	.Banner        = 110,
	.Content_Info  = 110,
	.Complementary = 110,
	.Region        = 110,
	.Search        = 110,
	.Form          = 87,
	.Alert         = 2,
	.Status        = 54, // status bar
	.Progress_Bar  = 42,
	.Tree          = 65,
	.Tree_Item     = 91,
	.Table         = 55,
	.Table_Row     = 90,
	.Cell          = 56, // table cell
	.Column_Header = 10, // as browsers give a columnheader
	.Toolbar       = 63, // tool bar
	.Spin_Button   = 52,
	.Block_Quote   = 105,
	.Splitter      = 50, // separator
}

// The ARIA role of a landmark, as its xml-roles attribute says.
@(private)
ATSPI_XML_ROLES := #partial [Role]string {
	.Navigation    = "navigation",
	.Main          = "main",
	.Banner        = "banner",
	.Content_Info  = "contentinfo",
	.Complementary = "complementary",
	.Region        = "region",
	.Search        = "search",
	.Form          = "form",
	.Alert         = "alert",
	.Status        = "status",
	.Heading       = "heading",
	.Switch        = "switch", // (a toggle button to clients that know no switch)
}

@(private)
ATSPI_ROLE_NAMES := [Role]string {
	.None         = "invalid",
	.Window       = "frame",
	.Group        = "panel",
	.Label        = "label",
	.Button       = "push button",
	.Text_Field   = "entry",
	.Text_Area    = "text",
	.Check_Box    = "check box",
	.Switch       = "toggle button",
	.Radio_Group  = "panel",
	.Radio_Button = "radio button",
	.Combo_Box    = "combo box",
	.Option       = "list item",
	.Tab_List     = "page tab list",
	.Tab          = "page tab",
	.Tab_Panel    = "panel",
	.Dialog       = "dialog",
	.List         = "list",
	.List_Item    = "list item",
	.Image        = "image",
	.Slider       = "slider",
	.Tooltip      = "tool tip",
	.Link         = "link",
	.List_Box     = "list box",
	.Menu         = "menu",
	.Menu_Item    = "menu item",
	.Separator    = "separator",
	.Password_Text = "password text",
	.Heading       = "heading",
	.Navigation    = "landmark",
	.Main          = "landmark",
	.Banner        = "landmark",
	.Content_Info  = "landmark",
	.Complementary = "landmark",
	.Region        = "landmark",
	.Search        = "landmark",
	.Form          = "form",
	.Alert         = "alert",
	.Status        = "status bar",
	.Progress_Bar  = "progress bar",
	.Tree          = "tree",
	.Tree_Item     = "tree item",
	.Table         = "table",
	.Table_Row     = "table row",
	.Cell          = "table cell",
	.Column_Header = "column header",
	.Toolbar       = "tool bar",
	.Spin_Button   = "spin button",
	.Block_Quote   = "block quote",
	.Splitter      = "separator",
}

@(private)
ATSPI_APPLICATION_ROLE :: 75

// AtspiStateType bits.
@(private)
Atspi_State :: enum u8 {
	Active      = 1,
	Busy        = 3,
	Checked     = 4,
	Collapsed   = 5,
	Editable    = 7,
	Enabled     = 8,
	Expandable  = 9,
	Expanded    = 10,
	Focusable   = 11,
	Focused     = 12,
	Has_Tooltip = 13,
	Horizontal  = 14,
	Modal       = 16,
	Multi_Line  = 17,
	Selectable  = 22,
	Selected    = 23,
	Sensitive   = 24,
	Showing     = 25,
	Single_Line = 26,
	Vertical    = 29,
	Visible     = 30,
	Indeterminate = 32,
	Required    = 33,
	Invalid_Entry = 36,
	Checkable   = 41,
	Read_Only   = 43,
}

// Their names, as StateChanged events give them.
@(private)
ATSPI_STATE_NAMES := #sparse[Atspi_State]string {
	.Active      = "active",
	.Busy        = "busy",
	.Checked     = "checked",
	.Collapsed   = "collapsed",
	.Editable    = "editable",
	.Enabled     = "enabled",
	.Expandable  = "expandable",
	.Expanded    = "expanded",
	.Focusable   = "focusable",
	.Focused     = "focused",
	.Has_Tooltip = "has-tooltip",
	.Horizontal  = "horizontal",
	.Modal       = "modal",
	.Multi_Line  = "multi-line",
	.Selectable  = "selectable",
	.Selected    = "selected",
	.Sensitive   = "sensitive",
	.Showing     = "showing",
	.Single_Line = "single-line",
	.Vertical    = "vertical",
	.Visible     = "visible",
	.Indeterminate = "indeterminate",
	.Required    = "required",
	.Invalid_Entry = "invalid-entry",
	.Checkable   = "checkable",
	.Read_Only   = "read-only",
}

// How a live region's politeness is said in the `live` attributes (ARIA's
// words).
@(private)
ATSPI_LIVE_NAMES := [Live]string {
	.Off       = "off",
	.Polite    = "polite",
	.Assertive = "assertive",
}

// AtspiRelationType values.
@(private)
ATSPI_RELATION_LABEL_FOR :: 1
@(private)
ATSPI_RELATION_LABELLED_BY :: 2

@(private)
A11y_Result :: enum u8 {
	Done,
	Unknown_Method,
	Invalid_Args,
}

// The window as the root's only child.
@(private)
ATSPI_ROOT_CHILDREN := [1]i32{0}

@(private)
ATSPI_ACTION_DESCRIPTIONS := [A11y_Action]string {
	.Activate  = "Activates it as a click would",
	.Focus     = "Gives it keyboard focus",
	.Increment = "Increases the value by one step",
	.Decrement = "Decreases the value by one step",
	.Expand    = "Opens its list",
	.Collapse  = "Closes its list",
}

// Introspection data for an object with interfaces `ifaces`.
@(private)
a11y_introspect :: proc(ifaces: bit_set[A11y_Iface]) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, INTROSPECT_HEAD)
	for f in ifaces do strings.write_string(&sb, INTROSPECT[f])
	strings.write_string(&sb, "</node>\n")
	return strings.to_string(sb)
}

@(private)
INTROSPECT_HEAD :: `<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>
<interface name="org.freedesktop.DBus.Introspectable"><method name="Introspect"><arg direction="out" type="s"/></method></interface>
<interface name="org.freedesktop.DBus.Properties">
<method name="Get"><arg direction="in" type="s"/><arg direction="in" type="s"/><arg direction="out" type="v"/></method>
<method name="GetAll"><arg direction="in" type="s"/><arg direction="out" type="a{sv}"/></method>
<method name="Set"><arg direction="in" type="s"/><arg direction="in" type="s"/><arg direction="in" type="v"/></method>
</interface>
`

@(private)
INTROSPECT := [A11y_Iface]string {
	.Accessible = `<interface name="org.a11y.atspi.Accessible">
<property name="Name" type="s" access="read"/><property name="Description" type="s" access="read"/>
<property name="Parent" type="(so)" access="read"/><property name="ChildCount" type="i" access="read"/>
<property name="Locale" type="s" access="read"/><property name="AccessibleId" type="s" access="read"/>
<property name="HelpText" type="s" access="read"/>
<method name="GetChildAtIndex"><arg direction="in" type="i"/><arg direction="out" type="(so)"/></method>
<method name="GetChildren"><arg direction="out" type="a(so)"/></method>
<method name="GetIndexInParent"><arg direction="out" type="i"/></method>
<method name="GetRelationSet"><arg direction="out" type="a(ua(so))"/></method>
<method name="GetRole"><arg direction="out" type="u"/></method>
<method name="GetRoleName"><arg direction="out" type="s"/></method>
<method name="GetLocalizedRoleName"><arg direction="out" type="s"/></method>
<method name="GetState"><arg direction="out" type="au"/></method>
<method name="GetAttributes"><arg direction="out" type="a{ss}"/></method>
<method name="GetApplication"><arg direction="out" type="(so)"/></method>
<method name="GetInterfaces"><arg direction="out" type="as"/></method>
</interface>
`,
	.Application = `<interface name="org.a11y.atspi.Application">
<property name="ToolkitName" type="s" access="read"/><property name="Version" type="s" access="read"/>
<property name="AtspiVersion" type="s" access="read"/><property name="Id" type="i" access="readwrite"/>
<method name="GetLocale"><arg direction="in" type="u"/><arg direction="out" type="s"/></method>
</interface>
`,
	.Component = `<interface name="org.a11y.atspi.Component">
<method name="Contains"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="b"/></method>
<method name="GetAccessibleAtPoint"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="(so)"/></method>
<method name="GetExtents"><arg direction="in" type="u"/><arg direction="out" type="(iiii)"/></method>
<method name="GetPosition"><arg direction="in" type="u"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetSize"><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetLayer"><arg direction="out" type="u"/></method>
<method name="GetMDIZOrder"><arg direction="out" type="n"/></method>
<method name="GrabFocus"><arg direction="out" type="b"/></method>
<method name="GetAlpha"><arg direction="out" type="d"/></method>
<method name="ScrollTo"><arg direction="in" type="u"/><arg direction="out" type="b"/></method>
<method name="ScrollToPoint"><arg direction="in" type="u"/><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
</interface>
`,
	.Action = `<interface name="org.a11y.atspi.Action">
<property name="NActions" type="i" access="read"/>
<method name="GetDescription"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetName"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetLocalizedName"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetKeyBinding"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetActions"><arg direction="out" type="a(sss)"/></method>
<method name="DoAction"><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
</interface>
`,
	.Value = `<interface name="org.a11y.atspi.Value">
<property name="MinimumValue" type="d" access="read"/><property name="MaximumValue" type="d" access="read"/>
<property name="MinimumIncrement" type="d" access="read"/><property name="CurrentValue" type="d" access="readwrite"/>
<property name="Text" type="s" access="read"/>
</interface>
`,
	.Text = `<interface name="org.a11y.atspi.Text">
<property name="CharacterCount" type="i" access="read"/><property name="CaretOffset" type="i" access="read"/>
<method name="GetText"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetCharacterAtOffset"><arg direction="in" type="i"/><arg direction="out" type="i"/></method>
<method name="GetCaretOffset"><arg direction="out" type="i"/></method>
<method name="SetCaretOffset"><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="GetNSelections"><arg direction="out" type="i"/></method>
<method name="AddSelection"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="RemoveSelection"><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="SetSelection"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="GetSelection"><arg direction="in" type="i"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetStringAtOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetTextAtOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetTextBeforeOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetTextAfterOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetAttributes"><arg direction="in" type="i"/><arg direction="out" type="a{ss}"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetDefaultAttributes"><arg direction="out" type="a{ss}"/></method>
<method name="GetCharacterExtents"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="i"/><arg direction="out" type="i"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetOffsetAtPoint"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="i"/></method>
</interface>
`,
	.Editable_Text = `<interface name="org.a11y.atspi.EditableText">
<method name="SetTextContents"><arg direction="in" type="s"/><arg direction="out" type="b"/></method>
<method name="InsertText"><arg direction="in" type="i"/><arg direction="in" type="s"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="DeleteText"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="CopyText"><arg direction="in" type="i"/><arg direction="in" type="i"/></method>
<method name="CutText"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="PasteText"><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
</interface>
`,
}
