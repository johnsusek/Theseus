import AppKit
import SwiftUI

/// The library's native artifacts and those every open project has loaded, each with whether it is on. Reveal in Finder acts on the
/// selected one. One waiting for approval is opened from its tab or list, not switched on here.
struct ArtifactsPane: View {
  let loader: ExtensionLoader
  @State private var selection: ExtensionEntry.ID?

  var body: some View {
    let entries = loader.entries(in: loader.projects)
    let selected = entries.first { $0.id == selection }

    VStack(spacing: 12) {
      if let notice = loader.registryNotice { Text(notice).textSelection(.enabled) }

      Table(entries, selection: $selection) {
        TableColumn(String(localized: .extensionColumnOn)) { entry in
          Toggle(String(localized: .extensionColumnOn), isOn: Binding(get: { ![.off, .crashed, .unapproved].contains(entry.state) }, set: { loader.setEnabled($0, entry.folder, window: nil) }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(entry.state == .unapproved)
        }
        .width(28)

        TableColumn(String(localized: .extensionColumnName)) { entry in
          Text(entry.name)
            .help(entry.folder.path)
        }

        TableColumn(String(localized: .extensionColumnScope)) { entry in
          Text(entry.project?.lastPathComponent ?? String(localized: .extensionScopeAllProjects))
        }

        TableColumn(String(localized: .extensionColumnState)) { entry in
          Text(entry.state.title)
            .foregroundStyle(entry.state == .running ? .primary : .secondary)
        }
      }
      .contextMenu(forSelectionType: ExtensionEntry.ID.self) { ids in
        if let entry = entries.first(where: { ids.contains($0.id) }) {
          Button(String(localized: .changesReveal)) { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
        }
      }

      HStack {
        Spacer()

        Button(String(localized: .changesReveal)) { selected.map { NSWorkspace.shared.activateFileViewerSelecting([$0.folder]) } }
          .disabled(selected == nil)
      }
    }
    .padding(20)
    .frame(width: 560, height: 340)
  }
}
