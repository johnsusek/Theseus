import SwiftUI
import WidgetKit

/// A line through daily values, oldest on the left, scaled between their minimum and maximum. A day with no value breaks the line,
/// and the last day gets a dot.
package struct Sparkline: View {
  let values: [Double?]

  package init(values: [Double?]) { self.values = values }

  package var body: some View {
    GeometryReader { geometry in
      let points = points(in: geometry.size)

      ZStack {
        Path { path in
          path.move(to: CGPoint(x: 0, y: geometry.size.height))
          path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height))
        }
        .stroke(.quaternary, lineWidth: 1)

        Path { path in
          var drawing = false

          for point in points {
            guard let point else {
              drawing = false
              continue
            }

            if drawing { path.addLine(to: point) } else { path.move(to: point) }

            drawing = true
          }
        }
        .stroke(.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .widgetAccentable()

        if let last = points.last ?? nil {
          Circle().fill(.tint).frame(width: 4, height: 4).position(last).widgetAccentable()
        }
      }
    }
  }

  private func points(in size: CGSize) -> [CGPoint?] {
    let present = values.compactMap(\.self)
    guard let low = present.min(), let high = present.max() else { return values.map { _ in nil } }

    let step = values.count > 1 ? size.width / CGFloat(values.count - 1) : 0
    // Leave room for the line's width at the top and bottom; a flat series sits in the middle.
    let inset: CGFloat = 2

    return values.enumerated().map { index, value in
      guard let value else { return nil }

      let fraction = high > low ? (value - low) / (high - low) : 0.5
      return CGPoint(x: CGFloat(index) * step, y: inset + (size.height - inset * 2) * (1 - fraction))
    }
  }
}
