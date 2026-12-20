import AppKit
@_spi(Host) import TheseusExtensionKit

/// Theseus's calls to the shell: a runner's, with windows opened after each load, pictures taken with ScreenCaptureKit, and quit.
final class ShellService: RunnerService, AppShellProtocol {
  override func load(artifact: String, dylib: String, symbol: String, generation: Int, capabilities: [String], wipe: Bool, files: Data, drafts: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) {
    super.load(artifact: artifact, dylib: dylib, symbol: symbol, generation: generation, capabilities: capabilities, wipe: wipe, files: files, drafts: drafts) { data, failure in
      reply(data, failure)

      if data != nil { Task { @MainActor in ShellWindows.shared.loaded(artifact: artifact) } }
    }
  }

  /// SceneTools' own picture leaves out the toolbar and draws the sidebar blank in a real window.
  override func act(scene: String, action: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    let decoded: RunnerAction

    do {
      decoded = try JSONDecoder().decode(RunnerAction.self, from: action)
    } catch {
      return reply(nil, String(describing: error))
    }

    guard case .picture = decoded else { return super.act(scene: scene, action: action, reply: reply) }

    Task { @MainActor in
      do {
        reply(try JSONEncoder().encode(try await ShellPicture.take(of: ShellWindows.shared.window(showing: scene))), nil)
      } catch {
        reply(nil, String(describing: error))
      }
    }
  }

  func setBuildProblem(text: String?) { Task { @MainActor in ShellClaude.shared.buildProblem = text } }

  func setIcon(_ icns: Data) {
    Task { @MainActor in NSApp.applicationIconImage = NSImage(data: icns) }
  }

  func setAttachments(artifact: String, attachments: Data) {
    Task { @MainActor in
      do {
        Runner.shared.data(for: artifact).setAttachments(try JSONDecoder().decode([TheseusAttachment].self, from: attachments))
      } catch {
        ShellConnection.shared.note("Theseus sent attachments that do not decode: \(error)")
      }
    }
  }

  func setVersions(_ items: Data) { Task { @MainActor in Self.decode(items, into: ShellMenus.versions) } }

  func setTriggers(_ items: Data) { Task { @MainActor in Self.decode(items, into: ShellMenus.triggers) } }

  @MainActor private static func decode(_ items: Data, into menu: ShellListMenu) {
    do {
      menu.items = try JSONDecoder().decode([ShellMenuItem].self, from: items)
    } catch {
      ShellConnection.shared.note("Theseus sent menu items that do not decode: \(error)")
    }
  }

  func setTriggerRunning(_ running: Bool) { Task { @MainActor in ShellClaude.shared.isWorking = running } }

  func quit(reply: @escaping @Sendable () -> Void) {
    reply()
    Task { @MainActor in ShellConnection.shared.quit() }
  }
}
