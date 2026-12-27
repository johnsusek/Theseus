/// The host's side of `ContextRequest.member`; the kit framework declares the same two in its TheseusContext.swift.
extension ContextRequest {
  package var name: String { member.name }

  /// Theseus refuses the request unless it granted this capability.
  package var capability: AppletCapability? { member.capability }

  /// Whether the request acts for the user, so Theseus takes it only right after a click or keystroke in the applet.
  package var needsInput: Bool {
    switch self {
    case .copy, .insertIntoPrompt, .open, .openTab, .pickFiles, .sendToClaude: true
    case .ask: false
    }
  }
}
