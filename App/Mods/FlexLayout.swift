import SwiftUI

/// A flex child's own settings, read by `FlexLayout`.
struct FlexItem: Equatable {
  var grow: CGFloat = 0
  var shrink: CGFloat = 1
  /// `flex-start`, `center`, `flex-end` or `stretch`, overriding the container's `alignItems`.
  var alignSelf: String?
  /// Fractions of the container for widths and heights given as percentages.
  var width: CGFloat?
  var height: CGFloat?
  /// Offsets from the container's edges for `position: "absolute"`, which takes no room in the flow.
  var absolute: Offsets?

  struct Offsets: Equatable {
    var left, top, right, bottom: CGFloat?
  }
}

struct FlexItemKey: LayoutValueKey {
  static let defaultValue = FlexItem()
}

/// The part of CSS flexbox that Ink and Claude Desktop use: direction, gaps, `justifyContent`, `alignItems` and `alignSelf`,
/// `flexGrow`, `flexShrink` and `flexWrap`, and absolute children. A cross axis left to `stretch` offers each child the line's
/// whole cross size, which fills fields and leaves buttons at their own size.
struct FlexLayout: Layout {
  var isRow = true
  var isReversed = false
  var mainGap: CGFloat = 0
  var crossGap: CGFloat = 0
  var justify = "flex-start"
  var align = "stretch"
  var wraps = false

  private struct Placed {
    var index: Int
    var main: CGFloat
    var cross: CGFloat
  }

  private struct Line {
    var items: [Placed] = []
    var cross: CGFloat = 0
  }

  private struct Arrangement {
    var lines: [Line]
    var size: CGSize
    var availableMain: CGFloat?
  }

  private func proposal(main: CGFloat?, cross: CGFloat?) -> ProposedViewSize { isRow ? ProposedViewSize(width: main, height: cross) : ProposedViewSize(width: cross, height: main) }

  private func main(_ size: CGSize) -> CGFloat { isRow ? size.width : size.height }

  private func cross(_ size: CGSize) -> CGFloat { isRow ? size.height : size.width }

  private func finite(_ value: CGFloat?) -> CGFloat? { value.flatMap { $0.isFinite ? $0 : nil } }

  private func fraction(_ item: FlexItem, main: Bool) -> CGFloat? { main == isRow ? item.width : item.height }

  private func arrange(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Arrangement {
    let availableMain = finite(isRow ? proposal.width : proposal.height)
    let availableCross = finite(isRow ? proposal.height : proposal.width)
    let items = subviews.indices.filter { subviews[$0][FlexItemKey.self].absolute == nil }
    let flow = isReversed ? items.reversed() : items
    var lines = [Line()]
    var lineMain: CGFloat = 0

    for index in flow {
      let item = subviews[index][FlexItemKey.self]
      let crossOffer = fraction(item, main: false).flatMap { fraction in availableCross.map { $0 * fraction } } ?? availableCross
      let base = fraction(item, main: true).flatMap { fraction in availableMain.map { $0 * fraction } } ?? main(subviews[index].sizeThatFits(self.proposal(main: nil, cross: crossOffer)))

      if wraps, let availableMain, !lines[lines.count - 1].items.isEmpty, lineMain + mainGap + base > availableMain {
        lines.append(Line())
        lineMain = 0
      }

      lineMain += (lines[lines.count - 1].items.isEmpty ? 0 : mainGap) + base
      lines[lines.count - 1].items.append(Placed(index: index, main: base, cross: 0))
    }

    for lineIndex in lines.indices {
      var line = lines[lineIndex]
      let used = line.items.reduce(0) { $0 + $1.main } + mainGap * CGFloat(max(line.items.count - 1, 0))

      if let availableMain {
        let spare = availableMain - used
        let grows = line.items.map { subviews[$0.index][FlexItemKey.self].grow }
        let totalGrow = grows.reduce(0, +)
        let shrinks = line.items.map { subviews[$0.index][FlexItemKey.self].shrink * $0.main }
        let totalShrink = shrinks.reduce(0, +)

        for itemIndex in line.items.indices {
          if spare > 0, totalGrow > 0 { line.items[itemIndex].main += spare * grows[itemIndex] / totalGrow }

          if spare < 0, totalShrink > 0 { line.items[itemIndex].main = max(0, line.items[itemIndex].main + spare * shrinks[itemIndex] / totalShrink) }
        }
      }

      for itemIndex in line.items.indices {
        let placed = line.items[itemIndex]
        let item = subviews[placed.index][FlexItemKey.self]
        let crossOffer = fraction(item, main: false).flatMap { fraction in availableCross.map { $0 * fraction } } ?? availableCross

        line.items[itemIndex].cross = cross(subviews[placed.index].sizeThatFits(self.proposal(main: placed.main, cross: crossOffer)))
        line.cross = max(line.cross, line.items[itemIndex].cross)
      }

      // A lone line stretches across what the container is offered, as a CSS block fills its parent's width.
      if lines.count == 1, let availableCross { line.cross = max(line.cross, availableCross) }

      lines[lineIndex] = line
    }

    let contentMain = lines.map { line in line.items.reduce(0) { $0 + $1.main } + mainGap * CGFloat(max(line.items.count - 1, 0)) }.max() ?? 0
    let contentCross = lines.reduce(0) { $0 + $1.cross } + crossGap * CGFloat(max(lines.count - 1, 0))
    let fillsMain = isRow || justify != "flex-start" || items.contains { subviews[$0][FlexItemKey.self].grow > 0 }
    let mainSize = fillsMain ? availableMain ?? contentMain : contentMain
    let size = isRow ? CGSize(width: mainSize, height: contentCross) : CGSize(width: contentCross, height: mainSize)

    return Arrangement(lines: lines, size: size, availableMain: availableMain)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal, subviews).size }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let arrangement = arrange(proposal, subviews)
    let mainLength = main(bounds.size)
    var crossOffset: CGFloat = 0

    for line in arrangement.lines {
      let used = line.items.reduce(0) { $0 + $1.main }
      let spare = max(0, mainLength - used - mainGap * CGFloat(max(line.items.count - 1, 0)))
      // At least one, since a line can hold only absolute children, which take no place in it.
      let count = CGFloat(max(line.items.count, 1))
      var mainOffset: CGFloat
      var between = mainGap

      switch justify {
      case "flex-end", "end": mainOffset = spare
      case "center": mainOffset = spare / 2
      case "space-between": mainOffset = 0; between += count > 1 ? spare / (count - 1) : 0
      case "space-around": mainOffset = spare / count / 2; between += spare / count
      case "space-evenly": mainOffset = spare / (count + 1); between += spare / (count + 1)
      default: mainOffset = 0
      }

      for placed in line.items {
        let alignment = subviews[placed.index][FlexItemKey.self].alignSelf ?? align
        let stretches = alignment == "stretch"
        let crossLength = stretches ? line.cross : placed.cross
        var itemCross = crossOffset

        switch alignment {
        case "center": itemCross += (line.cross - crossLength) / 2
        case "flex-end", "end": itemCross += line.cross - crossLength
        default: break
        }

        let point = isRow ? CGPoint(x: bounds.minX + mainOffset, y: bounds.minY + itemCross) : CGPoint(x: bounds.minX + itemCross, y: bounds.minY + mainOffset)

        subviews[placed.index].place(at: point, anchor: .topLeading, proposal: self.proposal(main: placed.main, cross: crossLength))
        mainOffset += placed.main + between
      }

      crossOffset += line.cross + crossGap
    }

    for index in subviews.indices {
      guard let offsets = subviews[index][FlexItemKey.self].absolute else { continue }

      let size = subviews[index].sizeThatFits(.unspecified)
      let left = offsets.left ?? offsets.right.map { bounds.width - $0 - size.width } ?? 0
      let top = offsets.top ?? offsets.bottom.map { bounds.height - $0 - size.height } ?? 0

      subviews[index].place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + top), anchor: .topLeading, proposal: ProposedViewSize(size))
    }
  }
}
