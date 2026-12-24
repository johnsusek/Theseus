import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import ToolPages
import UniformTypeIdentifiers

/// The host tools that show the user a file or page: in the Viewer, in Finder or in the file's own app.
@MainActor
enum ViewerTools {
  static func tools(for session: Session, services: AppServices) -> [HostTool] {
    let path = HostTools.path

    return [
      hostTool("show_file", "Shows a file to the user in Theseus's Viewer; call it whenever the user wants to see a file, instead of quoting the file in your reply.", path, for: session) { [weak services] call, session in
        let url = try HostTools.existingFile(call, session)
        let conversation = try HostTools.conversation(for: session, services: services)

        conversation.showInViewer(.file(url))
        return "Shown \(url.path) in the Viewer."
      },
      hostTool("viewer_item", "Says which file or page the Viewer has selected and whether the Viewer is on screen.", for: session) { [weak services] _, session in
        let viewer = try HostTools.conversation(for: session, services: services).viewer

        let state = viewer.isVisible ? "on screen" : "hidden"
        guard let item = viewer.selected else { return "The Viewer is \(state) and has nothing selected." }

        if item.kind == .file { return "The Viewer is \(state), showing the file \(item.address)." }

        if let mount = MountAddress(item.address), let runtime = services?.applets,
           let folder = runtime.folder(for: mount), !runtime.trust.isVouched(folder) {
          return HostToolResult("The Viewer is \(state), showing applet \(mount.applet).")
        }

        let address = viewer.shownPage?.url?.absoluteString ?? item.address
        return "The Viewer is \(state), showing the page \(item.title.isEmpty ? address : "\(item.title) at \(address)")."
      },
      hostTool("reveal_in_finder", "Selects a file or folder in a Finder window.", path, for: session) { call, session in
        let url = try HostTools.existingFile(call, session)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return "Revealed \(url.path) in Finder."
      },
      hostTool("open_file", "Opens a document or folder in its default app; it refuses apps and scripts, which you run with Bash instead.", path, for: session) { call, session in
        let url = try HostTools.existingFile(call, session)
        var type: UTType?

        do {
          type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        } catch {
          log.error("Could not read the type of \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        let isProgram = [UTType.application, .executable, .script].contains { type?.conforms(to: $0) == true }

        if isProgram || (!url.hasDirectoryPath && FileManager.default.isExecutableFile(atPath: url.path)) {
          throw ToolFailure("open_file does not open apps or scripts. Run them with Bash so the user can approve the command.")
        }

        guard NSWorkspace.shared.open(url) else { throw ToolFailure("No app opened \(url.path).") }
        return "Opened \(url.path)."
      }
    ]
  }
}
