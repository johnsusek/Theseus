import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// Data files that could not be read, and edits not yet saved or that failed to save, above an extension's or artifact's view.
struct ArtifactSaveStatus: View {
  let data: ExtensionData

  var body: some View {
    if !data.readFailures.isEmpty || !data.unsaved.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(data.readFailures, id: \.self) { failure in
          Label("Could not read data files. \(failure)", systemImage: "exclamationmark.triangle")
            .textSelection(.enabled)
        }

        ForEach(data.unsaved, id: \.self) { name in
          if let failure = data.saveFailure(for: name) {
            HStack {
              Text("Unsaved: \(name). \(failure)")
                .textSelection(.enabled)

              Button("Retry") { data.retry(name) }
              Button("Discard Edit") { data.discard(name) }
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
