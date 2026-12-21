import ClaudeWorkspace

extension LiveSession {
  /// The model first, since a model change can reset the effort.
  public func apply(_ code: Shortcode) async throws {
    try await setModel(code.model)

    if let effort = code.effort { try await setEffort(effort) }
  }
}
