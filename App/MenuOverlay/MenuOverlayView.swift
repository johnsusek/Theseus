import SwiftUI

/// The modifiers held now; shortcuts that use exactly these draw their keys in the accent color.
@MainActor
@Observable
final class HeldModifiers {
  var flags: NSEvent.ModifierFlags = []
}

/// The menus' commands in columns, in menu bar order. Clicking a row runs it the way the menu would.
struct MenuOverlayView: View {
  let columns: [[MenuSection]]
  let held: HeldModifiers
  let run: (NSMenuItem) -> Void

  static let columnWidth: CGFloat = 340
  static let titleInset: CGFloat = 6 + 80 + 6

  var body: some View {
    ViewThatFits(in: .vertical) {
      grid
      ScrollView { grid }
    }
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
  }

  private var grid: some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(columns.indices, id: \.self) { column in
        if column > 0 { Divider() }

        VStack(alignment: .leading, spacing: 16) {
          ForEach(columns[column]) { section in
            VStack(alignment: .leading, spacing: 3) {
              Text(section.title)
                .font(.system(size: 17, weight: .bold))
                .padding(.leading, Self.titleInset)
                .padding(.bottom, 4)

              ForEach(section.entries) { entry in
                if let item = entry.item {
                  MenuEntryRow(entry: entry, isMatch: !held.flags.isEmpty && entry.modifiers == held.flags) { run(item) }
                } else {
                  Text(entry.title)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.leading, Self.titleInset)
                    .padding(.top, 6)
                }
              }
            }
          }
        }
        .frame(width: Self.columnWidth, alignment: .leading)
      }
    }
    .font(.system(size: 15))
    .padding(18)
  }

  /// Splits sections into columns of about equal height, keeping menu bar order and as many columns as the width allows.
  static func columns(_ sections: [MenuSection], fitting width: CGFloat) -> [[MenuSection]] {
    let count = max(1, min(sections.count, 6, Int((width - 36) / (columnWidth + 25))))
    let total = sections.reduce(0) { $0 + $1.rows }
    let target = (total + count - 1) / count
    var columns: [[MenuSection]] = [[]]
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

private struct MenuEntryRow: View {
  let entry: MenuEntry
  let isMatch: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        HStack(spacing: 1) {
          Text(entry.symbols)
            .foregroundStyle(isMatch ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          Text(entry.key)
            .fontWeight(.semibold)
            .foregroundStyle(isMatch ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(minWidth: 17)
        }
        .lineLimit(1)
        .frame(width: 80, alignment: .trailing)
        Text(entry.title)
          .fontWeight(isMatch ? .semibold : nil)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .contentShape(.rect)
      .background(.quaternary.opacity(isHovered ? 1 : 0), in: .rect(cornerRadius: 5))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }
}
