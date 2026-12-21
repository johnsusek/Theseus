import Foundation

/// The host's side of `ContextRequest.member`; the kit framework declares the same two in its TheseusContext.swift.
extension ContextRequest {
  package var name: String { member.name }

  /// Theseus refuses the request unless it granted this capability.
  package var capability: ArtifactCapability? { member.capability }
}
