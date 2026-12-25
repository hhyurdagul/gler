#+build darwin:default
package skald

// What NSAccessibility calls things: the roles, attributes, actions and
// notifications of the backend (a11y_ns.odin). AppKit's constants are strings
// with these values; those it has no constant for are WebKit's, which
// VoiceOver knows.

// How a role shows: its role and subrole ("" for none), what a screen reader
// calls it where AppKit has no words for that pair ("": AppKit's), and how
// its name is given.
@(private)
Ns_Role :: struct {
	role:        string,
	subrole:     string,
	description: string,
	titled:      bool, // its name is on it (AXTitle), not a label for it (AXDescription)
	leaf:        bool, // its name says what the texts and pictures in it do: they are left out
}

@(private)
NS_ROLES := [Role]Ns_Role {
	.None          = {role = "AXGroup"}, // (no node has it)
	.Window        = {role = "AXGroup"}, // (the NSWindow is the window)
	.Group         = {role = "AXGroup"},
	.Label         = {role = "AXStaticText", leaf = true},
	.Button        = {role = "AXButton", titled = true, leaf = true},
	.Text_Field    = {role = "AXTextField"},
	.Text_Area     = {role = "AXTextArea"},
	.Check_Box     = {role = "AXCheckBox", titled = true, leaf = true},
	.Switch        = {role = "AXCheckBox", subrole = "AXSwitch", titled = true, leaf = true},
	.Radio_Group   = {role = "AXRadioGroup"},
	.Radio_Button  = {role = "AXRadioButton", titled = true, leaf = true},
	.Combo_Box     = {role = "AXPopUpButton", leaf = true},
	.Option        = {role = "AXMenuItem", titled = true, leaf = true},
	.Tab_List      = {role = "AXTabGroup"},
	.Tab           = {role = "AXRadioButton", subrole = "AXTabButton", titled = true, leaf = true},
	.Tab_Panel     = {role = "AXGroup", subrole = "AXTabPanel", description = "tab panel"},
	.Dialog        = {role = "AXGroup", subrole = "AXApplicationDialog", description = "dialog"},
	.List          = {role = "AXList", subrole = "AXContentList", description = "list"},
	.List_Item     = {role = "AXGroup", description = "list item"},
	.Image         = {role = "AXImage"},
	.Slider        = {role = "AXSlider"},
	.Tooltip       = {role = "AXGroup", subrole = "AXUserInterfaceTooltip", description = "tooltip"},
	.Link          = {role = "AXLink", titled = true, leaf = true},
	.List_Box      = {role = "AXMenu"},
	.Menu          = {role = "AXMenu"},
	.Menu_Item     = {role = "AXMenuItem", titled = true, leaf = true},
	.Separator     = {role = "AXSplitter", subrole = "AXContentSeparator", description = "separator"},
	.Password_Text = {role = "AXTextField", subrole = "AXSecureTextField"},
	.Heading       = {role = "AXHeading", description = "heading", titled = true},
	.Navigation    = {role = "AXGroup", subrole = "AXLandmarkNavigation", description = "navigation"},
	.Main          = {role = "AXGroup", subrole = "AXLandmarkMain", description = "main"},
	.Banner        = {role = "AXGroup", subrole = "AXLandmarkBanner", description = "banner"},
	.Content_Info  = {role = "AXGroup", subrole = "AXLandmarkContentInfo", description = "content information"},
	.Complementary = {role = "AXGroup", subrole = "AXLandmarkComplementary", description = "complementary"},
	.Region        = {role = "AXGroup", subrole = "AXLandmarkRegion", description = "region"},
	.Search        = {role = "AXGroup", subrole = "AXLandmarkSearch", description = "search"},
	.Form          = {role = "AXGroup", subrole = "AXLandmarkForm", description = "form"},
	.Alert         = {role = "AXGroup", subrole = "AXApplicationAlert", description = "alert"},
	.Status        = {role = "AXGroup", subrole = "AXApplicationStatus", description = "status"},
	.Progress_Bar  = {role = "AXProgressIndicator"},
	.Tree          = {role = "AXOutline"},
	.Tree_Item     = {role = "AXRow", subrole = "AXOutlineRow"},
	.Table         = {role = "AXTable"},
	.Table_Row     = {role = "AXRow", subrole = "AXTableRow"},
	.Cell          = {role = "AXCell"},
	.Column_Header = {role = "AXCell", description = "column header"},
	.Toolbar       = {role = "AXToolbar"},
	.Spin_Button   = {role = "AXIncrementor"}, // (a number field: AXTextField, ns_role)
	.Block_Quote   = {role = "AXGroup", description = "block quote"},
	.Splitter      = {role = "AXSplitter"},
}

// The attributes an element can have; which ones it has: ns_attributes.
@(private)
Ns_Attr :: enum u8 {
	Role,
	Subrole,
	Role_Description,
	Title,
	Description,
	Title_Element,
	Help,
	Placeholder,
	Value,
	Value_Description,
	Min_Value,
	Max_Value,
	Orientation,
	Enabled,
	Focused,
	Selected,
	Expanded,
	Disclosing,
	Disclosure_Level,
	Disclosed_Rows,
	Disclosed_By_Row,
	Required,
	Invalid,
	Busy,
	Modal,
	Live,
	Identifier,
	Parent,
	Window,
	Top_Level,
	Position,
	Size,
	Children,
	Selected_Children,
	Tabs,
	Rows,
	Visible_Rows,
	Selected_Rows,
	Row_Count,
	Column_Count,
	Column_Headers,
	Index,
	Row_Range,
	Column_Range,
	Character_Count,
	Selected_Text,
	Selected_Range,
	Visible_Range,
	Caret_Line,
}

@(private)
NS_ATTRS := [Ns_Attr]string {
	.Role              = "AXRole",
	.Subrole           = "AXSubrole",
	.Role_Description  = "AXRoleDescription",
	.Title             = "AXTitle",
	.Description       = "AXDescription",
	.Title_Element     = "AXTitleUIElement",
	.Help              = "AXHelp",
	.Placeholder       = "AXPlaceholderValue",
	.Value             = "AXValue",
	.Value_Description = "AXValueDescription",
	.Min_Value         = "AXMinValue",
	.Max_Value         = "AXMaxValue",
	.Orientation       = "AXOrientation",
	.Enabled           = "AXEnabled",
	.Focused           = "AXFocused",
	.Selected          = "AXSelected",
	.Expanded          = "AXExpanded",
	.Disclosing        = "AXDisclosing",
	.Disclosure_Level  = "AXDisclosureLevel",
	.Disclosed_Rows    = "AXDisclosedRows",
	.Disclosed_By_Row  = "AXDisclosedByRow",
	.Required          = "AXRequired",
	.Invalid           = "AXInvalid",
	.Busy              = "AXElementBusy",
	.Modal             = "AXModal",
	.Live              = "AXARIALive",
	.Identifier        = "AXIdentifier",
	.Parent            = "AXParent",
	.Window            = "AXWindow",
	.Top_Level         = "AXTopLevelUIElement",
	.Position          = "AXPosition",
	.Size              = "AXSize",
	.Children          = "AXChildren",
	.Selected_Children = "AXSelectedChildren",
	.Tabs              = "AXTabs",
	.Rows              = "AXRows",
	.Visible_Rows      = "AXVisibleRows",
	.Selected_Rows     = "AXSelectedRows",
	.Row_Count         = "AXRowCount",
	.Column_Count      = "AXColumnCount",
	.Column_Headers    = "AXColumnHeaderUIElements",
	.Index             = "AXIndex",
	.Row_Range         = "AXRowIndexRange",
	.Column_Range      = "AXColumnIndexRange",
	.Character_Count   = "AXNumberOfCharacters",
	.Selected_Text     = "AXSelectedText",
	.Selected_Range    = "AXSelectedTextRange",
	.Visible_Range     = "AXVisibleCharacterRange",
	.Caret_Line        = "AXInsertionPointLineNumber",
}

// The attributes that take a parameter: a text's, and a table's cell.
@(private)
Ns_Param :: enum u8 {
	String,            // of a range
	Attributed_String,
	Bounds,            // on screen, of a range
	Style_Range,       // around an index
	Character_Range,
	Range_At,          // of the character at a point on screen
	Line_Range,
	Line,              // of an index
	Cell,              // at [column, row]
}

@(private)
NS_PARAMS := [Ns_Param]string {
	.String            = "AXStringForRange",
	.Attributed_String = "AXAttributedStringForRange",
	.Bounds            = "AXBoundsForRange",
	.Style_Range       = "AXStyleRangeForIndex",
	.Character_Range   = "AXRangeForIndex",
	.Range_At          = "AXRangeForPosition",
	.Line_Range        = "AXRangeForLine",
	.Line              = "AXLineForIndex",
	.Cell              = "AXCellForColumnAndRow",
}

@(private)
Ns_Action :: enum u8 {
	Press, // (first: what VoiceOver takes for the default)
	Increment,
	Decrement,
	Confirm,   // a field: Enter
	Cancel,    // Escape: a dialog, popover, menu or open popup
	Show_Menu, // a popup button's popup, else the context menu
	Scroll,    // into view
}

@(private)
NS_ACTIONS := [Ns_Action]string {
	.Press     = "AXPress",
	.Increment = "AXIncrement",
	.Decrement = "AXDecrement",
	.Confirm   = "AXConfirm",
	.Cancel    = "AXCancel",
	.Show_Menu = "AXShowMenu",
	.Scroll    = "AXScrollToVisible",
}

@(private)
Ns_Note :: enum u8 {
	Focus,
	Value,
	Title,
	Selected_Text,
	Selected_Children,
	Selected_Rows,
	Row_Count,
	Row_Expanded,
	Row_Collapsed,
	Expanded,
	Invalid,
	Busy,
}

@(private)
NS_NOTES := [Ns_Note]string {
	.Focus             = "AXFocusedUIElementChanged",
	.Value             = "AXValueChanged",
	.Title             = "AXTitleChanged",
	.Selected_Text     = "AXSelectedTextChanged",
	.Selected_Children = "AXSelectedChildrenChanged",
	.Selected_Rows     = "AXSelectedRowsChanged",
	.Row_Count         = "AXRowCountChanged",
	.Row_Expanded      = "AXRowExpanded",
	.Row_Collapsed     = "AXRowCollapsed",
	.Expanded          = "AXExpandedChanged",
	.Invalid           = "AXInvalidStatusChanged",
	.Busy              = "AXElementBusyChanged",
}
