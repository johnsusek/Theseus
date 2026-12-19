import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// Data files that could not be read, and edits not yet saved or that failed to save, above an extension's or artifact's view.
struct ArtifactSaveStatus: View {
  let data: ExtensionData
  @State private var discard: ExtensionData.DecodeFailure?

  var body: some View {
    if !data.readFailures.isEmpty || !data.decodeFailures.isEmpty || !data.unsaved.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(data.readFailures, id: \.self) { failure in
          Label("Could not read data files. \(failure)", systemImage: "exclamationmark.triangle")
            .textSelection(.enabled)
        }

        ForEach(data.decodeFailures) { failure in
          HStack {
            Label("Could not decode \(failure.name). \(failure.message)", systemImage: "exclamationmark.triangle")
              .textSelection(.enabled)

            Button("Discard Saved Data…") { discard = failure }
          }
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
      .alert("Discard Saved Data?", isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard) { failure in
        Button("Discard", role: .destructive) { data.discardSavedData(failure) }
        Button("Cancel", role: .cancel) {}
      } message: { failure in
        Text("The next save will replace \(failure.name).")
      }
    }
  }
}
