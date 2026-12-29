---
name: applet-design
description: "Use before writing or changing the views of a Theseus applet (an applets/<name>/ folder with an applet.json and Swift files), so it looks and behaves like part of a Mac app. For a standalone Mac app, use mac-assed-mac-app."
---

# Mac conventions for applets

Build the applet so a long-time Mac user has nothing to learn: stock SwiftUI controls, system behavior, no custom chrome. Rule ids match the mac-assed-mac-app skill, so a review can cite them.

## Where it lives

Each applet has its own `applets/<name>/` folder directly under the project root, holding `applet.json`, its Swift files and its `data/`, and nothing else. Theseus refuses to open an applet anywhere else. Move one you find elsewhere there whole before changing it.

## Where it runs

An applet's views show in Viewer tabs (`ViewerTab`).
- The window and menu bar are Theseus's; the tab has neither.
- `.toolbar`, `.searchable` and `.navigationTitle` show nothing; controls go in the tab itself: a pane header (P1), a bottom bar (P3) or the row they act on (R2).
- The Viewer can be a narrow side panel or a whole window.

## Commands
- M2 Every command has a visible route in the tab: a button in a pane header, in a bottom bar or on its row. Commands on items are also in the item's context menu.
- M3 Commands act on the selection and disable, never hide, when they don't apply: `.disabled(selection.isEmpty)`.
- M4 Titles use title case, end in an ellipsis when the command needs more input (Export…), and commands that show or hide something rename themselves (Show Details / Hide Details). A standing preference keeps its title and takes a checkmark.
- M6 Give frequent commands a `.keyboardShortcut`, never a standard one (Command-N, O, S, W, Q, Z, A, C, X, V, F, G, H, M, comma) with another meaning.
- M9 Menus and pop-ups are grouped: separators between groups of related items, a header over each group in a long list, a checkmark on the current choice, and after a last separator the commands that manage the listed things (Edit Destinations…). An empty group shows a disabled placeholder (No Recent Searches).
- M10 A command with variants is one button with a pull-down attached (`Menu` with `primaryAction`). Rarely used commands for a pane or an item go behind one ellipsis button at its trailing edge.
- M11 The default button and frequent commands show their shortcut, in the title (Save ⌘S) or in the `.help` tooltip, since a tab has no menu bar to list them. A row picked by key shows the key at its trailing edge, and a field with a shortcut shows it in its placeholder.
- M12 (C) A command whose scope is not obvious names it: "Edit 4 Photos", or Import Selected beside Import All.

## Keyboard
- K1 Every action is reachable by keyboard; Tab moves focus; Return and Esc press the `.keyboardShortcut(.defaultAction)` and `.cancelAction` buttons.
- K2 (C) Lists are `List` or `Table` with `selection:`: arrows move, Command-A selects all, Command-click and Shift-click extend, Delete removes (`.onDeleteCommand`), Return or double-click opens (`contextMenu(forSelectionType:menu:primaryAction:)`).
- K4 Text entry uses `TextField` and `TextEditor`, never a custom key handler for typing.
- K5 (C) A field that reads formatted input (fractions, units, currency) keeps what is typed as text and parses it on Return or when focus leaves. `TextField(value:format:)` with a custom format can parse and rewrite the text at every key, which turns 33 3/8 into another number.

## Search
- Q1 (C) A search or filter field sits in the pane it searches: at the top of the list or sidebar, under a segmented scope if there is one, at the trailing end of its header, or in the bar under the list beside Add, taking the spare width. It is a `TextField` with a leading magnifying glass and, once it has text, a clear button. Command-F focuses it. The placeholder names what it searches (Filter File Name); plain Search will do when the tab has one field.
- Q2 (C) Search that can look in more than one place offers the scope at the field: a menu on the magnifier (scopes, then recent searches, then Clear Recent Searches), or a row of choices under the header that starts with All.
- Q3 (C) Results mark the matched letters in each row and in the open content, and the count shows at the field (143 matches). A filtered outline keeps the parents of each match and says what it left out (2 Hidden).

## Selection and focus
- S1 S2 S3 (C) `List` and `Table` draw selection gray when unfocused, a ring on the right-clicked row without changing the selection, and the focus ring; prefer them to stacks of rows.
- S4 (C) Hierarchies use `OutlineGroup` in a `List` or `Table(_:children:)`.
- S7 (C) Objects on a custom canvas behave like list rows: click selects, Command-click adds or removes, Command-A selects all, arrows nudge, Delete removes, right-click opens the same menu as elsewhere, and selection is gray when the canvas is unfocused.
- S8 (C) Commands that move or space several items keep items that belong together, such as a stack, in their arrangement.
- S9 (C) A selected canvas object has a thin accent outline with small square handles, never a fill over it, and its row in the layer list is selected too. Modal tools are one strip of icon buttons beside or above the canvas, with exactly one drawn as current.

## Work in progress
- B1 (C) Work in progress, such as a timer, a download or playback, runs whatever is selected. Its state lives in a data file and its task in the tab's root view, never in a detail view that goes away with the selection, and starting another one never silently replaces it.
- B2 (C) When people use the applet while looking away from the screen (a timer, a recipe, a workout), its cues have sound: a warning early enough to act on before the deadline, and a different sound for each thing to do. Text on screen alone is not a cue.
- B3 (C) A process with an end shows that it finished. It does not go back to its first step looking ready to start.
- B4 (C) Running work shows on the item that runs: a state word, the elapsed time or amount, and Stop in place of Start. A busy row shows its progress in place of its usual value. Idle is drawn too, never left blank.
- B5 (C) How far along a set of items is shows small and inline, with numbers: a fraction (1/4), a pie, or a thin `ProgressView` bar with "61,475 of 75,000 words" under it.
- B6 (C) State that outlasts the selection has one fixed place, in a pane header or the bottom bar: the applet's state and the last result with how long it took, as a glyph, words and a figure (Connected; 201 Created, 283 ms). A state the person must resolve stays in a box above the list until it is over, with what is left and the way out (2 unresolved conflicts, Abort). A line beside Run says what it will do, or why it can't.
- B7 (C) An action on many items gathers them first, states the outcome, and runs from one button beside the count (3 items to copy, Apply…).
- B8 (C) Data that came from elsewhere shows its age (Last update: Today, 4:52 PM). An applet has no network, so take the date from the data file, not from when the tab opened.

## Look
- L1 System controls, the system font through text styles (`.font(.headline)`, never `.system(size:)`), SF Symbols, and semantic colors (`.primary`, `.secondary`, `.tint`) for text and chrome. Other colors only as data (L12). No hard-coded materials, shadows or corner radii.
- L2 Laid out for a pointer and a keyboard: split views (`NavigationSplitView`, `HSplitView`), no `NavigationStack` push navigation in place of a sidebar, oversized buttons, full-size sheets or bottom tab bars. A pane beside a sidebar may open one of its items in place, with Back (P8).
- L3 Every icon-only button has a `.help` tooltip.
- L4 Dark Mode, the accent color, Reduce Motion and Increase Contrast all work, which semantic colors and `@Environment(\.accessibilityReduceMotion)` give.
- L6 Static text worth copying (values, paths, errors) has `.textSelection(.enabled)`.
- L7 Controls look the way the system draws them. When a request (a screenshot, a mockup, "make it look like X") needs custom drawing or restyles a stock control, say so before building and offer the closest stock control. Build the custom look only if the person insists, as one reusable view in a file of its own.
- L10 (C) Icon-only state columns, such as a status or an On switch, go first and are as narrow as their header. Row action buttons go last.
- L11 Layout is declarative: stacks, `Grid`, `ViewThatFits`, `.frame(minWidth:idealWidth:maxWidth:)` and `.layoutPriority`, set once. No `GeometryReader` arithmetic, sizing in `onAppear` or per-frame layout code; when a layout seems to need it, say so before writing it. A drawing to scale is a custom `Layout` that places each item from its real measurements, with `onGeometryChange` only to convert drag distances.
- L12 (C) Color beyond the system roles carries data and nothing else: a status dot, a tinted capsule for a tag or a code, a stripe for a label the person assigned, a chart series. One color means one thing throughout, and it always comes with text or a glyph. Text stays primary or secondary, except syntax-colored source and query text, a title in the color its category was given, a negative amount in red that also has its minus sign, and a small accent-colored command that reveals more (Show More, `.buttonStyle(.link)`). Fixed sidebar rows may each have an icon color of their own.
- L13 (C) Empty is designed. An empty pane shows one gray line naming what is missing (`ContentUnavailableView`, "No Filter Selected") and, when the person can fill it, the button that does, a field with a computed default shows it as its placeholder ("Automatic"), and an empty drop target is a dashed outline with one line saying what to drop.
- L14 An icon button that toggles is tinted or filled while on and plain while off (`Toggle` with `.toggleStyle(.button)`), so a row of them reads without clicking.

## Panes
- P1 (C) Each pane opens with a header row that names what it shows, with a count or scope in secondary text ("297 rules", "7 of 1,119 records"). A segmented `Picker` there, or in the bar under the content, switches views of the same subject (Content | Structure | DDL), and its segments may carry counts.
- P2 (C) Selection and totals go in one line of small secondary text under the content ("1 of 37 selected", "433 words"). When rows have amounts, it also sums the selected ones. Totals of the whole table follow R11.
- P3 (C) A list's Add sits with that list: in a bar under it at the leading end, with Remove and an action menu, or at the trailing end of its header. Where a pane holds more than one kind of thing, the button names what it adds (New Session). Remove is disabled while nothing is selected, and may be left to Delete and the context menu. View toggles and zoom go at the trailing end of the bottom bar, zoom shows its percentage, and the P2 line shares the bar.
- P4 (C) A sidebar lists fixed rows first (Today, Inbox), then groups under small gray headers (`Section`) or, when they need no name, set apart by space. Each row is an icon, a one-line title and an optional trailing count (`Label`, `.badge`). Folders disclose in place. Rows that are a document's own headings need no icon.
- P5 (C) Editable details of the selection go in a narrow pane beside the content: titled sections that collapse, small controls (`.controlSize(.small)`), paired fields two to a row (X and Y), and the unit inside or after each number field. A section with nothing to edit stays visible and disabled. A section's own switch, reset or + sits at the trailing end of its header, and a section that is off shrinks to that header. In a pane this narrow, labels lead without a colon, beside their fields or above them.
- P6 Each side pane has its own Show / Hide button. In a narrow tab the layout drops text labels and column headings first and keeps icons, values and controls.
- P7 (C) Saved searches are their own sidebar group, with a glyph that differs from a folder. A sidebar of labels (projects, tags, categories) has an All row first and a row for items with none. Different kinds of list share a sidebar behind an icon strip at its top or stacked under their own headers, never merged into one list.
- P8 (C) Where people move among many items, a joined Back / Forward pair starts the pane header, each chevron dimmed when it has nowhere to go. It adds to the sidebar and never replaces it. A pane that only opens an item one level down has Back alone. A pane that shows a place in a hierarchy is headed by a chevron path with the current item last; when space is short the middle segments collapse first.
- P9 (C) A detail pane opens with the item's icon or picture and its name in the largest type on screen, then its key facts, then its main actions, then the body. A pane that edits one object has a rename control and the object's On switch in that first row.
- P10 (C) When the list needs several columns or the detail is wide (code, logs, tables), the list goes above and the selected item below at full width (`VSplitView`). This also suits a narrow tab better than three columns.
- P11 (C) With the sidebar hidden or no room for one, the pane's title becomes a pop-up that switches lists.
- P12 (C) Filters that hide items stay in view above the list while they apply, as tokens or a strip naming them, with a way to clear them.
- P13 (C) A field that adds to a log, such as messages or questions and answers, spans the bottom of the pane under the log, and Return sends.

## Rows and data views
- R1 (C) A row that needs more than a title has a leading icon or thumbnail, the title on line one, a secondary line under it (path, source, preview) and a trailing right-aligned value in secondary color (count, time, size), or in primary when it is what the row is about, such as an amount of money. When only some rows have a picture, it goes at the trailing edge so that titles line up. Something to read adds a gray preview as a third tier, and several attributes show as a small gray glyph and a short value each. A person is a round picture, or initials on a circle of the same size.
- R2 (C) A row's most frequent action sits on the row as a control: a switch, a Run button, a slider or a trailing ellipsis menu. It works without selecting the row first.
- R3 (C) Table columns fit their values: numbers right-aligned with their unit and `.monospacedDigit()`, hashes and code monospaced, dates short in a list and in full in the detail, with near dates relative (Yesterday, in 7 days), empty cells blank or a dimmed dash, one way throughout, the sorted column marked in its header (`Table` with `sortOrder`), and spare width given to the title column. Names whose ends tell them apart, such as file names, truncate in the middle (`.truncationMode(.middle)`).
- R4 (C) Items that are pictures show as a grid of thumbnails with a ring on the selection. Items with names have a caption; photos need none. A grid / list switch is for items that also have facts worth a list.
- R5 (C) A diff has a line-number gutter with +, - or ~ marks, a tint across each changed line (green added, red removed) with a stronger tint on the changed words, unchanged runs folded into one row ("40 Unchanged Lines"), and a "Change 1 of 2" stepper.
- R6 (C) A chart gives its exact values. A few are on the marks or in a list beside it: the series color as a dot, the name, and the value right-aligned, largest first. With many, pointing at the chart marks the position and shows the value there (`chartXSelection(value:)`). Axes have few, short, rounded labels (200K) and a heavier line at zero. The headline figure is a large number with a small gray caption, and the records behind a chart are in the same view.
- R7 (C) Multi-column tables and long checkbox lists tint every other row (`.alternatingRowBackgrounds()`). Sidebars are never striped.
- R8 (C) A long content list is split by bold headings on a hairline, with the group's own + or … on the heading line. A list in time order gets date headers, and today stands out. Its rows show the time for today, then Yesterday, then the weekday, then a short numeric date.
- R9 (C) An item that is done, paused or turned off stays in place or moves to a group of its own, dimmed or struck through, with a glyph or word giving the reason.
- R10 (C) Text the person writes or reads as a document is set in the document's font, not the UI font. Code is monospaced beside a gutter of right-aligned gray line numbers, with a faint band on the current line.
- R11 (C) A table of amounts has a bold Total in line with its columns, above the first row or after the last, where sorting does not move it. Groups carry their own subtotals.
- R12 (C) In a table that mixes typed and computed values, the ones that can be edited have a field border and the computed ones are plain text. Expected or planned amounts look different from actual ones and are never added to them unmarked.

## Forms
- F1 A form in a dialog or a wide pane, outside settings (F11) and inspectors (P5), has labels right-aligned in one column, each ending in a colon, and controls on one shared leading edge (`Form` with `LabeledContent`, the default `.columns` style). Groups are set apart by space or a hairline, not boxes. Checkbox labels use sentence case; buttons and pop-up items use title case.
- F2 An option that depends on another sits indented under it and is disabled, not hidden, while its parent is off. A number or pop-up that completes a sentence sits inside it, with its unit after it (Prune log after [30] days).
- F3 A slider whose exact value matters shows it with its unit at the trailing end, as text or as a field that also takes typing. A level set by eye or ear (volume, zoom, size) needs no number and has a glyph at each end instead. Label both ends when the directions need naming (Shorter / Longer), and mark a neutral point with a tick.
- F4 (C) In a rule editor each condition is a row of attribute pop-up, operator pop-up and value field, with - and + at its trailing edge, under a heading sentence that holds the All / Any pop-up. Nested groups indent. Show a live example of the result where there is one ("Example: item-2020-10-18.pdf").
- F5 Only when a control's label cannot carry its consequence, limit or accepted format, one line of small secondary text sits directly under it, on the control's leading edge. It never restates the label.
- F6 (C) A pop-up that sets several values at once shows the result in one small line under it (MP3 256 kbps VBR Stereo) and reads Custom when the values match no preset. Settings behind Options… or Edit… are summed up in words beside that button.
- F7 A choice among a few options that is easier to see than to name is a row of icon segments or small captioned pictures with a ring on the current one, not a pop-up.
- F8 (C) A field that holds several tags, or mixes typed text with variables, shows each as a token. SwiftUI has no token field, so say so before building one (L7).
- F9 (C) Read-only facts about an item are label and value pairs: gray right-aligned labels, and plain values with `.textSelection(.enabled)` on one leading edge, with no field borders. In a narrow pane the labels lead and the values trail.
- F10 A button disabled for a reason the person can't see has a short line beside it saying why (No silence found, try decreasing sensitivity).
- F11 (C) Settings rows (`Form` with `.formStyle(.grouped)`) have the label leading in sentence case with no colon and the control trailing. Rows that belong together share a box, with a bold title above it when the group needs a name.
- F12 (C) A value people step or nudge has its reset beside it: Today between the two arrows of a date stepper, or a reset button next to an adjusted value.
- F13 (C) In a popover or inspector, an empty optional field may drop its label and say in its placeholder what to add (Add Location). It still has its accessibility label.

## Icon
- A1 The icon's symbol looks centered on its tile, not only measures centered. Theseus centers a symbol by its bounding box, so a glyph whose bright or heavy parts sit to one side reads as off-center: a gauge with dots across the top and an empty bottom, a needle pointing up, an arrow leaning right. 

## Dialogs and settings
- D1 Confirmations are `.confirmationDialog` or `.alert` with verb buttons (Delete, not OK) and `role: .destructive` where it applies. An action that can be undone needs no confirmation.
- D2 Settings apply at once, with no OK or Apply button, and live in a data file (`@AppletFile("settings")`). A few options go in a popover or menu from one button; many go in a grouped `Form` (`.formStyle(.grouped)`) in their own `ViewerTab`. Never in a sheet.
- D3 (C) Applets get copies of files the person picks with `theseus.pickFiles(types:multiple:)` or drops on a view with `.onFileDrop(types:isTargeted:)`, never a path. `.fileImporter`, `.onDrop` and `.dropDestination` get no files. A view that takes drops also has a button that picks, and shows `isTargeted` while files are over it.
- D4 In a sheet, Cancel and the default button sit at the bottom trailing edge, default last. Actions that don't dismiss it (Reset, Validate) sit at the bottom leading edge. A sheet that edits one thing starts with its name field. The default button is disabled until the required fields are filled.
- D5 (C) A short pick or set on one item (a date, a tag, a color, one parameter), or a quick edit of a small item such as a calendar event, is a popover anchored to the item. A long list in it starts with a field that filters it, with the first match highlighted.
- D7 (C) Editing that takes over a pane has a prominent Done and a Revert, which is disabled while nothing has changed.

## System integration
- I1 (C) A tab has no Edit menu of its own: keep the undo history in the applet, with Undo and Redo buttons on Command-Z and Shift-Command-Z, and handle Command-A in custom views, where `.onCommand` for `selectAll` did not fire when tried.
- I2 (C) Values people reuse have Copy in their context menu, through `theseus.copy(_:)`.
- I3 (C) Lists people order themselves reorder by dragging (`.onMove`).
- I5 Every control has an accessibility label: icon buttons through `Label` or `.accessibilityLabel`, custom views through `.accessibilityElement` with a label, and each `TextField` in a `Form` through its own `.accessibilityLabel`, since its visible title does not reach it. Claude's tools read and press the applet through these, so an unlabeled control is one Claude cannot find.

## Code
- E1 Never `try?` or `try!`. Use do/catch, and `theseus.log` the error unless the failure is an expected miss.
- E2 No private APIs, no looking up AppKit internals by class name, no walking the view hierarchy for undocumented subviews, and no similar hacks without asking first. When the public API cannot do it, say what the limitation is and offer options.

## Tells
Any of these fails on its own:
- A hamburger menu.
- A hand cursor on buttons (`.pointerStyle(.link)`, `NSCursor.pointingHand`).
- A toast or banner where an alert or plain status text belongs. A box that stays above a list until a blocked state is resolved (B6) is fine.
- Custom title bars, window controls or scroll bars, or controls drawn from shapes.
- `.onTapGesture` on text or shapes standing in for a `Button`. Selecting an object on a canvas (S7) is fine.
- A `NavigationStack` back button standing in for a sidebar or split view. Back, or a Back / Forward pair, beside a sidebar (P8) is fine.
- Settings in a sheet or in a file the person edits by hand.
- Context menu items hidden instead of disabled.
- Hierarchies built from stacked `DisclosureGroup`s.

## Runtime check
When you have the tab tools (`computer`, `read_page`), look at each change to the layout once it has built, before replying:
- Take a screenshot and read the elements.
- Look for truncated or clipped text, collapsed or oversized columns, overlapping views and empty panes.
- Use what you changed: click it, open its context menu, Tab through it.
- Type into fields one key at a time, with a pause between keys. Setting the whole value at once hides fields that rewrite themselves.
- Right-clicks on views with a tap gesture, Command-A and Command-Z can fail through the tools and still work for a person. Ask the person to try them before changing code for it.
- Fix what you find, then check again.

## Trial by a user
Before showing the person a new applet or a new flow in one, and when you can start subagents, have one judge it as someone who does the task it is for:
- Give it a persona with years of that task and the tools they use now, and one session of that task to walk through. Leave out your own list of weak spots.
- It reads the source and data and takes at most two screenshots. It does not click or type, and changes nothing.
- It reports at most five problems, worst first: wrong numbers, wrong order of steps, what would go wrong for real. It cites a source for any fact it calls wrong.
- Check its problems yourself, fix the bugs, and give the person the rest as choices.
