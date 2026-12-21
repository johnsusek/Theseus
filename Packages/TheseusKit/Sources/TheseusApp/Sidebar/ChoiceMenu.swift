import AppKit
import TheseusCore

/// A sort or grouping a menu picks from: its cases in menu order, each with a title, and its raw value the item's tag.
protocol MenuChoice: CaseIterable, RawRepresentable where RawValue == Int {
  var title: String { get }
}

extension SidebarStyle.Order: MenuChoice {}

extension SidebarStyle.Grouping: MenuChoice {}

/// One item per case of `choice`, in case order, each sending `action` to `target`, or along the responder chain when it is nil, with
/// the case's raw value as its tag. The target checks the current case's item as it validates.
@MainActor
func choiceItems<Choice: MenuChoice>(_ choice: Choice.Type, action: Selector, target: AnyObject? = nil) -> [NSMenuItem] {
  Choice.allCases.map { option in
    let item = NSMenuItem(title: option.title, action: action, keyEquivalent: "")
    item.tag = option.rawValue
    item.target = target
    return item
  }
}

/// A list's sort menu: a Sort By section when `order` has items, then a Group By section.
@MainActor
func sortAndGroupMenu(title: String, order: [NSMenuItem], grouping: [NSMenuItem]) -> NSMenu {
  let menu = NSMenu(title: title)
  let sorts: [NSMenuItem] = order.isEmpty ? [] : [.sectionHeader(title: String(localized: .menuViewSortBy))] + order + [.separator()]
  menu.items = sorts + [.sectionHeader(title: String(localized: .menuViewGroupBy))] + grouping
  return menu
}
