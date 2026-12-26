import AppKit
import TheseusCore
import TheseusUI

extension ProjectsListOrder: MenuChoice {
  var title: String {
    switch self {
    case .name: String(localized: .projectsColumnName)
    case .lastActive: SidebarStyle.Order.lastActive.title
    case .attention: SidebarStyle.Order.attention.title
    }
  }
}

extension ProjectsRecency: MenuChoice {
  var title: String {
    switch self {
    case .any: String(localized: .projectsRecencyAny)
    case .today: String(localized: .projectsRecencyToday)
    case .week: String(localized: .projectsRecencyWeek)
    case .month: String(localized: .projectsRecencyMonth)
    }
  }
}

/// The sidebar's sort menu for the Projects window: Sort By, then Group By.
@MainActor
func projectsSortMenu(target: AnyObject? = nil) -> NSMenu {
  let order = choiceItems(ProjectsListOrder.self, action: #selector(ProjectsWindowController.sortProjects(_:)), target: target)
  let grouping = choiceItems(SidebarStyle.Grouping.self, action: #selector(ProjectsWindowController.groupProjects(_:)), target: target)
  return sortAndGroupMenu(title: String(localized: .projectsSortProjects), order: order, grouping: grouping)
}

/// The sidebar's date filter for the Projects window.
@MainActor
func projectsRecencyMenu(target: AnyObject? = nil) -> NSMenu {
  let menu = NSMenu(title: String(localized: .projectsFilterProjects))
  menu.items = choiceItems(ProjectsRecency.self, action: #selector(ProjectsWindowController.filterProjects(_:)), target: target)
  return menu
}
