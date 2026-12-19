# Extensions

An extension is a folder of Swift files that Theseus compiles and runs in a sandboxed process. Its SwiftUI views show in the app's windows, and buttons, menus, popovers and sheets behave as they do in any Mac app. Claude can write one, so you can ask for a small tool in a conversation and have it running beside that conversation a few seconds later.

## Features

- An extension adds Viewer tabs and sidebar lists, each showing a SwiftUI view.
- A tab is listed under Artifacts in the sidebar and opens beside the conversation.
- A sidebar list adds a segment to the picker above the sidebar. Right-click the picker to hide any segment, which also takes that list out of the View menu.
- Switching to another list and back leaves a sidebar list as it was. Saving a file in the folder recompiles the extension in about two seconds and swaps the running views, which resets their `@State`.
- An extension works in one project or in every project, depending on where its folder is.

## With Claude

Ask for one in plain words: "Make an extension that scales this recipe to any number of servings." Claude then works in a loop you can watch:

- It writes the folder and calls `load_extension`, which compiles the extension and opens its first tab (or its first sidebar list when it has no tab), or replies with the compiler's errors.
- It reads the text and controls of a tab or sidebar list, takes screenshots, and clicks, types and sets sliders, fields and pop-up menus with the same tools it uses on web pages.
- It reads the lines the extension writes with `theseus.log`.
- After it edits a file, its next look at the tab waits for the compiler and starts with the errors if there are any.

## Creating an extension

1. Make a folder. For one project, use `.claude/extensions/<name>/` inside the project. For every project, use `~/Library/Application Support/Theseus/Extensions/<name>/`.
2. Add Swift files. One of them declares `struct Main: TheseusExtension` with a name and a body:

```swift
import SwiftUI
import TheseusExtensionKit

struct Main: TheseusExtension {
  let name = "Tip Calculator"

  var body: some Contribution {
    ViewerTab("Tips", systemImage: "percent") { TipView() }
    SidebarList("Bills", systemImage: "list.bullet") { BillList() }
  }
}

struct TipView: View {
  @Environment(\.theseus) private var theseus
  @State private var bill = 40.0
  @State private var percent = 18.0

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

3. Approve it. A new extension is listed in the Extensions menu and in Settings > Extensions with an Approve command, and nothing in it is compiled until you approve. When Claude loads a new extension, the same question appears as a sheet.
4. Open its tab from Artifacts in the sidebar, or click its list's segment above the sidebar.

`BillList` can be any view; a `List` with `.listStyle(.sidebar)` matches the other sidebar lists. There is no filter bar under an extension's list, so add a search field to the view if it needs one.

Files in subfolders are compiled too, except a folder named `data`. An extension can import the macOS SDK and `TheseusExtensionKit`, and no other packages.

## The `theseus` value

A view reads it with `@Environment(\.theseus) private var theseus`. Each window has its own: the project, conversations and shown conversation are those of the window the view is in. Storage, tasks and the console belong to the extension and are shared by its tabs and lists in every window. Views that read `project`, `conversations` or `currentConversation` update when those change.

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
| `open(_ url:)` | Opens a file, or an http or https page, in the Viewer. |
| `open(tab:)` | Opens one of the extension's own Viewer tabs by its id. |
| `show(list:)` | Shows one of the extension's own sidebar lists by its id, bringing back its segment if it was hidden. |
| `storage` | Codable values by key, kept as JSON in the extension's `data/` folder. They survive reloads and relaunches: `theseus.storage["count", default: 0] += 1`, or `theseus.storage.binding("compact", default: false)` for a control. A key is letters, digits, `_` and `-`. |
| `task { ... }` | Runs async work that is cancelled when the extension reloads, is turned off or its window closes. |
| `log(_ line: String)` | Adds a line to the extension's console, where Claude can read it. The console keeps the last 500 lines. |

The actions (`send`, `startConversation`, `insertIntoPrompt`, both `open`s and `show(list:)`) return at once; if one fails, the reason goes to the console. Output from `print` goes to the app's log, which Claude cannot read, so use `log` for anything Claude should see.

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

## Approval and crashes

Extension code runs in a sandbox that cannot read your files, use the network or reach your conversations. It can still draw anything in its tab, such as a fake sign-in form, and use as much CPU and memory as it likes. Approve only code you asked for or have read.

You approve a folder once, not each version of it. It then loads whenever its project's window opens, and later edits run without another question, including edits that `git pull` brings in.

Every extension runs in one shared process, so a crash in one extension stops the others for a moment but leaves the app running. Theseus turns off the extension that crashed, names it in a notice and starts the others again. Turn On, in that notice or in the Extensions menu, starts it again. Settings > Extensions lists every extension with its state and a checkbox to turn it off.

## Native artifacts

A native artifact is an artifact folder with Swift files and no `index.html`. Its code runs in the extensions' sandbox, so you aren't asked to approve it, and you'll find it under Artifacts next to your web artifacts. The folder can sit anywhere in the project; an `artifact.json` inside it gives the name. Claude opens one with `show_artifact`, which writes a manifest if the folder lacks one and replies with the compiler's errors.

One file declares `struct Main: Artifact`, a SwiftUI view:

```swift
import SwiftUI
import TheseusExtensionKit

struct Main: Artifact {
  @ArtifactFile("pantry") var items: [String] = []

  var body: some View {
    List(items, id: \.self) { Text($0) }
  }
}
```

`@ArtifactFile("pantry")` stores a `Codable` value in `pantry.json` at the top of the folder. Setting the value writes the file. If Claude (or you, in an editor) changes the file, the view updates to match. A missing file reads as the initial value, as does one that fails to decode.

If a native artifact crashes, its tab shows a Restart button, and the extensions and other artifacts start up again without it. Claude can also restart it by calling `show_artifact` after a fix.

## Requirements

Xcode or the Command Line Tools must be installed, because extensions are compiled on your Mac. Without them, the extension's tab shows the error from `xcrun`.
