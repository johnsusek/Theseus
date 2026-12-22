import AppKit
import SwiftUI

/// The Settings window's sidebar rows: Models, then what Claude Code is configured with.
enum SettingsSection: String, CaseIterable {
  case models, skills, agents, memories, instructions, plugins, mcpServers, hooks, permissions, doctor

  var title: String {
    switch self {
    case .models: String(localized: .settingsModels)
    case .skills: String(localized: .settingsSectionSkills)
    case .agents: String(localized: .settingsSectionAgents)
    case .memories: String(localized: .settingsSectionMemories)
    case .instructions: String(localized: .settingsSectionInstructions)
    case .plugins: String(localized: .settingsSectionPlugins)
    case .mcpServers: String(localized: .settingsSectionMcpServers)
    case .hooks: String(localized: .settingsSectionHooks)
    case .permissions: String(localized: .settingsSectionPermissions)
    case .doctor: String(localized: .settingsSectionDoctor)
    }
  }

  var symbol: String {
    switch self {
    case .models: "cpu"
    case .skills: "graduationcap"
    case .agents: "person.2"
    case .memories: "brain"
    case .instructions: "doc.plaintext"
    case .plugins: "puzzlepiece.extension"
    case .mcpServers: "point.3.connected.trianglepath.dotted"
    case .hooks: "terminal"
    case .permissions: "hand.raised"
    case .doctor: "stethoscope"
    }
  }

  /// The section's content: Models' form, or a pane listing what Claude Code is configured with.
  @MainActor
  func makeContent(services: AppServices, showList: @escaping (DoctorList) -> Void) -> NSViewController {
    switch self {
    case .models:
      let host = NSHostingController(rootView: ModelsPane(services: services))
      // The window sizes the pane, never the other way.
      host.sizingOptions = []
      return host
    case .skills, .agents, .memories, .instructions, .plugins, .mcpServers, .hooks, .permissions:
      return ConfigPane(services: services, section: self)
    case .doctor:
      let doctor = DoctorPane(services: services)
      doctor.onShow = showList
      return doctor
    }
  }
}
