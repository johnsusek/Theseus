import SwiftUI
@_spi(Host) import TheseusAppletKit

struct AppletSaveStatus: View {
  let data: AppletData
  @State private var showsDetails = false
  @State private var discard: AppletData.DecodeFailure?

  var body: some View {
    let readFailures = data.readFailures
    let decodeFailures = data.decodeFailures
    let failedSaves = data.unsaved.filter { data.saveFailure(for: $0) != nil }
    let detailAction = showsDetails ? String(localized: .appletSaveHideIssues) : String(localized: .appletSaveShowIssues)
    let hasIssues = !readFailures.isEmpty || !decodeFailures.isEmpty || !failedSaves.isEmpty

    Group {
      if hasIssues {
        VStack(alignment: .trailing, spacing: 6) {
          if showsDetails {
            let details = VStack(alignment: .leading, spacing: 10) {
              ForEach(readFailures, id: \.self) { failure in
                Text(.appletSaveReadFailed(reason: failure))
              }

              ForEach(decodeFailures) { failure in
                VStack(alignment: .leading, spacing: 4) {
                  Text(.appletSaveDecodeFailed(name: failure.name, reason: failure.message))

                  if discard?.id == failure.id {
                    Text(.appletSaveDiscardDetail(name: failure.name))
                    HStack {
                      Button(String(localized: .appletSaveDiscardConfirm), role: .destructive) {
                        data.discardSavedData(failure)
                        discard = nil
                      }
                      Button(String(localized: .appletSaveCancel)) { discard = nil }
                    }
                  } else {
                    Button(String(localized: .appletSaveDiscardRequest)) { discard = failure }
                  }
                }
              }

              ForEach(failedSaves, id: \.self) { name in
                if let failure = data.saveFailure(for: name) {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(.appletSaveSaveFailed(name: name, reason: failure))
                    HStack {
                      Button(String(localized: .appletSaveRetry)) { data.retry(name) }
                      Button(String(localized: .appletSaveDiscardEdit)) { data.discard(name) }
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
          .accessibilityLabel(detailAction)
          .help(detailAction)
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
