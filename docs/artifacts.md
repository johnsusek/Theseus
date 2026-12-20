# Artifacts

An artifact is a folder with an `artifact.json` that names it. A folder with an `index.html` is a web artifact, which the Viewer shows as a page. A folder with Swift files and no `index.html` is a native artifact. Theseus compiles it and runs it in a sandboxed process, and its SwiftUI views show in Viewer tabs and sidebar lists. Claude can write either kind, so you can ask for a small tool in a conversation and have it running beside that conversation a few seconds later.

## Features

- The Artifacts sidebar lists every artifact in the project, then the Library, which holds the artifacts you use in every project.
- A native artifact adds Viewer tabs and sidebar lists, each showing a SwiftUI view. Buttons, menus, popovers and sheets behave as they do in any Mac app.
- A sidebar list adds a segment to the picker above the sidebar. Right-click the picker to hide any segment, which also takes that list out of the View menu.
- Saving a file recompiles a native artifact in about two seconds and swaps the running views, which resets their `@State`.
- An artifact's data lives in JSON files at the top of its folder, so Claude can change what it shows by editing those files.
- A `theseus://` link opens an app someone published on GitHub, after you approve what it asks for.

## With Claude

Ask in plain words: "Make an artifact that scales this recipe to any number of servings." Claude then works in a loop you can watch:

- It writes the folder and calls `show_artifact`, which compiles a native artifact and opens its first tab (or its first sidebar list when it has no tab), or replies with the compiler's errors.
- It reads the text and controls of a tab or sidebar list, takes screenshots, and clicks, types and sets sliders, fields and pop-up menus with the same tools it uses on web pages.
- It reads the lines the artifact writes with `theseus.log`.
- After it edits a file, its next look at the tab waits for the compiler and starts with the errors if there are any.
- `send_to_app` turns files or text into an app's data: "add these recipes to this app". A separate Claude turn sees only what is sent and the app's data files, and writes the new data. Undo Send on the tab's menu puts the old data back.
- `edit_app` changes an app's code through a separate Claude run that can read and write only the app's folder. Use it for apps you didn't write, such as one from a link.

An app you opened from its approval page is code Claude didn't write, so Claude's page tools and `show_artifact` won't read or open it. `send_to_app` and `edit_app` tell Claude only which data files changed or whether the build passed, so text in the app's files never reaches your conversation.

## Creating a native artifact

1. Make a folder. For one project, put it anywhere in the project, such as `artifacts/<name>/`. For every project, use `~/Library/Application Support/Theseus/Apps/<name>/app/`.
2. Add an `artifact.json`:

```json
{
  "name": "Tip Calculator",
  "capabilities": {
    "conversations": {}
  }
}
```

3. Add Swift files. One of them declares `struct Main: Artifact`, whose body lists the artifact's tabs and lists:

```swift
import SwiftUI
import TheseusExtensionKit

struct Main: Artifact {
  var body: some Contribution {
    ViewerTab(systemImage: "percent") { TipView() }
    SidebarList("Bills", systemImage: "list.bullet") { BillList() }
  }
}

struct TipView: View {
  @Environment(\.theseus) private var theseus
  @ArtifactFile("percent") private var percent = 18.0
  @State private var bill = 40.0

  var body: some View {
    Form {
      TextField("Bill", value: $bill, format: .currency(code: "USD"))
      Slider(value: $percent, in: 0...30, step: 1) { Text("Tip \(Int(percent))%") }
      LabeledContent("Tip", value: bill * percent / 100, format: .currency(code: "USD"))
      Button("Log") { theseus.log("Tip of \(Int(percent))% on \(bill)") }
    }
    .padding()
  }
}
```

4. Open it from Artifacts in the sidebar.

A `ViewerTab` with no title takes the name from `artifact.json`. `BillList` can be any view; a `List` with `.listStyle(.sidebar)` matches the other sidebar lists. There is no filter bar under an artifact's list, so add a search field to the view if it needs one.

Files in subfolders are compiled too. An artifact can import the macOS SDK and `TheseusExtensionKit`, and no other packages.

## Data files

`@ArtifactFile("percent")` stores a `Codable` value in `percent.json` at the top of the folder. Setting the value writes the file, and when Claude or an editor changes the file, the view updates to match. A missing file reads as the initial value, and so does one that fails to decode. Every tab and list of the artifact, in every window, sees the same files.

A web artifact reads and writes the same files over HTTP: `GET /_data/<name>.json` reads one, `PUT` replaces it with a JSON body, and `GET /_data/events` streams a `change` event whenever a file in the folder changes. A record, `/_data/<collection>/<id>.json`, works the same way.

## Collections

A collection is a folder at the top of the artifact's folder with one JSON file per record, so adding an item to a list of thousands writes one small file.

```swift
struct Item: ArtifactRecord {
  var id = ""
  var name = ""
  var value = 0.0
}

struct ItemList: View {
  @ArtifactCollection("items") private var items: [Item]

  var body: some View {
    List(items) { item in Text(item.name) }
      .toolbar { Button("Add") { $items.insert(Item()) } }
  }
}
```

`items` holds the records in `items/`, sorted by id. `$items.insert(_:)` writes a record and gives it a new id when its id is empty; the new id sorts after earlier ones. `update(_:)`, `remove(_:)` and `binding(for:)` take a record or an id. The file's name is the record's id, so `items/lamp.json` reads as `lamp` whatever its `id` field holds. Collection names and ids use lowercase letters, digits, `-` and `_`, up to 64 characters.

A field a file lacks takes its value from `Item()`, so you can add a field to the type without touching the files. When the app writes a record, any key `Item` doesn't have is left in the file. If a file doesn't decode, the list leaves it out, the app never writes over it, and the artifact's console names it with the reason.

Records are part of an artifact's 10 MB of data. An app in the Library has no total limit, but each record is at most 256 KB, and a collection holds at most 50,000 records.

## Attachments

When you drop files on an app's window, each is copied into `attachments/` in its folder, up to 500 MB a file; a larger file, or a folder, is named in an alert instead. Each image also gets a JPEG preview in `.previews/` for Claude to read. Records hold the copy's path, such as `attachments/IMG_2031.heic`, and the original file is never read again.

`theseus.attachments` lists them, newest first, each with `path`, `name`, `added`, `bytes`, `isImage` and `isUnused`. An attachment is unused until a record or data file holds its path. `AttachmentImage(path, size:)` shows one, and `theseus.trash(attachment:)` moves one and its preview to the Trash. An artifact shown in Theseus has no attachments.

## Record browser

`RecordBrowser` shows a collection in a sidebar, a table and an inspector:

```swift
AppWindow {
  RecordBrowser($items, title: \.name, group: \.room) {
    Column("Name", \.name)
    Column("Category", \.category)
    Column("Value", \.value)
    Column("Photos", attachments: \.photos)
  }
}
```

The sidebar lists All, each value of `group` with its count, and New Files when some attachments are unused. You sort by clicking a header, edit a field in its cell or in the inspector, and search from the toolbar. Add puts the selected group's value in a new record, Delete removes the selected records, and Edit > Undo reverses any of these. A column takes a `String`, `Double`, `Int`, `Bool` or `Date` field, `attachment:` a field holding one attachment path, or `attachments:` a list of them. If any record's id starts with `sample-`, a bar above the table offers Remove Samples.

## Capabilities

An artifact can use its own folder, its console, its own tabs and lists, and `copy(_:)` without asking. Anything more is listed under `capabilities` in `artifact.json`:

| Capability | What it allows |
| --- | --- |
| `conversations` | `project`, `conversations`, `currentConversation`, `transcript(of:)`, `events`, `send(_:to:)`, `startConversation(prompt:)`, `insertIntoPrompt(_:)`, and `open(_:)` for the project's files. |
| `open` | `open(_:)` for http and https pages. An app from a link shows the full address and asks before each one opens. |
| `fetch` | `fetch(_:)` to the hosts listed as `"fetch": {"hosts": ["api.example.com", "*.example.org"]}`. A leading `*.` matches subdomains. |
| `ask` | `ask(_:)`, which asks Claude a question, 50 times a day. |

Without the capability, those members read as empty or nil, the calls fail, and the console says which capability was missing. If `artifact.json` names a capability this version of Theseus doesn't recognize, the artifact won't open.

## The `theseus` value

A view reads it with `@Environment(\.theseus) private var theseus`. Each window has its own: the project, conversations and shown conversation are those of the window the view is in. Data files, tasks and the console belong to the artifact and are shared by its tabs and lists in every window. Views that read `project`, `conversations` or `currentConversation` update when those change.

| Member | Effect |
| --- | --- |
| `project` | The window's project: `name` and `folder`. |
| `conversations` | The project's conversations, the most recently active first: `id`, `title`, `lastActivity` and `isRunning`, which is true while a turn runs or waits on you. Subagents and archived conversations are left out. |
| `currentConversation` | The conversation the window shows, or nil for a new one that hasn't sent a prompt. |
| `transcript(of: id) async throws` | The conversation's messages, each with a `role` (`user` or `assistant`), its `text` and its `toolUses` (`name`, `input` as JSON, `result`). |
| `events` | An async stream of `.turnFinished(conversation:)` and `.conversationsChanged`. Each read starts a new stream. |
| `send(_ prompt:, to: id)` | Sends a prompt to a conversation of the project, opening it in the window if no window has it open. |
| `startConversation(prompt:)` | Starts a conversation in the window with a prompt and shows it. |
| `insertIntoPrompt(_ text:)` | Adds text to the end of the shown conversation's prompt without sending it. |
| `open(_ url:)` | Opens a file, or an http or https page, in the Viewer. SwiftUI's `Link` and `openURL` come here too. |
| `fetch(_ request:) async throws` | Makes an HTTPS request to a listed host with no cookies or stored credentials, and returns `status`, `headers` and `body`. Plain http, unlisted hosts, names that resolve to this Mac or the local network, and redirects to any of those are refused. A response stops at 10 MB and 30 seconds, and an app has at most four requests running at once. |
| `ask(_ prompt:) async throws` | Asks Claude (Haiku) and returns the answer as text. Claude sees only the prompt, with no tools, files or memory. The question runs on your account and carries its email address. |
| `copy(_ text:)` | Puts text on the clipboard. Apps can't read the clipboard; Command-C, X and V and the Edit menu work in their text fields because Theseus runs them. |
| `open(tab:)` | Opens one of the artifact's own Viewer tabs by its id. |
| `show(list:)` | Shows one of the artifact's own sidebar lists by its id, bringing back its segment if it was hidden. |
| `task { ... }` | Runs async work that is cancelled when the artifact reloads, is turned off or its window closes. |
| `log(_ line: String)` | Adds a line to the artifact's console, where Claude can read it. The console keeps the last 500 lines. |

The actions (`send`, `startConversation`, `insertIntoPrompt`, both `open`s and `show(list:)`) return immediately; if one fails, the reason goes to the console. Output from `print` goes to the app's log, which Claude cannot read, so use `log` for anything Claude should see.

```swift
struct Recent: View {
  @Environment(\.theseus) private var theseus
  @State private var finished = 0

  var body: some View {
    List(theseus.conversations) { conversation in
      Button(conversation.title) { theseus.send("Summarize where we are.", to: conversation.id) }
    }
    .task {
      for await event in theseus.events {
        if case .turnFinished = event { finished += 1 }
      }
    }
  }
}
```

## Approval

Theseus records each `artifact.json` it writes or you approve. When Claude shows a folder with `show_artifact`, Theseus records its manifest, because Claude acts for you. Any other native artifact, such as one in a repository you cloned, opens on an approval page in its tab or list: its name, a line for each capability, and Open. Nothing in the folder compiles until you click Open.

Editing `artifact.json` outside Theseus, by hand or with `git pull`, stops the artifact and shows the page again, because the new manifest may ask for more. Edits to the Swift files and data files run without a question.

Native code runs in a sandbox that can't read your files, use the network, read the clipboard, open URLs or start other programs. The compiler runs in a sandbox too, with no network and no access to your files outside the app's folder. An app can still draw anything in its tab, such as a fake sign-in form, and use as much CPU and memory as it likes, so open only code you asked for or have read.

## Apps from links

An address such as `theseus://github.com/owner/repo/path?ref=main` names a folder in a public GitHub repository. Set `ref` to a branch or tag, or omit it to use the repository's default branch.

Put this `artifact.json` in the same folder as the Swift files. The app can read and write its data files. Linked apps cannot request the `conversations` capability.

```json
{
  "name": "Tip Calculator"
}
```

Review the requested capabilities and the GitHub address pinned to the commit. Click Open to add the app to your Library. Cancel discards the download. Opening the link again after a new commit offers an update. Your data files stay in the Library. Theseus skips updates after `edit_app` changes an app.

Theseus imports `.swift`, `.json` and `.md` files. The import limit is 200 files and 5 MiB total. The compressed archive and the unpacked app subtree each have a 50 MiB limit. The archive listing has an 8 MiB limit. The app subtree can have up to 800 entries. That count includes directories and every file in the subtree. Theseus rejects symbolic links, hard links and special files in the app subtree.

The tab's menu has Show Source, which opens the folder on GitHub at that commit, and Remove App, which trashes the Library copy.

## Crashes

Each native artifact runs in a process of its own, and up to eight run at once; past that, the one shown least recently gives up its process until you show it again. A crash stops only that artifact. Theseus turns it off and names it in a notice. Restart in its tab or Turn On in the notice starts it again, and so does Claude calling `show_artifact` after a fix. Settings > Artifacts lists every artifact with its state and a checkbox to turn it off.

## Requirements

Xcode or the Command Line Tools must be installed, because native artifacts are compiled on your Mac. Without them, the artifact's tab shows the error from `xcrun`.
