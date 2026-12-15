import AppKit
import TabKit
import TheseusCore

/// The project's files whose name contains what is typed in the Viewer's address field, offered as the field's suggestions, like
/// the Files sidebar's filter without the folders. The first match is highlighted, so Return opens it; Up past it leaves Return
/// loading the typed address.
@MainActor
final class AddressFileSearch: NSObject, NSTextSuggestionsDelegate {
  typealias SuggestionItemType = URL

  private var search: Task<Void, Never>?
  /// The git-ignored paths, read once per edit of the field.
  private var ignored: Task<Set<String>, Never>?
  private weak var strip: TabStrip?
  private var root: () -> URL = { URL(filePath: "/") }
  private var open: (URL) -> Void = { _ in }
  private static let limit = 12

  func attach(to strip: TabStrip, root: @escaping () -> URL, open: @escaping (URL) -> Void) {
    self.strip = strip
    self.root = root
    self.open = open
    strip.fieldView.suggestionsDelegate = self

    strip.onFieldChange = { [unowned self] text in
      guard text == nil else { return }

      search?.cancel()
      ignored = nil
    }
  }

  func textField(_ textField: NSTextField, provideUpdatedSuggestions responseHandler: @escaping (ItemResponse) -> Void) {
    search?.cancel()
    let query = textField.stringValue.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else { return responseHandler(ItemResponse()) }

    let root = root()
    let ignored = ignored ?? Task { await gitIgnoredPaths(root: root) }
    self.ignored = ignored

    search = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }

      let skip = await ignored.value
      guard !Task.isCancelled else { return }

      let found = await Task.detached { matchingFiles(query, root: root, ignored: skip) }.value
      guard !Task.isCancelled, self != nil else { return }

      let base = root.standardizedFileURL.path
      let items = found.prefix(Self.limit).map { url in
        let folder = url.deletingLastPathComponent().standardizedFileURL.path
        var item = Item(representedValue: url, title: url.lastPathComponent)
        item.secondaryTitle = folder == base ? nil : String(folder.dropFirst(base.count + 1))
        item.image = NSWorkspace.shared.icon(forFile: url.path)
        return item
      }
      var response = ItemResponse(items: items)
      response.preferredHighlight = .firstSelectableItem
      responseHandler(response)
    }
  }

  func textField(_ textField: NSTextField, textCompletionFor item: Item) -> String? { nil }

  func textField(_ textField: NSTextField, didSelect item: Item) {
    strip?.endEditing()
    open(item.representedValue)
  }
}
