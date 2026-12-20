import ApplicationServices

struct Failure: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

/// Reads and acts on one accessibility element.
struct Element {
  let ref: AXUIElement

  func attribute(_ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success else { return nil }

    return value
  }

  func string(_ name: String) -> String? {
    guard let value = attribute(name) else { return nil }

    if let text = value as? String { return text.isEmpty ? nil : text }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
  }

  var role: String { string(kAXRoleAttribute) ?? "?" }

  var children: [Element] { (attribute(kAXChildrenAttribute) as? [AXUIElement] ?? []).map(Element.init) }

  var actions: [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(ref, &names) == .success, let names = names as? [String] else { return [] }

    return names
  }

  /// The element's frame in global points, top-left origin.
  var frame: CGRect? {
    guard let position = attribute(kAXPositionAttribute), let size = attribute(kAXSizeAttribute) else { return nil }

    var origin = CGPoint.zero
    var extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &origin)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    return CGRect(origin: origin, size: extent)
  }

  func perform(_ action: String) throws {
    let result = AXUIElementPerformAction(ref, action as CFString)
    guard result == .success else { throw Failure("\(action) failed (\(result.rawValue)); the element offers: \(actions.joined(separator: ", "))") }
  }

  func set(_ name: String, to value: AnyObject) throws {
    let result = AXUIElementSetAttributeValue(ref, name as CFString, value)
    guard result == .success else { throw Failure("setting \(name) failed (\(result.rawValue))") }
  }

  /// Title, description or identifier; for an unnamed row, cell or group, the first text a few levels down, which is where list rows keep it.
  var label: String? {
    if let own = string(kAXTitleAttribute) ?? string(kAXDescriptionAttribute) ?? string(kAXIdentifierAttribute) { return own }
    guard [kAXRowRole, kAXCellRole, kAXGroupRole].contains(role) else { return nil }

    var level = children

    for _ in 0..<3 {
      if let text = level.first(where: { $0.role == kAXStaticTextRole })?.string(kAXValueAttribute) { return text }

      level = level.flatMap(\.children)
    }

    return nil
  }

  /// One line: role, label, a shortened value, the frame and the actions.
  var summary: String {
    var parts = [role.replacingOccurrences(of: "AX", with: "")]

    if let label { parts.append("\"\(label)\"") }
    if let value = string(kAXValueAttribute) { parts.append("value=\"\(value.count > 80 ? String(value.prefix(80)) + "..." : value)\"") }
    if let frame { parts.append("@\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))") }

    let names = actions.filter { $0 != kAXShowMenuAction && $0 != "AXScrollToVisible" }
    if !names.isEmpty { parts.append("[" + names.map { $0.replacingOccurrences(of: "AX", with: "") }.joined(separator: " ") + "]") }

    return parts.joined(separator: " ")
  }
}
