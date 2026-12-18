import AppKit
import ClaudeEngine
import TheseusCore
import TheseusUI

/// What the browser tools do on an extension's tab, so Claude drives it with the tools it uses on web pages. Elements come from the
/// tab's accessibility tree, pictures from drawing its view, a click by ref presses the element, and coordinates post real events to
/// the window. Coordinates are the view's points from its top left corner, which are a screenshot's pixels unless its reply says it was
/// scaled.
extension ExtensionPage {
  private typealias Listed = (element: TreeElement, isOffscreen: Bool)

  private static let interactive: Set = ["Button", "PopUpButton", "MenuButton", "CheckBox", "RadioButton", "Slider", "TextField", "TextArea", "ComboBox", "Incrementor", "Link", "DisclosureTriangle", "ColorWell", "MenuItem"]

  /// Runs one tool, first waiting for a build an edit just started. When that build failed the tool still runs on the build before,
  /// and its reply starts with the compiler's errors.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    let errors = try await loaded.settle()
    var result = try await perform(tool, input)

    if !errors.isEmpty { result.text = "The newest build failed, so the tab still runs the build before it:\n\(LoadedExtension.text(errors))\n\n\(result.text)" }

    return result
  }

  private var heading: String { "\(instance?.main.name ?? loaded.id)  \(address.url.absoluteString)" }

  private func perform(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    switch tool {
    case .readPage:
      let limit = input["max_chars"]?.int ?? 50000
      let text = try treeText(interactiveOnly: input["filter"]?.string == "interactive", depth: input["depth"]?.int, under: try input["ref_id"].map { try LivePage.ref($0) })

      return HostToolResult("\(heading)\n\(text.prefix(limit))\(text.count > limit ? "\n(cut at \(limit) characters; read a part with ref_id or raise max_chars)" : "")")
    case .find:
      guard let query = input["query"]?.string else { throw ToolFailure("query is required.") }

      let matches = listed().filter { [$0.element.label, $0.element.value].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }.prefix(20)
      guard !matches.isEmpty else { return "Nothing is named \"\(query)\"." }

      return HostToolResult(matches.map { Self.line($0, indent: 0) }.joined(separator: "\n"))
    case .getPageText:
      let limit = input["max_chars"]?.int ?? 50000
      let text = listed().compactMap { entry -> String? in
        let element = entry.element

        if element.role == "StaticText" { return element.value.isEmpty ? nil : element.value }

        if element.value.isEmpty { return element.label.isEmpty ? nil : element.label }

        // An unlabeled control (a Slider beside its own Text) still says what kind of value it holds.
        return "\(element.label.isEmpty ? element.role : element.label): \(element.value)"
      }.joined(separator: "\n")

      return HostToolResult("\(heading)\n\(text.prefix(limit))\(text.count > limit ? "\n(cut at \(limit) characters)" : "")")
    case .formInput:
      let ref = try LivePage.ref(input["ref"])
      guard let value = input["value"] else { throw ToolFailure("form_input needs a value.") }

      return HostToolResult(try await acting { try await self.setValue(value.formText, of: ref) })
    case .computer:
      return try await computer(input)
    case .resizeWindow:
      return HostToolResult(try resize(input))
    case .readConsoleMessages:
      return HostToolResult(try consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case .navigate:
      throw ToolFailure("An extension's tab has no address to load. load_extension opens an extension's tab, and tabs_create opens a web tab.")
    case .javascriptTool, .readNetworkRequests, .fileUpload:
      throw ToolFailure("\(tool.rawValue) works on web pages; this tab runs an extension, which has no page script, requests or file inputs.")
    default:
      throw ToolFailure("\(tool.rawValue) does not act on a tab.")
    }
  }

  // MARK: Reading

  private func elements() -> [TreeElement] { tree.read(view, generation: shownGeneration) }

  /// The elements worth a line: scroll bars and a slider's parts are left out, and what a scroll area clips counts as off screen.
  /// An open menu, popover or sheet may reach past the tab's edges, so only scroll areas clip.
  private func listed() -> [Listed] {
    var kept: [Listed] = []
    var skipped: Int?
    var clips: [(depth: Int, area: CGRect)] = []

    for element in elements() {
      if let depth = skipped {
        if element.depth > depth { continue }

        skipped = nil
      }

      clips.removeAll { $0.depth >= element.depth }

      if ["ScrollBar", "ValueIndicator"].contains(element.role) {
        skipped = element.depth
        continue
      }

      let frame = CGRect(x: element.x, y: element.y, width: element.width, height: element.height)
      let clip = clips.last?.area ?? .infinite

      kept.append((element, frame.isEmpty || !clip.intersects(frame)))

      if element.role == "ScrollArea" { clips.append((element.depth, frame.intersection(clip))) }
    }

    return kept
  }

  private static func line(_ entry: Listed, indent: Int) -> String {
    let element = entry.element
    let name = element.role == "StaticText" ? element.value : element.label
    var text = String(repeating: "  ", count: indent) + "[ref=\(element.ref)] \(element.role)"

    if !name.isEmpty { text += " \"\(name)\"" }

    if element.role != "StaticText", !element.value.isEmpty { text += " value \"\(element.value)\"" }

    if !element.isEnabled { text += " (disabled)" }

    if element.isFocused { text += " (focused)" }

    if entry.isOffscreen { text += " (offscreen)" }

    return text
  }

  private func treeText(interactiveOnly: Bool, depth: Int?, under ref: Int?) throws -> String {
    var entries = listed()
    var base = 0

    guard !entries.isEmpty || view.hosting == nil else { throw ToolFailure("The tab's elements cannot be read while its view is hidden; tabs_select brings it forward.") }

    if let ref {
      guard let start = entries.firstIndex(where: { $0.element.ref == ref }) else { throw ToolFailure("No element has ref \(ref); read the tab again.") }

      base = entries[start].element.depth
      let end = entries[(start + 1)...].firstIndex { $0.element.depth <= base } ?? entries.count
      entries = Array(entries[start..<end])
    }

    if let depth { entries = entries.filter { $0.element.depth - base <= depth } }

    if interactiveOnly { entries = entries.filter { Self.interactive.contains($0.element.role) } }

    return entries.map { Self.line($0, indent: interactiveOnly ? 0 : $0.element.depth - base) }.joined(separator: "\n")
  }

  /// The view as it is now, or `region` of it in points, as a PNG one pixel per point times `scale`.
  private func picture(of region: CGRect? = nil, scale: Double = 1) throws -> (image: HostToolImage, size: NSSize, scale: Double) {
    guard var picture = view.picture else { throw ToolFailure("The tab has nothing with a size to draw.") }

    if let region {
      guard let whole = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw ToolFailure("The tab could not be drawn.") }

      let pixelsPerPoint = Double(whole.width) / max(picture.size.width, 1)
      let pixels = CGRect(x: region.minX * pixelsPerPoint, y: region.minY * pixelsPerPoint, width: region.width * pixelsPerPoint, height: region.height * pixelsPerPoint)
      guard let cropped = whole.cropping(to: pixels.integral) else { throw ToolFailure("That region is outside the tab.") }

      picture = NSImage(cgImage: cropped, size: region.size)
    }

    let points = picture.size
    let fitted = min(scale, LivePage.widestPicture / max(points.width, 1))

    return (try LivePage.png(picture, at: NSSize(width: (points.width * fitted).rounded(), height: (points.height * fitted).rounded())), points, fitted)
  }

  private func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) throws -> String {
    var lines = loaded.console

    if case .failed(_, let output) = loaded.build.result { lines.append(output) }

    if onlyErrors { lines = lines.filter { $0.range(of: "error|fatal|exception|failed", options: [.regularExpression, .caseInsensitive]) != nil } }

    if let pattern {
      let expression = try Regex(pattern).ignoresCase()

      lines = lines.filter { $0.contains(expression) }
    }

    guard !lines.isEmpty else { return onlyErrors ? "No errors in what the extension logged." : "The extension has logged nothing; it logs with theseus.log." }

    return (lines.suffix(limit) + (lines.count > limit ? ["(\(lines.count - limit) earlier lines left out; raise limit to see them)"] : [])).joined(separator: "\n")
  }

  // MARK: Acting

  /// Runs an input and says what it changed: the lines of the tab that differ once the view has had a moment to settle.
  private func acting(_ input: () async throws -> String) async throws -> String {
    let before = listed()
    let summary = try await input()

    try await Task.sleep(for: .milliseconds(350))

    let after = listed()
    let known = Dictionary(before.map { ($0.element.ref, $0.element) }) { first, _ in first }
    var lines: [String] = []

    for entry in after {
      guard let old = known[entry.element.ref] else {
        lines.append("+ " + Self.line(entry, indent: 0))
        continue
      }

      let new = entry.element

      if (old.role, old.label, old.value, old.isEnabled, old.isFocused) != (new.role, new.label, new.value, new.isEnabled, new.isFocused) { lines.append("~ " + Self.line(entry, indent: 0)) }
    }

    let gone = Set(known.keys).subtracting(after.map(\.element.ref)).count

    if gone > 0 { lines.append("- \(gone) elements are gone") }

    guard !lines.isEmpty else { return summary + "\nThe tab's elements are unchanged." }

    return ([summary, "Changed:"] + lines.prefix(40) + (lines.count > 40 ? ["(\(lines.count - 40) more changed lines left out; read_page shows them)"] : [])).joined(separator: "\n")
  }

  private func computer(_ input: JSONValue) async throws -> HostToolResult {
    guard let action = input["action"]?.string else { throw ToolFailure("action is required.") }

    switch action {
    case "left_click", "double_click", "triple_click":
      let clicks = ["double_click": 2, "triple_click": 3][action] ?? 1

      return HostToolResult(try await acting { try await self.click(input, clicks: clicks) })
    case "right_click":
      return HostToolResult(try await acting { try await self.click(input, clicks: 1, isRight: true) })
    case "type":
      guard let text = input["text"]?.string else { throw ToolFailure("text is required.") }

      return HostToolResult(try await acting {
        for stroke in text.map(BrowserKeys.stroke(typing:)) { try self.press(stroke) }

        return "Typed \(text.count) characters."
      })
    case "key":
      guard let text = input["text"]?.string else { throw ToolFailure("text is required.") }

      let strokes = try text.split(separator: " ").map { try BrowserKeys.stroke(named: String($0)) }
      let times = max(1, min(input["repeat"]?.int ?? 1, 100))

      return HostToolResult(try await acting {
        for stroke in Array(repeating: strokes, count: times).flatMap(\.self) { try self.press(stroke) }

        return "Pressed \(text)\(times > 1 ? " \(times) times" : "")."
      })
    case "left_click_drag":
      let start = try point(LivePage.point(input["start_coordinate"], "start_coordinate"))
      let end = try point(LivePage.point(input["coordinate"]))

      return HostToolResult(try await acting {
        try self.post(.leftMouseDown, at: start)

        for step in 1...12 {
          let progress = Double(step) / 12

          try await Task.sleep(for: .milliseconds(16))
          try self.post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress))
        }

        try self.post(.leftMouseUp, at: end)
        return "Dragged from (\(Int(start.x)), \(Int(start.y))) to (\(Int(end.x)), \(Int(end.y)))."
      })
    case "scroll":
      return HostToolResult(try await scroll(input))
    case "scroll_to":
      let ref = try LivePage.ref(input["ref"])

      _ = try await reveal(ref)
      return "Scrolled ref \(ref) into view."
    case "wait":
      try await Task.sleep(for: .seconds(max(0, min(input["duration"]?.number ?? 1, 10))))
      return "Waited."
    case "screenshot":
      let shot = try picture()
      let scaled = shot.scale < 1 ? "; shown at \(Int(shot.scale * 100))%, so multiply its pixels by \(String(format: "%.2f", 1 / shot.scale)) for the view's points" : ""

      return HostToolResult("Tab \(id) as it is now, \(Int(shot.size.width)) x \(Int(shot.size.height)) points\(scaled). Menus, popovers and sheets are not in the picture; read_page lists them.", images: [shot.image])
    case "zoom":
      guard let region = input["region"]?.array?.compactMap(\.number), region.count == 4, region[2] > region[0], region[3] > region[1] else { throw ToolFailure("region must be [x0, y0, x1, y1] in points.") }

      let shot = try picture(of: CGRect(x: region[0], y: region[1], width: region[2] - region[0], height: region[3] - region[1]), scale: 2)

      return HostToolResult("That region at \(Int(shot.scale * 100))%.", images: [shot.image])
    default:
      throw ToolFailure(action == "hover" ? "The tab cannot hover; click the element, or read what it would show with read_page." : "computer has no action named \(action).")
    }
  }

  /// A point inside the view, or the failure that says it is outside.
  private func point(_ point: CGPoint) throws -> CGPoint {
    let size = view.contentSize
    guard CGRect(origin: .zero, size: size).contains(point) else { throw ToolFailure("(\(Int(point.x)), \(Int(point.y))) is outside the tab's \(Int(size.width)) x \(Int(size.height)) points.") }

    return point
  }

  /// Posts a mouse event at a point of the view to the app's queue, where a control that tracks the mouse finds the events after its
  /// press.
  private func post(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws {
    guard let window = view.window else { throw ToolFailure("The tab is in no window.") }

    let location = view.holder.convert(NSPoint(x: point.x, y: view.holder.bounds.height - point.y), to: nil)
    let isPressed = [.leftMouseDown, .leftMouseDragged, .rightMouseDown, .rightMouseDragged].contains(type)

    guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: isPressed ? 1 : 0) else {
      throw ToolFailure("The mouse event could not be made.")
    }

    NSApp.postEvent(event, atStart: false)
  }

  /// Presses one key at whatever the window has focused.
  private func press(_ stroke: KeyStroke) throws {
    guard let window = view.window else { throw ToolFailure("The tab is in no window.") }

    for type in [NSEvent.EventType.keyDown, .keyUp] {
      guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: stroke.modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: stroke.characters, charactersIgnoringModifiers: stroke.characters, isARepeat: false, keyCode: stroke.code) else {
        throw ToolFailure("The key press could not be made.")
      }

      window.sendEvent(event)
    }
  }

  /// Clicks what `input` names: by ref, the element's press action, or a click at its middle once it is in view when it has none; by
  /// coordinate, real events at that point.
  private func click(_ input: JSONValue, clicks: Int, isRight: Bool = false) async throws -> String {
    let modifiers = try BrowserKeys.flags(input["modifiers"]?.string ?? "")

    if input["ref"].map({ $0 != .null }) == true {
      let ref = try LivePage.ref(input["ref"])
      let element = try await reveal(ref)
      let name = Self.line((element, false), indent: 0)

      if clicks == 1, !isRight, modifiers.isEmpty, let target = tree.element(ref), Self.actions(of: target).contains(kAXPressAction) {
        try await pressLater(target)
        return "Pressed \(name)."
      }

      try clickPoint(CGPoint(x: element.x + element.width / 2, y: element.y + element.height / 2), clicks: clicks, isRight: isRight, modifiers: modifiers)
      return "\(isRight ? "Right-clicked" : ["Clicked", "Double-clicked", "Triple-clicked"][clicks - 1]) \(name)."
    }

    let spot = try point(LivePage.point(input["coordinate"]))
    // The deepest element under the point is the last one listed that holds it.
    let target = listed().last { !$0.isOffscreen && CGRect(x: $0.element.x, y: $0.element.y, width: $0.element.width, height: $0.element.height).contains(spot) }?.element

    try clickPoint(spot, clicks: clicks, isRight: isRight, modifiers: modifiers)
    return "\(isRight ? "Right-clicked" : ["Clicked", "Double-clicked", "Triple-clicked"][clicks - 1]) \(target.map { Self.line(($0, false), indent: 0) } ?? "(\(Int(spot.x)), \(Int(spot.y)))")."
  }

  private func clickPoint(_ spot: CGPoint, clicks: Int, isRight: Bool, modifiers: NSEvent.ModifierFlags) throws {
    let place = try point(spot)

    for count in 1...clicks {
      try post(isRight ? .rightMouseDown : .leftMouseDown, at: place, clicks: count, modifiers: modifiers)
      try post(isRight ? .rightMouseUp : .leftMouseUp, at: place, clicks: count, modifiers: modifiers)
    }
  }

  private static func actions(of element: AXUIElement) -> [String] {
    var names: CFArray?

    return AXUIElementCopyActionNames(element, &names) == .success ? names as? [String] ?? [] : []
  }

  /// Presses an element from a later turn of the run loop: a press that opens a menu or a sheet runs until it closes, and the tool
  /// replies while it is open.
  private func pressLater(_ element: AXUIElement) async throws {
    nonisolated(unsafe) let target = element

    DispatchQueue.main.async {
      let result = AXUIElementPerformAction(target, kAXPressAction as CFString)

      if result != .success { log.error("An extension element did not take a press: \(result.rawValue)") }
    }

    try await Task.sleep(for: .milliseconds(50))
  }

  /// Sets an element's value as an assistive app would: true or false presses a switch or checkbox that differs, a number moves a
  /// slider, text replaces what a field holds, typed in so the view hears of it, and a pop-up button picks the item it names.
  private func setValue(_ value: String, of ref: Int) async throws -> String {
    _ = listed()
    guard let element = tree.element(ref) else { throw ToolFailure("No element has ref \(ref); read the tab again.") }
    guard ExtensionTree.attribute(element, kAXEnabledAttribute) as? Bool ?? true else { throw ToolFailure("ref \(ref) is disabled.") }

    let role = ExtensionTree.role(element)
    let held = { "ref \(ref) now holds \"\(ExtensionTree.text(ExtensionTree.attribute(element, kAXValueAttribute)))\"." }

    switch role {
    case kAXCheckBoxRole, kAXRadioButtonRole:
      guard let wanted = ["true": true, "false": false, "1": true, "0": false, "on": true, "off": false][value.lowercased()] else { throw ToolFailure("ref \(ref) takes true or false.") }

      // A press flips it the way a click does, so the view's own action runs.
      if (ExtensionTree.text(ExtensionTree.attribute(element, kAXValueAttribute)) == "1") != wanted, AXUIElementPerformAction(element, kAXPressAction as CFString) != .success { throw ToolFailure("ref \(ref) could not be pressed.") }
    case kAXSliderRole, kAXIncrementorRole:
      guard let number = Double(value) else { throw ToolFailure("ref \(ref) takes a number.") }
      guard AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, NSNumber(value: number)) == .success else { throw ToolFailure("ref \(ref) did not take the value.") }
    case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
      guard AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, let editor = view.window?.firstResponder as? NSTextView else { throw ToolFailure("ref \(ref) could not take the keyboard.") }

      editor.selectAll(nil)
      editor.insertText(value, replacementRange: editor.selectedRange())
    case kAXPopUpButtonRole, kAXMenuButtonRole:
      return try await pick(value, from: element, ref: ref) + "\n" + held()
    default:
      throw ToolFailure("ref \(ref) is a \(role.replacingOccurrences(of: "AX", with: "")), which holds no value to set; click it with computer.")
    }

    return held()
  }

  /// Opens a pop-up button's menu and presses the item named `title` in it, as a click on the item would.
  private func pick(_ title: String, from element: AXUIElement, ref: Int) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in MenuPick(title: title, ref: ref, continuation: continuation).start(element) }
  }

  /// Scrolls the area around an element until the element is inside it, and returns the element where it is then.
  private func reveal(_ ref: Int) async throws -> TreeElement {
    let all = elements()
    guard let index = all.firstIndex(where: { $0.ref == ref }) else { throw ToolFailure("No element has ref \(ref); read the tab again.") }

    let element = all[index]
    guard let area = all[..<index].last(where: { $0.role == "ScrollArea" && $0.depth < element.depth }) else { return element }

    let above = element.y - area.y
    let below = (element.y + element.height) - (area.y + area.height)
    let before = element.x - area.x
    let after = (element.x + element.width) - (area.x + area.width)
    let deltaY = above < 0 ? above : max(below, 0)
    let deltaX = before < 0 ? before : max(after, 0)
    guard deltaX != 0 || deltaY != 0 else { return element }

    scrollClip(at: CGPoint(x: area.x + area.width / 2, y: area.y + area.height / 2), deltaX: deltaX, deltaY: deltaY)
    try await Task.sleep(for: .milliseconds(120))
    guard let moved = elements().first(where: { $0.ref == ref }) else { throw ToolFailure("ref \(ref) went away while it was scrolled into view.") }

    return moved
  }

  /// Moves the innermost scroll view under the point that can still go that way.
  @discardableResult
  private func scrollClip(at spot: CGPoint, deltaX: Double, deltaY: Double) -> Bool {
    let holder = view.holder
    var hit = holder.hitTest(holder.convert(NSPoint(x: spot.x, y: holder.bounds.height - spot.y), to: holder.superview))

    while let scrollView = hit?.enclosingScrollView {
      let clip = scrollView.contentView
      let moved = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: deltaX, dy: clip.isFlipped ? deltaY : -deltaY))

      if moved.origin != clip.bounds.origin {
        clip.scroll(to: moved.origin)
        scrollView.reflectScrolledClipView(clip)
        return true
      }

      hit = scrollView
    }

    return false
  }

  /// Scrolls what is under a point, or under the view's middle, by wheel ticks of 100 points.
  private func scroll(_ input: JSONValue) async throws -> String {
    let distance = Double(input["scroll_amount"]?.int ?? 3) * 100
    let offsets: [String: (left: Double, top: Double)] = ["up": (0, -distance), "down": (0, distance), "left": (-distance, 0), "right": (distance, 0)]
    guard let offset = offsets[input["scroll_direction"]?.string ?? ""] else { throw ToolFailure("scroll_direction must be up, down, left or right.") }

    let size = view.contentSize
    let spot = try input["coordinate"].map { try point(LivePage.point($0)) } ?? CGPoint(x: size.width / 2, y: size.height / 2)

    return scrollClip(at: spot, deltaX: offset.left, deltaY: offset.top) ? "Scrolled." : "Nothing scrolled; that edge is already reached, or nothing scrolls there."
  }

  /// Gives the view a fixed size, which the tab scales down to fit, and sets the appearance it sees.
  private func resize(_ input: JSONValue) throws -> String {
    var lines: [String] = []

    if let scheme = input["colorScheme"]?.string {
      let names = ["light": NSAppearance.Name.aqua, "dark": .darkAqua]
      guard scheme == "auto" || names[scheme] != nil else { throw ToolFailure("colorScheme is light, dark or auto.") }

      view.appearance = names[scheme].flatMap(NSAppearance.init(named:))
      lines.append("The tab sees the \(scheme == "auto" ? "app's" : scheme) appearance.")
    }

    let presets = ["mobile": NSSize(width: 375, height: 812), "tablet": NSSize(width: 768, height: 1024)]
    let preset = input["preset"]?.string

    if preset == "desktop" {
      view.viewport = nil
      lines.append("The view fills the tab again.")
    } else if let size = preset.flatMap({ presets[$0] }) ?? input["width"]?.number.flatMap({ width in input["height"]?.number.map { NSSize(width: width, height: $0) } }) {
      guard size.width >= 100, size.height >= 100, size.width <= 2000, size.height <= 1500 else { throw ToolFailure("width is 100 to 2000 points and height 100 to 1500.") }

      view.viewport = size
      lines.append("The view is \(Int(size.width)) x \(Int(size.height)) points, scaled down in the tab when it is larger. Clear it with preset desktop when done.")
    } else if preset != nil || input["width"] != nil || input["height"] != nil {
      throw ToolFailure("Give preset desktop, mobile or tablet, or both width and height.")
    }

    guard !lines.isEmpty else { throw ToolFailure("Give a preset, a width and height, or a colorScheme.") }

    return lines.joined(separator: "\n")
  }
}
