import AppKit

/// One accessibility element of an extension's tab, with its frame in the view's own points from the top left corner.
struct TreeElement {
  var ref: Int
  var depth: Int
  var role: String
  var label: String
  var value: String
  var x: Double
  var y: Double
  var width: Double
  var height: Double
  var isEnabled: Bool
  var isFocused: Bool
}

/// Reads an extension tab's accessibility elements for the tools. SwiftUI builds its elements only for an assistive client, so the
/// tree is read through the client API on Theseus's own pid, which needs no permission. An element keeps its ref from one read to the
/// next until the extension loads a new build.
@MainActor
final class ExtensionTree {
  /// An element as a dictionary key.
  private struct ElementKey: Hashable {
    let element: AXUIElement

    static func == (left: ElementKey, right: ElementKey) -> Bool { CFEqual(left.element, right.element) }

    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
  }

  private var refs: [ElementKey: Int] = [:]
  private var elements: [Int: AXUIElement] = [:]
  private var generation = 0
  private let application = AXUIElementCreateApplication(getpid())

  static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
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

  static func role(_ element: AXUIElement) -> String { attribute(element, kAXRoleAttribute) as? String ?? "" }

  private static func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

  /// An element's frame in the client API's coordinates, measured from the top left of the main display.
  private static func frame(_ element: AXUIElement) -> CGRect? {
    var position = CGPoint.zero
    var size = CGSize.zero

    // Both come as boxed geometry values.
    guard let boxedPosition = attribute(element, kAXPositionAttribute), CFGetTypeID(boxedPosition) == AXValueGetTypeID(), let boxedSize = attribute(element, kAXSizeAttribute), CFGetTypeID(boxedSize) == AXValueGetTypeID() else { return nil }

    AXValueGetValue(boxedPosition as! AXValue, .cgPoint, &position)
    AXValueGetValue(boxedSize as! AXValue, .cgSize, &size)
    return CGRect(origin: position, size: size)
  }

  /// A view's rectangle in the client API's coordinates.
  private static func screenRect(of view: NSView) -> CGRect? {
    guard let window = view.window else { return nil }

    let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
    let top = NSScreen.screens.first?.frame.maxY ?? 0

    return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
  }

  /// The element of a window, a sheet or a popover, found by its frame: the smallest window around it, since a popover also lies
  /// inside the window it hangs from.
  private func windowElement(_ window: NSWindow) -> AXUIElement? {
    guard let frame = window.contentView.flatMap(Self.screenRect(of:)) else { return nil }

    let around = (Self.attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { element -> (AXUIElement, CGRect)? in
      guard let found = Self.frame(element), found.insetBy(dx: -2, dy: -2).contains(frame) else { return nil }

      return (element, found)
    }

    return around.min { $0.1.width * $0.1.height < $1.1.width * $1.1.height }?.0
  }

  /// Finds the element of the tab's view: from its window down, only through elements whose frame holds the view's middle.
  private func pageElement(_ view: ExtensionPageView, in root: AXUIElement, middle: CGPoint) -> AXUIElement? {
    if Self.attribute(root, kAXIdentifierAttribute) as? String == view.accessibilityIdentifier() { return root }

    for child in Self.children(root) where Self.frame(child).map({ $0.contains(middle) }) ?? true {
      if let found = pageElement(view, in: child, middle: middle) { return found }
    }

    return nil
  }

  /// Every element of the tab in reading order, then those of its window's sheets and popovers and of an open menu, which reach past
  /// the tab's edges.
  func read(_ view: ExtensionPageView, generation: Int) -> [TreeElement] {
    if generation != self.generation {
      self.generation = generation
      refs = [:]
      elements = [:]
    }

    guard let window = view.window, let holder = Self.screenRect(of: view.holder), let main = windowElement(window),
          let page = pageElement(view, in: main, middle: CGPoint(x: holder.midX, y: holder.midY)) else { return [] }

    // A fixed size shows scaled down, and the tools speak in the view's own points.
    let scale = view.holder.bounds.width / max(view.holder.frame.width, 1)
    var found: [TreeElement] = []

    func walk(_ element: AXUIElement, depth: Int) {
      let key = ElementKey(element: element)
      let ref = refs[key] ?? refs.count + 1
      let frame = Self.frame(element) ?? .zero
      let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute].lazy.map { Self.text(Self.attribute(element, $0)) }.first { !$0.isEmpty } ?? ""

      refs[key] = ref
      elements[ref] = element
      found.append(TreeElement(
        ref: ref, depth: depth, role: Self.role(element).replacingOccurrences(of: "AX", with: ""), label: label, value: Self.text(Self.attribute(element, kAXValueAttribute)),
        x: (frame.minX - holder.minX) * scale, y: (frame.minY - holder.minY) * scale, width: frame.width * scale, height: frame.height * scale,
        isEnabled: Self.attribute(element, kAXEnabledAttribute) as? Bool ?? true, isFocused: Self.attribute(element, kAXFocusedAttribute) as? Bool ?? false
      ))

      for child in Self.children(element) { walk(child, depth: depth + 1) }
    }

    // The page's own element is left out; what it holds starts the tree.
    for child in Self.children(page) { walk(child, depth: 0) }

    for sheet in Self.children(main) where Self.role(sheet) == kAXSheetRole { walk(sheet, depth: 0) }

    for popover in window.childWindows ?? [] where popover.isVisible {
      if let element = windowElement(popover), !CFEqual(element, main) { walk(element, depth: 0) }
    }

    // An open menu is no window; it hangs from the app itself.
    for menu in Self.children(application) where Self.role(menu) == kAXMenuRole { walk(menu, depth: 0) }

    return found
  }

  /// The element a ref names, from the last read.
  func element(_ ref: Int) -> AXUIElement? { elements[ref] }
}
