import AppKit
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

/// Hands an applet copies of files the user picks in an open panel or drops on its tab.
@MainActor
enum AppletFiles {
  /// Shows an open panel on `window` that says which applet gets the files, and reads what the user picks, nothing on Cancel.
  static func pick(types: [String], multiple: Bool, for loaded: LoadedApplet, on window: NSWindow) async throws -> [PickedFile] {
    let known = types.compactMap { UTType($0) }
    guard known.count == types.count else { throw ToolFailure("pickFiles(types:multiple:) takes types this Mac knows.") }
    guard !loaded.isPickingFiles else { throw ToolFailure("This applet already has an open panel.") }

    loaded.isPickingFiles = true
    defer { loaded.isPickingFiles = false }

    let panel = NSOpenPanel()

    panel.message = String(localized: .appletFilesPick(name: loaded.name))
    panel.allowedContentTypes = known
    panel.allowsMultipleSelection = multiple
    panel.canChooseDirectories = false
    guard await runSheet(panel, on: window, begin: { await panel.beginSheetModal(for: window) }) == .OK else { return [] }

    return try await PickedFile.read(panel.urls)
  }
}

extension AppletPage {
  /// Offers the scene the files dragged over the tab, while its view shows and the applet may run.
  func acceptDrops() {
    view.drop.onDrag = { [weak self] point, types in
      guard let self, let scene, view.status == .running, runtime.trust.mayServe(loaded.folder) else { return nil }

      do {
        return try await runtime.runner(for: loaded.folder).dropTypes(at: point, dragged: types, on: scene)
      } catch {
        log.error("A drag over \(self.loaded.folder.path, privacy: .public) was refused: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
    view.drop.onDragEnd = { [weak self] in
      guard let self, let scene, let runner = runtime.pool.runner(of: loaded.folder) else { return }

      runner.endDrag(on: scene)
    }
    view.drop.onDrop = { [weak self] point, files in
      Task { await self?.drop(files, at: point) }
    }
  }

  private func drop(_ files: [URL], at point: CGPoint) async {
    guard let scene else { return }

    let copies: [PickedFile]

    do {
      copies = try await PickedFile.read(files)
    } catch {
      loaded.print("Dropped files did not reach the applet: \(error.localizedDescription)")
      return showError(error, as: String(localized: .appletFilesDropFailed(name: loaded.name)), on: view.window)
    }

    guard self.scene == scene, view.status == .running, runtime.trust.mayServe(loaded.folder) else { return loaded.print("Dropped files did not reach the applet: it is not running.") }

    // The runner words its own failure, which the applet's code can change, so it goes to the console and not into an alert.
    do {
      try await runtime.runner(for: loaded.folder).drop(copies, at: point, on: scene)
    } catch {
      loaded.print("Dropped files did not reach the applet: \(error.localizedDescription)")
    }
  }
}
