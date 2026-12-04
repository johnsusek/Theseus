import Testing

@Suite struct ConversationTabsTests {
  private final class Entry {}

  @Test func pinKeepsConversationWhenBrowsing() {
    let pinned = Entry()
    let browsed = Entry()
    var tabs = ConversationTabs<Entry>()
    let pinnedTab = tabs.add(pinned, title: "Pinned", pinned: true)

    tabs.show(browsed, title: "Browsed")
    #expect(tabs.current === browsed)
    #expect(tabs.group.items.count == 2)

    tabs.select(pinnedTab)
    #expect(tabs.current === pinned)
  }

  @Test func forwardHistoryPruningKeepsConversationOpenInAnotherTab() {
    let first = Entry()
    let shared = Entry()
    let last = Entry()
    var tabs = ConversationTabs<Entry>()
    let firstTab = tabs.add(first, title: "First")
    tabs.show(shared, title: "Shared")
    tabs.add(shared, title: "Also Shared")
    tabs.select(firstTab)
    tabs.history.move(to: 0)
    tabs.show(last, title: "Last")

    #expect(tabs.current === last)
    #expect(tabs.history.entries.count == 2)
    #expect(tabs.entries.contains { $0 === shared })
  }

  @Test func movingAConversationOutRemovesAllItsHistoryReferences() {
    let first = Entry()
    let moved = Entry()
    var tabs = ConversationTabs<Entry>()
    let firstTab = tabs.add(first, title: "First")
    tabs.show(moved, title: "Moved")
    tabs.add(moved, title: "Also Moved")

    tabs.remove(moved)
    #expect(tabs.group.items.map(\.id) == [firstTab])
    #expect(tabs.current === first)
    #expect(tabs.entries.count == 1)
  }

  @Test func closingSelectedTabKeepsTheOtherTabsNavigation() {
    let first = Entry()
    let second = Entry()
    let last = Entry()
    var tabs = ConversationTabs<Entry>()
    let firstTab = tabs.add(first, title: "First")
    tabs.show(second, title: "Second")
    let lastTab = tabs.add(last, title: "Last")

    tabs.close(lastTab)
    #expect(tabs.group.selection == firstTab)
    #expect(tabs.current === second)
    #expect(tabs.history.back { _ in true } == [0])
  }
}
