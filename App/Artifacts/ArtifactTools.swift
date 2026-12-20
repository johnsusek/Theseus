import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// The host tools that show an artifact and change a native artifact's data or code.
@MainActor
enum ArtifactTools {
  static func tools(for session: Session, app: AppDelegate) -> [HostTool] {
    [
      hostTool("show_artifact", "Shows a folder as an artifact, giving it an artifact.json naming it, either as a web page from its index.html or, with Swift files and no index.html, as a native SwiftUI artifact built and run in a sandbox and opened at its first Viewer tab or else its first sidebar list, and replies with its tabs and lists or the compiler's errors; a native artifact the user has not approved and let Claude control opens on its approval page instead.", HostTools.path, for: session) { [weak app] call, session in
        let folder = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, app: app)
        let app = conversation.app
        let loader = app.extensionLoader

        if AppBundle.isApp(folder) {
          // As with any artifact, nothing of an app the user has not vouched for reaches the reply.
          guard loader.isVouched(folder) else { throw ToolFailure("App \(LocalArtifact.id(for: folder)) is opened by the user.") }
          guard let (loaded, errors) = try await app.appHost.show(folder) else { return HostToolResult("Opened the app at \(folder.path). It has no Swift files yet, so it shows no window.") }
          guard loader.isVouched(loaded.folder) else { throw ToolFailure("App \(loaded.id) is opened by the user.") }

          let contents = loaded.contents
          let windows = contents?.windows ?? []
          let lines = windows.isEmpty
            ? contents?.tabs.first.map { ["- one window showing its first ViewerTab \"\($0.title.isEmpty ? loaded.name : $0.title)\""] } ?? []
            : windows.map { "- AppWindow \"\($0.title.isEmpty ? loaded.name : $0.title)\"\($0.id.isEmpty ? "" : " with id \"\($0.id)\"")" }
          let failed = errors.isEmpty ? "" : "The newest build failed, and the build before it still runs:\n\(LoadedExtension.text(errors))\n\n"

          return HostToolResult("\(failed)Opened the app \(loaded.name) from \(loaded.folder.path) in its own process.\n" + (lines.isEmpty ? "It declares no window." : "It declares:\n" + lines.joined(separator: "\n")))
        }

        let artifact = try app.localArtifacts.open(folder)

        guard artifact.isNative else {
          guard try AppSource.read(appFolder: artifact.folder) == nil else { throw ToolFailure("App \(artifact.id) is opened by the user.") }

          conversation.showInViewer(.page(artifact.url.absoluteString))
          return HostToolResult("Showing \(artifact.manifest.name) from \(artifact.folder.path) at \(artifact.url.absoluteString) in the Viewer.")
        }

        app.shownArtifacts.record(artifact.folder, session: session.id)

        // Nothing of a folder the user has not vouched for reaches the reply: no name, titles or compiler output.
        if loader.approval(of: artifact.folder) == .unapproved {
          conversation.viewer.show(MountAddress(artifact: artifact.id), title: artifact.manifest.name)
          return "App \(artifact.id) waits for the user on its approval page."
        }

        guard loader.isVouched(artifact.folder) else { throw ToolFailure("App \(artifact.id) is opened by the user.") }

        let (loaded, errors) = try await conversation.showNative(artifact.folder)
        guard loader.isVouched(loaded.folder) else { throw ToolFailure("App \(artifact.id) is opened by the user.") }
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
      hostTool("send_to_app", "Turns files and text into a native artifact's data files, in its data folder, through a separate Claude turn and reports the changes.", ["app": ["type": "string", "description": "The app's folder, absolute or relative to the working directory; the native artifact selected in the Viewer when left out."], "files": ["type": "array", "items": ["type": "string"], "description": "Text files to send, absolute or relative to the working directory, at most 1 MB each."], "text": ["type": "string", "description": "Text to send, such as part of the conversation."], "instruction": ["type": "string", "description": "What to do with what is sent, such as \"add these recipes\"."]], optional: ["app", "files", "text"], asksPermission: true, for: session) { [weak app] call, session in
        let conversation = try HostTools.conversation(for: session, app: app)

        let instruction = try call.string("instruction")
        let files = (call.arguments["files"]?.array ?? []).compactMap(\.string).map { FilePaths.resolve($0, in: session.workingDirectory) }

        let folder = try appFolder(call, session, conversation)
        let loader = conversation.app.extensionLoader

        do {
          return HostToolResult(try await loader.send(files: files, text: call.arguments["text"]?.string ?? "", instruction: instruction, to: folder, in: conversation.host))
        } catch where !loader.isVouched(folder) {
          log.error("Send to app failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not send data to app \(LocalArtifact.id(for: folder)).")
        }
      },
      hostTool("edit_app", "Changes a native artifact's code as the instruction says, through a separate Claude run that can read and write only the app's folder, and replies once the app has rebuilt.", ["app": ["type": "string", "description": "The app's folder, absolute or relative to the working directory; the native artifact selected in the Viewer when left out."], "instruction": ["type": "string", "description": "The change to make, such as \"add a toolbar with a search field\"."]], optional: ["app"], asksPermission: true, for: session) { [weak app] call, session in
        let conversation = try HostTools.conversation(for: session, app: app)

        let folder = try appFolder(call, session, conversation)
        let instruction = try call.string("instruction")
        let loader = conversation.app.extensionLoader

        do {
          return HostToolResult(try await loader.edit(folder, instruction: instruction, in: conversation.host))
        } catch where !loader.isVouched(folder) {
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
