import ClaudeEngine

extension InitializeInfo.Model {
  /// The model id the entry resolves to, or its `value` when it reports none.
  public var resolvedID: String { resolvedModel ?? value }
}

extension Collection where Element == InitializeInfo.Model {
  /// The aliases that follow their family's latest version, such as `opus`.
  public var current: [Element] { filter { $0.value != "default" && $0.resolvedID != $0.value } }

  /// The versions picked by their own id, such as `claude-opus-4-8`.
  public var older: [Element] { filter { $0.value != "default" && $0.resolvedID == $0.value } }

  /// The entry whose `value` is `value`.
  public func model(value: String?) -> Element? { first { $0.value == value } }

  /// Finds a reported id in catalog order, including the default entry.
  public func model(matching id: String) -> Element? { first { $0.value == id || $0.resolvedModel == id } }

  /// Resolves a transcript's model id, preferring an exact value over an alias.
  public func model(restoring id: String) -> Element? { model(value: id) ?? alias(resolving: id) }

  /// The first entry other than the default that resolves to `id`.
  public func alias(resolving id: String?) -> Element? { first { $0.value != "default" && $0.resolvedModel == id } }

  /// Finds the menu entry for a pick, including an exact version if the default resolves to it.
  public func shown(for model: Element) -> Element? {
    guard model.value == "default" else { return model }

    return first { $0.value != "default" && $0.resolvedID == model.resolvedModel }
  }

  /// Uses the saved pick when it resolves to the applied id, else the first entry that resolves to it.
  public func model(applied id: String?, preferredValue: String?) -> Element? {
    let matches = filter { $0.resolvedID == id }
    return matches.model(value: preferredValue) ?? matches.first
  }
}
