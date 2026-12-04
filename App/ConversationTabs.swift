import Foundation
import MacTabs

struct ConversationTabs<Entry: AnyObject> {
  private(set) var group = TabGroup()
  private var histories: [String: NavigationHistory<Entry>] = [:]

  var history: NavigationHistory<Entry> {
    get { group.selection.flatMap { histories[$0] } ?? NavigationHistory() }
    set {
      if let id = group.selection { histories[id] = newValue }
    }
  }

  var current: Entry? { history.current }

  var entries: [Entry] {
    var seen: Set<ObjectIdentifier> = []
    return group.items.flatMap { histories[$0.id]?.unique ?? [] }.filter { seen.insert(ObjectIdentifier($0)).inserted }
  }

  func current(in id: String) -> Entry? { histories[id]?.current }

  @discardableResult
  mutating func add(_ entry: Entry, title: String, pinned: Bool = false) -> String {
    let id = UUID().uuidString
    group.open(.init(id: id, title: title, kind: pinned ? .pinned : .regular))
    history.visit(entry)
    return id
  }

  mutating func show(_ entry: Entry, title: String) {
    if let match = group.items.first(where: { current(in: $0.id) === entry }) {
      group.select(match.id)
      return
    }

    if group.selected?.kind == .pinned, let reusable = group.items.last(where: { $0.kind == .regular }) {
      group.select(reusable.id)
    }

    if group.selected?.kind == .regular {
      history.visit(entry)
    } else {
      add(entry, title: title)
    }
  }

  mutating func select(_ id: String) { group.select(id) }

  mutating func cycle(_ offset: Int) { group.cycle(offset) }

  mutating func close(_ id: String) {
    group.close(id)
    histories[id] = nil
  }

  mutating func closeOthers(keeping id: String) {
    group.closeOthers(keeping: id)
    histories = histories.filter { key, _ in group.items.contains { $0.id == key } }
  }

  mutating func togglePin(_ id: String) {
    group.setPinned(group.items.first { $0.id == id }?.kind != .pinned, for: id)
  }

  mutating func move(_ id: String, before: String?) { group.move(id, before: before) }

  mutating func remove(_ entry: Entry) {
    for tab in group.items {
      histories[tab.id]?.remove(entry)

      if histories[tab.id]?.current == nil {
        close(tab.id)
      }
    }
  }

  mutating func updateTitles(_ title: (Entry) -> String) {
    for item in group.items {
      if let entry = current(in: item.id) {
        group.open(.init(id: item.id, title: title(entry)), selecting: false)
      }
    }
  }
}

struct SavedConversationTabs: Codable {
  struct Tab: Codable {
    var session: String?
    var isPinned: Bool
  }

  var tabs: [Tab]
  var selected: Int
}
