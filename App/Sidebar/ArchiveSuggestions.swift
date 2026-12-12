import AppKit
import ClaudeEngine
import ClaudeWorkspace
import SwiftUI
import TheseusCore

/// Sessions Haiku thinks are done with, each with its reason, for the Suggest Archiving sheet.
@MainActor @Observable
final class ArchiveSuggestions {
  struct Row: Identifiable {
    let id: String
    let session: Session
    let reason: String
  }

  private struct Answer: Decodable {
    struct Suggestion: Decodable {
      let id: String
      let reason: String
    }

    let suggestions: [Suggestion]
  }

  private static let batchSize = 100
  private static let system = "You help a developer tidy their list of Claude Code conversations. Suggest archiving the ones that look finished, abandoned, replaced by a later conversation, or trivial, such as a quick question already answered. Leave out any that look like ongoing work or that end waiting on the developer. Give each suggestion a reason of at most eight words."
  private static let schema: JSONValue = ["type": "object", "properties": ["suggestions": ["type": "array", "items": ["type": "object", "properties": ["id": ["type": "string"], "reason": ["type": "string"]], "required": ["id", "reason"]]]], "required": ["suggestions"]]

  /// Nil until Haiku answers.
  var rows: [Row]?
  /// Rows the user unchecked; the rest archive.
  var unchecked: Set<String> = []

  var checked: [Session] { rows?.filter { !unchecked.contains($0.id) }.map(\.session) ?? [] }

  /// Asks about `sessions` in batches. A failure throws and leaves `rows` nil.
  func load(_ sessions: [Session]) async throws {
    var found: [Row] = []

    for start in stride(from: 0, to: sessions.count, by: Self.batchSize) {
      let batch = Array(sessions[start..<min(start + Self.batchSize, sessions.count)])
      let answer = try await sideQuery("Which of these conversations should be archived? One JSON object per line:", sessions: batch, system: Self.system, schema: Self.schema, as: Answer.self)
      var byId = Dictionary(batch.map { ($0.id, $0) }) { first, _ in first }
      // Each session lists once, even when the answer names it twice.
      found += answer.suggestions.compactMap { suggestion in byId.removeValue(forKey: suggestion.id).map { Row(id: $0.id, session: $0, reason: suggestion.reason) } }
    }

    rows = found
  }
}

/// The Suggest Archiving sheet: a spinner while Haiku looks, then the suggestions to check off and archive.
struct ArchiveSuggestionsView: View {
  @Bindable var model: ArchiveSuggestions
  let archive: ([Session]) -> Void
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(.archiveSuggestionsTitle)
        .font(.headline)

      content
        .frame(minHeight: 240)

      HStack {
        Spacer()

        Button(String(localized: .commonCancel), action: close)
          .keyboardShortcut(.cancelAction)

        Button(String(localized: .archiveSuggestionsArchive)) { archive(model.checked) }
          .keyboardShortcut(.defaultAction)
          .disabled(model.checked.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 620)
  }

  @ViewBuilder private var content: some View {
    if let rows = model.rows {
      if rows.isEmpty {
        Text(.archiveSuggestionsNone)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Table(rows) {
          TableColumn("") { row in
            Toggle("", isOn: Binding { !model.unchecked.contains(row.id) } set: { on in
              if on { model.unchecked.remove(row.id) } else { model.unchecked.insert(row.id) }
            })
            .labelsHidden()
            .accessibilityLabel(row.session.rowTitle)
          }
          .width(20)

          TableColumn(String(localized: .archiveSuggestionsConversation)) { row in Text(row.session.rowTitle).lineLimit(1) }

          TableColumn(String(localized: .archiveSuggestionsLastActive)) { row in Text(row.session.lastActive, format: .relative(presentation: .named)) }
            .width(110)

          TableColumn(String(localized: .archiveSuggestionsReason)) { row in Text(row.reason).lineLimit(2).foregroundStyle(.secondary) }
        }
      }
    } else {
      ProgressView(String(localized: .archiveSuggestionsLoading))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

extension ProjectWindowController {
  /// View > Suggest Archiving… and the sessions list's bar: asks Haiku which of the project's idle, unpinned sessions look done, and
  /// shows them in a sheet to check off and archive.
  @objc func suggestArchiving(_ sender: Any?) {
    guard let window, window.attachedSheet == nil else { return }

    let roots = app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path }?.rootSessions ?? []
    let candidates = roots.filter { listsSession($0, archived: false) && !$0.isPinned && [.idle, .unread].contains(SidebarStatus($0)) }
    let model = ArchiveSuggestions()
    let sheet = NSHostingController(rootView: ArchiveSuggestionsView(model: model, archive: { _ in }, close: {}))
    let load = Task { [weak self, weak sheet] in
      do {
        try await model.load(candidates)
      } catch {
        // Cancel already closed the sheet, so a stopped query has nothing to report.
        guard let sheet, !Task.isCancelled else { return }

        sheet.dismiss(nil)
        showError(error, as: String(localized: .archiveSuggestionsFailed), on: self?.window)
      }
    }

    sheet.rootView = ArchiveSuggestionsView(model: model, archive: { [unowned self, unowned sheet] sessions in
      sheet.dismiss(nil)
      // Conversation > Archive also moves the window off the conversation on screen when that one is archived.
      let item = NSMenuItem()
      item.representedObject = sessions
      toggleArchived(item)
    }, close: { [unowned sheet] in
      load.cancel()
      sheet.dismiss(nil)
    })
    window.contentViewController?.presentAsSheet(sheet)
  }
}

extension NSImage {
  /// The archivebox symbol with a sparkle cut into its top-trailing corner, as a template like the sidebar bar's other symbols.
  @MainActor static let suggestArchiving: NSImage = {
    let box = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)!.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))!
    let sparkle = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)!.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold))!
    let gap: CGFloat = 1.5
    let size = NSSize(width: box.size.width + sparkle.size.width / 3, height: box.size.height + sparkle.size.height / 3)
    let sparkleRect = NSRect(x: size.width - sparkle.size.width, y: size.height - sparkle.size.height, width: sparkle.size.width, height: sparkle.size.height)
    let image = NSImage(size: size, flipped: false) { _ in
      box.draw(in: NSRect(origin: .zero, size: box.size))
      // A wider sparkle erased first leaves a gap between the two.
      sparkle.draw(in: sparkleRect.insetBy(dx: -gap, dy: -gap), from: .zero, operation: .destinationOut, fraction: 1)
      sparkle.draw(in: sparkleRect)
      return true
    }
    image.isTemplate = true
    return image
  }()
}
