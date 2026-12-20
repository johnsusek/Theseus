import AppKit
import ClaudeEngine
import TheseusCore
import TheseusUI

/// The tools every `ToolPage` answers: read_page, find, get_page_text, form_input, read_console_messages and computer. Decodes
/// their arguments, applies the clamps and writes the replies the model reads.
@MainActor
enum PageTools {
  /// The widest picture a tool hands the model; a wider page is scaled down to it.
  private static let widestPicture = 1568.0
  static let tools: Set<BrowserTools.Tool> = [.readPage, .find, .getPageText, .formInput, .readConsoleMessages, .computer]

  static func run(_ tool: BrowserTools.Tool, _ input: JSONValue, on page: some ToolPage) async throws -> HostToolResult {
    switch tool {
    case .readPage:
      let limit = input["max_chars"]?.int ?? 50000
      let tree = try await page.tree(interactiveOnly: input["filter"]?.string == "interactive", depth: input["depth"]?.int, under: try input["ref_id"].map { try ref($0) }, limit: limit)

      return HostToolResult("\(page.heading)\n\(tree.text)\(tree.isCut ? "\n(cut at \(limit) characters; read a part with ref_id or raise max_chars)" : "")")
    case .find:
      let query = try input.text("query")
      let lines = try await page.find(query)
      guard !lines.isEmpty else { return HostToolResult("\(page.wording.unmatched) is named \"\(query)\".") }

      return HostToolResult(lines.joined(separator: "\n"))
    case .getPageText:
      let limit = input["max_chars"]?.int ?? 50000
      let text = try await page.pageText(limit: limit)

      return HostToolResult("\(page.heading)\n\(text.text)\(text.isCut ? "\n(cut at \(limit) characters)" : "")")
    case .formInput:
      let ref = try Self.ref(input["ref"])
      guard let value = input["value"] else { throw ToolFailure("form_input needs a value.") }

      return HostToolResult(try await page.acting { try await page.setControl(ref, to: value) })
    case .readConsoleMessages:
      return HostToolResult(try await page.consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case .computer:
      return try await computer(input, on: page)
    default:
      throw ToolFailure("\(tool.rawValue) is not a page tool.")
    }
  }

  private static func computer(_ input: JSONValue, on page: some ToolPage) async throws -> HostToolResult {
    let action = try input.text("action")

    switch action {
    case "left_click", "double_click", "triple_click", "right_click":
      let clicks = ["double_click": 2, "triple_click": 3][action] ?? 1
      let isRight = action == "right_click"
      let verb = isRight ? "Right-clicked" : ["Clicked", "Double-clicked", "Triple-clicked"][clicks - 1]
      let target: PageTarget

      if let value = input["ref"], value != .null {
        target = .ref(try ref(value))
      } else {
        target = .point(try point(input["coordinate"]))
      }

      let modifiers = try BrowserKeys.flags(input["modifiers"]?.string ?? "")

      return HostToolResult(try await page.acting {
        switch try await page.click(target, clicks: clicks, isRight: isRight, modifiers: modifiers) {
        case .clicked(let what): return "\(verb) \(what)."
        case .said(let reply): return reply
        }
      })
    case "type":
      let text = try input.text("text")

      return HostToolResult(try await page.acting {
        try await page.press(text.map(BrowserKeys.stroke(typing:)))
        return "Typed \(text.count) characters."
      })
    case "key":
      let text = try input.text("text")
      let strokes = try text.split(separator: " ").map { try BrowserKeys.stroke(named: String($0)) }
      let times = max(1, min(input["repeat"]?.int ?? 1, 100))

      return HostToolResult(try await page.acting {
        try await page.press(Array(repeating: strokes, count: times).flatMap(\.self))
        return "Pressed \(text)\(times > 1 ? " \(times) times" : "")."
      })
    case "left_click_drag":
      let start = try point(input["start_coordinate"], "start_coordinate")
      let end = try point(input["coordinate"])

      return HostToolResult(try await page.acting {
        try await page.drag(from: start, to: end)
        return "Dragged from (\(Int(start.x)), \(Int(start.y))) to (\(Int(end.x)), \(Int(end.y)))."
      })
    case "scroll":
      let distance = Double(input["scroll_amount"]?.int ?? 3) * 100
      let offsets = ["up": CGVector(dx: 0, dy: -distance), "down": CGVector(dx: 0, dy: distance), "left": CGVector(dx: -distance, dy: 0), "right": CGVector(dx: distance, dy: 0)]
      guard let offset = offsets[input["scroll_direction"]?.string ?? ""] else { throw ToolFailure("scroll_direction must be up, down, left or right.") }

      return HostToolResult(try await page.scroll(at: try input["coordinate"].map { try point($0) }, by: offset))
    case "scroll_to":
      let ref = try Self.ref(input["ref"])

      try await page.reveal(ref)
      return "Scrolled ref \(ref) into view."
    case "wait":
      try await Task.sleep(for: .seconds(max(0, min(input["duration"]?.number ?? 1, 10))))
      return "Waited."
    case "screenshot":
      let shot = try await page.picture(of: nil, scale: 1)
      let wording = page.wording
      let scaled = shot.scale < 1 ? "; shown at \(Int(shot.scale * 100))%, so multiply its pixels by \(String(format: "%.2f", 1 / shot.scale)) for \(wording.pictureUnits)" : ""

      return HostToolResult("\(wording.pictured), \(Int(shot.size.width)) x \(Int(shot.size.height)) \(wording.units)\(scaled).", images: [shot.image])
    case "zoom":
      guard let region = input["region"]?.array?.compactMap(\.number), region.count == 4, region[2] > region[0], region[3] > region[1] else { throw ToolFailure("region must be [x0, y0, x1, y1] in \(page.wording.units).") }

      let shot = try await page.picture(of: CGRect(x: region[0], y: region[1], width: region[2] - region[0], height: region[3] - region[1]), scale: 2)

      return HostToolResult("That region at \(Int(shot.scale * 100))%.", images: [shot.image])
    default:
      throw ToolFailure(action == "hover" ? "\(page.wording.hoverer) cannot hover; click the element, or read what it would show with read_page." : "computer has no action named \(action).")
    }
  }

  /// Throws for a count below zero, which no tool takes; on a scene such a count would reach `prefix` or `suffix`, which trap on it.
  static func checkCounts(_ input: JSONValue) throws {
    for key in ["max_chars", "limit", "lines", "depth", "repeat"] where (input[key]?.int ?? 0) < 0 {
      throw ToolFailure("\(key) must be 0 or more.")
    }
  }

  /// A ref as the tools write it: 12, "12", "ref_12" or "[ref=12]".
  static func ref(_ value: JSONValue?) throws -> Int {
    if let number = value?.int { return number }

    guard let text = value?.string, let number = Int(text.filter(\.isNumber)) else { throw ToolFailure("Give a ref from read_page or find, such as 12.") }

    return number
  }

  static func point(_ value: JSONValue?, _ name: String = "coordinate") throws -> CGPoint {
    guard let pair = value?.array, pair.count == 2, let left = pair[0].number, let top = pair[1].number else { throw ToolFailure("\(name) must be [x, y] in page px.") }

    return CGPoint(x: left, y: top)
  }

  /// `picture` as the PNG a tool hands the model, one pixel per point of its size times `scale`, or fewer when that is wider than
  /// `widestPicture`, with its size and the scale it was drawn at.
  static func png(_ picture: NSImage, scale: Double) throws -> (image: HostToolImage, size: NSSize, scale: Double) {
    let fitted = min(scale, widestPicture / max(picture.size.width, 1))
    let size = NSSize(width: (picture.size.width * fitted).rounded(), height: (picture.size.height * fitted).rounded())

    guard size.width >= 1, size.height >= 1,
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw ToolFailure("There is nothing with a size to draw.") }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    picture.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()

    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ToolFailure("The picture could not be made a PNG.") }

    return (HostToolImage(data: data, mimeType: "image/png"), picture.size, fitted)
  }
}

extension JSONValue {
  /// A required string argument.
  func text(_ key: String) throws -> String {
    guard let value = self[key]?.string else { throw ToolFailure("\(key) is required.") }

    return value
  }
}
