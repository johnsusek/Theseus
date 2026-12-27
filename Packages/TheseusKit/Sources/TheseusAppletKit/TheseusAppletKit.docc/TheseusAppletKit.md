# ``TheseusAppletKit``

Write SwiftUI applets that run in Theseus.

## Overview

An applet is a folder with an `applet.json` and Swift files. Theseus compiles the files, runs the result in a sandboxed process with no access to the user's files or the network, and shows its views as Viewer tabs.

- ``Applet`` is the one type named `Main`, whose `body` lists where the applet's views show: each a ``ViewerTab``.
- ``AppletFile``, ``AppletText`` and ``AppletCollection`` keep the applet's state in files in its `data` folder. Setting a value writes its file, and an edit to the file from outside, by Claude or anyone, updates every view that reads it.
- ``TheseusContext``, read as `@Environment(\.theseus)`, logs to the console Claude reads, adds text to the prompt, opens web pages in the Viewer, runs tasks, and asks Claude questions when `applet.json` declares the `ask` capability.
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
