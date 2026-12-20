import AppKit
import ClaudeEngine
import TheseusCore
import TheseusUI

/// What the browser tools do on a native artifact's tab or sidebar list, so Claude drives it with the tools it uses on web pages.
/// The view runs in the runner, so the runner reads its accessibility elements, draws it and makes its input. Coordinates are the
/// tab's points from its top left corner, which are a screenshot's pixels unless its reply says it was scaled.
extension ExtensionPage {
  private typealias Listed = (element: RunnerElement, isOffscreen: Bool)

  private static let interactive: Set = ["Button", "PopUpButton", "MenuButton", "CheckBox", "RadioButton", "Slider", "TextField", "TextArea", "ComboBox", "Incrementor", "Link", "DisclosureTriangle", "ColorWell", "MenuItem"]

  /// Runs one tool, first waiting for a build an edit just started. When that build failed the tool still runs on the build before,
  /// and its reply starts with the compiler's errors.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    // A shared app's views are written by someone else, so what they show never reaches Claude as page text or pictures.
    guard !loader.isShared(loaded.folder) else { throw ToolFailure("Claude's page tools are unavailable for app \(loaded.id).") }

    return try await loader.withSettled(loaded) { errors in
      var result = try await perform(tool, input)

      if !errors.isEmpty { result.text = "The newest build failed, so the tab still runs the build before it:\n\(LoadedExtension.text(errors))\n\n\(result.text)" }

      return result
    }
  }

  private var heading: String { "\(title)  \(url.absoluteString)" }

  private func perform(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    switch tool {
    case .readPage:
      let limit = input["max_chars"]?.int ?? 50000
      let text = try await treeText(interactiveOnly: input["filter"]?.string == "interactive", depth: input["depth"]?.int, under: try input["ref_id"].map { try LivePage.ref($0) })

      return HostToolResult("\(heading)\n\(text.prefix(limit))\(text.count > limit ? "\n(cut at \(limit) characters; read a part with ref_id or raise max_chars)" : "")")
    case .find:
      guard let query = input["query"]?.string else { throw ToolFailure("query is required.") }

      let matches = try await listed().filter { [$0.element.label, $0.element.value].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }.prefix(20)
      guard !matches.isEmpty else { return "Nothing is named \"\(query)\"." }

      return HostToolResult(matches.map { Self.line($0, indent: 0) }.joined(separator: "\n"))
    case .getPageText:
      let limit = input["max_chars"]?.int ?? 50000
      let text = try await listed().compactMap { entry -> String? in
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

      return HostToolResult(try await acting {
        let held = try await self.ask(.setValue(ref: ref, value: value.formText)).value ?? ""

        return "ref \(ref) now holds \"\(held)\"."
      })
    case .computer:
      return try await computer(input)
    case .readConsoleMessages:
      return HostToolResult(try consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case .navigate:
      throw ToolFailure("A native artifact's tab has no address to load. show_artifact opens a native artifact's tab, and tabs_create a web tab.")
    case .javascriptTool, .readNetworkRequests, .fileUpload:
      throw ToolFailure("\(tool.rawValue) works on web pages; this tab runs Swift, which has no page script, requests or file inputs.")
    default:
      throw ToolFailure("\(tool.rawValue) works on web pages; a native artifact's tab always fills the Viewer.")
    }
  }

  /// Asks the runner to act on the tab's scene, which exists only while the tab shows.
  @discardableResult
  private func ask(_ action: RunnerAction) async throws -> RunnerAnswer {
    guard let scene else { throw ToolFailure("Tab \(id) is not running; read_console_messages says why.") }

    return try await loader.runner(for: loaded.folder).act(action, on: scene)
  }

  // MARK: Reading

  /// The elements worth a line: scroll bars and a slider's parts are left out, and what a scroll area clips counts as off screen.
  /// An open menu, popover or sheet may reach past the tab's edges, so only scroll areas clip.
  private func listed() async throws -> [Listed] {
    var kept: [Listed] = []
    var skipped: Int?
    var clips: [(depth: Int, area: CGRect)] = []

    for element in try await ask(.read).elements {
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

      kept.append((element, !element.isFloating && (frame.isEmpty || !clip.intersects(frame))))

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

    // Containers report themselves disabled; only a control's state means anything.
    if !element.isEnabled, interactive.contains(element.role) { text += " (disabled)" }

    if element.isFocused { text += " (focused)" }

    if entry.isOffscreen { text += " (offscreen)" }

    return text
  }

  private func treeText(interactiveOnly: Bool, depth: Int?, under ref: Int?) async throws -> String {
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

    return entries.map { Self.line($0, indent: interactiveOnly ? 0 : $0.element.depth - base) }.joined(separator: "\n")
  }

  /// The tab as it is now, or `region` of it in points, as a PNG one pixel per point times `scale`.
  func picture(of region: CGRect? = nil, scale: Double = 1) async throws -> (image: HostToolImage, size: NSSize, scale: Double) {
    let answer = try await ask(.picture)
    guard let png = answer.png, var frame = NSBitmapImageRep(data: png)?.cgImage else { throw ToolFailure("The runner sent no picture of the tab.") }

    if let region {
      let pixels = CGRect(x: region.minX * answer.scale, y: region.minY * answer.scale, width: region.width * answer.scale, height: region.height * answer.scale)
      guard let cropped = frame.cropping(to: pixels.integral) else { throw ToolFailure("That region is outside the tab.") }

      frame = cropped
    }

    let points = NSSize(width: Double(frame.width) / answer.scale, height: Double(frame.height) / answer.scale)
    let fitted = min(scale, LivePage.widestPicture / max(points.width, 1))

    return (try LivePage.png(NSImage(cgImage: frame, size: points), at: NSSize(width: (points.width * fitted).rounded(), height: (points.height * fitted).rounded())), points, fitted)
  }

  private func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) throws -> String {
    var lines = loaded.console

    if case .failed(_, let output) = loaded.build.result { lines.append(output) }

    if onlyErrors { lines = lines.filter { $0.range(of: "error|fatal|exception|failed", options: [.regularExpression, .caseInsensitive]) != nil } }

    if let pattern {
      let expression = try Regex(pattern).ignoresCase()

      lines = lines.filter { $0.contains(expression) }
    }

    guard !lines.isEmpty else { return onlyErrors ? "No errors in what the artifact logged." : "The artifact has logged nothing; it logs with theseus.log." }

    return (lines.suffix(limit) + (lines.count > limit ? ["(\(lines.count - limit) earlier lines left out; raise limit to see them)"] : [])).joined(separator: "\n")
  }

  // MARK: Acting

  /// Runs an input and says what it changed: the lines of the tab that differ once the view has had a moment to settle.
  private func acting(_ input: () async throws -> String) async throws -> String {
    let before = try await listed()
    let summary = try await input()

    try await Task.sleep(for: .milliseconds(350))

    let after = try await listed()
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
    case "left_click", "double_click", "triple_click", "right_click":
      let clicks = ["double_click": 2, "triple_click": 3][action] ?? 1

      return HostToolResult(try await acting { try await self.click(input, clicks: clicks, isRight: action == "right_click") })
    case "type":
      guard let text = input["text"]?.string else { throw ToolFailure("text is required.") }

      return HostToolResult(try await acting {
        try await self.press(text.map(BrowserKeys.stroke(typing:)))
        return "Typed \(text.count) characters."
      })
    case "key":
      guard let text = input["text"]?.string else { throw ToolFailure("text is required.") }

      let strokes = try text.split(separator: " ").map { try BrowserKeys.stroke(named: String($0)) }
      let times = max(1, min(input["repeat"]?.int ?? 1, 100))

      return HostToolResult(try await acting {
        try await self.press(Array(repeating: strokes, count: times).flatMap(\.self))
        return "Pressed \(text)\(times > 1 ? " \(times) times" : "")."
      })
    case "left_click_drag":
      let start = try LivePage.point(input["start_coordinate"], "start_coordinate")
      let end = try LivePage.point(input["coordinate"])

      return HostToolResult(try await acting {
        try await self.ask(.drag(fromX: start.x, fromY: start.y, toX: end.x, toY: end.y))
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
      let shot = try await picture()
      let scaled = shot.scale < 1 ? "; shown at \(Int(shot.scale * 100))%, so multiply its pixels by \(String(format: "%.2f", 1 / shot.scale)) for the tab's points" : ""

      return HostToolResult("Tab \(id) as it is now, \(Int(shot.size.width)) x \(Int(shot.size.height)) points\(scaled).", images: [shot.image])
    case "zoom":
      guard let region = input["region"]?.array?.compactMap(\.number), region.count == 4, region[2] > region[0], region[3] > region[1] else { throw ToolFailure("region must be [x0, y0, x1, y1] in points.") }

      let shot = try await picture(of: CGRect(x: region[0], y: region[1], width: region[2] - region[0], height: region[3] - region[1]), scale: 2)

      return HostToolResult("That region at \(Int(shot.scale * 100))%.", images: [shot.image])
    default:
      throw ToolFailure(action == "hover" ? "The tab cannot hover; click the element, or read what it would show with read_page." : "computer has no action named \(action).")
    }
  }

  private func press(_ strokes: [KeyStroke]) async throws {
    let clipboard: [String: ExtensionPageView.ClipboardAction] = ["c": .copy, "x": .cut, "v": .paste]
    var pending: [RunnerKey] = []

    for stroke in strokes {
      if stroke.modifiers == .command, let action = clipboard[stroke.characters.lowercased()] {
        if !pending.isEmpty {
          try await ask(.keys(pending))
          pending.removeAll()
        }

        try await performClipboard(action, computer: true)
      } else {
        pending.append(RunnerKey(code: stroke.code, characters: stroke.characters, modifiers: stroke.modifiers.rawValue))
      }
    }

    if !pending.isEmpty { try await ask(.keys(pending)) }
  }

  /// Clicks what `input` names by ref, at its middle once it is in view, or by coordinate.
  private func click(_ input: JSONValue, clicks: Int, isRight: Bool) async throws -> String {
    let target: RunnerElement?
    let spot: CGPoint

    if input["ref"].map({ $0 != .null }) == true {
      let element = try await reveal(LivePage.ref(input["ref"]))

      target = element
      spot = CGPoint(x: element.x + element.width / 2, y: element.y + element.height / 2)
    } else {
      spot = try LivePage.point(input["coordinate"])
      // The deepest element under the point is the last one listed that holds it.
      target = try await listed().last { !$0.isOffscreen && !$0.element.isFloating && CGRect(x: $0.element.x, y: $0.element.y, width: $0.element.width, height: $0.element.height).contains(spot) }?.element
    }

    let name = target.map { Self.line(($0, false), indent: 0) } ?? "(\(Int(spot.x)), \(Int(spot.y)))"

    // A sheet, popover or menu has no place in the tab's points, and an open menu tracks the mouse itself, so their elements are pressed.
    if let target, target.isFloating {
      guard !isRight, clicks == 1 else { throw ToolFailure("ref \(target.ref) is in a sheet, popover or menu, where only a left_click reaches it.") }

      try await ask(.press(ref: target.ref))
      return "\(target.role == "MenuItem" ? "Picked" : "Pressed") \(name)."
    }

    try await ask(.click(x: spot.x, y: spot.y, clicks: clicks, isRight: isRight, modifiers: try BrowserKeys.flags(input["modifiers"]?.string ?? "").rawValue))
    return "\(isRight ? "Right-clicked" : ["Clicked", "Double-clicked", "Triple-clicked"][clicks - 1]) \(name)."
  }

  /// Scrolls the area around an element until the element is inside it, and returns the element where it is then.
  private func reveal(_ ref: Int) async throws -> RunnerElement {
    let all = try await ask(.read).elements
    guard let index = all.firstIndex(where: { $0.ref == ref }) else { throw ToolFailure("No element has ref \(ref); read the tab again.") }

    let element = all[index]
    guard !element.isFloating, let area = all[..<index].last(where: { $0.role == "ScrollArea" && $0.depth < element.depth }) else { return element }

    let above = element.y - area.y
    let below = (element.y + element.height) - (area.y + area.height)
    let before = element.x - area.x
    let after = (element.x + element.width) - (area.x + area.width)
    let deltaY = above < 0 ? above : max(below, 0)
    let deltaX = before < 0 ? before : max(after, 0)
    guard deltaX != 0 || deltaY != 0 else { return element }

    try await ask(.scroll(x: area.x + area.width / 2, y: area.y + area.height / 2, deltaX: deltaX, deltaY: deltaY))
    guard let moved = try await ask(.read).elements.first(where: { $0.ref == ref }) else { throw ToolFailure("ref \(ref) went away while it was scrolled into view.") }

    return moved
  }

  /// Scrolls what is under a point, or under the tab's middle, by wheel ticks of 100 points.
  private func scroll(_ input: JSONValue) async throws -> String {
    let distance = Double(input["scroll_amount"]?.int ?? 3) * 100
    let offsets: [String: (left: Double, top: Double)] = ["up": (0, -distance), "down": (0, distance), "left": (-distance, 0), "right": (distance, 0)]
    guard let offset = offsets[input["scroll_direction"]?.string ?? ""] else { throw ToolFailure("scroll_direction must be up, down, left or right.") }

    let size = view.bounds.size
    let spot = try input["coordinate"].map { try LivePage.point($0) } ?? CGPoint(x: size.width / 2, y: size.height / 2)
    let moved = try await ask(.scroll(x: spot.x, y: spot.y, deltaX: offset.left, deltaY: offset.top)).value != nil

    return moved ? "Scrolled." : "Nothing scrolled; that edge is already reached, or nothing scrolls there."
  }
}
