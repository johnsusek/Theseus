import SwiftUI

/// The conversation's settings, in the popover the prompt's ring opens: favorites, then model, fast mode, effort and permission
/// mode, then what applies to every conversation.
struct ConversationSettingsView: View {
  let settings: ConversationSettings
  @Bindable var general: GeneralSettings

  var body: some View {
    let state = settings.state
    let picks = settings.shown
    let efforts = state.efforts
    let level = Binding<Double> {
      Double(efforts.firstIndex { $0.id == picks.effort } ?? 0)
    } set: { value in
      let index = Int(value.rounded())
      guard efforts.indices.contains(index), efforts[index].id != settings.shown.effort else { return }

      settings.pick({ $0.effort = efforts[index].id }) { settings.onEffort(efforts[index].id) }
    }

    VStack(alignment: .leading, spacing: 10) {
      // Rows of four keep the popover no wider than its controls.
      ForEach(Array(stride(from: 0, to: state.favorites.count, by: 4)), id: \.self) { start in
        HStack(spacing: 4) {
          ForEach(state.favorites[start..<min(start + 4, state.favorites.count)]) { favorite in
            Toggle(favorite.title, isOn: Binding(get: { picks.model == favorite.model && picks.effort == favorite.effort }, set: { _ in
              settings.pick({ $0.model = favorite.model; $0.effort = favorite.effort }) { settings.onFavorite(favorite.id) }
            }))
            .toggleStyle(.button)
            .fixedSize()
            .disabled(favorite.problem != nil || !state.canPick)
            .help(favorite.problem ?? "")
          }
        }
      }

      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 6, verticalSpacing: 8) {
        GridRow {
          Text(.menuSessionModel).gridColumnAlignment(.trailing)

          HStack {
            Picker(String(localized: .menuSessionModel), selection: Binding(get: { picks.model }, set: { value in
              guard let value else { return }

              settings.pick({ $0.model = value }) { settings.onModel(value) }
            })) {
              ForEach(state.models) { Text($0.title).tag($0.id as String?) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Menu {
              ForEach(state.otherModels) { model in
                Toggle(model.title, isOn: Binding(get: { picks.model == model.id }, set: { _ in settings.pick({ $0.model = model.id }) { settings.onModel(model.id) } }))
              }
            } label: {
              Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(state.otherModels.isEmpty)
            .help(String(localized: .conversationSettingsOtherModels))
            .accessibilityLabel(String(localized: .conversationSettingsOtherModels))
          }
        }

        GridRow {
          Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
          Toggle(String(localized: .menuSessionFastMode), isOn: Binding(get: { picks.isFast }, set: { isOn in settings.pick({ $0.isFast = isOn }) { settings.onFast(isOn) } })).disabled(!state.canPickFast)
        }

        GridRow {
          Text(.menuSessionEffort)

          HStack {
            Slider(value: level, in: 0...Double(max(efforts.count - 1, 1)), step: 1).labelsHidden().disabled(efforts.count < 2).accessibilityLabel(String(localized: .menuSessionEffort))
            Text(efforts.first { $0.id == picks.effort }?.title ?? "").foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
          }
        }

        GridRow {
          Text(.conversationSettingsPermissions)

          Picker(String(localized: .conversationSettingsPermissions), selection: Binding(get: { picks.mode }, set: { value in
            guard let value else { return }

            settings.pick({ $0.mode = value }) { settings.onMode(value) }
          })) {
            ForEach(state.modes) { Text($0.title).tag($0.id as String?) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }
      }
      .disabled(!state.canPick)

      Divider()

      HStack {
        Toggle(String(localized: .menuSessionPromptSuggestions), isOn: $general.promptSuggestions).help(String(localized: .conversationSettingsPromptSuggestionsHelp))
        Spacer(minLength: 16)
        Button(String(localized: .favoritesSave)) { settings.onSaveFavorite() }.disabled(!state.canSaveFavorite)
        Button(String(localized: .favoritesEdit)) { settings.onEditFavorites() }.disabled(state.favorites.isEmpty)
      }
    }
    .controlSize(.mini)
    .font(.system(size: NSFont.systemFontSize(for: .mini)))
    .padding(12)
    .fixedSize()
  }
}
