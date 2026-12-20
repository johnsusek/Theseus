import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// The name a model goes by in the row. The CLI's default entry is "Default (recommended)", so it takes the name of the model it resolves to.
public func modelName(_ model: InitializeInfo.Model?, id: String?, among models: [InitializeInfo.Model]) -> String {
  guard let model else { return id ?? String(localized: .modelUnknown) }

  guard model.value == "default" else { return model.displayName }

  return models.alias(resolving: model.resolvedModel)?.displayName ?? model.displayName
}

/// The title of the menu item and transcript link that undo the CLI's switch to another model.
public func switchBackTitle(_ model: String) -> String { String(localized: .modelSwitchBack(model: model)) }

public func effortName(_ level: String) -> String {
  level == "xhigh" ? String(localized: .effortExtraHigh) : level.capitalized
}

public func modeName(_ mode: PermissionMode) -> String {
  switch mode {
  case .default: String(localized: .modeAsk)
  case .acceptEdits: String(localized: .modeAcceptEdits)
  case .plan: String(localized: .modePlan)
  case .auto: String(localized: .modeAuto)
  case .bypassPermissions: String(localized: .modeBypassPermissions)
  case .dontAsk: String(localized: .modeDontAsk)
  default: mode.rawValue
  }
}
