import SwiftUI
@_spi(Host) import TheseusExtensionKit

struct ArtifactSaveStatus: View {
  let context: TheseusContext

  var body: some View {
    if !context.readFailures.isEmpty || !context.unsaved.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(context.readFailures, id: \.self) { failure in
          Label("Could not read artifact data. \(failure)", systemImage: "exclamationmark.triangle")
            .textSelection(.enabled)
        }

        ForEach(context.unsaved, id: \.self) { name in
          if let failure = context.saveFailure(for: name) {
            HStack {
              Text("Unsaved: \(name). \(failure)")
                .textSelection(.enabled)

              Button("Retry") { context.retry(name) }
              Button("Discard Edit") { context.discard(name) }
            }
          } else {
            Text("Saving \(name)…")
          }
        }
      }
      .controlSize(.small)
      .font(.callout)
      .padding(8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.bar)
    }
  }
}
