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
- `.toolbar`, `.searchable` and `.navigationTitle` show nothing; put the controls in a row above the content.
- The Viewer can be a narrow side panel or a whole window.

## Commands
- M2 Every command has a visible route: a control in the row above the content. Commands on items are also in the item's context menu.
- M3 Commands act on the selection and disable, never hide, when they don't apply: `.disabled(selection.isEmpty)`.
- M4 Titles use title case, end in an ellipsis when the command needs more input (Export…), and toggles rename themselves (Show Details / Hide Details).
- M6 Give frequent commands a `.keyboardShortcut`, never a standard one (Command-N, O, S, W, Q, Z, A, C, X, V, F, G, H, M, comma) with another meaning.

## Keyboard
- K1 Every action is reachable by keyboard; Tab moves focus; Return and Esc press the `.keyboardShortcut(.defaultAction)` and `.cancelAction` buttons.
- K2 (C) Lists are `List` or `Table` with `selection:`: arrows move, Command-A selects all, Command-click and Shift-click extend, Delete removes (`.onDeleteCommand`), Return or double-click opens (`contextMenu(forSelectionType:menu:primaryAction:)`).
- K4 Text entry uses `TextField` and `TextEditor`, never a custom key handler for typing.
- K5 (C) A field that reads formatted input (fractions, units, currency) keeps what is typed as text and parses it on Return or when focus leaves. `TextField(value:format:)` with a custom format can parse and rewrite the text at every key, which turns 33 3/8 into another number.

## Selection and focus
- S1 S2 S3 (C) `List` and `Table` draw selection gray when unfocused, a ring on the right-clicked row without changing the selection, and the focus ring; prefer them to stacks of rows.
- S4 (C) Hierarchies use `OutlineGroup` in a `List` or `Table(_:children:)`.
- S5 (C) A sidebar listing entries has a filter field matching on the title.
- S6 (C) Editable details of the selection go in a pane beside the content that follows the selection, with a Show Details / Hide Details button, not in a popover, which covers the content and closes on a click elsewhere.
- S7 (C) Objects on a custom canvas behave like list rows: click selects, Command-click adds or removes, Command-A selects all, arrows nudge, Delete removes, right-click opens the same menu as elsewhere, and selection is gray when the canvas is unfocused.
- S8 (C) Commands that move or space several items keep items that belong together, such as a stack, in their arrangement.

## Work in progress
- B1 (C) Work in progress, such as a timer, a download or playback, runs whatever is selected. Its state lives in a data file and its task in the tab's root view, never in a detail view that goes away with the selection, and starting another one never silently replaces it.
- B2 (C) When people use the applet while looking away from the screen (a timer, a recipe, a workout), its cues have sound: a warning early enough to act on before the deadline, and a different sound for each thing to do. Text on screen alone is not a cue.
- B3 (C) A process with an end shows that it finished. It does not go back to its first step looking ready to start.

## Look
- L1 System controls, the system font through text styles (`.font(.headline)`, never `.system(size:)`), SF Symbols, and semantic colors (`.primary`, `.secondary`, `.tint`). No hard-coded colors, materials, shadows or corner radii.
- L2 Laid out for a pointer and a keyboard: regular control sizes, split views (`NavigationSplitView`, `HSplitView`), no `NavigationStack` push navigation, oversized buttons, full-size sheets or bottom tab bars.
- L3 Every icon-only button has a `.help` tooltip.
- L4 Dark Mode, the accent color, Reduce Motion and Increase Contrast all work, which semantic colors and `@Environment(\.accessibilityReduceMotion)` give.
- L6 Static text worth copying (values, paths, errors) has `.textSelection(.enabled)`.
- L7 Controls look the way the system draws them. When a request (a screenshot, a mockup, "make it look like X") needs custom drawing or restyles a stock control, say so before building and offer the closest stock control. Build the custom look only if the person insists, as one reusable view in a file of its own.
- L8 Two to four choices are a segmented `Picker` (`.pickerStyle(.segmented)`); more are a pop-up (`.pickerStyle(.menu)`).
- L9 Words cost. Labels are as short as stays clear. No eyebrow, footer or summary text, no subtitle restating the title, and no explanatory text unless asked.
- L10 (C) Icon-only table columns, such as a status or an On switch, go first and are as narrow as their header.
- L11 Layout is declarative: stacks, `Grid`, `ViewThatFits`, `.frame(minWidth:idealWidth:maxWidth:)` and `.layoutPriority`, set once. No `GeometryReader` arithmetic, sizing in `onAppear` or per-frame layout code; when a layout seems to need it, say so before writing it. A drawing to scale is a custom `Layout` that places each item from its real measurements, with `onGeometryChange` only to convert drag distances.

## Icon
- A1 The icon's symbol looks centered on its tile, not only measures centered. Theseus centers a symbol by its bounding box, so a glyph whose bright or heavy parts sit to one side reads as off-center: a gauge with dots across the top and an empty bottom, a needle pointing up, an arrow leaning right. 

## Dialogs and settings
- D1 Confirmations are `.confirmationDialog` or `.alert` with verb buttons (Delete, not OK) and `role: .destructive` where it applies. An action that can be undone needs no confirmation.
- D2 Settings apply at once, with no OK or Apply button, and live in a data file (`@AppletFile("settings")`). A few options go in a popover or menu from one button; many go in a grouped `Form` (`.formStyle(.grouped)`) in their own `ViewerTab`. Never in a sheet.
- D3 (C) Applets get copies of files the person picks with `theseus.pickFiles(types:multiple:)` or drops on a view with `.onFileDrop(types:isTargeted:)`, never a path. `.fileImporter`, `.onDrop` and `.dropDestination` get no files. A view that takes drops also has a button that picks, and shows `isTargeted` while files are over it.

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
