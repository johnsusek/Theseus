import StatsSnapshot
import SwiftUI

/// The conversations of the last 7 days that went above 200k tokens of context, newest first, under a title with their count.
public struct LargeContextsView: View {
  let contexts: [LargeContext]
  let rows: Int

  /// A view listing the first `rows` of `contexts`.
  public init(contexts: [LargeContext], rows: Int) {
    self.contexts = contexts
    self.rows = rows
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text(.Widgets.widgetLargeContextsTitle).font(.headline.weight(.semibold))
        Spacer()
        Text(contexts.count, format: .number).font(.title2.bold().monospacedDigit())
      }

      if contexts.isEmpty {
        Text(.Widgets.widgetLargeContextsNone).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ForEach(contexts.prefix(rows)) { context in
          HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
              Text(context.title.isEmpty ? String(localized: .Widgets.widgetLargeContextsUntitled) : context.title).font(.callout).lineLimit(1)
              Text(context.project).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(context.peak, format: .number.notation(.compactName)).font(.callout.weight(.semibold).monospacedDigit())
          }
        }

        Spacer(minLength: 0)
      }
    }
  }
}
