import ExtensionFoundation
import ExtensionKit
import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// One sandboxed artifact runner. Theseus connects to it to load builds and show the artifact's tabs and lists as remote scenes.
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

/// A scene for every id Theseus names, since an id carries the artifact and the tab or list it shows. Declared scenes have fixed ids, so this makes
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
    Group { view }
      .background(SceneAnchor(scene: scene.id))
  }

  @ViewBuilder private var view: some View {
    if let running = Runner.shared.extensions[scene.artifact], let content = running.content(for: scene) {
      let context = Runner.shared.context(for: scene.artifact, window: scene.window)

      // The sandbox denies opening URLs, so `Link` and `openURL` go through Theseus.
      content
        .environment(\.theseus, context)
        .environment(\.openURL, OpenURLAction { url in
          context.open(url)
          return .handled
        })
        .id(running.generation)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
          ArtifactSaveStatus(data: Runner.shared.data(for: scene.artifact))
        }
    }
  }
}
