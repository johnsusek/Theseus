import AppKit
import ClaudeEngine
import TheseusCore
import TheseusUI
import ToolPages

/// What the browser tools do to a tab's page, each answering in text the model reads.
extension LivePage: ToolPage {
  var heading: String { "\(title)  \(url?.absoluteString ?? "")" }
  var wording: PageWording { PageWording(units: "page px", pictured: "Tab \(id) as shown", sized: "page px", unmatched: "Nothing visible", hoverer: "The browser") }

  func tree(interactiveOnly: Bool, depth: Int?, under ref: Int?, limit: Int) async throws -> (text: String, isCut: Bool) {
    let result = try await ask(["op": "readPage", "filter": interactiveOnly ? "interactive" : "all", "maxChars": limit, "ref": ref ?? NSNull(), "depth": depth ?? NSNull(), "prefix": "", "viewport": false, "clip": NSNull()])

    return (result["text"]?.string ?? "", result["truncated"]?.bool == true)
  }

  func find(_ query: String) async throws -> [String] {
    let matches = try await ask(["op": "find", "name": query, "role": ""])["matches"]?.array ?? []

    return matches.map { match in
      "[ref=\(match["ref"]?.int ?? 0)] \(match["role"]?.string ?? "") \"\(match["name"]?.string ?? "")\" <\(match["tag"]?.string ?? "")>\(match["inViewport"]?.bool == false ? " (offscreen)" : "")\(match["disabled"]?.bool == true ? " (disabled)" : "")"
    }
  }

  func pageText(limit: Int) async throws -> (text: String, isCut: Bool) {
    let result = try await ask(["op": "pageText", "maxChars": limit, "format": "text", "ref": NSNull()])

    return (result["text"]?.string ?? "", result["truncated"]?.bool == true)
  }

  func reveal(_ ref: Int) async throws { try await ask(["op": "scrollIntoView", "ref": ref]) }

  /// Runs an input and says what it did to the page: the page it loaded, or the lines of the page that differ once it is still.
  func acting(_ input: () async throws -> String) async throws -> String {
    driving += 1
    defer { driving -= 1 }

    let address = url
    var isWatching = true

    do {
      try await ask(["op": "diffStart"])
    } catch {
      isWatching = false
    }

    let summary = try await input()
    let acted = ContinuousClock.now
    var lines = [summary]

    // A link or a form has started its load by the time the page has had the input; one a script schedules starts soon after.
    if try await loaded(startingWithin: .milliseconds(50)) {
      lines.append("The page loaded \(url?.absoluteString ?? "") (\(title)).")
    } else {
      if isWatching { lines.append(await changes(since: acted)) }
      if url != address { lines.append("The address is now \(url?.absoluteString ?? "").") }
    }

    return (lines + takeDialogNotes()).joined(separator: "\n")
  }

  /// What differs on the page since `diffStart`, read once it is still and its requests are done, or 2 s after the input.
  private func changes(since acted: ContinuousClock.Instant) async -> String {
    let waitMs = max(0, Int((Duration.seconds(2) - (.now - acted)) / .milliseconds(1)))
    let diff: JSONValue

    do {
      diff = try await ask(["op": "diff", "prefix": "", "waitMs": waitMs, "maxChars": 2000])
    } catch {
      return "Page changes not read: \(error.localizedDescription)"
    }

    if diff["started"]?.bool == false { return "The page was replaced, so read_page shows the new document." }

    if diff["tooLarge"]?.bool == true { return "The page is too large to diff; read_page shows it." }

    let counts = ["added", "changed", "removed"].compactMap { name in diff[name]?.int.flatMap { $0 > 0 ? "\($0) \(name)" : nil } }
    var lines = counts.isEmpty ? ["Page unchanged."] : ["Page changed: \(counts.joined(separator: ", "))"] + (diff["lines"]?.array ?? []).compactMap(\.string)

    if let omitted = diff["omitted"]?.int, omitted > 0 { lines.append("(\(omitted) more changed lines left out; read_page shows them)") }

    if let pending = diff["pending"]?.int, pending > 0 {
      lines.append("(\(pending) fetch or XHR requests were still loading 2 s after the input)")
    } else if diff["settled"]?.bool == false {
      lines.append("(the page was still changing 2 s after the input)")
    }

    return lines.joined(separator: "\n")
  }

  /// Starts the page's log of input events, which `delivered` reads.
  private func watchInput() async {
    do {
      try await ask(["op": "events", "clear": true, "arm": false, "watch": NSNull()])
    } catch {
      log.error("Could not start the page's input log: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Waits until the page has logged `count` events of `type` since `watchInput`. Input reaches the page a moment after it is sent, so what is
  /// read or sent next would otherwise get ahead of it. Input the page never logs, as when it loads another document, ends the wait.
  private func delivered(_ type: String, _ count: Int) async {
    let deadline = ContinuousClock.now + .seconds(1) + .milliseconds(10 * count)

    while ContinuousClock.now < deadline {
      let reply: JSONValue

      do {
        reply = try await ask(["op": "events", "clear": false, "arm": false, "watch": NSNull()])
      } catch {
        return
      }

      guard let events = reply["events"]?.array else { return }

      if events.filter({ $0["type"]?.string == type }).reduce(0, { $0 + ($1["count"]?.int ?? 1) }) >= count { return }

      do {
        try await Task.sleep(for: .milliseconds(15))
      } catch {
        return
      }
    }
  }

  /// Clicks a page point and waits for the page to have had the clicks.
  func click(at point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) async throws {
    await watchInput()
    try sendClick(at: point, clicks: clicks, modifiers: modifiers)
    await delivered("pointerup", clicks)
  }

  func drag(from start: CGPoint, to end: CGPoint) async throws {
    await watchInput()
    try await sendDrag(from: start, to: end)
    await delivered("pointerup", 1)
  }

  /// Presses keys in order and waits for the page to have had them. An editing command runs once the page has had the keys before it.
  func press(_ strokes: [KeyStroke]) async throws {
    await watchInput()

    for (index, stroke) in strokes.enumerated() {
      try send(stroke)
      guard let command = Self.editingCommand(for: stroke) else { continue }

      await delivered("keydown", index + 1)
      NSApp.sendAction(command, to: webView, from: nil)
    }

    await delivered("keydown", strokes.count)
  }

  /// Clicks a ref or a point. A ref is scrolled into view first and pressed where the press lands on it.
  func click(_ target: PageTarget, clicks: Int, isRight: Bool, modifiers: NSEvent.ModifierFlags) async throws -> PageClick {
    let ref: Int
    var spot: CGPoint?

    switch target {
    case .ref(let given):
      ref = given
    case .point(let point):
      spot = point
      ref = try await ask(["op": "refAt", "left": point.x, "top": point.y])["ref"]?.int ?? 0
    }

    let named = spot == nil
    let located = try await ask(["op": "locate", "ref": ref, "clip": NSNull(), "scroll": named])
    let described = located["hitDescription"]?.string ?? "ref \(ref)"

    if named, located["hitsTarget"]?.bool != true {
      throw ToolFailure(located["covered"]?.bool == true ? "ref \(ref) is under \(described); close what covers it, or click that." : "ref \(ref) has no point in view to click; read_page shows whether it is still there.")
    }

    // A pop-up select opens a menu that holds the app until someone picks from it.
    if !isRight, try await ask(["op": "inspect", "ref": ref])["kind"]?.string == "select" { throw ToolFailure("ref \(ref) is a pop-up menu; pick its option with form_input.") }

    // A real right click opens the web view's context menu, which holds the app the same way, so the page gets the events alone.
    if isRight {
      try await ask(["op": "syntheticClick", "ref": ref, "action": "right_click", "modifiers": [String]()])
      return .said("Right-clicked \(described) with untrusted events.")
    }

    let point = spot ?? CGPoint(x: located["point"]?["left"]?.number ?? 0, y: located["point"]?["top"]?.number ?? 0)

    try await click(at: point, clicks: clicks, modifiers: modifiers)
    return .clicked(described)
  }

  /// Scrolls the box under a point, or the page.
  func scroll(at point: CGPoint?, by offset: CGVector) async throws -> String {
    var request: [String: Any] = ["op": "scroll", "ref": NSNull(), "left": offset.dx, "top": offset.dy]

    if let point { request["ref"] = try await ask(["op": "refAt", "left": point.x, "top": point.y])["ref"]?.int ?? NSNull() }

    let result = try await ask(request)
    guard result["moved"]?.bool == true else { return "Nothing scrolled; that edge is already reached." }

    return "Scrolled. The page is at \(result["viewport"]?["scrollX"]?.int ?? 0), \(result["viewport"]?["scrollY"]?.int ?? 0)."
  }

  /// Sets a form control: text for a field, true or false for a checkbox or radio, an option's label or value for a select, a value for a date, time, color or slider.
  func setControl(_ ref: Int, to value: JSONValue) async throws -> String {
    let control = try await ask(["op": "inspect", "ref": ref])
    let kind = control["kind"]?.string ?? "other"
    let text = value.formText

    switch kind {
    case "checkbox", "radio":
      guard let wanted = value.bool ?? ["true": true, "false": false][text.lowercased()] else { throw ToolFailure("A \(kind) takes true or false.") }

      if control["checked"]?.bool != wanted {
        let located = try await ask(["op": "locate", "ref": ref, "clip": NSNull(), "scroll": true])

        // A hidden or covered box, the usual custom checkbox, gets the page's events alone, since a real click would land on something else.
        if located["hitsTarget"]?.bool == true {
          try await click(at: CGPoint(x: located["point"]?["left"]?.number ?? 0, y: located["point"]?["top"]?.number ?? 0))
        } else {
          try await ask(["op": "syntheticClick", "ref": ref, "action": "left_click", "modifiers": [String]()])
        }

        guard try await ask(["op": "inspect", "ref": ref])["checked"]?.bool == wanted else { throw ToolFailure("ref \(ref) did not change; click its label instead.") }
      }
    case "select", "listbox":
      let options = control["options"]?.array ?? []
      let matches = { (option: JSONValue) in [option["label"]?.string, option["value"]?.string].contains { $0?.caseInsensitiveCompare(text) == .orderedSame } }
      guard let index = options.firstIndex(where: matches) else {
        throw ToolFailure("No option is \(text). The options are: \(options.compactMap { $0["label"]?.string }.joined(separator: ", ")).")
      }

      try await ask(["op": "selectOption", "ref": ref, "index": index])
    case "text":
      try await ask(["op": "focus", "ref": ref])
      replaceFocusedText(with: text)
    case "date", "time", "datetime-local", "color", "slider":
      try await ask(["op": "setValue", "ref": ref, "value": text])
    default:
      throw ToolFailure("ref \(ref) is not a form control; click it or type into it with computer.")
    }

    // The page answers after it has taken the input, so this reads what the control holds now.
    let after = try await ask(["op": "inspect", "ref": ref])

    if after["secure"]?.bool == true { return "Set the password field." }

    if let checked = after["checked"]?.bool { return "The \(kind) is now \(checked ? "checked" : "unchecked")." }

    if let index = after["selectedIndex"]?.int, let options = after["options"]?.array, options.indices.contains(index), let label = options[index]["label"]?.string { return "Selected \(label)." }

    return "The control now holds \"\(after["value"]?.string ?? "")\"."
  }

  /// One line per message: level, text, and where it was logged.
  func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) async throws -> String {
    let result = try await ask(["op": "console", "onlyErrors": onlyErrors, "pattern": pattern ?? NSNull(), "limit": limit, "clear": false])
    guard result["capturing"]?.bool == true else { return "This page loaded without the console capture; reload it to read its console." }

    let entries = result["entries"]?.array ?? []
    guard !entries.isEmpty else { return onlyErrors ? "No errors in the console." : "The console is empty." }

    let lines = entries.map { entry in "[\(entry["level"]?.string ?? "log")] \(entry["text"]?.string ?? "")\(entry["source"]?.string.map { " (\($0))" } ?? "")" }
    let left = (result["matched"]?.int ?? entries.count) - entries.count

    return (lines + (left > 0 ? ["(\(left) earlier messages left out; raise limit to see them)"] : [])).joined(separator: "\n")
  }

  /// The page's loads, or with `id` the bodies of one fetch or XMLHttpRequest call.
  func requestsText(limit: Int, pattern: String?, id: Int?) async throws -> String {
    if let id {
      let result = try await ask(["op": "resourceBody", "id": id])
      guard let record = result["record"], record != .null else {
        return result["capturing"]?.bool == true ? "No body was kept for request \(id): only fetch and XMLHttpRequest calls have one." : "This page loaded without the request capture; reload it to read bodies."
      }

      let sent = record["requestBody"]?.string.map { "\nRequest body:\n\($0)" } ?? ""
      let body = record["responseBody"]?.string ?? "(\(record["note"]?.string ?? "no body"))"

      return "\(record["method"]?.string ?? "") \(record["url"]?.string ?? "") \(record["status"]?.int.map(String.init) ?? "")\nContent-Type: \(record["contentType"]?.string ?? "")\(sent)\nResponse body\(record["truncated"]?.bool == true ? " (cut)" : ""):\n\(body)"
    }

    let result = try await ask(["op": "resources", "pattern": pattern ?? NSNull(), "limit": limit])
    let resources = result["resources"]?.array ?? []
    guard !resources.isEmpty else { return "No requests\(pattern.map { " matching \($0)" } ?? "")." }

    let lines = resources.map { resource in
      "\(resource["id"]?.int ?? 0)  \(resource["status"]?.int.map(String.init) ?? "-")  \(resource["kind"]?.string ?? "")  \(resource["durationMs"]?.int ?? 0) ms  \(resource["url"]?.string ?? "")"
    }
    let left = (result["matched"]?.int ?? resources.count) - resources.count

    return (["requestId  status  kind  time  url"] + lines + (left > 0 ? ["(\(left) earlier requests left out; raise limit or give urlPattern)"] : [])).joined(separator: "\n")
  }
}
