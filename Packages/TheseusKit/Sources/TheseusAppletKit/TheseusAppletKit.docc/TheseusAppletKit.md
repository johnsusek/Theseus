# ``TheseusAppletKit``

Write SwiftUI applets that run in Theseus.

## Overview

Create `applets/<name>/` under your project root and put `applet.json` beside your Swift files. Theseus compiles the applet and shows its views in Viewer tabs. The applet runs in a sandboxed process with no direct network access.

- ``Applet`` is the one type named `Main`, whose `body` lists where the applet's views show: each a ``ViewerTab``.
- ``AppletFile``, ``AppletText`` and ``AppletCollection`` keep the applet's state in files in its `data` folder. Setting a value writes its file, and an edit to the file from outside, by Claude or anyone, updates every view that reads it.
- ``TheseusContext``, read as `@Environment(\.theseus)`, runs tasks and writes to the applet console. Theseus asks before opening links, inserting text in a draft or replacing the clipboard. Declare `ask` in `applet.json` to ask Claude questions.
- ``RecordBrowser`` shows a collection as a sidebar, a sortable table and an inspector in one declaration.

## Topics

### Essentials

- <doc:GettingStarted>
- ``Applet``
- ``Contribution``

### Places Views Show

- ``ViewerTab``
- ``ContributionBuilder``
- ``ContributionGroup``

### Reaching Theseus

- ``TheseusContext``

### Data Files

- ``AppletFile``
- ``AppletText``

### Collections

- ``AppletRecord``
- ``AppletCollection``
- ``RecordQuery``
- ``RecordPage``

### Files From the User

Both hand the applet a `PickedFile` for each file, with its `name`, `type` and `data`.

- ``TheseusContext/pickFiles(types:multiple:)``
- ``SwiftUICore/View/onFileDrop(types:isTargeted:perform:)``

### Record Browser

- ``RecordBrowser``
- ``Column``
- ``ColumnBuilder``

### Loading

- ``AppletBox``
