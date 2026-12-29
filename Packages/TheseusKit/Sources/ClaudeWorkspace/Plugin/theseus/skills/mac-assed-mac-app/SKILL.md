---
name: "mac-assed-mac-app"
description: "Use when building, porting, reviewing or quickly sketching a macOS app UI (Swift, SwiftUI, AppKit) so it behaves like a true Mac app, not an iOS, web or cross-platform one. For a Theseus applet, use applet-design."
---

# Mac-assed Mac app

An app that is unapologetically a Mac app: native, uses system controls and conventions, plugs into OS features, and invents no custom non-Mac UI. "Native" is not enough; Catalyst ports and many SwiftUI apps are native and still feel wrong. Test: would a long-time Mac user feel at home with nothing to learn?

Canon: NetNewsWire, Transmit, Nova, BBEdit, MarsEdit, Pages.

## First: pick the archetype

The archetype sets the scene type and which rules apply. Decide before writing UI.

| Archetype | Scene | Last window closed | Comes with |
|---|---|---|---|
| Document (BBEdit, Pages) | `DocumentGroup` | keeps running | autosave, versions, revert, proxy icon, Open Recent, window tabs |
| Library (NetNewsWire, Transmit) | `WindowGroup` + `NavigationSplitView` | keeps running, Dock click reopens | sidebar, list, detail; several windows onto one store |
| Utility | `Window` | quits | one window, no New |
| Menu bar extra | `MenuBarExtra` + `LSUIElement` | n/a | no Dock icon; Settings is still a real window |

## Tiers and ids

- Unmarked rules apply to every app.
- (C) applies when the app has content of that kind: items, files, text, selections.
- (O) is optional: do it when cheap or asked.

Rule ids (M1, K2 and so on) are stable. Cite them in reviews.

## Menus
- M1 Full menu bar: App, File, Edit, View, Window, Help, in that order, with the standard items.
- M2 Every command lives in the menu bar; toolbar and context menus are shortcuts to it, never the only route.
- M3 Commands act on the key window and its selection, and disable (never hide) when they don't apply.
- M4 Titles use title case, end in an ellipsis when the command needs more input (Export…), and commands that show or hide something rename themselves (Show Sidebar / Hide Sidebar). A standing preference keeps its title and takes a checkmark.
- M5 Settings… on ⌘, opens a window (Settings scene), never a tab, sheet or file.
- M6 Standard shortcuts work and are never reassigned: ⌘N O S W Q Z ⇧⌘Z A C X V F G H M, ⌘, and ⌃⌘F.
- M7 (C) Open Recent in file-based apps.
- M8 (C) Services work, including from context menus.
- M9 Menus and pop-ups are grouped: separators between groups of related items, a header over each group in a long list, a checkmark on the current choice, and after a last separator the commands that manage the listed things (Edit Destinations…). An empty group shows a disabled placeholder (No Recent Searches).
- M10 A command with variants is one button with a pull-down attached. Rarely used commands for a pane or an item go behind one ellipsis button at its trailing edge, as well as in the menu bar.
- M11 (O) Buttons in sheets and popovers show their shortcut in the title (Add Time Entry ⌘↩). A row picked by key shows the key at its trailing edge, and a field with a shortcut shows it in its placeholder (Filter ⌘F).
- M12 (C) A command whose scope is not obvious names it: "Edit 4 Photos", or Import Selected beside Import All.

## Keyboard
- K1 Every action reachable by keyboard; Tab moves focus; Return and Esc hit default and cancel.
- K2 (C) Lists: arrows move, ⌘A selects all, ⌘-click and ⇧-click extend, Delete removes, Return or double-click opens, Space previews, typing jumps to a match.
- K3 (C) In search/filter fields, Up/Down move through results while typing continues.
- K4 Text fields are system text fields: Emacs bindings, user key bindings, system text replacements, smart quotes per system setting, spell check.
- K5 (C) A field that reads formatted input (fractions, units, currency) keeps what is typed as text and parses it on Return or when focus leaves. Parsing and rewriting at every key turns 33 3/8 into another number.

## Search
- Q1 (C) Search across the window is the last toolbar item at the trailing end, with only the inspector toggle after it, or at the top of the sidebar when it searches what the sidebar lists. A filter for one list sits in that list's pane: at its top, in the bar under it beside Add or at the trailing end of its header. The placeholder names what it searches (Filter File Name); plain Search will do when the window has one field.
- Q2 (C) Search that can look in more than one place offers the scope at the field: a menu on the magnifier (scopes, then recent searches, then Clear Recent Searches), or a row of choices under the header that starts with All.
- Q3 (C) Results mark the matched letters in each row and in the open content, and the count shows at the field (143 matches). A filtered outline keeps the parents of each match and says what it left out (2 Hidden).

## Windows
- W1 Windows remember size and position, have a sensible minimum size, and restore with their state on relaunch.
- W2 (C) Multiple windows where the archetype allows. Document apps use NSDocument / DocumentGroup: autosave, versions, revert, proxy icon.
- W3 Inactive windows look subdued; only the key window's controls have color (`appearsActive`).
- W4 Full screen works; document and library apps support window tabs.
- W5 Last-window-closed behavior follows the archetype table.
- W6 (C) A menu bar extra shows live state in the bar itself. Its menu opens with a disabled status line (Hazel: Running), then the command that changes that state, and ends with the command that opens the app. A panel opens with the insertion point in its search field.
- W7 (O) A list or set of controls used alongside other windows is a small floating panel (NSPanel, utility style) with a short title and only the controls for its one job.

## Selection and focus
- S1 (C) Selected rows in an unfocused view draw de-emphasized (gray).
- S2 (C) Right-click on an unselected item draws a focus ring on that item, acts on that item, and does NOT change the selection. Right-click inside the selection acts on the whole selection.
- S3 A focus ring shows which view takes keystrokes.
- S4 (C) Hierarchies use an outline view: disclosure triangles in one list, with selection and keyboard behavior shared across levels.
- S7 (C) Objects on a custom canvas behave like list rows: click selects, ⌘-click adds or removes, ⌘A selects all, arrows nudge, Delete removes, right-click opens the same menu as elsewhere, and selection is gray when the canvas is unfocused.
- S8 (C) Commands that move or space several items keep items that belong together, such as a stack, in their arrangement.
- S9 (C) A selected canvas object has a thin accent outline with small square handles, never a fill over it, and its row in the layer list is selected too. Modal tools are one strip of icon buttons beside or above the canvas, with exactly one drawn as current.

## Work in progress
- B1 (C) Work in progress, such as a timer, a download or playback, runs whatever is selected. It belongs to the app's model, never to a detail view that goes away with the selection, and starting another one never silently replaces it.
- B2 (C) When people use the app while looking away from the screen (a timer, a recipe, a workout), its cues have sound: a warning early enough to act on before the deadline, and a different sound for each thing to do. Text on screen alone is not a cue.
- B3 (C) A process with an end shows that it finished. It does not go back to its first step looking ready to start.
- B4 (C) Running work shows on the item that runs: a state word, the elapsed time or amount, and Stop in place of Start. A busy row shows its progress in place of its usual value. Idle is drawn too, never left blank.
- B5 (C) How far along a set of items is shows small and inline, with numbers: a fraction (1/4), a pie, or a thin bar with "61,475 of 75,000 words" under it.
- B6 (C) State that outlasts the selection has one fixed place: the app's or document's state and the last result with how long it took, as a glyph, words and a figure (Connected; 201 Created, 283 ms). A state the person must resolve stays in a box above the list until it is over, with what is left and the way out (2 unresolved conflicts, Abort). A line beside Run says what it will do, or why it can't.
- B7 (C) An action on many items gathers them first, states the outcome, and runs from one button beside the count (3 items to copy, Apply…).
- B8 (C) Data fetched from elsewhere shows its age (Last update: Today, 4:52 PM), with a refresh button when the app can fetch it again.

## Look
- L1 System controls, SF font, SF Symbols. Take the current system design from standard controls; never hard-code chrome, materials or corner radii.
- L2 Laid out for pointer, keyboard and big windows: no iOS nav stacks in place of a sidebar, oversized buttons, full-page sheets or bottom tab bars. A pane beside a sidebar may open one of its items in place, with Back (P8).
- L3 Hover states and tooltips on icon buttons.
- L4 Respect Dark Mode, accent color, Reduce Motion, Reduce Transparency, Increase Contrast.
- L5 Lay out toolbar items per pane on purpose in split views; let users customize the toolbar. The sidebar toggle comes first, a Back / Forward pair next where there is history, and search last.
- L6 Static text worth copying (values, paths, errors) is selectable.
- L7 Controls look the way the system draws them. When a request (often a screenshot or mockup) needs custom drawing or overrides a stock control's look, say so before building and offer the closest stock control; Apple's design wins over the request's particulars unless the user insists. Custom views that remain are shared components in one folder, built once and reused.
- L10 (C) Icon-only state columns, such as a status or an On switch, go first and are as narrow as their header. Row action buttons go last.
- L11 Layout is declarative: sizing only as constraints and values set once on properties (init, class constants, enums), such as `minimumThickness`, `holdingPriority` or `preferredThicknessFraction`. No layout math in `viewDidAppear`, `viewWillAppear`, resize callbacks or per-frame code; when a layout seems to need code, say so before writing it. A drawing to scale is a custom SwiftUI `Layout` that places each item from its real measurements, with `onGeometryChange` only to convert drag distances.
- L12 (C) Color beyond the system roles carries data and nothing else: a status dot, a tinted capsule for a tag or a code, a stripe for a label the user assigned, a chart series. One color means one thing throughout, and it always comes with text or a glyph. Text stays primary or secondary, except syntax-colored source and query text, a title in the color its category was given, a negative amount in red that also has its minus sign, and a small accent-colored command that reveals more (Show More). Fixed sidebar rows may each have an icon color of their own.
- L13 (C) Empty is designed. An empty pane shows one gray line naming what is missing ("No Filter Selected") and, when the user can fill it, the button that does, a field with a computed default shows it as its placeholder ("Automatic"), and an empty drop target is a dashed outline with one line saying what to drop.
- L14 An icon button that toggles is tinted or filled while on and plain while off, so a row of them reads without clicking.

## Panes
- P1 (C) Each pane says what it shows, with a count or scope in secondary text ("297 rules", "7 of 1,119 records"): the window title and subtitle for the main pane, a header row for the others. A segmented control there, or in the bar under the content, switches views of the same subject (Content | Structure | DDL), and its segments may carry counts.
- P2 (C) Selection and totals go in one line of small secondary text under the content ("1 of 37 selected", "433 words"). When rows have amounts, it also sums the selected ones. Totals of the whole table follow R11.
- P3 (C) A list's Add sits with that list: in a bar under it at the leading end, with Remove and an action menu, or at the trailing end of its header. Where a pane holds more than one kind of thing, the button names what it adds (New Session). Remove is disabled while nothing is selected, and may be left to Delete and the context menu. View toggles and zoom go at the trailing end of the bottom bar, zoom shows its percentage, and the P2 line shares the bar.
- P4 (C) A sidebar lists fixed rows first (Today, Inbox), then groups under small gray headers or, when they need no name, set apart by space. Each row is an icon, a one-line title and an optional trailing count. Folders disclose in place. Rows that are a document's own headings need no icon.
- P5 (C) An inspector is a narrow pane beside the content: titled sections that collapse, small controls, paired fields two to a row (X and Y), and the unit inside or after each number field. A section with nothing to edit stays visible and disabled. A section's own switch, reset or + sits at the trailing end of its header, and a section that is off shrinks to that header. In a pane this narrow, labels lead without a colon, beside their fields or above them.
- P6 Each side pane has its own Show / Hide command and button. A narrow window drops text labels and column headings first and keeps icons, values and controls.
- P7 (C) Saved searches are their own sidebar group, with a glyph that differs from a folder. A sidebar of labels (projects, tags, categories) has an All row first and a row for items with none. Different kinds of list share a sidebar behind an icon strip at its top or stacked under their own headers, never merged into one list. In a document app the sidebar outlines the open document.
- P8 (C) Where people move among many items, a joined Back / Forward pair sits before the title, each chevron dimmed when it has nowhere to go. It adds to the sidebar and never replaces it. A pane that only opens an item one level down has Back alone. A pane that shows a place in a hierarchy is headed by a chevron path with the current item last; when space is short the middle segments collapse first.
- P9 (C) A detail pane opens with the item's icon or picture and its name in the largest type on screen, then its key facts, then its main actions, then the body. A panel that edits one object has a rename control and the object's On switch in that first row.
- P10 (C) When the list needs several columns or the detail is wide (code, logs, tables), the list goes above and the selected item below at full width, with a divider to drag.
- P11 (C) With the sidebar hidden or no room for one, the pane's title becomes a pop-up that switches lists.
- P12 (C) Filters that hide items stay in view above the list while they apply, as tokens or a strip naming them, with a way to clear them.
- P13 (C) A field that adds to a log, such as messages or questions and answers, spans the bottom of the pane under the log, and Return sends.

## Rows and data views
- R1 (C) A row that needs more than a title has a leading icon or thumbnail, the title on line one, a secondary line under it (path, source, preview) and a trailing right-aligned value in secondary color (count, time, size), or in primary when it is what the row is about, such as an amount of money. When only some rows have a picture, it goes at the trailing edge so that titles line up. Something to read adds a gray preview as a third tier, and several attributes show as a small gray glyph and a short value each. A person is a round picture, or initials on a circle of the same size.
- R2 (C) A row's most frequent action sits on the row as a control: a switch, a Run button, a slider or a trailing ellipsis menu. It works without selecting the row first.
- R3 (C) Table columns fit their values: numbers right-aligned with their unit in monospaced digits, hashes and code monospaced, dates short in a list and in full in the detail, with near dates relative (Yesterday, in 7 days), empty cells blank or a dimmed dash, one way throughout, the sorted column marked in its header, and spare width given to the title column. Names whose ends tell them apart, such as file names, truncate in the middle.
- R4 (C) Items that are pictures show as a grid of thumbnails with a ring on the selection. Items with names have a caption; photos need none. A grid / list switch is for items that also have facts worth a list.
- R5 (C) A diff has a line-number gutter with +, - or ~ marks, a tint across each changed line (green added, red removed) with a stronger tint on the changed words, unchanged runs folded into one row ("40 Unchanged Lines"), and a "Change 1 of 2" stepper.
- R6 (C) A chart gives its exact values. A few are on the marks or in a list beside it: the series color as a dot, the name, and the value right-aligned, largest first. With many, pointing at the chart marks the position and shows the value there. Axes have few, short, rounded labels (200K) and a heavier line at zero. The headline figure is a large number with a small gray caption, and the records behind a chart are in the same view.
- R7 (C) Multi-column tables and long checkbox lists tint every other row, and the tint continues below the last row. Sidebars are never striped.
- R8 (C) A long content list is split by bold headings on a hairline, with the group's own + or … on the heading line. A list in time order gets date headers, and today stands out. Its rows show the time for today, then Yesterday, then the weekday, then a short numeric date.
- R9 (C) An item that is done, paused or turned off stays in place or moves to a group of its own, dimmed or struck through, with a glyph or word giving the reason.
- R10 (C) Text the person writes or reads as a document is set in the document's font, not the UI font. Code is monospaced beside a gutter of right-aligned gray line numbers, with a faint band on the current line.
- R11 (C) A table of amounts has a bold Total in line with its columns, above the first row or after the last, where sorting does not move it. Groups carry their own subtotals.
- R12 (C) In a table that mixes typed and computed values, the ones that can be edited have a field border and the computed ones are plain text. Expected or planned amounts look different from actual ones and are never added to them unmarked.

## Forms
- F1 A form, outside grouped settings (F11) and inspectors (P5), has labels right-aligned in one column, each ending in a colon, and controls on one shared leading edge. Groups are set apart by space or a hairline; a settings pane may box them. Checkbox labels use sentence case; buttons and pop-up items use title case.
- F2 An option that depends on another sits indented under it and is disabled, not hidden, while its parent is off. A number or pop-up that completes a sentence sits inside it, with its unit after it (Prune log after [30] days).
- F3 A slider whose exact value matters shows it with its unit at the trailing end, as text or as a field that also takes typing. A level set by eye or ear (volume, zoom, size) needs no number and has a glyph at each end instead. Label both ends when the directions need naming (Shorter / Longer), and mark a neutral point with a tick.
- F4 (C) In a rule editor each condition is a row of attribute pop-up, operator pop-up and value field, with - and + at its trailing edge, under a heading sentence that holds the All / Any pop-up. Nested groups indent. Show a live example of the result where there is one ("Example: item-2020-10-18.pdf").
- F5 Only when a control's label cannot carry its consequence, limit or accepted format, one line of small secondary text sits directly under it, on the control's leading edge. It never restates the label.
- F6 (C) A pop-up that sets several values at once shows the result in one small line under it (MP3 256 kbps VBR Stereo) and reads Custom when the values match no preset. Settings behind Options… or Edit… are summed up in words beside that button.
- F7 A choice among a few options that is easier to see than to name is a row of icon segments or small captioned pictures with a ring on the current one, not a pop-up.
- F8 (C) A field that holds several tags, or mixes typed text with variables, shows each as a token (NSTokenField).
- F9 (C) Read-only facts about an item are label and value pairs: gray right-aligned labels, and plain selectable values on one leading edge with no field borders. In a narrow pane the labels lead and the values trail.
- F10 A button disabled for a reason the person can't see has a short line beside it saying why (No silence found, try decreasing sensitivity).
- F11 (C) Grouped settings rows, as in System Settings, have the label leading in sentence case with no colon and the control trailing. Rows that belong together share a box, with a bold title above it when the group needs a name. A settings window uses F1 or F11 throughout, not both.
- F12 (C) A value people step or nudge has its reset beside it: Today between the two arrows of a date stepper, or a reset button next to an adjusted value.
- F13 (C) In a popover or inspector, an empty optional field may drop its label and say in its placeholder what to add (Add Location). It still has its accessibility label.

## Dialogs and settings
- D1 Alerts and confirmations are sheets on their window, with verb-labeled buttons (Delete, not OK), a destructive role where it applies, and Return/Esc wired.
- D2 Settings apply instantly (no OK or Apply), live in UserDefaults, and use toolbar-tabbed panes when there is more than one group, or a sidebar of panes with a search field when there are too many for a tab row. Two or three small groups can share one pane.
- D3 Open and save go through the system panels; files live where the user puts them.
- D4 In a sheet, Cancel and the default button sit at the bottom trailing edge, default last. Actions that don't dismiss it (Reset, Validate) and the help button sit at the bottom leading edge. A sheet that edits one thing starts with its name field. The default button is disabled until the required fields are filled.
- D5 (C) A short pick or set on one item (a date, a tag, a color, one parameter), or a quick edit of a small item such as a calendar event, is a popover anchored to the item. A long list in it starts with a field that filters it, with the first match highlighted.
- D6 (O) Go-to-anything is a small panel over the window: one large field, and under it rows of icon, name and where the item lives, with the first match selected.
- D7 (C) Editing that takes over a pane has a prominent Done and a Revert, which is disabled while nothing has changed.

## System integration
- I1 (C) Undo/Redo everywhere, with named actions (Undo Rename).
- I2 (C) Copy/paste rich and plain types.
- I3 (C) Drag and drop in and out wherever content can move (files, text, images, reordering), with feedback on the drag source.
- I4 (C) Quick Look, Share menu and Print for content that suits them.
- I5 VoiceOver labels on everything; full keyboard access. A SwiftUI `TextField` in a `Form` needs its own `.accessibilityLabel`, since its visible title may not reach it.
- I6 Launch fast, stay small, support sudden termination.
- I7 (O) Spotlight, AppleScript, Shortcuts (App Intents).

## Errors
- E1 Never `try?` or `try!`. Use do/catch, and log the error unless the failure is an expected miss.
- E2 No private APIs, no looking up AppKit internals by class name, no walking the view hierarchy for undocumented subviews, and no similar hacks without asking first. When the public API cannot do it, say what the limitation is and offer options.

## Tells
Any of these is a fail on its own:
- Hamburger menu, or commands that exist only in a button or popover.
- Hand cursor on buttons.
- `.onTapGesture` on text or shapes standing in for a button. Selecting an object on a canvas (S7) is fine.
- In-window toasts or banners where an alert or a system notification belongs. A box that stays above a list until a blocked state is resolved (B6) is fine.
- Custom title bar, window controls or scroll bars.
- In-window back button standing in for sidebar or split navigation. Back, or a Back / Forward pair, beside a sidebar (P8) is fine.
- Settings in a sheet, a tab or a text file.
- Menu items hidden instead of disabled.
- Hierarchies built from stacked DisclosureGroups.

## SwiftUI map

Assumes macOS 14 or later; check the project's deployment target before using a row.

| Need | API |
|---|---|
| Menu bar (M1, M2) | `.commands`, `CommandGroup(replacing:)`, `CommandMenu`, plus `SidebarCommands()`, `ToolbarCommands()`, `InspectorCommands()`, `TextEditingCommands()` |
| Commands follow the key window (M3) | `focusedSceneValue` with `@FocusedValue` / `@FocusedBinding`; `.disabled` when the value is nil |
| Settings (M5, D2) | `Settings { TabView { } }`, `@AppStorage`, `SettingsLink` |
| List behavior (K2, S1, S2) | `List` / `Table` with `selection:` and `contextMenu(forSelectionType:menu:primaryAction:)`, `.onDeleteCommand`, `.quickLookPreview`; `.onMoveCommand` for arrows in a custom container |
| Sidebar rows (P4) | `List` with `Section`, `Label` and `.badge` |
| Empty pane (L13) | `ContentUnavailableView` |
| Table columns (R3) | `Table` with `sortOrder`, `.monospacedDigit()`, `.font(.body.monospaced())` |
| Split button (M10) | `Menu` with `primaryAction` |
| Row stripes (R7) | `.alternatingRowBackgrounds()` |
| Toggle buttons (L14) | `Toggle` with `.toggleStyle(.button)` |
| List over detail (P10) | `VSplitView` |
| Token field (F8) | AppKit only: wrap NSTokenField |
| Forms (F1, F11) | `Form` with `LabeledContent`, the default `.columns` style; `.formStyle(.grouped)` for F11 |
| Chart readout (R6) | `chartXSelection(value:)` with a `RuleMark` |
| Hierarchies (S4) | `Table(_:children:)`, or `OutlineGroup` in `List`; NSOutlineView when those fall short |
| Default and cancel (K1) | `.keyboardShortcut(.defaultAction)`, `.keyboardShortcut(.cancelAction)`, `.onExitCommand` |
| Arrows while typing (K3) | AppKit only: a focused SwiftUI text field eats the arrows, so wrap NSSearchField and handle `moveUp:` / `moveDown:` in the delegate's `control(_:textView:doCommandBy:)` |
| Window state (W1) | `@SceneStorage`, `.defaultSize`, `.windowResizability`, `.frame(minWidth:minHeight:)` |
| Inactive look (W3) | `@Environment(\.appearsActive)` |
| Quit on last window (W5) | free when `Window` is the only scene; otherwise `applicationShouldTerminateAfterLastWindowClosed` via `NSApplicationDelegateAdaptor` |
| Toolbar (L5) | `.toolbar(id:)` with `ToolbarItem(id:)` |
| Tooltips, selectable text (L3, L6) | `.help()`, `.textSelection(.enabled)` |
| View switch (P1) | `Picker` with `.pickerStyle(.segmented)` |
| Declarative sizing (L11) | `.frame(minWidth:idealWidth:maxWidth:)`, `.layoutPriority`, `Grid`, `ViewThatFits`; `NSSplitViewItem` properties in AppKit |
| Alerts (D1) | `.alert` / `.confirmationDialog` with `Button(role: .destructive)`, `.dialogSuppressionToggle` |
| File panels (D3) | `.fileImporter`, `.fileExporter` |
| Undo (I1) | `@Environment(\.undoManager)`, `setActionName` |
| Copy/paste, drag and drop (I2, I3) | `Transferable`, `.copyable`, `.pasteDestination`, `.draggable`, `.dropDestination`, `.onMove` |
| Share (I4), inspector (P5) | `ShareLink`, `.inspector(isPresented:)`, `.controlSize(.small)` |
| Sudden termination (I6) | `NSSupportsSuddenTermination` in Info.plist; `disableSuddenTermination()` around unsaved work |

- Prefer List / Table: they give the system selection states and the context-menu ring for free.
- Since macOS 15 a plain List is no longer an NSTableView underneath, so don't count on NSTableView extras; type-select needs a wrapped NSTableView (`allowsTypeSelect`).
- Drop to AppKit (NSViewRepresentable, NSTableView, NSDraggingSource, NSToolbar) when SwiftUI can't do it: context-menu ring outside List, drag source state, arrows while typing, type-select, precise toolbars, Services on custom views (`validRequestor(forSendType:returnType:)`).
- Never ship an iOS layout as-is.

## Runtime check
A first pass written from code alone usually has problems that are obvious on screen. When you have access and permission to launch the app, take screenshots and drive it after every UI change and before replying, in a throwaway VM or a separate macOS account when tools for one are installed:
- Look for truncated or clipped text, collapsed or oversized columns, overlapping views, empty panes and controls missing from the toolbar.
- Use what you changed: click it, choose its menu item, press its shortcut, right-click it, Tab through it, and resize the window.
- Type into fields one key at a time, with a pause between keys. Setting the whole value at once hides fields that rewrite themselves.
- When a click or shortcut fails only through a tool, ask the person to try it before changing code for it.
- Fix what you find, then check again.

Without that access, say so and list what to check by hand.

## Trial by a user
Before showing the person a new app or a new flow in one, and when you can start subagents, have one judge it as someone who does the task it is for:
- Give it a persona with years of that task and the tools they use now, and one session of that task to walk through. Leave out your own list of weak spots.
- It reads the source and data and takes at most two screenshots. It does not click or type, and changes nothing.
- It reports at most five problems, worst first: wrong numbers, wrong order of steps, what would go wrong for real. It cites a source for any fact it calls wrong.
- Check its problems yourself, fix the bugs, and give the person the rest as choices.

## Review mode
1. State the archetype.
2. Give every rule one status by id: pass, fail, n/a or check by hand. Check by hand is for behavior that code can't confirm (S2 ring, W3 inactive look, K4 text behavior). Settle what you can with a runtime check; the rest stays check by hand.
3. List fails first, worst first (unmarked, then (C), then (O)), each with its fix and file:line. Then any tells. Collapse passes and n/a to one line of ids each.
4. End with the check-by-hand items as a test script: one action and one expected result per line.

## Appearance audit
Run on request ("appearance audit", "custom UI audit"), or as part of review mode for L7. It finds code whose only job is a look that no stock control gives. Report only; change nothing.
1. Search for `draw(_:)` overrides; symbol images redrawn (`NSImage(size:flipped:drawingHandler:)`, `lockFocus`, compositing operations such as `.destinationOut` or `.sourceAtop`); `paletteColors` or baked tints on bezeled buttons; hard-coded alpha, inset or offset values with comments like "to match"; subviews added on top of controls; layer overrides (`backgroundColor`, `cornerRadius`, `borderColor`) on standard views; SwiftUI `.background` or `.overlay` shapes that restyle a stock control.
2. For each hit give file:line, the look it produces, the stock control or API that comes closest, what would look different, and how many lines it would delete.
3. Rank worst first: chains where custom code patches other custom code, then code that copies system rendering values, then one-off styling.
4. Mark candidates for a shared component when the same custom look appears in more than one place.

## Sketch mode
Use when the user wants to brainstorm or iterate on a UI before any model, persistence or project structure exists. The sketch is one `.swift` file with hardcoded data, compiled with `swiftc` and relaunched in about two seconds.

### Setup
1. Pick the archetype, then a short PascalCase name, e.g. `Feeds`. The binary name becomes the app menu title.
2. Copy `sketch-template.swift` from this skill's directory to `sketches/<Name>.swift` at the project root.
3. Rename `SketchApp` to `<Name>App`, set the window title, and replace `ContentView` with a first pass at the UI.

### Build and launch
Build output goes to `$TMPDIR/ui-sketch/<Name>`, so only the `.swift` file lands in the project. Build:

```bash
dir="$TMPDIR/ui-sketch/<Name>"; mkdir -p "$dir"; swiftc -parse-as-library -Onone sketches/<Name>.swift -o "$dir/<Name>"
```

A failed build leaves the previous window running; fix the errors and rebuild. Then relaunch, setting `SKETCH_RELOAD=1` on every launch after the first so the window comes forward without taking focus:

```bash
pkill -f "$dir/<Name>"; rm -f "$dir/window"; SKETCH_RELOAD=1 SKETCH_WINDOW_FILE="$dir/window" nohup "$dir/<Name>" >"$dir/log" 2>&1 &
```

The app writes its window number to `$dir/window`. Wait for it, give layout a second, and capture:

```bash
for _ in {1..50}; do [ -s "$dir/window" ] && break; sleep 0.1; done; sleep 1; screencapture -x -o -l "$(cat "$dir/window")" "$dir/shot.png"
```

If `$dir/window` stays empty, read `$dir/log`.

### Loop
- Rebuild and relaunch after every edit, then do the runtime check. At minimum read `shot.png`; the user asked for this screenshot, so it is an exception to the no-screen-capture rule.
- The window is usually not key when captured, so subdued colors are expected.
- Check new or changed code against the sketch rules below; a new button, list or field usually needs its menu item, shortcut, context menu or keyboard behavior in the same edit.
- Reply in a line or two: what changed, plus any visual problem or rule left for the user to decide.

### Sketch rules
- Everything lives in one file. Data is top-level `let` arrays of small structs with realistic, varied values (long names, empty states, odd lengths), so the layout gets stressed.
- When several sketches of one app share code, each sketch gets `sketches/<Name>/<Name>.swift` and the common code goes in `sketches/Shared/*.swift`, passed to `swiftc` after the sketch.
- Actions are empty closures or toggle local `@State`. No persistence, networking, async loading, view models or protocols.
- Use real system containers: `NavigationSplitView`, `Table`, `List`, `Form`, `.toolbar`, `.inspector`, `.commands`.
- Visible controls work against the hardcoded data: search filters, selection drives the detail pane, a sidebar choice changes the list. Actions that would write data stay stubs.
- Don't name a type `Task`; it shadows Swift Concurrency.
- Required in every sketch: all Tells; M1, M2, M3, M4, M6, M9; K1, K2; S1, S2, S3; L1, L2, L3, L5, L6, L10, L11, L13, L14; D1; W3.
- Required when the sketch shows that surface: M5 for Settings, W2 for documents or multiple windows, the P, R, F and Q rules for the panes, rows, forms and search it shows, D4 and D5 for sheets and popovers, S7 and S9 for a canvas, I3 and I4 when the UI implies dragging, sharing or previewing.
- Skipped: W1 (the template pins the window on purpose), M7, M8, M11, M12, K3, K4, K5, S8, D2, D3, I1, I2, I5, I6, I7, E1, B1, B2, B3, B4, B5, B6, B7, B8, W6, W7, D6, D7, and the trial by a user.
- When the user is choosing between layouts, put the alternatives in one sketch behind a toolbar `Picker` plus View menu items on ⌘1, ⌘2 and so on.

### Limits
- Each relaunch resets selection and scroll position. If the user is iterating on a deep state, make that state the `@State` default.
- No Info.plist or entitlements: document types, sandbox, notifications, URL schemes and App Intents don't work. Stub them visually.

### Finishing
When the UI is settled, the sketch is the reference for the real app. Offer to write the model types and fields its view hierarchy implies, plus the skipped rules, into the project's notes.
