import AppKit
import ClaudeEngine
import TheseusCore
import TheseusUI

extension AppletPage {
  /// Runs one tool, first waiting for a build an edit just started. When that build failed the tool still runs on the build before,
  /// which the user cannot see under the errors, and its reply starts with the compiler's errors and says so.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    // Only an applet the user vouched for reaches Claude as page text or pictures; any other may be written by someone else.
    guard runtime.trust.isVouched(loaded.folder) else { throw ToolFailure("Claude's page tools are unavailable for applet \(loaded.id).") }

    let driver = SceneDriver(name: "Tab \(id)", heading: "\(title)  \(url.absoluteString)", console: { [loaded] in
      if case .failed(_, let output) = loaded.build.result { return loaded.console + [output] }

      return loaded.console
    }, clipboard: { [weak self] action in
      guard let self else { throw ToolFailure("The tab has closed.") }

      try await performClipboard(action, computer: true)
    }) { [weak self] action in
      guard let self, let scene else { throw ToolFailure("Tab \(self?.id ?? "") is not running; read_console_messages says why.") }

      return try await runtime.runner(for: loaded.folder).act(action, on: scene)
    }

    return try await runtime.withSettled(loaded) { errors in
      var result = try await driver.perform(tool, input)

      if !errors.isEmpty { result.text = "The newest build failed, and the user sees these errors in place of the view:\n\(errors.toolText)\n\nThe build before it still runs under them, and this is from it:\n\(result.text)" }

      return result
    }
  }
}

/// What the browser tools do on an applet's scene, a Viewer tab, a sidebar list or an applet's window, so Claude drives it with
/// the tools it uses on web pages. The view runs in another process, which reads its accessibility elements, draws it and makes its
/// input. Coordinates are the scene's points from its top left corner, which are a screenshot's pixels unless its reply says it was
/// scaled.
@MainActor
struct SceneDriver: ToolPage {
  /// What replies call the scene, such as "Tab 3" or "Window window-1".
  let name: String
  /// The first line of read_page and get_page_text.
  let heading: String
  /// What the applet logged, the newest last, then the compiler's output when its newest sources do not build.
  let console: () async throws -> [String]
  /// Runs Command-C, X and V typed with the computer tool, for a process kept off the clipboard; nil sends them as keys.
  let clipboard: ((AppletPageView.ClipboardAction) async throws -> Void)?
  /// Sends an action to the scene in its process.
  let act: (RunnerAction) async throws -> RunnerAnswer

  var wording: PageWording { PageWording(units: "the tab's points", pictured: "\(name) as it is now", sized: "in the tab's points", unmatched: "Nothing", hoverer: "The tab") }

  private struct Listed: Equatable {
    var element: RunnerElement
    var scrollAncestors: [RunnerElement]
    var visibleFrame: CGRect
    var isOffscreen: Bool { !element.isFloating && visibleFrame.isEmpty }
  }

  private static let interactive: Set = ["Button", "PopUpButton", "MenuButton", "CheckBox", "RadioButton", "Slider", "TextField", "TextArea", "ComboBox", "Incrementor", "Link", "DisclosureTriangle", "ColorWell", "MenuItem"]

  func perform(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    try PageTools.checkCounts(input)

    if PageTools.tools.contains(tool) { return try await PageTools.run(tool, input, on: self) }

    switch tool {
    case .navigate:
      throw ToolFailure("An applet's tab has no address to load. show_applet opens an applet's tab, and tabs_create a web tab.")
    case .javascriptTool, .readNetworkRequests, .fileUpload:
      throw ToolFailure("\(tool.rawValue) works on web pages; this tab runs Swift, which has no page script, requests or file inputs.")
    default:
      throw ToolFailure("\(tool.rawValue) works on web pages; an applet's tab always fills the Viewer.")
    }
  }

  @discardableResult
  private func ask(_ action: RunnerAction) async throws -> RunnerAnswer { try await act(action) }

  // MARK: Reading

  /// The elements worth a line: scroll bars and a slider's parts are left out, and what a scroll area clips counts as off screen.
  /// An open menu, popover or sheet may reach past the scene's edges, so only scroll areas clip.
  private func listed() async throws -> [Listed] {
    var kept: [Listed] = []
    var skipped: Int?
    var scrollAncestors: [RunnerElement] = []
    let read = try await ask(.read)
    let bounds = CGRect(x: 0, y: 0, width: read.width, height: read.height)

    for element in read.elements {
      if let depth = skipped {
        if element.depth > depth { continue }

        skipped = nil
      }

      scrollAncestors.removeAll { $0.depth >= element.depth }

      if ["ScrollBar", "ValueIndicator"].contains(element.role) {
        skipped = element.depth
        continue
      }

      let visibleFrame = scrollAncestors.reduce(element.frame.intersection(bounds)) {
        $0.intersection($1.frame)
      }
      kept.append(Listed(element: element, scrollAncestors: scrollAncestors, visibleFrame: visibleFrame))

      if element.role == "ScrollArea" { scrollAncestors.append(element) }
    }

    return kept
  }

  private static func line(_ entry: Listed, indent: Int) -> String {
    let element = entry.element
    let name = element.role == "StaticText" ? element.value : element.label
    var text = String(repeating: "  ", count: indent) + "[ref=\(element.ref)] \(element.role)"

    if !name.isEmpty { text += " \"\(name)\"" }

    if element.role != "StaticText", !element.value.isEmpty { text += " value \"\(element.value)\"" }

    // Containers report themselves disabled; only a control's state means anything.
    if !element.isEnabled, interactive.contains(element.role) { text += " (disabled)" }

    if element.isFocused { text += " (focused)" }

    if entry.isOffscreen { text += " (offscreen)" }

    return text
  }

  func tree(interactiveOnly: Bool, depth: Int?, under ref: Int?, limit: Int) async throws -> (text: String, isCut: Bool) {
    var entries = try await listed()
    var base = 0

    if let ref {
      guard let start = entries.firstIndex(where: { $0.element.ref == ref }) else { throw ToolFailure("No element has ref \(ref); read the tab again.") }

      base = entries[start].element.depth
      let end = entries[(start + 1)...].firstIndex { $0.element.depth <= base } ?? entries.count
      entries = Array(entries[start..<end])
    }

    if let depth { entries = entries.filter { $0.element.depth - base <= depth } }

    if interactiveOnly { entries = entries.filter { Self.interactive.contains($0.element.role) } }

    let text = entries.map { Self.line($0, indent: interactiveOnly ? 0 : $0.element.depth - base) }.joined(separator: "\n")

    return (String(text.prefix(limit)), text.count > limit)
  }

  func find(_ query: String) async throws -> [String] {
    try await listed().filter { [$0.element.label, $0.element.value].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }.prefix(20).map { Self.line($0, indent: 0) }
  }

  func pageText(limit: Int) async throws -> (text: String, isCut: Bool) {
    let text = try await listed().compactMap { entry -> String? in
      let element = entry.element

      if element.role == "StaticText" { return element.value.isEmpty ? nil : element.value }

      if element.value.isEmpty { return element.label.isEmpty ? nil : element.label }

      // An unlabeled control (a Slider beside its own Text) still says what kind of value it holds.
      return "\(element.label.isEmpty ? element.role : element.label): \(element.value)"
    }.joined(separator: "\n")

    return (String(text.prefix(limit)), text.count > limit)
  }

  /// The tab as it is now, or `region` of it in points.
  func picture(of region: CGRect?, scale: Double) async throws -> (image: HostToolImage, size: NSSize, scale: Double) {
    let answer = try await ask(.picture)
    guard let png = answer.png, var frame = NSBitmapImageRep(data: png)?.cgImage else { throw ToolFailure("The runner sent no picture of the tab.") }

    if let region {
      let pixels = CGRect(x: region.minX * answer.scale, y: region.minY * answer.scale, width: region.width * answer.scale, height: region.height * answer.scale)
      guard let cropped = frame.cropping(to: pixels.integral) else { throw ToolFailure("That region is outside the tab.") }

      frame = cropped
    }

    let points = NSSize(width: Double(frame.width) / answer.scale, height: Double(frame.height) / answer.scale)

    return try PageTools.png(NSImage(cgImage: frame, size: points), scale: scale)
  }

  func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) async throws -> String {
    var lines = try await console()

    if onlyErrors { lines = lines.filter { $0.range(of: "error|fatal|exception|failed", options: [.regularExpression, .caseInsensitive]) != nil } }

    if let pattern {
      let expression = try Regex(pattern).ignoresCase()

      lines = lines.filter { $0.contains(expression) }
    }

    guard !lines.isEmpty else { return onlyErrors ? "No errors in what the applet logged." : "The applet has logged nothing; it logs with theseus.log." }

    return (lines.suffix(limit) + (lines.count > limit ? ["(\(lines.count - limit) earlier lines left out; raise limit to see them)"] : [])).joined(separator: "\n")
  }

  // MARK: Acting

  /// Runs an input and says what it changed: the lines of the tab that differ once two reads 50 ms apart agree, or after a second.
  func acting(_ input: () async throws -> String) async throws -> String {
    let before = try await listed()
    let summary = try await input()
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))

    try await Task.sleep(for: .milliseconds(50))

    var after = try await listed()

    while ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))

      let next = try await listed()

      if next == after { break }

      after = next
    }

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

  func setControl(_ ref: Int, to value: JSONValue) async throws -> String {
    let held = try await ask(.setValue(ref: ref, value: value.formText)).value ?? ""

    return "ref \(ref) now holds \"\(held)\"."
  }

  func press(_ strokes: [KeyStroke]) async throws {
    let actions: [String: AppletPageView.ClipboardAction] = ["c": .copy, "x": .cut, "v": .paste]
    var pending: [RunnerKey] = []

    for stroke in strokes {
      if stroke.modifiers == .command, let clipboard, let action = actions[stroke.characters.lowercased()] {
        if !pending.isEmpty {
          try await ask(.keys(pending))
          pending.removeAll()
        }

        try await clipboard(action)
      } else {
        pending.append(RunnerKey(code: stroke.code, characters: stroke.characters, modifiers: stroke.modifiers.rawValue))
      }
    }

    if !pending.isEmpty { try await ask(.keys(pending)) }
  }

  func drag(from start: CGPoint, to end: CGPoint) async throws { try await ask(.drag(fromX: start.x, fromY: start.y, toX: end.x, toY: end.y)) }

  /// Clicks a ref, at its middle once it is in view, or a point.
  func click(_ target: PageTarget, clicks: Int, isRight: Bool, modifiers: NSEvent.ModifierFlags) async throws -> PageClick {
    let hit: Listed?
    let spot: CGPoint

    switch target {
    case .ref(let ref):
      let entry = try await revealed(ref)

      hit = entry
      spot = entry.element.isFloating ? .zero : CGPoint(x: entry.visibleFrame.midX, y: entry.visibleFrame.midY)
    case .point(let point):
      spot = point
      // The deepest element under the point is the last one listed that holds it.
      hit = try await listed().last { !$0.element.isFloating && $0.visibleFrame.contains(point) }
    }

    let name = hit.map { Self.line($0, indent: 0) } ?? "(\(Int(spot.x)), \(Int(spot.y)))"

    // A sheet, popover or menu has no place in the tab's points, and an open menu tracks the mouse itself, so their elements are pressed.
    if let element = hit?.element, element.isFloating {
      guard !isRight, clicks == 1 else { throw ToolFailure("ref \(element.ref) is in a sheet, popover or menu, where only a left_click reaches it.") }

      try await ask(.press(ref: element.ref))
      return .said("\(element.role == "MenuItem" ? "Picked" : "Pressed") \(name).")
    }

    try await ask(.click(x: spot.x, y: spot.y, clicks: clicks, isRight: isRight, modifiers: modifiers.rawValue))
    return .clicked(name)
  }

  func reveal(_ ref: Int) async throws { _ = try await revealed(ref) }

  /// Scrolls the element's own scroll areas, from the innermost out.
  private func revealed(_ ref: Int) async throws -> Listed {
    guard var entry = try await listed().first(where: { $0.element.ref == ref }) else { throw ToolFailure("No element has ref \(ref); read the tab again.") }

    for ancestor in entry.scrollAncestors.reversed() where entry.isOffscreen {
      guard let area = entry.scrollAncestors.first(where: { $0.ref == ancestor.ref }) else { continue }

      let frame = entry.element.frame
      let deltaX = frame.minX < area.frame.minX ? frame.minX - area.frame.minX : max(frame.maxX - area.frame.maxX, 0)
      let deltaY = frame.minY < area.frame.minY ? frame.minY - area.frame.minY : max(frame.maxY - area.frame.maxY, 0)

      if deltaX == 0, deltaY == 0 { continue }

      try await ask(.scrollArea(ref: area.ref, deltaX: deltaX, deltaY: deltaY))
      guard let moved = try await listed().first(where: { $0.element.ref == ref }) else { throw ToolFailure("ref \(ref) went away while it was scrolled into view.") }

      entry = moved
    }

    guard !entry.isOffscreen else { throw ToolFailure("ref \(ref) is still outside the visible tab.") }

    return entry
  }

  /// Scrolls what is under a point, or under the tab's middle.
  func scroll(at point: CGPoint?, by offset: CGVector) async throws -> String {
    let spot: CGPoint

    if let point {
      spot = point
    } else {
      let read = try await ask(.read)
      spot = CGPoint(x: read.width / 2, y: read.height / 2)
    }

    let moved = try await ask(.scroll(x: spot.x, y: spot.y, deltaX: offset.dx, deltaY: offset.dy)).value != nil

    return moved ? "Scrolled." : "Nothing scrolled; that edge is already reached, or nothing scrolls there."
  }
}

private extension RunnerElement {
  var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
