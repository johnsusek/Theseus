import SwiftUI

/// The menus' shortcuts in columns, in menu bar order. Commands that wouldn't run now are dimmed.
struct ShortcutsView: View {
  let columns: [[ShortcutSection]]

  var body: some View {
    HStack(alignment: .top, spacing: 32) {
      ForEach(columns.indices, id: \.self) { column in
        VStack(alignment: .leading, spacing: 18) {
          ForEach(columns[column]) { section in
            VStack(alignment: .leading, spacing: 3) {
              Text(section.title)
                .font(.headline)
                .padding(.bottom, 3)

              ForEach(section.shortcuts) { shortcut in
                HStack(spacing: 16) {
                  Text(shortcut.title)
                    .lineLimit(1)
                  Spacer(minLength: 0)
                  Text(shortcut.keys)
                    .foregroundStyle(.secondary)
                }
                .opacity(shortcut.isEnabled ? 1 : 0.4)
              }
            }
          }
        }
        .frame(width: ShortcutsView.columnWidth, alignment: .leading)
      }
    }
    .font(.callout)
    .padding(24)
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
  }

  static let columnWidth: CGFloat = 250

  /// Splits sections into columns of about equal height, keeping menu bar order and as many columns as the width allows.
  static func columns(_ sections: [ShortcutSection], fitting width: CGFloat) -> [[ShortcutSection]] {
    let count = max(1, min(sections.count, 5, Int((width - 48) / (columnWidth + 32))))
    let total = sections.reduce(0) { $0 + $1.rows }
    let target = (total + count - 1) / count
    var columns: [[ShortcutSection]] = [[]]
    var height = 0

    for section in sections {
      if height >= target, columns.count < count {
        columns.append([])
        height = 0
      }

      columns[columns.count - 1].append(section)
      height += section.rows
    }

    return columns
  }
}
