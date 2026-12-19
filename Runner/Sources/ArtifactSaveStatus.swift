import SwiftUI
@_spi(Host) import TheseusExtensionKit

struct ArtifactSaveStatus: View {
  let data: ExtensionData
  @State private var showsDetails = false
  @State private var discard: ExtensionData.DecodeFailure?

  var body: some View {
    let readFailures = data.readFailures
    let decodeFailures = data.decodeFailures
    let failedSaves = data.unsaved.filter { data.saveFailure(for: $0) != nil }
    let hasIssues = !readFailures.isEmpty || !decodeFailures.isEmpty || !failedSaves.isEmpty

    Group {
      if hasIssues {
        VStack(alignment: .trailing, spacing: 6) {
          if showsDetails {
            let details = VStack(alignment: .leading, spacing: 10) {
              ForEach(readFailures, id: \.self) { failure in
                Text("Could not read data files. \(failure)")
              }

              ForEach(decodeFailures) { failure in
                VStack(alignment: .leading, spacing: 4) {
                  Text("Could not decode \(failure.name). \(failure.message)")

                  if discard?.id == failure.id {
                    Text("The next save will replace \(failure.name).")
                    HStack {
                      Button("Discard Saved Data", role: .destructive) {
                        data.discardSavedData(failure)
                        discard = nil
                      }
                      Button("Cancel") { discard = nil }
                    }
                  } else {
                    Button("Discard Saved Data…") { discard = failure }
                  }
                }
              }

              ForEach(failedSaves, id: \.self) { name in
                if let failure = data.saveFailure(for: name) {
                  VStack(alignment: .leading, spacing: 4) {
                    Text("Could not save \(name). \(failure)")
                    HStack {
                      Button("Retry") { data.retry(name) }
                      Button("Discard Edit") { data.discard(name) }
                    }
                  }
                }
              }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)

            GroupBox {
              ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }
              }
            }
            .frame(maxWidth: 340, maxHeight: 240, alignment: .bottomTrailing)
          }

          Button {
            showsDetails.toggle()
            discard = nil
          } label: {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
          }
          .buttonStyle(.bordered)
          .buttonBorderShape(.capsule)
          .background(.regularMaterial, in: .capsule)
          .accessibilityLabel(showsDetails ? "Hide Artifact Data Issues" : "Show Artifact Data Issues")
          .help(showsDetails ? "Hide Artifact Data Issues" : "Show Artifact Data Issues")
        }
        .controlSize(.small)
        .font(.callout)
        .padding(8)
      }
    }
    .onChange(of: hasIssues) { _, hasIssues in
      if !hasIssues {
        showsDetails = false
        discard = nil
      }
    }
  }
}
