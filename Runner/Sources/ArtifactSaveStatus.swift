import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// Data files that could not be read and edits that failed to save, above an extension's or artifact's view.
struct ArtifactSaveStatus: View {
  let data: ExtensionData
  @State private var discard: ExtensionData.DecodeFailure?

  var body: some View {
    let failedSaves = data.unsaved.filter { data.saveFailure(for: $0) != nil }

    if !data.readFailures.isEmpty || !data.decodeFailures.isEmpty || !failedSaves.isEmpty {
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

        ForEach(failedSaves, id: \.self) { name in
          HStack {
            Text("Unsaved: \(name). \(data.saveFailure(for: name) ?? "")")
              .textSelection(.enabled)

            Button("Retry") { data.retry(name) }
            Button("Discard Edit") { data.discard(name) }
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
