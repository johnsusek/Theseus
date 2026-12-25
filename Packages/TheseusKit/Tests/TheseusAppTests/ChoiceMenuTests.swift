import AppKit
import Testing
@testable import TheseusApp
import TheseusCore

@MainActor
struct ChoiceMenuTests {
  final class Target: NSObject {
    @objc func pick(_ sender: NSMenuItem) {}
  }

  @Test func itemsFollowTheCasesWithTheirRawValuesAsTags() {
    let target = Target()
    let items = choiceItems(SidebarStyle.Order.self, action: #selector(Target.pick(_:)), target: target)

    #expect(items.map(\.title) == SidebarStyle.Order.allCases.map(\.title))
    #expect(items.map(\.tag) == [0, 1, 2, 3])
    #expect(items.allSatisfy { $0.action == #selector(Target.pick(_:)) && $0.target === target })
  }

  @Test func itemsWithNoTargetGoAlongTheResponderChain() {
    let items = choiceItems(SidebarStyle.Grouping.self, action: #selector(Target.pick(_:)))

    #expect(items.map(\.tag) == SidebarStyle.Grouping.allCases.map(\.rawValue))
    #expect(items.allSatisfy { $0.target == nil })
  }

  @Test func theMenuHasASortSectionOnlyWithOrderItems() {
    let order = Array(choiceItems(SidebarStyle.Order.self, action: #selector(Target.pick(_:))).prefix(2))
    let grouping = choiceItems(SidebarStyle.Grouping.self, action: #selector(Target.pick(_:)))
    let both = sortAndGroupMenu(title: "Sort", order: order, grouping: grouping)
    let groupOnly = sortAndGroupMenu(title: "Group", order: [], grouping: choiceItems(SidebarStyle.Grouping.self, action: #selector(Target.pick(_:))))

    #expect(both.title == "Sort")
    #expect(both.items.map(\.isSectionHeader) == [true, false, false, false, true, false, false, false])
    #expect(both.items[3].isSeparatorItem)
    #expect(Array(both.items[1...2]) == order)
    #expect(Array(both.items[5...]) == grouping)
    #expect(groupOnly.items.map(\.isSectionHeader) == [true, false, false, false])
    #expect(groupOnly.items.map(\.tag).suffix(3) == SidebarStyle.Grouping.allCases.map(\.rawValue))
  }
}
