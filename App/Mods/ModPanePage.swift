import AppKit
import ClaudeEngine
import ClaudeWorkspace
import SwiftUI
import TheseusCore

/// The surface a pane's view draws from, nil while the conversation's process is not running.
@MainActor @Observable
final class ModPaneModel {
  var surface: ModSurface?
  let paneId: String

  init(paneId: String) { self.paneId = paneId }
}

/// A mod pane's Viewer tab. It mounts the pane on the session's surface with a viewport measured from its size, so the mod draws
/// for the room it has.
@MainActor
final class ModPanePage {
  let itemId: String
  let address: ModAddress
  let view: ModPaneHostView
  private let model: ModPaneModel
  private var viewport: ModViewport?
  private var measuring: Task<Void, Never>?

  init(itemId: String, address: ModAddress) {
    self.itemId = itemId
    self.address = address
    model = ModPaneModel(paneId: address.pane)
    view = ModPaneHostView(rootView: ModPaneView(model: model))
    view.onResize = { [weak self] in self?.scheduleMeasure() }
    view.onEscape = { [weak self] in
      guard let self, let surface = model.surface, surface.pane(address.pane)?.closesOnEscape == true else { return false }

      surface.close(address.pane)
      return true
    }
  }

  /// Draws from another surface, as when the conversation's process starts or exits.
  func follow(_ surface: ModSurface?) {
    guard surface !== model.surface else { return }

    model.surface?.unmount(address.pane)
    model.surface = surface
    viewport = nil
    measure()
  }

  /// Asks the mod to draw again, as the tab's reload button does.
  func render() { model.surface?.render(address.pane) }

  func stop() {
    measuring?.cancel()
    model.surface?.unmount(address.pane)
    model.surface = nil
  }

  /// Waits out a live resize before the mod draws again.
  private func scheduleMeasure() {
    measuring?.cancel()
    measuring = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(200))
      } catch {
        return
      }

      self?.measure()
    }
  }

  private func measure() {
    let size = view.bounds.size
    guard let surface = model.surface, size.width > 0, size.height > 0 else { return }

    let measured = ModViewport(columns: max(1, Int(size.width / ModStyle.ch)), rows: max(1, Int(size.height / ModStyle.line)))
    guard measured != viewport else { return }

    viewport = measured
    surface.mount(address.pane, viewport: measured)
  }
}

/// Hosts a pane's SwiftUI view. Esc closes a pane that asks for it, and a new size is measured again.
final class ModPaneHostView: NSHostingView<ModPaneView> {
  var onResize: () -> Void = {}
  var onEscape: () -> Bool = { false }

  override func layout() {
    super.layout()
    onResize()
  }

  override var acceptsFirstResponder: Bool { true }

  /// A click on the pane's background takes the keyboard, so Esc reaches the pane.
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    super.mouseDown(with: event)
  }

  override func cancelOperation(_ sender: Any?) {
    if !onEscape() { super.cancelOperation(sender) }
  }
}

struct ModPaneView: View {
  let model: ModPaneModel

  var body: some View {
    let surface = model.surface
    let pane = surface?.pane(model.paneId)

    content(surface)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(pane?.backgroundColor.flatMap(ModStyle.nsColor).map(Color.init(nsColor:)) ?? .clear)
  }

  @ViewBuilder private func content(_ surface: ModSurface?) -> some View {
    if let surface {
      if let failure = surface.attachFailure {
        message(String(localized: .modRenderFailed(reason: failure)))
      } else {
        switch surface.drawings[model.paneId] {
        case .tree(let node):
          ScrollView {
            ModNodeView(node: node, context: ModContext(surface: surface, paneId: model.paneId))
              .padding(16)
              .frame(maxWidth: .infinity, alignment: .topLeading)
          }
        case .failed(let reason):
          message(String(localized: .modRenderFailed(reason: reason)))
        case .empty:
          Color.clear
        case nil:
          ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    } else {
      message(String(localized: .modNotRunning))
    }
  }

  private func message(_ text: String) -> some View {
    Text(text)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
