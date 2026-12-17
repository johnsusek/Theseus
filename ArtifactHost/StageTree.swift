import AppKit
import ArtifactWire

/// The view's accessibility elements, for the tools that read the tab and act on what they read. SwiftUI builds its elements only for
/// an assistive client, so the helper reads its own window through the client API, which needs no permission for one's own process.
extension Stage {
  /// An element as a dictionary key.
  struct ElementKey: Hashable {
    let element: AXUIElement

    static func == (left: ElementKey, right: ElementKey) -> Bool { CFEqual(left.element, right.element) }

    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
  }

  func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?

    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
  }

  static func text(_ value: CFTypeRef?) -> String {
    switch value {
    case let text as String: text
    case let number as NSNumber: number.stringValue
    case let text as NSAttributedString: text.string
    default: ""
    }
  }

  /// Every element under the helper window in reading order. An element keeps its ref from one tree to the next.
  func readTree() -> [TreeElement] {
    let application = AXUIElementCreateApplication(getpid())
    let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    // Quartz, like the client API, measures from the top left of the main display.
    let top = (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY
    var found: [TreeElement] = []

    func walk(_ element: AXUIElement, depth: Int) {
      let key = ElementKey(element: element)
      let ref = refs[key] ?? refs.count + 1
      var position = CGPoint.zero
      var size = CGSize.zero

      refs[key] = ref
      elements[ref] = element

      // Both come as boxed geometry values.
      if let boxed = attribute(element, kAXPositionAttribute), CFGetTypeID(boxed) == AXValueGetTypeID() { AXValueGetValue(boxed as! AXValue, .cgPoint, &position) }

      if let boxed = attribute(element, kAXSizeAttribute), CFGetTypeID(boxed) == AXValueGetTypeID() { AXValueGetValue(boxed as! AXValue, .cgSize, &size) }

      let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute].lazy.map { Self.text(self.attribute(element, $0)) }.first { !$0.isEmpty } ?? ""

      found.append(TreeElement(
        ref: ref, depth: depth, role: (attribute(element, kAXRoleAttribute) as? String ?? "").replacingOccurrences(of: "AX", with: ""), label: label,
        value: Self.text(attribute(element, kAXValueAttribute)), x: position.x - window.frame.minX, y: position.y - top, width: size.width, height: size.height,
        isEnabled: attribute(element, kAXEnabledAttribute) as? Bool ?? true, isFocused: attribute(element, kAXFocusedAttribute) as? Bool ?? false
      ))

      for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth: depth + 1) }
    }

    for candidate in windows {
      // The window's own element is left out; what it holds starts the tree.
      for child in attribute(candidate, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth: 0) }
    }

    // An open menu is no window; it hangs from the app itself.
    for menu in attribute(application, kAXChildrenAttribute) as? [AXUIElement] ?? [] where attribute(menu, kAXRoleAttribute) as? String == kAXMenuRole { walk(menu, depth: 0) }

    return found
  }

  /// Presses an element as an assistive app would, such as an item of an open menu, which no posted click reaches.
  func press(_ ref: Int, request: Int) {
    guard let element = elements[ref] else { return send(.valueSet(request: request, value: "", failure: "No element has ref \(ref); read the tab again.")) }

    let failure = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success ? nil : "ref \(ref) could not be pressed."

    send(.valueSet(request: request, value: Self.text(attribute(element, kAXValueAttribute)), failure: failure))
  }

  /// Sets an element's value as an assistive app would: true or false presses a switch or checkbox that differs, a number moves a
  /// slider, and text replaces what a field holds, typed in so the view hears of it.
  func setValue(_ value: String, of ref: Int, request: Int) {
    guard let element = elements[ref] else { return send(.valueSet(request: request, value: "", failure: "No element has ref \(ref); read the tab again.")) }

    func answer(_ failure: String? = nil) { send(.valueSet(request: request, value: Self.text(attribute(element, kAXValueAttribute)), failure: failure)) }

    guard attribute(element, kAXEnabledAttribute) as? Bool ?? true else { return answer("ref \(ref) is disabled.") }

    let role = attribute(element, kAXRoleAttribute) as? String ?? ""

    switch role {
    case kAXCheckBoxRole, kAXRadioButtonRole:
      guard let wanted = ["true": true, "false": false, "1": true, "0": false, "on": true, "off": false][value.lowercased()] else { return answer("ref \(ref) takes true or false.") }

      // A press flips it the way a click does, so the view's own action runs.
      if (Self.text(attribute(element, kAXValueAttribute)) == "1") != wanted, AXUIElementPerformAction(element, kAXPressAction as CFString) != .success { return answer("ref \(ref) could not be pressed.") }
    case kAXSliderRole, kAXIncrementorRole:
      guard let number = Double(value) else { return answer("ref \(ref) takes a number.") }
      guard AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, NSNumber(value: number)) == .success else { return answer("ref \(ref) did not take the value.") }
    case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
      guard AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, let editor = window.firstResponder as? NSTextView else { return answer("ref \(ref) could not take the keyboard.") }

      editor.selectAll(nil)
      editor.insertText(value, replacementRange: editor.selectedRange())
    case kAXPopUpButtonRole, kAXMenuButtonRole:
      // The menu tracking observer picks the item once the menu opens, and answers then.
      menuPick = MenuPick(title: value, request: request, ref: ref, element: element)
      guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
        menuPick = nil
        return answer("ref \(ref) could not be pressed.")
      }

      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
        guard let self, menuPick?.request == request else { return }

        menuPick = nil
        answer("ref \(ref) opened no menu.")
      }
      return
    default:
      return answer("ref \(ref) is a \(role.replacingOccurrences(of: "AX", with: "")), which holds no value to set; click it with computer.")
    }

    answer()
  }
}
