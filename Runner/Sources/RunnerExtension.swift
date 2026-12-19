import ExtensionFoundation
import ExtensionKit
import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// The sandboxed process every Theseus extension runs in. Theseus connects to it once to load builds, and each extension tab in the
/// Viewer is one of its scenes.
@main
struct RunnerExtension: AppExtension {
  var configuration: AppExtensionSceneConfiguration {
    AppExtensionSceneConfiguration(TabScenes(), configuration: ConnectionHandler(onConnection: { connection in
      connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
      connection.exportedObject = RunnerService()
      connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
      connection.resume()
      // NSXPCConnection is thread safe but not marked Sendable.
      nonisolated(unsafe) let host = connection
      Task { @MainActor in Runner.shared.host = host }
      return true
    }))
  }
}

/// A scene for every id Theseus names, since an id carries the folder and the tab or list it shows. Declared scenes have fixed ids, so this makes
/// them through `_makeScene(with:)`, the one requirement that sees the id.
struct TabScenes: AppExtensionScene {
  var body: Never { fatalError("TabScenes makes its scenes by id") }

  func _makeScene(with id: String) -> PrimitiveAppExtensionScene? {
    guard let scene = RunnerScene(id: id) else { return nil }

    return PrimitiveAppExtensionScene(id: id) { TabRoot(scene: scene) }
  }
}

/// The newest build's view for one tab or list, with the extension's context in its window, which an extension that has not loaded yet
/// leaves empty.
struct TabRoot: View {
  let scene: RunnerScene

  var body: some View {
    if let running = Runner.shared.extensions[scene.folder], let content = running.content(for: scene) {
      let context = Runner.shared.context(for: scene.folder, window: scene.window)

      // The sandbox denies opening URLs, so `Link` and `openURL` go through Theseus.
      content
        .environment(\.theseus, context)
        .environment(\.openURL, OpenURLAction { url in
          context.open(url)
          return .handled
        })
        .id(running.generation)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
          ArtifactSaveStatus(data: Runner.shared.data(for: scene.folder))
        }
        .background(SceneAnchor(scene: scene.id))
    }
  }
}
