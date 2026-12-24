import ClaudeEngine

/// One element of a tree a mod's hooks drew, as the CLI sends it in a `ui_render` reply.
public struct ModNode: Sendable, Hashable {
  /// A child of a node: a run of text or another node.
  public enum Child: Sendable, Hashable {
    case text(String)
    case node(ModNode)
  }

  /// What `ui_press`, `ui_input` and `ui_select` send back. The handle changes with every render.
  public struct Press: Sendable, Hashable {
    public var plugin: String
    public var handle: JSONValue
  }

  /// The element type, such as `Box` or `Text`.
  public var type: String
  public var props: [String: JSONValue]
  public var children: [Child]
  /// What to send back when the node is pressed, typed in or selected; nil for a node that takes no input.
  public var press: Press?

  /// Makes a node from its parts.
  public init(type: String, props: [String: JSONValue] = [:], children: [Child] = [], press: Press? = nil) {
    self.type = type
    self.props = props
    self.children = children
    self.press = press
  }

  /// Nil for anything that is not an object with a `type`.
  public init?(_ json: JSONValue) {
    guard let type = json["type"]?.string else { return nil }

    self.type = type
    props = json["props"]?.object ?? [:]
    children = (json["children"]?.array ?? []).compactMap { child in
      if let text = child.string { return .text(text) }

      // Ink draws numbers in children as text.
      if let number = child.number { return .text(child.int.map(String.init) ?? String(number)) }

      return ModNode(child).map(Child.node)
    }
    press = json["press"].flatMap { press in
      guard let plugin = press["plugin"]?.string, let handle = press["handle"] else { return nil }

      return Press(plugin: plugin, handle: handle)
    }
  }

  /// The `key` prop, which names a node across renders.
  public var key: String? { props["key"]?.string }

  /// The value of the prop named `prop`.
  public subscript(prop: String) -> JSONValue? { props[prop] }

  /// The text of the string children and of nested text elements, in order.
  public var text: String {
    children.map { child in
      switch child {
      case .text(let text): text
      case .node(let node): node.text
      }
    }.joined()
  }

  /// The first node in the tree, this one included, whose `key` is `key`.
  public func first(key: String) -> ModNode? {
    if self.key == key { return self }

    for case .node(let node) in children {
      if let found = node.first(key: key) { return found }
    }

    return nil
  }
}
