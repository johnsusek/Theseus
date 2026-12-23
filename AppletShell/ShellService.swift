import AppKit
@_spi(Host) import TheseusAppletKit

/// The agent's calls to the shell: a runner's, with windows opened after each load, pictures taken with ScreenCaptureKit, and quit.
final class ShellService: RunnerService, AppletShellProtocol, @unchecked Sendable {
  /// SceneTools' own picture leaves out the toolbar and draws the sidebar blank in a real window.
  override func answer(_ call: RunnerCall) async throws -> Data {
    switch call {
    case .load(let load):
      let contents = try await super.answer(call)

      // Runs once the reply is on its way.
      Task { @MainActor in ShellWindows.shared.loaded(applet: load.applet) }
      return contents
    case .act(let scene, .picture):
      return try JSONEncoder().encode(try await ShellPicture.take(of: ShellWindows.shared.window(showing: scene)))
    default:
      return try await super.answer(call)
    }
  }

  func setBuildProblem(text: String?) { Task { @MainActor in ShellClaude.shared.buildProblem = text } }

  func setIcon(_ icns: Data) {
    Task { @MainActor in NSApp.applicationIconImage = NSImage(data: icns) }
  }

  func setAttachments(applet: String, attachments: Data) {
    Task { @MainActor in
      do {
        Runner.shared.data(for: applet).setAttachments(try JSONDecoder().decode([TheseusAttachment].self, from: attachments))
      } catch {
        ShellConnection.shared.note("The agent sent attachments that do not decode: \(error)")
      }
    }
  }

  func setVersions(_ items: Data) { Task { @MainActor in Self.decode(items, into: ShellMenus.versions) } }

  func setTriggers(_ items: Data) { Task { @MainActor in Self.decode(items, into: ShellMenus.triggers) } }

  @MainActor private static func decode(_ items: Data, into menu: ShellListMenu) {
    do {
      menu.items = try JSONDecoder().decode([ShellMenuItem].self, from: items)
    } catch {
      ShellConnection.shared.note("The agent sent menu items that do not decode: \(error)")
    }
  }

  func setTriggerRunning(_ running: Bool) { Task { @MainActor in ShellClaude.shared.isWorking = running } }

  func showProblem(message: String, detail: String) {
    Task { @MainActor in
      let alert = NSAlert()

      alert.alertStyle = .warning
      alert.messageText = message
      alert.informativeText = detail


      if let window = NSApp.keyWindow ?? NSApp.mainWindow {
        alert.beginSheetModal(for: window, completionHandler: nil)
      } else {
        alert.runModal()
      }
    }
  }

  func quit(reply: @escaping @Sendable () -> Void) {
    reply()
    Task { @MainActor in ShellConnection.shared.quit() }
  }
}
