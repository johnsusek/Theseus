import AppKit
import ArtifactWire
import ClaudeEngine
import TheseusCore
import TheseusUI

/// What the browser tools do on a native artifact's tab, so Claude drives it with the tools it uses on web pages. Elements come from
/// the helper's accessibility tree, pictures from a frame drawn on request, and input goes to the helper as the tab's own does.
/// Coordinates are the artifact's points from its top left corner, which are a screenshot's pixels unless its reply says it was scaled.
extension NativePage {
  private typealias Listed = (element: TreeElement, isOffscreen: Bool)

  private static let interactive: Set = ["Button", "PopUpButton", "MenuButton", "CheckBox", "RadioButton", "Slider", "TextField", "TextArea", "ComboBox", "Incrementor", "Link", "DisclosureTriangle", "ColorWell", "MenuItem"]

  /// Runs one tool, first waiting for a build an edit just started. When that build failed the tool still runs on the build before,
  /// and its reply starts with the compiler's errors.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    let errors = try await settle()
    var result = try await perform(tool, input)

    if !errors.isEmpty {
      let lines = errors.map { error in (error.file.map { "\($0.path)\(error.line.map { ":\($0)" } ?? ""): " } ?? "") + error.message }

      result.text = "The newest build failed, so the tab still runs the build before it:\n\(lines.joined(separator: "\n"))\n\n\(result.text)"
    }

    return result
  }

  private func perform(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    switch tool {
    case .readPage:
      let limit = input["max_chars"]?.int ?? 50000
      let text = try await treeText(interactiveOnly: input["filter"]?.string == "interactive", depth: input["depth"]?.int, under: try input["ref_id"].map { try LivePage.ref($0) })

      return HostToolResult("\(artifact.manifest.name)  \(artifact.url.absoluteString)\n\(text.prefix(limit))\(text.count > limit ? "\n(cut at \(limit) characters; read a part with ref_id or raise max_chars)" : "")")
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

      return HostToolResult("\(artifact.manifest.name)  \(artifact.url.absoluteString)\n\(text.prefix(limit))\(text.count > limit ? "\n(cut at \(limit) characters)" : "")")
    case .formInput:
      let ref = try LivePage.ref(input["ref"])
      guard let value = input["value"] else { throw ToolFailure("form_input needs a value.") }

      let text = value.string ?? value.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? value.bool.map(String.init) ?? ""

      return HostToolResult(try await acting {
        guard case .value(let held) = try await self.ask({ .setValue(request: $0, ref: ref, value: text) }) else { throw ToolFailure("The artifact answered with something else.") }

        return "ref \(ref) now holds \"\(held)\"."
      })
    case .computer:
      return try await computer(input)
    case .resizeWindow:
      return HostToolResult(try resize(input))
    case .readConsoleMessages:
      return HostToolResult(try consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case .navigate:
      throw ToolFailure("A native artifact has no address to load. show_artifact opens an artifact folder, and tabs_create opens a web tab.")
    case .javascriptTool, .readNetworkRequests, .fileUpload:
      throw ToolFailure("\(tool.rawValue) works on web pages; this tab runs a native artifact, which has no page script, requests or file inputs.")
    default:
      throw ToolFailure("\(tool.rawValue) does not act on a tab.")
    }
  }

  // MARK: Reading

  private func elements() async throws -> [TreeElement] {
    guard case .tree(let elements) = try await ask({ .readTree(request: $0) }) else { throw ToolFailure("The artifact answered with something else.") }

    return elements
  }

  /// The elements worth a line: scroll bars and a slider's parts are left out, and what a scroll area clips counts as off screen.
  /// An open menu, popover or sheet may reach past the artifact's edges, so only scroll areas clip.
  private func listed() async throws -> [Listed] {
    var kept: [Listed] = []
    var skipped: Int?
    var clips: [(depth: Int, area: CGRect)] = []

    for element in try await elements() {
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

  /// The artifact as it is now, or `region` of it in points, as a PNG one pixel per point times `scale`.
  private func picture(of region: CGRect? = nil, scale: Double = 1) async throws -> (image: HostToolImage, size: NSSize, scale: Double) {
    guard case .picture(var frame, let pixelsPerPoint) = try await ask({ .capture(request: $0) }) else { throw ToolFailure("The artifact answered with something else.") }

    if let region {
      let pixels = CGRect(x: region.minX * pixelsPerPoint, y: region.minY * pixelsPerPoint, width: region.width * pixelsPerPoint, height: region.height * pixelsPerPoint)
      guard let cropped = frame.cropping(to: pixels.integral) else { throw ToolFailure("That region is outside the artifact.") }

      frame = cropped
    }

    let points = NSSize(width: Double(frame.width) / pixelsPerPoint, height: Double(frame.height) / pixelsPerPoint)
    let fitted = min(scale, LivePage.widestPicture / max(points.width, 1))

    return (try LivePage.png(NSImage(cgImage: frame, size: points), at: NSSize(width: (points.width * fitted).rounded(), height: (points.height * fitted).rounded())), points, fitted)
  }

  private func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) throws -> String {
    var lines = console

    if onlyErrors { lines = lines.filter { $0.range(of: "error|fatal|exception|failed", options: [.regularExpression, .caseInsensitive]) != nil } }

    if let pattern {
      let expression = try Regex(pattern).ignoresCase()

      lines = lines.filter { $0.contains(expression) }
    }

    guard !lines.isEmpty else { return onlyErrors ? "No errors in what the artifact printed." : "The artifact has printed nothing." }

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
    case "left_click", "double_click", "triple_click":
      let clicks = ["double_click": 2, "triple_click": 3][action] ?? 1

      return HostToolResult(try await acting { try await self.click(input, clicks: clicks) })
    case "right_click":
      return HostToolResult(try await acting { try await self.click(input, clicks: 1, isRight: true) })
    case "type":
      guard let text = input["text"]?.string else { throw ToolFailure("text is required.") }

      return HostToolResult(try await acting {
        for stroke in text.map(BrowserKeys.stroke(typing:)) { self.press(stroke) }

        return "Typed \(text.count) characters."
      })
    case "key":
      guard let text = input["text"]?.string else { throw ToolFailure("text is required.") }

      let strokes = try text.split(separator: " ").map { try BrowserKeys.stroke(named: String($0)) }
      let times = max(1, min(input["repeat"]?.int ?? 1, 100))

      return HostToolResult(try await acting {
        for stroke in Array(repeating: strokes, count: times).flatMap(\.self) { self.press(stroke) }

        return "Pressed \(text)\(times > 1 ? " \(times) times" : "")."
      })
    case "left_click_drag":
      let start = try point(LivePage.point(input["start_coordinate"], "start_coordinate"))
      let end = try point(LivePage.point(input["coordinate"]))

      return HostToolResult(try await acting {
        self.view.send(.mouse(MouseInput(phase: .down, x: start.x, y: start.y)))

        for step in 1...12 {
          let progress = Double(step) / 12

          try await Task.sleep(for: .milliseconds(16))
          self.view.send(.mouse(MouseInput(phase: .dragged, x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)))
        }

        self.view.send(.mouse(MouseInput(phase: .up, x: end.x, y: end.y)))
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
      let scaled = shot.scale < 1 ? "; shown at \(Int(shot.scale * 100))%, so multiply its pixels by \(String(format: "%.2f", 1 / shot.scale)) for the artifact's points" : ""

      return HostToolResult("Tab \(id) as it is now, \(Int(shot.size.width)) x \(Int(shot.size.height)) points\(scaled).", images: [shot.image])
    case "zoom":
      guard let region = input["region"]?.array?.compactMap(\.number), region.count == 4, region[2] > region[0], region[3] > region[1] else { throw ToolFailure("region must be [x0, y0, x1, y1] in points.") }

      let shot = try await picture(of: CGRect(x: region[0], y: region[1], width: region[2] - region[0], height: region[3] - region[1]), scale: 2)

      return HostToolResult("That region at \(Int(shot.scale * 100))%.", images: [shot.image])
    default:
      throw ToolFailure(action == "hover" ? "The tab cannot hover; click the element, or read what it would show with read_page." : "computer has no action named \(action).")
    }
  }

  /// A point inside the artifact, or the failure that says it is outside.
  private func point(_ point: CGPoint) throws -> CGPoint {
    let size = view.artifactSize
    guard CGRect(origin: .zero, size: size).contains(point) else { throw ToolFailure("(\(Int(point.x)), \(Int(point.y))) is outside the artifact's \(Int(size.width)) x \(Int(size.height)) points.") }

    return point
  }

  private func press(_ stroke: KeyStroke) {
    for isDown in [true, false] {
      view.send(.key(KeyInput(isDown: isDown, characters: stroke.characters, charactersIgnoringModifiers: stroke.characters, keyCode: stroke.code, modifiers: stroke.modifiers.rawValue)))
    }
  }

  /// Clicks what `input` names by ref, at its middle once it is in view, or by coordinate.
  private func click(_ input: JSONValue, clicks: Int, isRight: Bool = false) async throws -> String {
    let all = try await listed()
    let target: TreeElement?
    let spot: CGPoint

    if input["ref"].map({ $0 != .null }) == true {
      let element = try await reveal(LivePage.ref(input["ref"]))

      target = element
      spot = CGPoint(x: element.x + element.width / 2, y: element.y + element.height / 2)
    } else {
      spot = try LivePage.point(input["coordinate"])
      // The deepest element under the point is the last one listed that holds it.
      target = all.last { !$0.isOffscreen && CGRect(x: $0.element.x, y: $0.element.y, width: $0.element.width, height: $0.element.height).contains(spot) }?.element
    }

    let name = target.map { Self.line(($0, false), indent: 0) } ?? "(\(Int(spot.x)), \(Int(spot.y)))"

    // An open menu tracks the mouse itself and never sees a posted click, so its items are pressed.
    if let target, target.role == "MenuItem" {
      _ = try await ask { .press(request: $0, ref: target.ref) }
      return "Picked \(name)."
    }

    let place = try point(spot)
    let modifiers = try BrowserKeys.flags(input["modifiers"]?.string ?? "").rawValue

    for count in 1...clicks {
      view.send(.mouse(MouseInput(phase: .down, x: place.x, y: place.y, clicks: count, isRight: isRight, modifiers: modifiers)))
      view.send(.mouse(MouseInput(phase: .up, x: place.x, y: place.y, clicks: count, isRight: isRight, modifiers: modifiers)))
    }

    return "\(isRight ? "Right-clicked" : ["Clicked", "Double-clicked", "Triple-clicked"][clicks - 1]) \(name)."
  }

  /// Scrolls the area around an element until the element is inside it, and returns the element where it is then.
  private func reveal(_ ref: Int) async throws -> TreeElement {
    let all = try await elements()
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

    view.send(.scroll(ScrollInput(x: area.x + area.width / 2, y: area.y + area.height / 2, deltaX: deltaX, deltaY: deltaY)))
    try await Task.sleep(for: .milliseconds(120))
    guard let moved = try await elements().first(where: { $0.ref == ref }) else { throw ToolFailure("ref \(ref) went away while it was scrolled into view.") }

    return moved
  }

  /// Scrolls what is under a point, or under the artifact's middle, by wheel ticks of 100 points.
  private func scroll(_ input: JSONValue) async throws -> String {
    let distance = Double(input["scroll_amount"]?.int ?? 3) * 100
    let offsets: [String: (left: Double, top: Double)] = ["up": (0, -distance), "down": (0, distance), "left": (-distance, 0), "right": (distance, 0)]
    guard let offset = offsets[input["scroll_direction"]?.string ?? ""] else { throw ToolFailure("scroll_direction must be up, down, left or right.") }

    let size = view.artifactSize
    let spot = try input["coordinate"].map { try point(LivePage.point($0)) } ?? CGPoint(x: size.width / 2, y: size.height / 2)
    let bars = { (elements: [TreeElement]) in elements.filter { $0.role == "ScrollBar" }.map(\.value) }
    let before = bars(try await elements())

    view.send(.scroll(ScrollInput(x: spot.x, y: spot.y, deltaX: offset.left, deltaY: offset.top)))
    try await Task.sleep(for: .milliseconds(120))

    return bars(try await elements()) == before ? "Nothing scrolled; that edge is already reached, or nothing scrolls there." : "Scrolled."
  }

  /// Gives the artifact a fixed size, which the tab scales down to fit, and sets the appearance it sees.
  private func resize(_ input: JSONValue) throws -> String {
    var lines: [String] = []

    if let scheme = input["colorScheme"]?.string {
      let names = ["light": NSAppearance.Name.aqua, "dark": .darkAqua]
      guard scheme == "auto" || names[scheme] != nil else { throw ToolFailure("colorScheme is light, dark or auto.") }

      view.appearance = names[scheme].flatMap(NSAppearance.init(named:))
      lines.append("The artifact sees the \(scheme == "auto" ? "app's" : scheme) appearance.")
    }

    let presets = ["mobile": NSSize(width: 375, height: 812), "tablet": NSSize(width: 768, height: 1024)]
    let preset = input["preset"]?.string

    if preset == "desktop" {
      view.viewport = nil
      lines.append("The artifact fills the tab again.")
    } else if let size = preset.flatMap({ presets[$0] }) ?? input["width"]?.number.flatMap({ width in input["height"]?.number.map { NSSize(width: width, height: $0) } }) {
      guard size.width >= 100, size.height >= 100, size.width <= 2000, size.height <= 1500 else { throw ToolFailure("width is 100 to 2000 points and height 100 to 1500.") }

      view.viewport = size
      lines.append("The artifact is \(Int(size.width)) x \(Int(size.height)) points, scaled down in the tab when it is larger. Clear it with preset desktop when done.")
    } else if preset != nil || input["width"] != nil || input["height"] != nil {
      throw ToolFailure("Give preset desktop, mobile or tablet, or both width and height.")
    }

    guard !lines.isEmpty else { throw ToolFailure("Give a preset, a width and height, or a colorScheme.") }

    return lines.joined(separator: "\n")
  }
}
