import AppKit
import TabKit
import TheseusCore

/// The files of the project and its added folders whose name contains every word typed in the Viewer's address field, offered as the
/// field's suggestions, like the Files sidebar's filter without the folders. A match in an added folder shows that folder's name in
/// front of its path. The first match is highlighted, so Return opens it; Up past it leaves Return loading the typed address.
@MainActor
final class AddressFileSearch: NSObject, NSTextSuggestionsDelegate {
  typealias SuggestionItemType = URL

  private var search: Task<Void, Never>?
  /// The git-ignored paths of every root, read once per edit of the field.
  private var ignored: Task<Set<String>, Never>?
  private weak var strip: TabStrip?
  /// The project folder first, then its added folders.
  private var roots: () -> [URL] = { [] }
  private var open: (URL) -> Void = { _ in }
  private static let limit = 12

  func attach(to strip: TabStrip, roots: @escaping () -> [URL], open: @escaping (URL) -> Void) {
    self.strip = strip
    self.roots = roots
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

    let roots = roots().map(\.standardizedFileURL)
    let ignored = ignored ?? Task {
      await withTaskGroup(of: Set<String>.self) { group in
        for root in roots { group.addTask { await gitIgnoredPaths(root: root) } }
        var all: Set<String> = []
        for await paths in group { all.formUnion(paths) }
        return all
      }
    }
    self.ignored = ignored

    search = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }

      let skip = await ignored.value
      guard !Task.isCancelled else { return }

      // A root inside another is walked with that one, so its files come once.
      let walked = roots.filter { root in !roots.contains { root.path.hasPrefix($0.path + "/") } }
      let found = await matchingFiles(query, in: walked, ignored: skip)
      guard !Task.isCancelled, self != nil else { return }

      let items = found.prefix(Self.limit).map { url in
        let folder = url.deletingLastPathComponent().standardizedFileURL.path
        let root = roots.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count } ?? roots[0]
        let path = folder == root.path ? nil : String(folder.dropFirst(root.path.count + 1))
        var item = Item(representedValue: url, title: url.lastPathComponent)

        if root == roots[0] {
          item.secondaryTitle = path
        } else {
          item.secondaryTitle = [root.lastPathComponent, path].compactMap { $0 }.joined(separator: "/")
        }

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
