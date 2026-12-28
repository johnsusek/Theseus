import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusStorage

/// Where a link clicked in a conversation's transcript goes: a mentioned session, a turn, the CLI's model switch-back, Local Network
/// settings, or a page or file in the Viewer.
@MainActor
package struct ConversationLinks {
  private let conversation: Conversation
  private let workspace: Workspace
  private let window: () -> NSWindow?
  private let show: (ViewerTarget) -> Void
  private let showTurn: (Int) -> Void
  private let switchBack: () -> Void
  private let showConversation: (Session) -> Void
  private let showShell: (String) -> Void

  /// `window` holds the sheet for a link whose file is missing, `show` shows a page or file in the Viewer, `showConversation`
  /// opens a mentioned session, and `showShell` shows the output of the background command a tool call started.
  init(conversation: Conversation, workspace: Workspace, window: @escaping () -> NSWindow?, show: @escaping (ViewerTarget) -> Void, showTurn: @escaping (Int) -> Void, switchBack: @escaping () -> Void, showConversation: @escaping (Session) -> Void, showShell: @escaping (String) -> Void) {
    self.conversation = conversation
    self.workspace = workspace
    self.window = window
    self.show = show
    self.showTurn = showTurn
    self.switchBack = switchBack
    self.showConversation = showConversation
    self.showShell = showShell
  }

  /// The file a transcript link names, in `folder` or a subfolder of it; nil for a link that is no file.
  package static func file(ofLink link: Any, in folder: URL) -> URL? {
    if let url = link as? URL, [sessionLinkScheme, toggleScheme, turnLinkScheme, shellLinkScheme].contains(url.scheme) { return nil }

    guard let target = FilePaths.target(ofLink: link, in: folder) else { return nil }

    return FileManager.default.fileExists(atPath: target.path) ? target : FilePaths.inSubfolder(target, of: folder) ?? target
  }

  /// A web link shows its page in the Viewer and a path link its file; a folder opens in Finder. Command-click opens the link in its
  /// default app instead. The `linksOpenExternally` setting swaps the two. A file that opening could run always shows in the Viewer.
  func open(_ link: Any) -> Bool {
    let isCommand = NSApp.currentEvent?.modifierFlags.contains(.command) == true
    let isExternal = isCommand != (AppSettings.shared.read(.linksOpenExternally) ?? false)
    let folder = conversation.folder

    if let url = link as? URL, url.scheme == sessionLinkScheme {
      openMentioned(url.absoluteString.dropFirst(sessionLinkScheme.count + 1).removingPercentEncoding ?? "")
      return true
    }

    if let url = link as? URL, url.scheme == turnLinkScheme {
      if let turn = Int(url.absoluteString.dropFirst(turnLinkScheme.count + 1)) { showTurn(turn) }

      return true
    }

    if let url = link as? URL, url.scheme == shellLinkScheme {
      showShell(String(url.absoluteString.dropFirst(shellLinkScheme.count + 1)))
      return true
    }

    if let url = link as? URL, url.absoluteString == switchBackLink {
      switchBack()
      return true
    }

    if let url = link as? URL, url.absoluteString == localNetworkSettingsLink {
      NSWorkspace.shared.open(url)
      return true
    }

    guard let target = FilePaths.target(ofLink: link, in: folder) else {
      guard let web = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }

      ViewerLink.address(web).open(externally: isExternal, show: show, missing: showMissing)
      return true
    }

    let url = Self.file(ofLink: link, in: folder) ?? target
    ViewerLink.file(url, place: FilePaths.place(ofLink: link)).open(externally: isExternal && !Self.canRun(url), show: show, missing: showMissing)

    return true
  }

  /// Whether opening `file` in its default app could run it, as Terminal does with a script.
  static func canRun(_ file: URL) -> Bool {
    let runnable: Set = ["bash", "command", "csh", "jar", "ksh", "sh", "terminal", "tool", "zsh"]
    return runnable.contains(file.pathExtension.lowercased()) || FileManager.default.isExecutableFile(atPath: file.path)
  }

  /// The session a prompt @-mentions, matched by title, in this project first.
  private func openMentioned(_ title: String) {
    let project = conversation.project
    let projects = workspace.projects.filter { $0.path == project } + workspace.projects.filter { $0.path != project }
    guard let mentioned = projects.lazy.flatMap(\.sessions).first(where: { $0.title == title || $0.rowTitle == title }) else {
      log.error("No session titled \(title, privacy: .public)")
      return NSSound.beep()
    }

    showConversation(mentioned)
  }

  private func showMissing(_ url: URL) {
    guard let window = window() else { return }

    let alert = NSAlert()
    alert.messageText = String(localized: .conversationMissingLink(name: url.lastPathComponent))
    alert.informativeText = displayPath(url.path, abbreviated: false)
    alert.beginSheetModal(for: window)
  }
}
