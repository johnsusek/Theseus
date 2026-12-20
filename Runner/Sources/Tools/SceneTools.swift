import AppKit
import UniformTypeIdentifiers

/// Claude's tools on one scene, run here because the runner owns the scene's views: Theseus sees only a remote view it cannot read,
/// draw or send input to. Elements come from SwiftUI's own accessibility objects, walked in process, which needs no grant.
@MainActor
final class SceneTools {
  private var cutSelection: (field: NSTextView, range: NSRange)?
  private static var all: [String: SceneTools] = [:]
  private static var isAccessible = false

  static func tools(for scene: String) throws -> SceneTools {
    guard let tools = all[scene] else { throw RunnerFailure(description: "The tab's view is not on screen in the runner.") }

    return tools
  }

  private weak var window: NSWindow?

  func attach(to window: NSWindow, scene: String) {
    self.window = window
    Self.all[scene] = self
  }

  func detach(from scene: String) {
    if Self.all[scene] === self { Self.all.removeValue(forKey: scene) }

    window = nil
    cutSelection = nil
    refs.removeAll()
    elements.removeAll()
  }

  /// Refs by element, so an element keeps its ref from one read to the next.
  private var refs: [ObjectIdentifier: Int] = [:]
  private var elements: [Int: AnyObject] = [:]
  private var nextRef = 1

  func act(_ action: RunnerAction) async throws -> RunnerAnswer {
    guard let window, let content = window.contentView else { throw RunnerFailure(description: "The tab's view is not on screen in the runner.") }

    // SwiftUI builds its accessibility objects only once an assistive app asks for them, which this stands in for.
    if !Self.isAccessible {
      NSApp.perform(Selector(("accessibilitySetEnhancedUserInterfaceAttribute:")), with: NSNumber(value: true))
      Self.isAccessible = true
    }

    switch action {
    case .read:
      return RunnerAnswer(elements: read(window, content), width: content.bounds.width, height: content.bounds.height)
    case .press(let ref):
      let element = try element(ref)

      if let item = element as? NSMenuItem { return RunnerAnswer(value: try MenuWatch.shared.pick(item)) }

      await MenuWatch.shared.settle { _ = element.accessibilityPerformPress?() }
      return RunnerAnswer(value: Self.text(Self.read(element, "accessibilityValue", "AXValue")))
    case .setValue(let ref, let value):
      return RunnerAnswer(value: try await set(try element(ref), ref: ref, to: value, in: window))
    case .click(let x, let y, let clicks, let isRight, let modifiers):
      let location = try point(x, y, in: content)
      let flags = NSEvent.ModifierFlags(rawValue: modifiers)

      let events = (1...clicks).flatMap { count in
        [Self.mouse(isRight ? .rightMouseDown : .leftMouseDown, at: location, in: window, clicks: count, modifiers: flags), Self.mouse(isRight ? .rightMouseUp : .leftMouseUp, at: location, in: window, clicks: count, modifiers: flags)]
      }

      await MenuWatch.shared.settle { Self.deliver(events.compactMap(\.self)) }
      return RunnerAnswer()
    case .drag(let fromX, let fromY, let toX, let toY):
      let from = try point(fromX, fromY, in: content)
      let to = try point(toX, toY, in: content)
      let steps = (1...12).map { step in
        let progress = Double(step) / 12

        return Self.mouse(.leftMouseDragged, at: NSPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress), in: window)
      }
      let events = [Self.mouse(.leftMouseDown, at: from, in: window)] + steps + [Self.mouse(.leftMouseUp, at: to, in: window)]

      await MenuWatch.shared.settle { Self.deliver(events.compactMap(\.self)) }
      return RunnerAnswer()
    case .keys(let keys):
      for key in keys {
        var failure: (any Error)?

        await MenuWatch.shared.settle {
          do {
            try self.press(key, in: MenuWatch.shared.frontWindow(over: window))
          } catch {
            failure = error
          }
        }

        if let failure { throw failure }
      }

      return RunnerAnswer()
    case .scroll(let x, let y, let deltaX, let deltaY):
      return RunnerAnswer(value: scroll(at: try point(x, y, in: content), by: deltaX, deltaY, in: content) ? "moved" : nil)
    case .scrollArea(let ref, let deltaX, let deltaY):
      guard let scrollView = try element(ref) as? NSScrollView else { return RunnerAnswer() }

      return RunnerAnswer(value: scroll(scrollView, by: deltaX, deltaY) ? "moved" : nil)
    case .picture:
      return try picture(content)
    case .copySelection(let cut):
      cutSelection = nil
      guard let field = MenuWatch.shared.frontWindow(over: window).firstResponder as? NSTextView else { return RunnerAnswer() }

      guard !(field.delegate is NSSecureTextField) else { return RunnerAnswer() }

      let action = cut ? #selector(NSText.cut(_:)) : #selector(NSText.copy(_:))
      guard field.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")) else { return RunnerAnswer() }

      let range = field.selectedRange()
      let text = Self.plainText(of: field, in: range)

      guard !text.isEmpty, text.utf8.count <= RunnerContents.clipboardLimit else { return RunnerAnswer() }

      if cut { cutSelection = (field, range) }

      return RunnerAnswer(value: text)
    case .deleteSelection(let text):
      let selection = cutSelection
      cutSelection = nil

      guard let selection, let field = MenuWatch.shared.frontWindow(over: window).firstResponder as? NSTextView,
            field === selection.field, field.isEditable, let storage = field.textStorage, field.selectedRange() == selection.range,
            Self.plainText(of: field, in: selection.range) == text,
            field.shouldChangeText(in: selection.range, replacementString: "") else { return RunnerAnswer() }

      storage.replaceCharacters(in: selection.range, with: "")
      field.didChangeText()
      return RunnerAnswer(value: "deleted")
    case .insert(let text):
      guard !text.isEmpty, text.utf8.count <= RunnerContents.clipboardLimit,
            let field = MenuWatch.shared.frontWindow(over: window).firstResponder as? NSTextView, field.isEditable,
            !(field.delegate is NSSecureTextField), let storage = field.textStorage,
            field.shouldChangeText(in: field.selectedRange(), replacementString: text) else { return RunnerAnswer() }

      storage.replaceCharacters(in: field.selectedRange(), with: text)
      field.didChangeText()
      return RunnerAnswer(value: "inserted")
    }
  }

  /// The selected text as the clipboard gets it: an attachment whose contents are plain text, such as a checkbox standing for
  /// `- [ ] `, copies as that text, and any other attachment copies as nothing.
  private static func plainText(of field: NSTextView, in range: NSRange) -> String {
    var text = ""

    field.attributedString().enumerateAttribute(.attachment, in: range) { value, run, _ in
      guard let attachment = value as? NSTextAttachment else {
        text += (field.string as NSString).substring(with: run)
        return
      }

      guard attachment.fileType.flatMap(UTType.init)?.conforms(to: .plainText) == true, let contents = attachment.contents else { return }

      text += String(decoding: contents, as: UTF8.self)
    }

    return text
  }

  // MARK: Reading

  /// Every element of the scene in reading order: its view, then a sheet or popover open over it, then the items of an open menu.
  private func read(_ window: NSWindow, _ content: NSView) -> [RunnerElement] {
    var found: [RunnerElement] = []
    var kept: [Int: AnyObject] = [:]

    func add(_ element: AnyObject, depth: Int, isFloating: Bool, label: String? = nil, role: String? = nil) {
      let key = ObjectIdentifier(element)
      let ref = refs[key] ?? nextRef

      if ref == nextRef { nextRef += 1 }

      refs[key] = ref
      kept[ref] = element

      let screen = (element as? NSScrollView).map { scroll in
        window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
      } ?? Self.screenFrame(of: element)
      let frame = isFloating ? .zero : frame(of: screen, in: window, content)

      found.append(RunnerElement(
        ref: ref, depth: depth, role: role ?? Self.role(of: element).replacingOccurrences(of: "AX", with: ""),
        label: label ?? [("accessibilityLabel", "AXDescription"), ("accessibilityTitle", "AXTitle"), ("accessibilityPlaceholderValue", "AXPlaceholderValue")].lazy.map { Self.text(Self.read(element, $0.0, $0.1)) }.first { !$0.isEmpty } ?? "",
        value: Self.text(Self.read(element, "accessibilityValue", "AXValue")), x: frame.minX, y: frame.minY, width: frame.width, height: frame.height,
        isEnabled: element.isAccessibilityEnabled?() ?? true, isFocused: element.isAccessibilityFocused?() ?? false, isFloating: isFloating
      ))
    }

    let floating = MenuWatch.shared.attached(to: window)

    func walk(_ element: AnyObject, depth: Int, isFloating: Bool) {
      // A sheet is also a child of the window it covers; it is read with the other floating windows.
      if !isFloating, let shown = element as? NSWindow, floating.contains(shown) { return }

      add(element, depth: depth, isFloating: isFloating)
      // A stepper's arrows report themselves disabled; the stepper itself takes a value.
      guard Self.role(of: element) != NSAccessibility.Role.incrementor.rawValue else { return }

      let children = (element.accessibilityChildren?() as? [AnyObject]).flatMap { $0.isEmpty ? nil : $0 } ?? Self.attribute(element, "AXChildren") as? [AnyObject] ?? []

      for child in children { walk(child, depth: depth + 1, isFloating: isFloating) }
    }

    // The scene window's own element is left out; what it holds starts the tree.
    for child in window.accessibilityChildren() ?? [] { walk(child as AnyObject, depth: 0, isFloating: false) }

    for shown in floating { walk(shown, depth: 0, isFloating: true) }

    for item in MenuWatch.shared.items { add(item, depth: 0, isFloating: true, label: item.title, role: "MenuItem") }

    elements = kept
    refs = refs.filter { kept[$0.value] != nil }
    return found
  }

  private func element(_ ref: Int) throws -> AnyObject {
    guard let element = elements[ref] else { throw RunnerFailure(description: "No element has ref \(ref); read the tab again.") }

    return element
  }

  /// A screen rectangle in the scene's points from its top left corner.
  private func frame(of screen: CGRect, in window: NSWindow, _ content: NSView) -> CGRect {
    let local = content.convert(window.convertFromScreen(screen), from: nil)

    return content.isFlipped ? local : CGRect(x: local.minX, y: content.bounds.height - local.maxY, width: local.width, height: local.height)
  }

  /// Reads an accessibility property that returns an object. SwiftUI's objects keep no formal conformance, and some answer with a
  /// type other than the one the property declares, so each is read untyped.
  private static func get(_ element: AnyObject, _ name: String) -> Any? {
    let selector = Selector(name)
    guard element.responds(to: selector) else { return nil }

    return element.perform(selector)?.takeUnretainedValue()
  }

  /// Reads an attribute through AppKit's older API, which is all that some of its own elements, such as a List's rows, answer.
  /// SwiftUI's elements answer only the properties.
  private static func attribute(_ element: AnyObject, _ name: String) -> Any? {
    let selector = Selector(("accessibilityAttributeValue:"))
    guard element.responds(to: selector) else { return nil }

    return element.perform(selector, with: name)?.takeUnretainedValue()
  }

  /// A property, or the attribute when the property is empty.
  private static func read(_ element: AnyObject, _ property: String, _ attributeName: String) -> Any? {
    let value = get(element, property)

    return text(value).isEmpty ? attribute(element, attributeName) ?? value : value
  }

  private static func role(of element: AnyObject) -> String { text(read(element, "accessibilityRole", "AXRole")) }

  private static func screenFrame(of element: AnyObject) -> CGRect {
    let frame = element.accessibilityFrame?() ?? .zero
    guard frame == .zero, let position = attribute(element, "AXPosition") as? NSValue, let size = attribute(element, "AXSize") as? NSValue else { return frame }

    return CGRect(origin: position.pointValue, size: size.sizeValue)
  }

  private static func text(_ value: Any?) -> String {
    switch value {
    case let text as String: text
    case let number as NSNumber: number.stringValue
    case let text as NSAttributedString: text.string
    default: ""
    }
  }

  // MARK: Acting

  /// Sets a value as an assistive app would: true or false presses a switch or checkbox that differs, a number moves a slider, text
  /// replaces what a field holds as typing would, and a title picks from a pop-up button's menu.
  private func set(_ element: AnyObject, ref: Int, to value: String, in window: NSWindow) async throws -> String {
    guard element.isAccessibilityEnabled?() ?? true else { throw RunnerFailure(description: "ref \(ref) is disabled.") }

    let role = Self.role(of: element)
    let held = { Self.text(Self.read(element, "accessibilityValue", "AXValue")) }

    switch role {
    case NSAccessibility.Role.checkBox.rawValue, NSAccessibility.Role.radioButton.rawValue:
      guard let wanted = ["true": true, "false": false, "1": true, "0": false, "on": true, "off": false][value.lowercased()] else { throw RunnerFailure(description: "ref \(ref) takes true or false.") }

      // A press flips it the way a click does, so the view's own action runs. SwiftUI's switches answer false to a press that worked,
      // and show the change a moment later.
      if (held() == "1") != wanted {
        _ = element.accessibilityPerformPress?()
        guard try await Self.until({ (held() == "1") == wanted }) else { throw RunnerFailure(description: "ref \(ref) could not be pressed.") }
      }
    case NSAccessibility.Role.slider.rawValue:
      guard let number = Double(value) else { throw RunnerFailure(description: "ref \(ref) takes a number.") }

      element.setAccessibilityValue?(NSNumber(value: number))
    case NSAccessibility.Role.incrementor.rawValue:
      guard let number = Double(value) else { throw RunnerFailure(description: "ref \(ref) takes a number.") }

      // A stepper takes no value, only steps, each of which its view must see before the next. The steps stop well inside the host's
      // 10 second wait for a reply, which it would take for a crash.
      let deadline = ContinuousClock.now + .seconds(5)

      for _ in 0..<500 {
        guard let current = Double(held()), current != number else { break }
        guard ContinuousClock.now < deadline else { throw RunnerFailure(description: "ref \(ref) stopped at \(held()) after 5 seconds of steps; set it again to go on.") }

        _ = current < number ? element.accessibilityPerformIncrement?() : element.accessibilityPerformDecrement?()
        guard try await Self.until({ Double(held()) != current }) else { throw RunnerFailure(description: "ref \(ref) stopped at \(held()).") }
      }
    case NSAccessibility.Role.textField.rawValue, NSAccessibility.Role.textArea.rawValue, NSAccessibility.Role.comboBox.rawValue:
      element.setAccessibilityFocused?(true)
      guard let editor = MenuWatch.shared.frontWindow(over: window).firstResponder as? NSTextView else { throw RunnerFailure(description: "ref \(ref) could not take the keyboard.") }

      editor.selectAll(nil)
      editor.insertText(value, replacementRange: editor.selectedRange())
    case NSAccessibility.Role.popUpButton.rawValue, NSAccessibility.Role.menuButton.rawValue:
      let before = held()

      try await MenuWatch.shared.choose(value, ref: ref) { _ = element.accessibilityPerformPress?() }
      // The item's action runs on the next turn, and the view shows it after that; picking the item already shown changes nothing.
      _ = try await Self.until { held() != before }
    default:
      throw RunnerFailure(description: "ref \(ref) is a \(role.replacingOccurrences(of: "AX", with: "")), which holds no value to set; click it with computer.")
    }

    return held()
  }

  /// Waits up to half a second for `done`, and says whether it came.
  private static func until(_ done: () -> Bool) async throws -> Bool {
    for _ in 0..<50 {
      if done() { return true }

      try await Task.sleep(for: .milliseconds(10))
    }

    return done()
  }

  /// A scene point as a point in its window, or the failure that says it is outside the scene.
  private func point(_ x: Double, _ y: Double, in content: NSView) throws -> NSPoint {
    let size = content.bounds.size
    guard x >= 0, y >= 0, x < size.width, y < size.height else { throw RunnerFailure(description: "(\(Int(x)), \(Int(y))) is outside the tab's \(Int(size.width)) x \(Int(size.height)) points.") }

    return content.convert(NSPoint(x: x, y: content.isFlipped ? y : size.height - y), to: nil)
  }

  /// A mouse event at a point of the scene's window.
  private static func mouse(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
    let isUp = [.leftMouseUp, .rightMouseUp].contains(type)

    return NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: isUp ? 0 : 1)
  }

  /// Hands mouse events to their windows. The app drops events it dispatches itself to a scene's window, so each goes to its window
  /// directly; those after a press wait in the queue first, where a control that tracks the mouse from its press reads them.
  private static func deliver(_ events: [NSEvent]) {
    var waiting = events

    while !waiting.isEmpty {
      let event = waiting.removeFirst()

      for later in waiting { NSApp.postEvent(later, atStart: false) }

      event.window?.sendEvent(event)
      waiting = []

      // What the press left in the queue nobody tracked, so it goes to its window in turn.
      while let left = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown, .rightMouseDown, .rightMouseUp], until: .distantPast, inMode: .default, dequeue: true) { waiting.append(left) }
    }
  }

  private static let editing: [String: Selector] = ["a": #selector(NSText.selectAll(_:)), "z": Selector(("undo:")), "Z": Selector(("redo:"))]

  /// Presses a key at what the window has focused. The runner has no main menu, so a command key that edits text is sent as the
  /// command it stands for.
  private func press(_ key: RunnerKey, in window: NSWindow) throws {
    let modifiers = NSEvent.ModifierFlags(rawValue: key.modifiers)

    if modifiers.contains(.command), ["c", "x", "v"].contains(key.characters.lowercased()) {
      throw RunnerFailure(description: "Clipboard shortcuts require the host clipboard.")
    }

    if modifiers.contains(.command), let command = Self.editing[modifiers.contains(.shift) ? key.characters.uppercased() : key.characters] {
      guard window.firstResponder?.tryToPerform(command, with: nil) == true else { throw RunnerFailure(description: "Nothing focused takes \(NSStringFromSelector(command)).") }

      return
    }

    // An open menu tracks the keyboard itself and never sees these events, so Escape closes it here.
    if key.code == 53, MenuWatch.shared.cancel() { return }

    for type in [NSEvent.EventType.keyDown, .keyUp] {
      guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code) else {
        throw RunnerFailure(description: "The key press could not be made.")
      }

      window.sendEvent(event)
    }
  }

  /// Moves the innermost scroll view under the point that can still go that way. A wheel event made here names no device, and a
  /// scroll view drops it, so the clip view is moved instead.
  private func scroll(at location: NSPoint, by deltaX: Double, _ deltaY: Double, in content: NSView) -> Bool {
    var view = content.hitTest(content.superview?.convert(location, from: nil) ?? location)

    while let scrollView = view?.enclosingScrollView {
      if scroll(scrollView, by: deltaX, deltaY) { return true }

      view = scrollView
    }

    return false
  }

  private func scroll(_ scrollView: NSScrollView, by deltaX: Double, _ deltaY: Double) -> Bool {
    let clip = scrollView.contentView
    let moved = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: deltaX, dy: clip.isFlipped ? deltaY : -deltaY))
    guard moved.origin != clip.bounds.origin else { return false }

    clip.scroll(to: moved.origin)
    scrollView.reflectScrolledClipView(clip)
    return true
  }

  private func picture(_ content: NSView) throws -> RunnerAnswer {
    guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { throw RunnerFailure(description: "The tab's view has no size to draw.") }

    content.cacheDisplay(in: content.bounds, to: bitmap)

    // A view with no background of its own draws over the Viewer's, which a cached drawing leaves transparent.
    let pixels = NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
    guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide, pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: canvas) else { throw RunnerFailure(description: "The tab's picture could not be drawn.") }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    content.effectiveAppearance.performAsCurrentDrawingAppearance {
      NSColor.windowBackgroundColor.setFill()
      pixels.fill()
    }
    bitmap.draw(in: pixels, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
    NSGraphicsContext.restoreGraphicsState()

    guard let png = canvas.representation(using: .png, properties: [:]) else { throw RunnerFailure(description: "The tab's picture could not be made a PNG.") }

    return RunnerAnswer(png: png, scale: Double(bitmap.pixelsWide) / max(content.bounds.width, 1), width: content.bounds.width, height: content.bounds.height)
  }
}
