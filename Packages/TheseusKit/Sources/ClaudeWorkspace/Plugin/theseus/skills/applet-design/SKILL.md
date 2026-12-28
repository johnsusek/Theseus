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
- M4 Titles use title case, end in an ellipsis when the command needs more input (Export…), and toggles rename themselves (Show Details / Hide Details).
- M6 Give frequent commands a `.keyboardShortcut`, never a standard one (Command-N, O, S, W, Q, Z, A, C, X, V, F, G, H, M, comma) with another meaning.
- M9 Menus and pop-ups are grouped: separators between groups of related items, a header over each group in a long list, a checkmark on the current choice, and after a last separator the commands that manage the listed things (Edit Destinations…). An empty group shows a disabled placeholder (No Recent Searches).
- M10 A command with variants is one button with a pull-down attached (`Menu` with `primaryAction`). Rarely used commands for a pane or an item go behind one ellipsis button at its trailing edge.
- M11 The default button and frequent commands show their shortcut, in the title (Save ⌘S) or in the `.help` tooltip, since a tab has no menu bar to list them.

## Keyboard
- K1 Every action is reachable by keyboard; Tab moves focus; Return and Esc press the `.keyboardShortcut(.defaultAction)` and `.cancelAction` buttons.
- K2 (C) Lists are `List` or `Table` with `selection:`: arrows move, Command-A selects all, Command-click and Shift-click extend, Delete removes (`.onDeleteCommand`), Return or double-click opens (`contextMenu(forSelectionType:menu:primaryAction:)`).
- K4 Text entry uses `TextField` and `TextEditor`, never a custom key handler for typing.
- K5 (C) A field that reads formatted input (fractions, units, currency) keeps what is typed as text and parses it on Return or when focus leaves. `TextField(value:format:)` with a custom format can parse and rewrite the text at every key, which turns 33 3/8 into another number.

## Selection and focus
- S1 S2 S3 (C) `List` and `Table` draw selection gray when unfocused, a ring on the right-clicked row without changing the selection, and the focus ring; prefer them to stacks of rows.
- S4 (C) Hierarchies use `OutlineGroup` in a `List` or `Table(_:children:)`.
- S7 (C) Objects on a custom canvas behave like list rows: click selects, Command-click adds or removes, Command-A selects all, arrows nudge, Delete removes, right-click opens the same menu as elsewhere, and selection is gray when the canvas is unfocused.
- S8 (C) Commands that move or space several items keep items that belong together, such as a stack, in their arrangement.

## Work in progress
- B1 (C) Work in progress, such as a timer, a download or playback, runs whatever is selected. Its state lives in a data file and its task in the tab's root view, never in a detail view that goes away with the selection, and starting another one never silently replaces it.
- B2 (C) When people use the applet while looking away from the screen (a timer, a recipe, a workout), its cues have sound: a warning early enough to act on before the deadline, and a different sound for each thing to do. Text on screen alone is not a cue.
- B3 (C) A process with an end shows that it finished. It does not go back to its first step looking ready to start.
- B4 (C) Running work shows on the item that runs: a state word, the elapsed time or amount, and Stop in place of Start. A busy row shows its progress in place of its usual value. Idle is drawn too, never left blank.
- B5 (C) How far along a set of items is shows small and inline, with numbers: a fraction (1/4), a pie, or a thin `ProgressView` bar with "61,475 of 75,000 words" under it.

## Look
- L1 System controls, the system font through text styles (`.font(.headline)`, never `.system(size:)`), SF Symbols, and semantic colors (`.primary`, `.secondary`, `.tint`) for text and chrome. Other colors only as data (L12). No hard-coded materials, shadows or corner radii.
- L2 Laid out for a pointer and a keyboard: split views (`NavigationSplitView`, `HSplitView`), no `NavigationStack` push navigation, oversized buttons, full-size sheets or bottom tab bars.
- L3 Every icon-only button has a `.help` tooltip.
- L4 Dark Mode, the accent color, Reduce Motion and Increase Contrast all work, which semantic colors and `@Environment(\.accessibilityReduceMotion)` give.
- L6 Static text worth copying (values, paths, errors) has `.textSelection(.enabled)`.
- L7 Controls look the way the system draws them. When a request (a screenshot, a mockup, "make it look like X") needs custom drawing or restyles a stock control, say so before building and offer the closest stock control. Build the custom look only if the person insists, as one reusable view in a file of its own.
- L10 (C) Icon-only state columns, such as a status or an On switch, go first and are as narrow as their header. Row action buttons go last.
- L11 Layout is declarative: stacks, `Grid`, `ViewThatFits`, `.frame(minWidth:idealWidth:maxWidth:)` and `.layoutPriority`, set once. No `GeometryReader` arithmetic, sizing in `onAppear` or per-frame layout code; when a layout seems to need it, say so before writing it. A drawing to scale is a custom `Layout` that places each item from its real measurements, with `onGeometryChange` only to convert drag distances.
- L12 (C) Color beyond the system roles carries data and nothing else: a status dot, a tinted capsule for a tag or a code, a stripe for a label the person assigned, a chart series. One color means one thing throughout, and it always comes with text or a glyph. Text stays primary or secondary.
- L13 (C) Empty is designed. An empty pane shows one gray line naming what is missing (`ContentUnavailableView`, "No Filter Selected"), a field with a computed default shows it as its placeholder ("Automatic"), and an empty drop target is a dashed outline with one line saying what to drop.

## Panes
- P1 (C) Each pane opens with a header row that names what it shows, with a count or scope in secondary text ("297 rules", "7 of 1,119 records"). A segmented `Picker` there switches views of the same subject (Content | Structure | DDL), and its segments may carry counts.
- P2 (C) Selection and totals go in one line of small secondary text under the content ("1 of 37 selected", "433 words").
- P3 (C) Add, Remove and an action menu sit in a bar under the list they act on, at its leading end, with Remove disabled while nothing is selected. View toggles and zoom go at the trailing end, and the P2 line shares the bar.
- P4 (C) A sidebar lists fixed rows first (Today, Inbox), then groups under small gray headers (`Section`). Each row is an icon, a one-line title and an optional trailing count (`Label`, `.badge`). Folders disclose in place.
- P5 (C) Editable details of the selection go in a narrow pane beside the content: titled sections that collapse, small controls (`.controlSize(.small)`), paired fields two to a row (X and Y), and the unit inside or after each number field. A section with nothing to edit stays visible and disabled.
- P6 Each side pane has its own Show / Hide button. In a narrow tab the layout drops text labels and column headings first and keeps icons, values and controls.

## Rows and data views
- R1 (C) A row that needs more than a title has a leading icon or thumbnail, the title on line one, a secondary line under it (path, source, preview) and a trailing right-aligned value in secondary color (count, time, size).
- R2 (C) A row's most frequent action sits on the row as a control: a switch, a Run button, a slider or a trailing ellipsis menu. It works without selecting the row first.
- R3 (C) Table columns fit their values: numbers right-aligned with their unit and `.monospacedDigit()`, code-like values (hashes, URLs, paths) monospaced, dates in one short format, empty cells a dimmed dash, the sorted column marked in its header (`Table` with `sortOrder`), and spare width given to the title column.
- R4 (C) Items that are pictures show as a grid of equal thumbnails with a caption under each, a ring on the selection, and a grid / list switch.
- R5 (C) A diff has a line-number gutter with +, - or ~ marks, a tint across each changed line (green added, red removed) with a stronger tint on the changed words, unchanged runs folded into one row ("40 Unchanged Lines"), and a "Change 1 of 2" stepper.
- R6 (C) A chart comes with a list of its values: the series color as a dot, the name, and the exact value right-aligned, largest first. The headline figure is a large number with a small gray caption.

## Forms
- F1 A form outside a settings tab (D2) has labels right-aligned in one column, each ending in a colon, and controls on one shared leading edge (`Form` with `LabeledContent`, the default `.columns` style). Groups are set apart by space or a hairline, not boxes. Checkbox labels use sentence case; buttons and pop-up items use title case.
- F2 An option that depends on another sits indented under it and is disabled, not hidden, while its parent is off. A number or pop-up that completes a sentence sits inside it, with its unit after it (Prune log after [30] days).
- F3 A slider shows its value as text with its unit at the trailing end, and labels at both ends when the directions need naming (Shorter / Longer).
- F4 (C) In a rule editor each condition is a row of attribute pop-up, operator pop-up and value field, with - and + at its trailing edge, under a heading sentence that holds the All / Any pop-up. Nested groups indent. Show a live example of the result where there is one ("Example: item-2020-10-18.pdf").

## Icon
- A1 The icon's symbol looks centered on its tile, not only measures centered. Theseus centers a symbol by its bounding box, so a glyph whose bright or heavy parts sit to one side reads as off-center: a gauge with dots across the top and an empty bottom, a needle pointing up, an arrow leaning right. 

## Dialogs and settings
- D1 Confirmations are `.confirmationDialog` or `.alert` with verb buttons (Delete, not OK) and `role: .destructive` where it applies. An action that can be undone needs no confirmation.
- D2 Settings apply at once, with no OK or Apply button, and live in a data file (`@AppletFile("settings")`). A few options go in a popover or menu from one button; many go in a grouped `Form` (`.formStyle(.grouped)`) in their own `ViewerTab`. Never in a sheet.
- D3 (C) Applets get copies of files the person picks with `theseus.pickFiles(types:multiple:)` or drops on a view with `.onFileDrop(types:isTargeted:)`, never a path. `.fileImporter`, `.onDrop` and `.dropDestination` get no files. A view that takes drops also has a button that picks, and shows `isTargeted` while files are over it.
- D4 In a sheet, Cancel and the default button sit at the bottom trailing edge, default last. Actions that don't dismiss it (Reset, Validate) sit at the bottom leading edge. A sheet that edits one thing starts with its name field.
- D5 (C) A short pick or set on one item (a date, a tag, a color, one parameter) is a popover anchored to the item. A long list in it starts with a field that filters it, with the first match highlighted.

## System integration
- I1 (C) A tab has no Edit menu of its own: keep the undo history in the applet, with Undo and Redo buttons on Command-Z and Shift-Command-Z, and handle Command-A in custom views, where `.onCommand` for `selectAll` did not fire when tried.
- I2 (C) Values people reuse have Copy in their context menu, through `theseus.copy(_:)`.
- I3 (C) Lists people order themselves reorder by dragging (`.onMove`).
- I5 Every control has an accessibility label: icon buttons through `Label` or `.accessibilityLabel`, custom views through `.accessibilityElement` with a label, and each `TextField` in a `Form` through its own `.accessibilityLabel`, since its visible title does not reach it. Claude's tools read and press the applet through these, so an unlabeled control is one Claude cannot find.

## Code
- E1 Never `try?` or `try!`. Use do/catch, and `theseus.log` the error unless the failure is an expected miss.

## Tells
Any of these fails on its own:
- A hamburger menu.
- A hand cursor on buttons (`.pointerStyle(.link)`, `NSCursor.pointingHand`).
- A toast or banner where an alert or plain status text belongs.
- Custom title bars, window controls or scroll bars, or controls drawn from shapes.
- `.onTapGesture` on text or shapes standing in for a `Button`. Selecting an object on a canvas (S7) is fine.
- A `NavigationStack` back button standing in for a sidebar or split view.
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
Before showing the person a new applet or a new flow in one, and when you can start subagents, have one use it as someone who does the task it is for:
- Give it a persona with years of that task and the tools they use now, how to open and drive the applet, and one full session to do from start to end. Leave out your own list of weak spots.
- It judges the task first (numbers, order of steps, what would go wrong for real), then the use of it where the task happens. It cites a source for any fact it calls wrong, and says for each problem whether it saw it, read it in the code or knows it from the task.
- It changes no code, and puts back any data it changed.
- Check its problems yourself, fix the bugs, and give the person the rest as choices.
