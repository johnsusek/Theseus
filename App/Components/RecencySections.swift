import Foundation

/// `items` under Today, Yesterday, Previous 7 Days and Older by `date`, leaving out empty sections and keeping each section's order.
func recencySections<Item>(_ items: [Item], date: (Item) -> Date) -> [(title: String, items: [Item])] {
  let calendar = Calendar.current
  let today = calendar.startOfDay(for: .now)
  let starts = [today, calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar.date(byAdding: .day, value: -7, to: today) ?? today, .distantPast]
  let titles = [String(localized: .projectSectionToday), String(localized: .projectSectionYesterday), String(localized: .projectSectionPreviousWeek), String(localized: .projectSectionOlder)]

  return titles.enumerated().compactMap { index, title in
    let members = items.filter { item in starts.firstIndex { date(item) >= $0 } == index }
    return members.isEmpty ? nil : (title, members)
  }
}
