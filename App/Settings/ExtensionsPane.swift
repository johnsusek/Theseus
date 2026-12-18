import AppKit
import SwiftUI

/// The app-wide extensions and those of every open project, each with whether it is on. Approve and Reveal in Finder act on the
/// selected one.
struct ExtensionsPane: View {
  let loader: ExtensionLoader
  @State private var selection: ExtensionEntry.ID?

  var body: some View {
    let entries = loader.entries(in: loader.projects)
    let selected = entries.first { $0.id == selection }

    VStack(spacing: 12) {
      if let notice = loader.registryNotice { Text(notice).textSelection(.enabled) }

      Table(entries, selection: $selection) {
        TableColumn(String(localized: .extensionColumnOn)) { entry in
          Toggle(String(localized: .extensionColumnOn), isOn: Binding(get: { ![.needsApproval, .off, .crashed].contains(entry.state) }, set: { loader.setEnabled($0, entry.folder) }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(entry.state == .needsApproval)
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
          Button(String(localized: .extensionApproveCommand)) { approve(entry) }
            .disabled(entry.state != .needsApproval)
          Button(String(localized: .changesReveal)) { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
        }
      }

      HStack {
        Button(String(localized: .extensionApproveCommand)) { selected.map(approve) }
          .disabled(selected?.state != .needsApproval)

        Spacer()

        Button(String(localized: .changesReveal)) { selected.map { NSWorkspace.shared.activateFileViewerSelecting([$0.folder]) } }
          .disabled(selected == nil)
      }
    }
    .padding(20)
    .frame(width: 560, height: 340)
  }

  /// The sheet goes on the Settings window, which is key while its buttons are clicked.
  private func approve(_ entry: ExtensionEntry) {
    guard let window = NSApp.keyWindow else { return }

    Task {
      do {
        _ = try await loader.askToApprove(entry.folder, on: window)
      } catch {
        showError(error, as: "Extension Approval Failed", on: window)
      }
    }
  }
}
