import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI
import ToolPages

/// The host tools that show a web artifact or an applet and change an applet's data or code.
@MainActor
enum ArtifactTools {
  /// How to write an applet, which show_applet shows, as the theseus server's instructions.
  static let guide = """
    - An applet is a folder with an applet.json and Swift files, anywhere in the project, or in ~/Library/Application Support/Theseus/Applets/<name>/applet/ for every project. Theseus compiles it, subfolders included, and runs it in a sandboxed process with no access to the user's files, and no network unless it has the internet capability. applet.json names it and draws its icon: `{"name": "Pantry", "icon": {"symbol": "basket.fill", "background": "green"}}`; give every applet an icon with at least those two. `icon` also takes `rendering` (monochrome, hierarchical, palette or multicolor), `colors` (the symbol's, up to three for palette; white by default, near-black on light tiles), `gradient` (true), `variable` (0 to 1) with `variableMode` (color or draw), and `scale` (0.5 to 1.5); `background` takes one color or two for a top-to-bottom gradient. A color is red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray, white, black or #RRGGBB. One file declares `struct Main: Applet` with a `body` of mounts: `ViewerTab(systemImage: "symbol") { SomeView() }`, a Viewer tab titled with the applet's name unless given a title first. Files `import SwiftUI` and `import TheseusAppletKit`; a view reads `@Environment(\\.theseus) var theseus` and logs with `theseus.log("text")`. It keeps state in JSON files in its folder's `data` subfolder with `@AppletFile("notes") var notes: [Note] = []` (Codable values), which writes `data/notes.json` when set and updates when the file changes on disk, so you can read and edit those files to change what it shows; `@AppletText("notes.md") var text: String` does the same with `data/notes.md`. A folder the user has not approved opens on its approval page, where the user clicks Open and decides whether you may read and control it; once you may, show_applet builds the folder and opens its first tab, and every save builds it again and swaps the running views, which resets their @State. An edit to applet.json stops the applet on an approval page until the user clicks Open, and a change to its sources made other than with your Write or Edit takes it out of your reach until the user allows you again. The tab tools work on its tab as on a page: read_page, find and get_page_text read its accessibility elements, computer clicks, types, scrolls and takes screenshots in the tab's points, and form_input sets a switch, slider, stepper, field or pop-up button by ref. A menu, popover or sheet that a click opens follows the tab's elements in read_page, a menu's items as MenuItem; reach what is in it with a left_click by ref, form_input or keys, since coordinates point only into the tab. read_console_messages returns what the applet logged; navigate, javascript_tool, read_network_requests, file_upload and resize_window work only on web pages. A tool called right after an edit waits for the build, and its reply starts with the compiler's errors when the build failed, which show_applet also reports.
    - Applets cannot read conversations. `insertIntoPrompt(_:)` adds text to the shown conversation's prompt without sending it, after a click or keystroke in the applet. Actions return at once and log a failure to the console. With `"capabilities": {"open": {}}` in its applet.json, `open(_ url:)` shows an http(s) page in the Viewer, and SwiftUI's `Link` and `openURL` go through it. `"internet": {}` lets the applet's own URLSession, AVPlayer, WKWebView and sockets connect to any host on any port, localhost included; without it every connection fails. `"ask": {}` allows `try await ask(prompt)`, a Haiku answer with no tools, 50 a day. `copy(_:)` sets the clipboard, which applets cannot read. Every applet has `open(tab:)` for the applet's own tabs by id. `theseus.task { }` runs async work cancelled when the applet reloads, is turned off or its window closes.
    - Load the theseus:applet-design skill before writing or changing an applet's views.
    """

  static func tools(for session: Session, services: AppServices) -> [HostTool] {
    [
      hostTool("show_artifact", "Shows a web artifact, a folder with an index.html, in the Viewer, giving it an artifact.json naming it when it has none.", HostTools.path, for: session) { [weak services] call, session in
        let folder = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, services: services)
        guard !LocalArtifact.isApplet(folder) else { throw ToolFailure("\(folder.path) holds an applet; show_applet shows it.") }
        guard FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) else { throw ToolFailure("\(folder.path) has no index.html; show_applet shows an applet folder.") }

        let artifact = try conversation.services.localArtifacts.open(folder, applet: false)

        conversation.showInViewer(.page(artifact.url.absoluteString))
        return HostToolResult("Showing \(artifact.manifest.name) from \(artifact.folder.path) at \(artifact.url.absoluteString) in the Viewer.")
      },
      hostTool("show_applet", "Shows an applet folder, giving it an applet.json naming it when it has none, built and run in a sandbox and opened at its first Viewer tab, or in its own process for an applet in the Dock, and replies with its tabs or windows or the compiler's errors; an applet the user has not approved and let Claude control opens on its approval page instead.", HostTools.path, for: session) { [weak services] call, session in
        let folder = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, services: services)
        let services = conversation.services
        let runtime = services.applets
        let isPage = FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path)
        guard LocalArtifact.isApplet(folder) || !isPage else { throw ToolFailure("\(folder.path) holds a web artifact; show_artifact shows it.") }

        if AppletBundle.isDocked(folder) {
          // As with any applet, nothing of one the user has not vouched for reaches the reply.
          guard runtime.trust.isVouched(folder) else { throw ToolFailure("Applet \(LocalArtifact.id(for: folder)) is opened by the user.") }
          guard let shown = try await services.appletProcesses.show(folder) else { return HostToolResult("Opened the applet at \(folder.path). It has no Swift files yet, so it shows no window.") }
          guard runtime.trust.isVouched(folder) else { throw ToolFailure("Applet \(LocalArtifact.id(for: folder)) is opened by the user.") }

          let windows = shown.contents.windows
          let lines = windows.isEmpty
            ? shown.contents.tabs.first.map { ["- one window showing its first ViewerTab \"\($0.title.isEmpty ? shown.name : $0.title)\""] } ?? []
            : windows.map { "- AppletWindow \"\($0.title.isEmpty ? shown.name : $0.title)\"\($0.id.isEmpty ? "" : " with id \"\($0.id)\"")" }
          let failed = shown.errors.isEmpty ? "" : "The newest build failed, and the build before it still runs:\n\(shown.errors)\n\n"

          return HostToolResult("\(failed)Opened the applet \(shown.name) from \(folder.path) in its own process.\n" + (lines.isEmpty ? "It declares no window." : "It declares:\n" + lines.joined(separator: "\n")))
        }

        let applet = try services.localArtifacts.open(folder, applet: true)

        services.sessionStores.shownApplets.record(applet.folder, session: session.id)

        // Nothing of a folder the user has not vouched for reaches the reply: no name, titles or compiler output.
        if runtime.trust.approval(of: applet.folder) == .unapproved {
          conversation.viewer.show(MountAddress(applet: applet.id), title: applet.manifest.name, selecting: conversation.isShown)
          return "Applet \(applet.id) waits for the user on its approval page."
        }

        guard runtime.trust.isVouched(applet.folder) else { throw ToolFailure("Applet \(applet.id) is opened by the user.") }

        let (loaded, errors) = try await conversation.showApplet(applet.folder)
        guard runtime.trust.isVouched(loaded.folder) else { throw ToolFailure("Applet \(applet.id) is opened by the user.") }
        guard let contents = loaded.contents else { throw ToolFailure("The applet did not load.") }

        let lines = contents.tabs.map { tab in
          let address = runtime.address(of: loaded.folder, mount: tab.id).url
          let page = ViewerItems.pageId(address).flatMap(conversation.viewer.appletPages.page(for:))

          return "- ViewerTab \"\(tab.title.isEmpty ? loaded.name : tab.title)\" at \(address.absoluteString)\(page.map { ", open as tab \($0.id)" } ?? "")"
        }
        let failed = errors.isEmpty ? "" : "The newest build failed, and the user sees these errors in place of the view, with the build before it still running under them:\n\(errors.toolText)\n\n"
        let iconProblems = AppletIcon.look(for: applet.manifest).problems
        let icon = iconProblems.isEmpty ? "" : "\n\nIts icon shows the template: " + iconProblems.joined(separator: " ")

        return HostToolResult("\(failed)Showing \(loaded.name) from \(loaded.folder.path).\n" + (lines.isEmpty ? "It declares no tab." : "It declares:\n" + lines.joined(separator: "\n")) + icon)
      },
      hostTool("send_to_applet", "Turns files and text into an applet's data files, in its data folder, through a separate Claude turn and reports the changes.", ["applet": ["type": "string", "description": "The applet's folder, absolute or relative to the working directory; the applet selected in the Viewer when left out."], "files": ["type": "array", "items": ["type": "string"], "description": "Text files to send, absolute or relative to the working directory, at most 1 MB each."], "text": ["type": "string", "description": "Text to send, such as part of the conversation."], "instruction": ["type": "string", "description": "What to do with what is sent, such as \"add these recipes\"."]], optional: ["applet", "files", "text"], asksPermission: true, for: session) { [weak services] call, session in
        let conversation = try HostTools.conversation(for: session, services: services)

        let instruction = try call.string("instruction")
        let files = (call.arguments["files"]?.array ?? []).compactMap(\.string).map { FilePaths.resolve($0, in: session.workingDirectory) }

        let folder = try appletFolder(call, session, conversation)
        let runtime = conversation.services.applets

        do {
          return HostToolResult(try await runtime.changes.send(files: files, text: call.arguments["text"]?.string ?? "", instruction: instruction, to: folder, in: conversation.projectWindow))
        } catch where !runtime.trust.isVouched(folder) {
          log.error("Send to applet failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not send data to applet \(LocalArtifact.id(for: folder)).")
        }
      },
      hostTool("edit_applet", "Changes an applet's code as the instruction says, through a separate Claude run that can read and write only the applet's folder, and replies once the applet has rebuilt.", ["applet": ["type": "string", "description": "The applet's folder, absolute or relative to the working directory; the applet selected in the Viewer when left out."], "instruction": ["type": "string", "description": "The change to make, such as \"add a toolbar with a search field\"."]], optional: ["applet"], asksPermission: true, for: session) { [weak services] call, session in
        let conversation = try HostTools.conversation(for: session, services: services)

        let folder = try appletFolder(call, session, conversation)
        let instruction = try call.string("instruction")
        let runtime = conversation.services.applets

        do {
          return HostToolResult(try await runtime.changes.edit(folder, instruction: instruction, in: conversation.projectWindow))
        } catch where !runtime.trust.isVouched(folder) {
          log.error("Editing applet failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not edit applet \(LocalArtifact.id(for: folder)).")
        }
      }
    ]
  }

  /// The applet folder a call names, or the applet the Viewer shows.
  private static func appletFolder(_ call: HostToolCall, _ session: Session, _ conversation: ConversationController) throws -> URL {
    if let path = call.arguments["applet"]?.string { return FilePaths.resolve(path, in: session.workingDirectory) }

    guard let shown = conversation.viewer.appletTab(nil, for: conversation) else { throw ToolFailure("The Viewer shows no applet; name its folder in applet.") }

    return shown.loaded.folder
  }
}
