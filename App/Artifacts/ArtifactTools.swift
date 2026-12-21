import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// The host tools that show an artifact and change a native artifact's data or code.
@MainActor
enum ArtifactTools {
  /// How to write a native artifact, which show_artifact shows, as the theseus server's instructions.
  static let guide = """
    - A native artifact is a folder with an artifact.json and Swift files and no index.html, anywhere in the project, or in ~/Library/Application Support/Theseus/Apps/<name>/app/ for every project. Theseus compiles it, subfolders included, and runs it in a sandboxed process with no access to the user's files or the network. One file declares `struct Main: Artifact` with a `body` of mounts: `ViewerTab(systemImage: "symbol") { SomeView() }`, a Viewer tab titled with the artifact's name unless given a title first, and `SidebarList("Title", systemImage: "symbol") { SomeView() }`, a list with its own segment above the window's sidebar (`.listStyle(.sidebar)` matches the built-in lists). Files `import SwiftUI` and `import TheseusExtensionKit`; a view reads `@Environment(\\.theseus) var theseus` and logs with `theseus.log("text")`. It keeps state in JSON files in its folder's `data` subfolder with `@ArtifactFile("notes") var notes: [Note] = []` (Codable values), which writes `data/notes.json` when set and updates when the file changes on disk, so you can read and edit those files to change what it shows; `@ArtifactText("notes.md") var text: String` does the same with `data/notes.md`. A folder the user has not approved opens on its approval page, where the user clicks Open and decides whether you may read and control it; once you may, show_artifact builds the folder and opens its first tab, or shows its first sidebar list when it has no tab, and every save builds it again and swaps the running views, which resets their @State. An edit to artifact.json stops the artifact on an approval page until the user clicks Open, and a change to its sources made other than with your Write or Edit takes it out of your reach until the user allows you again. The tab tools work on its tab as on a page, and on a sidebar list named by the sidebar-N tabId that tabs_context and show_artifact give: read_page, find and get_page_text read its accessibility elements, computer clicks, types, scrolls and takes screenshots in the tab's points, and form_input sets a switch, slider, stepper, field or pop-up button by ref. A menu, popover or sheet that a click opens follows the tab's elements in read_page, a menu's items as MenuItem; reach what is in it with a left_click by ref, form_input or keys, since coordinates point only into the tab. read_console_messages returns what the artifact logged; navigate, javascript_tool, read_network_requests, file_upload and resize_window work only on web pages. A tool called right after an edit waits for the build, and its reply starts with the compiler's errors when the build failed, which show_artifact also reports.
    - With `"capabilities": {"conversations": {}}` in its artifact.json, `theseus` also reaches the window's project, and views reading these update when they change: `project` (name, folder); `conversations` (id, title, lastActivity, isRunning; most recent first, no subagents or archived ones); `currentConversation` (nil for a new one); `try await transcript(of: id)` (messages with role, text and toolUses of name, input JSON and result); `events`, an AsyncStream of `.turnFinished(conversation:)` and `.conversationsChanged`, new per read; `send(_:to:)` to a conversation of the project, `startConversation(prompt:)` and `insertIntoPrompt(_:)`. Without the capability these read as empty and log why. Actions return at once and log a failure to the console. `open(_ url:)` shows a project file (with `conversations`) or an http(s) page (with `"open": {}`) in the Viewer, and SwiftUI's `Link` and `openURL` go through it. `"fetch": {"hosts": ["api.example.com"]}` allows `try await fetch(url)` or `fetch(TheseusRequest(...))` over HTTPS to those hosts, returning status, headers and body; `"ask": {}` allows `try await ask(prompt)`, a Haiku answer with no tools, 50 a day. `copy(_:)` sets the clipboard, which apps cannot read. Every artifact has `open(tab:)` and `show(list:)` for the artifact's own tabs and lists by id. `theseus.task { }` runs async work cancelled when the artifact reloads, is turned off or its window closes.
    """

  static func tools(for session: Session, services: AppServices) -> [HostTool] {
    [
      hostTool("show_artifact", "Shows a folder as an artifact, giving it an artifact.json naming it, either as a web page from its index.html or, with Swift files and no index.html, as a native SwiftUI artifact built and run in a sandbox and opened at its first Viewer tab or else its first sidebar list, and replies with its tabs and lists or the compiler's errors; a native artifact the user has not approved and let Claude control opens on its approval page instead.", HostTools.path, for: session) { [weak services] call, session in
        let folder = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, services: services)
        let services = conversation.services
        let loader = services.extensionLoader

        if AppBundle.isApp(folder) {
          // As with any artifact, nothing of an app the user has not vouched for reaches the reply.
          guard loader.trust.isVouched(folder) else { throw ToolFailure("App \(LocalArtifact.id(for: folder)) is opened by the user.") }
          guard let (loaded, errors) = try await services.appHost.show(folder) else { return HostToolResult("Opened the app at \(folder.path). It has no Swift files yet, so it shows no window.") }
          guard loader.trust.isVouched(loaded.folder) else { throw ToolFailure("App \(loaded.id) is opened by the user.") }

          let contents = loaded.contents
          let windows = contents?.windows ?? []
          let lines = windows.isEmpty
            ? contents?.tabs.first.map { ["- one window showing its first ViewerTab \"\($0.title.isEmpty ? loaded.name : $0.title)\""] } ?? []
            : windows.map { "- AppWindow \"\($0.title.isEmpty ? loaded.name : $0.title)\"\($0.id.isEmpty ? "" : " with id \"\($0.id)\"")" }
          let failed = errors.isEmpty ? "" : "The newest build failed, and the build before it still runs:\n\(LoadedExtension.text(errors))\n\n"

          return HostToolResult("\(failed)Opened the app \(loaded.name) from \(loaded.folder.path) in its own process.\n" + (lines.isEmpty ? "It declares no window." : "It declares:\n" + lines.joined(separator: "\n")))
        }

        let artifact = try services.localArtifacts.open(folder)

        guard artifact.isNative else {
          guard try AppSource.read(appFolder: artifact.folder) == nil else { throw ToolFailure("App \(artifact.id) is opened by the user.") }

          conversation.showInViewer(.page(artifact.url.absoluteString))
          return HostToolResult("Showing \(artifact.manifest.name) from \(artifact.folder.path) at \(artifact.url.absoluteString) in the Viewer.")
        }

        services.shownArtifacts.record(artifact.folder, session: session.id)

        // Nothing of a folder the user has not vouched for reaches the reply: no name, titles or compiler output.
        if loader.trust.approval(of: artifact.folder) == .unapproved {
          conversation.viewer.show(MountAddress(artifact: artifact.id), title: artifact.manifest.name)
          return "App \(artifact.id) waits for the user on its approval page."
        }

        guard loader.trust.isVouched(artifact.folder) else { throw ToolFailure("App \(artifact.id) is opened by the user.") }

        let (loaded, errors) = try await conversation.showNative(artifact.folder)
        guard loader.trust.isVouched(loaded.folder) else { throw ToolFailure("App \(artifact.id) is opened by the user.") }
        guard let contents = loaded.contents else { throw ToolFailure("The artifact did not load.") }

        let tabLines = contents.tabs.map { tab in
          let address = loader.address(of: loaded.folder, mount: tab.id).url
          let page = ViewerItems.pageId(address).flatMap(conversation.viewer.extensionPages.page(for:))

          return "- ViewerTab \"\(tab.title.isEmpty ? loaded.name : tab.title)\" at \(address.absoluteString)\(page.map { ", open as tab \($0.id)" } ?? "")"
        }
        let listLines = contents.lists.map { list in
          let page = conversation.host.split.container?.extensionLists.page(for: loader.address(of: loaded.folder, list: list.id))

          return "- SidebarList \"\(list.title)\"\(page.map { ", open as tab \($0.id)" } ?? ", not shown yet")"
        }
        let lines = tabLines + listLines
        let failed = errors.isEmpty ? "" : "The newest build failed, and the user sees these errors in place of the view, with the build before it still running under them:\n\(LoadedExtension.text(errors))\n\n"

        return HostToolResult("\(failed)Showing \(loaded.name) from \(loaded.folder.path).\n" + (lines.isEmpty ? "It declares no tab or list." : "It declares:\n" + lines.joined(separator: "\n")))
      },
      hostTool("send_to_app", "Turns files and text into a native artifact's data files, in its data folder, through a separate Claude turn and reports the changes.", ["app": ["type": "string", "description": "The app's folder, absolute or relative to the working directory; the native artifact selected in the Viewer when left out."], "files": ["type": "array", "items": ["type": "string"], "description": "Text files to send, absolute or relative to the working directory, at most 1 MB each."], "text": ["type": "string", "description": "Text to send, such as part of the conversation."], "instruction": ["type": "string", "description": "What to do with what is sent, such as \"add these recipes\"."]], optional: ["app", "files", "text"], asksPermission: true, for: session) { [weak services] call, session in
        let conversation = try HostTools.conversation(for: session, services: services)

        let instruction = try call.string("instruction")
        let files = (call.arguments["files"]?.array ?? []).compactMap(\.string).map { FilePaths.resolve($0, in: session.workingDirectory) }

        let folder = try appFolder(call, session, conversation)
        let loader = conversation.services.extensionLoader

        do {
          return HostToolResult(try await loader.changes.send(files: files, text: call.arguments["text"]?.string ?? "", instruction: instruction, to: folder, in: conversation.host))
        } catch where !loader.trust.isVouched(folder) {
          log.error("Send to app failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not send data to app \(LocalArtifact.id(for: folder)).")
        }
      },
      hostTool("edit_app", "Changes a native artifact's code as the instruction says, through a separate Claude run that can read and write only the app's folder, and replies once the app has rebuilt.", ["app": ["type": "string", "description": "The app's folder, absolute or relative to the working directory; the native artifact selected in the Viewer when left out."], "instruction": ["type": "string", "description": "The change to make, such as \"add a toolbar with a search field\"."]], optional: ["app"], asksPermission: true, for: session) { [weak services] call, session in
        let conversation = try HostTools.conversation(for: session, services: services)

        let folder = try appFolder(call, session, conversation)
        let instruction = try call.string("instruction")
        let loader = conversation.services.extensionLoader

        do {
          return HostToolResult(try await loader.changes.edit(folder, instruction: instruction, in: conversation.host))
        } catch where !loader.trust.isVouched(folder) {
          log.error("Editing app failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not edit app \(LocalArtifact.id(for: folder)).")
        }
      }
    ]
  }

  /// The app folder a call names, or the native artifact the Viewer shows.
  private static func appFolder(_ call: HostToolCall, _ session: Session, _ conversation: ConversationController) throws -> URL {
    if let path = call.arguments["app"]?.string { return FilePaths.resolve(path, in: session.workingDirectory) }

    guard let shown = conversation.viewer.shownExtension else { throw ToolFailure("The Viewer shows no native artifact; name its folder in app.") }

    return shown.loaded.folder
  }
}
