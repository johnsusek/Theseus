import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI
import ToolPages

/// The host tools that show a web artifact or an applet, change an applet's data or code and watch applets.
@MainActor
enum LibraryTools {
  /// How to write an applet, which show_applet shows, as the theseus server's instructions.
  static let guide = """
    - Give each applet its own applets/<name>/ folder directly under the project, with applet.json, Swift sources and its own data only. Theseus compiles it, subfolders included, and runs it in a sandbox with no access to the user's files, and no network. applet.json names it and draws its icon: `{"name": "Pantry", "icon": {"symbol": "basket.fill", "background": "green"}}`; always give at least those two. `icon` also takes `rendering` (monochrome, hierarchical, palette or multicolor), `colors` (the symbol's, up to three for palette; white by default, near-black on light tiles), `gradient` (true), `variable` (0 to 1) with `variableMode` (color or draw), and `scale` (0.5 to 1.5); `background` takes a color, or two for a gradient. A color is red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray, white, black or #RRGGBB. One file declares `struct Main: Applet` with a `body` of mounts: `ViewerTab(systemImage: "symbol") { SomeView() }`, titled with the applet's name unless given a title first. Files `import SwiftUI` and `import TheseusAppletKit`; a view reads `@Environment(\\.theseus) var theseus` and logs with `theseus.log("text")`. It keeps state in JSON files in its folder's `data` subfolder with `@AppletFile("notes") var notes: [Note] = []` (Codable values), which writes `data/notes.json` when set and updates when the file changes on disk, so edit those files to change what it shows; `@AppletText("notes.md") var text: String` does the same with `data/notes.md`. `@AppletCollection("items", query: .where("done", .eq, false).order(by: "name")) var items: [Item]` reads `AppletRecord` values, one file each in `data/items/`; leave `query` out for all of them. `$items.query(.limit(20), after: cursor)` returns a page's `records` and `nextCursor`. show_applet builds an applet and opens its first tab, and a rebuild swaps the running views and resets their @State. Use Write for new files and Edit for changes. Theseus can verify a new applet written in full and open it immediately. Otherwise the user must approve the current sources. Live Rebuild applies only to verified Claude edits during a development session. Other source changes and added capabilities need fresh approval. The tab tools work on its tab as on a page: read_page, find and get_page_text read its elements, computer works in the tab's points, and form_input sets a switch, slider, stepper, field or pop-up button by ref. An open menu, popover or sheet follows the tab's elements in read_page, a menu's items as MenuItem; reach into it with a left_click by ref, form_input or keys, since coordinates point only into the tab. read_console_messages returns what the applet logged; navigate, javascript_tool, read_network_requests, file_upload and resize_window work only on web pages. A tool called right after an edit waits for the build and reports any compiler errors instead of running on an older build, as show_applet does.
    - Applets can't read conversations or the clipboard. After a click or keystroke, Theseus asks before each action: `insertIntoPrompt(_:)` appends to the current draft without sending, `copy(_:)` replaces the clipboard, `open(_ url:)` opens an HTTP(S) link in the Viewer, and `sendToClaude(_:)` sends text, as data, to conversations watching the applet (see watch_applet). SwiftUI's `Link` and `openURL` use the same confirmation. Failures go to the console. Applets have no network access. Fetch what they need and write it to data files. `"capabilities": {"ask": {}}` in applet.json allows `try await ask(prompt)`, a Haiku answer with no tools, 50 a day. After a click, `try await theseus.pickFiles(types: [.image], multiple: true)` returns copies (`name`, `type`, `data`) of files the user picks, and `.onFileDrop(types: [.image]) { files in }` on a view takes dropped ones, 32 MB at most. `open(tab:)` opens the applet's own tabs by id. `theseus.task { }` runs async work until the applet reloads, is turned off or its window closes.
    - Load the theseus:applet-design skill before writing or changing an applet's views.
    """

  static func tools(for session: Session, services: AppServices) -> [HostTool] {
    [
      hostTool("show_artifact", "Shows a web artifact, a folder with an index.html, in the Viewer, giving it an artifact.json naming it when it has none.", HostTools.path, for: session) { [weak services] call, session in
        let folder = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, services: services)
        guard !Library.Item.isApplet(folder) else { throw ToolFailure("\(folder.path) holds an applet; show_applet shows it.") }
        guard FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) else { throw ToolFailure("\(folder.path) has no index.html; show_applet shows an applet folder.") }

        let artifact = try conversation.services.library.open(folder, applet: false, in: conversation.projectWindow.project)

        conversation.showInViewer(.page(artifact.url.absoluteString))
        return HostToolResult("Showing \(artifact.manifest.name) from \(artifact.folder.path) at \(artifact.url.absoluteString) in the Viewer.")
      },
      appletTool("show_applet", "Shows an applet folder under applets/<name>/ in the Viewer and reports its tabs, compiler errors or pending approval.", HostTools.path, for: session, services: services) { call, session, services in
        let folder = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, services: services)
        guard conversation.projectWindow.isProject else { throw ToolFailure(Library.Item.appletLocation) }

        let runtime = services.applets
        let isArtifact = FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path)
        guard Library.Item.isApplet(folder) || !isArtifact else { throw ToolFailure("\(folder.path) holds a web artifact; show_artifact shows it.") }

        let manifest = folder.appending(path: Library.Item.appletManifest)
        let hadManifest = FileManager.default.fileExists(atPath: manifest.path)
        let applet = try services.library.open(folder, applet: true, in: conversation.projectWindow.project)

        // A manifest Theseus just wrote declares only a name, so it does not make the applet someone else's.
        if !hadManifest { runtime.trust.createdManifest(for: applet.folder) }

        runtime.trust.approveClaudeWork(applet.folder)

        // Nothing of a folder the user has not vouched for reaches the reply: no name, titles or compiler output.
        if runtime.trust.approval(of: applet.folder) == .unapproved {
          conversation.viewer.show(MountAddress(applet: applet.id), title: applet.manifest.name, selecting: conversation.isShown)
          return "Applet \(applet.id) waits for the user on its approval page."
        }

        guard runtime.trust.isVouched(applet.folder) else { throw ToolFailure("Applet \(applet.id) is opened by the user.") }

        let loaded = try await conversation.showApplet(applet.folder, forClaude: true)
        try runtime.requireVouchedBuild(loaded)
        try runtime.requireCurrent(loaded, generation: loaded.generation)
        guard let contents = loaded.contents else { throw ToolFailure("The applet did not load.") }

        runtime.watchers.start(loaded.folder, by: session)

        let lines = contents.tabs.map { tab in
          let address = runtime.address(of: loaded.folder, mount: tab.id).url
          let page = ViewerItems.pageId(address).flatMap(conversation.viewer.appletPages.page(for:))

          return "- ViewerTab \"\(tab.title.isEmpty ? loaded.name : tab.title)\" at \(address.absoluteString)\(page.map { ", open as tab \($0.id)" } ?? "")"
        }
        let iconProblems = AppletIcon.look(for: applet.manifest).problems
        let icon = iconProblems.isEmpty ? "" : "\n\nIts icon shows the template: " + iconProblems.joined(separator: " ")

        return HostToolResult("Showing \(loaded.name) from \(loaded.folder.path).\n" + (lines.isEmpty ? "It declares no tab." : "It declares:\n" + lines.joined(separator: "\n")) + icon)
      },
      appletTool("send_to_applet", "Turns files and text into an applet's data files, in its data folder, through a separate Claude turn and reports the changes.", ["applet": ["type": "string", "description": "The applet's folder, absolute or relative to the working directory; the applet selected in the Viewer when left out."], "files": ["type": "array", "items": ["type": "string"], "description": "Text files to send, absolute or relative to the working directory, with the full request including current applet data limited to 400,000 bytes."], "text": ["type": "string", "description": "Text to send, such as part of the conversation."], "instruction": ["type": "string", "description": "What to do with what is sent, such as \"add these recipes\"."]], optional: ["applet", "files", "text"], asksPermission: true, for: session, services: services) { call, session, services in
        let conversation = try HostTools.conversation(for: session, services: services)

        let instruction = try call.string("instruction")
        let files = (call.arguments["files"]?.array ?? []).compactMap(\.string).map { FilePaths.resolve($0, in: session.workingDirectory) }

        let folder = try appletFolder(call, session, conversation)
        let runtime = services.applets

        runtime.watchers.start(folder, by: session)

        do {
          return HostToolResult(try await runtime.changes.send(files: files, text: call.arguments["text"]?.string ?? "", instruction: instruction, to: folder, in: conversation.projectWindow))
        } catch where !runtime.trust.isVouched(folder) {
          log.error("Send to applet failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not send data to applet \(Library.Item.id(for: folder)).")
        }
      },
      appletTool("edit_applet", "Edits code in the applet folder through a separate Claude run and reports when the user needs to approve the new version.", ["applet": ["type": "string", "description": "The applet's folder, absolute or relative to the working directory; the applet selected in the Viewer when left out."], "instruction": ["type": "string", "description": "The change to make, such as \"add a toolbar with a search field\"."]], optional: ["applet"], asksPermission: true, for: session, services: services) { call, session, services in
        let conversation = try HostTools.conversation(for: session, services: services)

        let folder = try appletFolder(call, session, conversation)
        let instruction = try call.string("instruction")
        let runtime = services.applets

        runtime.watchers.start(folder, by: session)

        do {
          return HostToolResult(try await runtime.changes.edit(folder, instruction: instruction))
        } catch where !runtime.trust.isVouched(folder) {
          log.error("Editing applet failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not edit applet \(Library.Item.id(for: folder)).")
        }
      },
      watchTool(for: session, services: services)
    ]
  }

  /// The applet folder a call names, or the applet the Viewer shows.
  private static func appletFolder(_ call: HostToolCall, _ session: Session, _ conversation: ConversationController) throws -> URL {
    guard conversation.projectWindow.isProject else { throw ToolFailure(Library.Item.appletLocation) }

    if let path = call.arguments["applet"]?.string {
      let folder = FilePaths.resolve(path, in: session.workingDirectory)
      guard Library.Item.isAppletFolder(folder, in: conversation.projectWindow.project) else { throw ToolFailure(Library.Item.appletLocation) }

      return folder
    }

    guard let shown = conversation.viewer.appletTab(nil, for: conversation) else { throw ToolFailure("The Viewer shows no applet; name its folder in applet.") }

    guard Library.Item.isAppletFolder(shown.loaded.folder, in: conversation.projectWindow.project) else { throw ToolFailure(Library.Item.appletLocation) }

    return shown.loaded.folder
  }
}
