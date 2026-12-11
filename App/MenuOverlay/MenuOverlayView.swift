import SwiftUI

/// The modifiers last held while the overlay shows; shortcuts that use them draw their keys in the accent color.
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

  static let columnWidth: CGFloat = 280
  static let titleInset: CGFloat = 6 + 52 + 2 + 22 + 10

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
            VStack(alignment: .leading, spacing: 1) {
              Text(section.title)
                .font(.headline)
                .padding(.leading, Self.titleInset)
                .padding(.bottom, 4)

              ForEach(section.entries) { entry in
                if let item = entry.item {
                  MenuEntryRow(entry: entry, isMatch: !held.flags.isEmpty && entry.modifiers.isSuperset(of: held.flags)) { run(item) }
                } else {
                  Text(entry.title)
                    .font(.subheadline)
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
    .font(.callout)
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
      HStack(spacing: 10) {
        HStack(spacing: 2) {
          Text(entry.symbols)
            .foregroundStyle(isMatch ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: 52, alignment: .trailing)
          Text(entry.key)
            .fontWeight(.semibold)
            .foregroundStyle(isMatch ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(width: 22)
        }
        .lineLimit(1)
        Text(entry.title)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .contentShape(.rect)
      .background(.quinary.opacity(isMatch ? 1 : 0), in: .rect(cornerRadius: 5))
      .background(.quaternary.opacity(isHovered && entry.isEnabled ? 1 : 0), in: .rect(cornerRadius: 5))
    }
    .buttonStyle(.plain)
    .disabled(!entry.isEnabled)
    .onHover { isHovered = $0 }
  }
}
