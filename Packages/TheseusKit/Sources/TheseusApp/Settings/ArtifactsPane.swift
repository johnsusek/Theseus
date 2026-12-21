import AppKit
import SwiftUI

/// The library's native artifacts and apps, and those every open project has loaded, each with whether it is on. Reveal in Finder acts
/// on the selected one, and Move to Trash on a selected app. One waiting for approval is opened from its tab or list, not switched on here.
struct ArtifactsPane: View {
  let services: AppServices
  private var loader: ArtifactRuntime { services.extensionLoader }
  @State private var selection: NativeArtifactEntry.ID?
  @State private var trashFailure: (name: String, reason: String)?

  var body: some View {
    let entries = loader.entries(in: loader.projects)
    let selected = entries.first { $0.id == selection }

    VStack(spacing: 12) {
      if let notice = loader.trust.registryNotice { Text(notice).textSelection(.enabled) }

      Table(entries, selection: $selection) {
        TableColumn(String(localized: .extensionColumnOn)) { entry in
          Toggle(String(localized: .extensionColumnOn), isOn: Binding(get: { ![.off, .crashed, .unapproved].contains(entry.state) }, set: { loader.trust.setEnabled($0, entry.folder, window: nil) }))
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
          Text(entry.isApp ? String(localized: .extensionScopeApp) : entry.project?.lastPathComponent ?? String(localized: .extensionScopeAllProjects))
        }

        TableColumn(String(localized: .extensionColumnState)) { entry in
          Text(entry.state.title)
            .foregroundStyle(entry.state == .running ? .primary : .secondary)
        }
      }
      .contextMenu(forSelectionType: NativeArtifactEntry.ID.self) { ids in
        if let entry = entries.first(where: { ids.contains($0.id) }) {
          Button(String(localized: .changesReveal)) { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
          Button(String(localized: .filesMoveToTrash)) { trash(entry) }
            .disabled(!entry.isApp)
        }
      }

      HStack {
        Spacer()

        Button(String(localized: .filesMoveToTrash)) { selected.map(trash) }
          .disabled(selected?.isApp != true)
        Button(String(localized: .changesReveal)) { selected.map { NSWorkspace.shared.activateFileViewerSelecting([$0.folder]) } }
          .disabled(selected == nil)
      }
    }
    .padding(20)
    .frame(width: 560, height: 340)
    .alert(String(localized: .appTrashFailed(name: trashFailure?.name ?? "")), isPresented: Binding(get: { trashFailure != nil }, set: { if !$0 { trashFailure = nil } })) {
      Button(String(localized: .commonOk)) { trashFailure = nil }
    } message: {
      Text(trashFailure?.reason ?? "")
    }
  }

  /// Quits the app and moves its bundle and library entry to the Trash together.
  private func trash(_ entry: NativeArtifactEntry) {
    Task {
      do {
        try await services.appHost.trash(entry.folder)
        selection = nil
      } catch {
        trashFailure = (entry.name, error.localizedDescription)
      }
    }
  }
}
