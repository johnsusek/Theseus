import AppKit
import JavaScriptCore

/// Colors code with highlight.js, run in JavaScriptCore, in Atom One colors that follow light and dark mode.
@MainActor
enum CodeHighlighter {
  typealias Run = (range: NSRange, color: NSColor)

  private struct Key: Hashable {
    var code: String
    var language: String
  }

  /// A theme rule: the classes a span needs, the classes one of its outer spans needs, and the color it gets.
  private struct Rule {
    var classes: Set<String>
    var outer: Set<String>
    var color: NSColor
  }

  private final class BundleMarker {}

  /// The app's bundle, or the test bundle the sources are compiled into.
  private static let bundle = Bundle(for: BundleMarker.self)
  private static let hljs = load()
  private static let light = rules("atom-one-light.css")
  private static let dark = rules("atom-one-dark.css")
  /// Each span's color by the classes of it and its outer spans, nil where the theme leaves it plain.
  private static var colors: [String: NSColor?] = [:]
  private static var cache: [Key: [Run]] = [:]
  private static var cachedBytes = 0

  /// File extensions highlight.js does not take as language names or aliases.
  nonisolated private static let extensions = ["h": "objectivec", "m": "objectivec", "command": "bash", "entitlements": "xml", "htm": "xml"]

  /// The name highlight.js may know a file's language by: its extension, or the language that extension stands for.
  nonisolated static func language(ofFile path: String) -> String? {
    let ext = URL(filePath: path).pathExtension.lowercased()
    return ext.isEmpty ? nil : extensions[ext] ?? ext
  }

  /// The language an output reads as: JSON that parses, a unified diff, an XML document, or else the output grammar's errors, warnings and paths.
  nonisolated static func language(ofOutput text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first, let last = trimmed.last else { return nil }

    if (first == "{" && last == "}") || (first == "[" && last == "]"), (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil { return "json" }

    if trimmed.hasPrefix("diff --git ") || trimmed.contains("\ndiff --git ") || (trimmed.contains("\n+++ ") && trimmed.contains("\n@@ -")) { return "diff" }

    let start = trimmed.prefix(9).lowercased()

    if ["<?xml", "<!doctype", "<html", "<svg", "<plist"].contains(where: start.hasPrefix) { return "xml" }

    return "output"
  }

  /// `lines` as text in `font`, colored as `language`, which highlight.js reads as a name or an alias. Without a language it knows, the lines are plain.
  static func lines(_ lines: [String], language: String?, font: NSFont, color: NSColor) -> [NSMutableAttributedString] {
    let colored = lines.map { NSMutableAttributedString(string: $0, attributes: [.font: font, .foregroundColor: color]) }
    guard let language, !language.isEmpty else { return colored }

    let runs = runs(lines.joined(separator: "\n"), language: language)
    var start = 0

    for line in colored {
      let range = NSRange(location: start, length: line.length)

      for run in runs {
        let overlap = NSIntersectionRange(run.range, range)

        if overlap.length > 0 { line.addAttribute(.foregroundColor, value: run.color, range: NSRange(location: overlap.location - start, length: overlap.length)) }
      }

      start += line.length + 1
    }

    return colored
  }

  /// `code` as text in `font`, colored as `language`.
  static func text(_ code: String, language: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
    let text = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: color])

    for run in runs(code, language: language) { text.addAttribute(.foregroundColor, value: run.color, range: run.range) }

    return text
  }

  /// Whether highlight.js knows `language` as a name or an alias.
  static func knows(_ language: String) -> Bool { hljs?.invokeMethod("getLanguage", withArguments: [language])?.isObject == true }

  private static func load() -> JSValue? {
    guard let context = JSContext() else { return nil }

    for name in ["highlight.min.js", "output-language.js"] {
      guard let url = bundle.url(forResource: name, withExtension: nil), let script = try? String(contentsOf: url, encoding: .utf8) else {
        log.error("\(name, privacy: .public) is missing; code shows without colors")
        return nil
      }

      context.evaluateScript(script)
    }

    if let exception = context.exception { log.error("highlight.js did not load: \(exception.toString() ?? "", privacy: .public)") }

    return context.objectForKeyedSubscript("hljs").flatMap { $0.isObject ? $0 : nil }
  }

  /// A stylesheet's rules that set a color on highlight.js's classes.
  private static func rules(_ name: String) -> [Rule] {
    guard let url = bundle.url(forResource: name, withExtension: nil), let css = try? String(contentsOf: url, encoding: .utf8) else {
      log.error("\(name, privacy: .public) is missing; code shows without colors")
      return []
    }

    var rules: [Rule] = []

    for match in css.replacing(/\/\*.*?\*\//.dotMatchesNewlines(), with: "").matches(of: /([^{}]+)\{([^}]*)\}/) {
      guard let hex = match.2.firstMatch(of: /(?:^|;)color:#([0-9a-fA-F]{6})/)?.1, let value = Int(hex, radix: 16) else { continue }

      let color = NSColor(srgbRed: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)

      for selector in match.1.split(separator: ",") {
        let parts = selector.split(separator: " ").map { Set($0.split(separator: ".").map(String.init)) }
        guard parts.count <= 2, let classes = parts.last, classes.allSatisfy({ $0.hasPrefix("hljs-") || $0.hasSuffix("_") }) else { continue }

        rules.append(Rule(classes: classes, outer: parts.count == 2 ? parts[0] : [], color: color))
      }
    }

    return rules
  }

  /// The colored stretches of `code`. Text the theme leaves plain is left out, so it keeps the transcript's color.
  private static func runs(_ code: String, language: String) -> [Run] {
    let key = Key(code: code, language: language)

    if let cached = cache[key] { return cached }

    guard let hljs, knows(language) else { return [] }

    let options: [String: Any] = ["language": language, "ignoreIllegals": true]
    guard let html = hljs.invokeMethod("highlight", withArguments: [code, options])?.objectForKeyedSubscript("value")?.toString(), let parsed = runs(html: html), parsed.length == (code as NSString).length else {
      log.error("highlight.js could not color \(language, privacy: .public)")
      return []
    }

    if cachedBytes > 2_000_000 {
      cache = [:]
      cachedBytes = 0
    }

    cache[key] = parsed.runs
    cachedBytes += code.utf8.count
    return parsed.runs
  }

  /// The colored stretches of highlight.js's HTML, placed in the text it stands for, and that text's length. Nil for HTML it does not write.
  private static func runs(html: String) -> (runs: [Run], length: Int)? {
    var runs: [Run] = []
    var stack: [(classes: Set<String>, path: String, color: NSColor?)] = []
    var location = 0
    var rest = html[...]

    func add(_ length: Int) {
      defer { location += length }
      guard length > 0, let color = stack.last?.color else { return }

      if let last = runs.last, last.color === color, NSMaxRange(last.range) == location {
        runs[runs.count - 1].range.length += length
      } else {
        runs.append((NSRange(location: location, length: length), color))
      }
    }

    while let mark = rest.firstIndex(where: { $0 == "<" || $0 == "&" }) {
      add(rest[..<mark].utf16.count)
      rest = rest[mark...]

      if rest.hasPrefix("&") {
        // highlight.js escapes only &, <, >, " and ', each one character.
        guard let end = rest.firstIndex(of: ";") else { return nil }

        add(1)
        rest = rest[rest.index(after: end)...]
      } else if rest.hasPrefix("</span>"), !stack.isEmpty {
        stack.removeLast()
        rest = rest.dropFirst(7)
      } else if rest.hasPrefix("<span class=\""), let end = rest.firstRange(of: "\">") {
        let attribute = rest[rest.index(rest.startIndex, offsetBy: 13)..<end.lowerBound]
        let classes = Set(attribute.split(separator: " ").map(String.init))
        let path = (stack.last?.path ?? "") + ">" + attribute
        let color = colors[path] ?? spanColor(classes, outer: stack.map(\.classes))
        colors[path] = .some(color)
        stack.append((classes, path, color ?? stack.last?.color))
        rest = rest[end.upperBound...]
      } else {
        return nil
      }
    }

    add(rest.utf16.count)
    return (runs, location)
  }

  /// A span's color in both themes, or nil when neither colors it.
  private static func spanColor(_ classes: Set<String>, outer: [Set<String>]) -> NSColor? {
    func pick(_ rules: [Rule]) -> NSColor? {
      var best: (score: Int, color: NSColor)?

      // The most specific rule wins, and the later one of two as specific, as in CSS.
      for rule in rules where rule.classes.isSubset(of: classes) && (rule.outer.isEmpty || outer.contains { rule.outer.isSubset(of: $0) }) {
        let score = rule.classes.count + rule.outer.count

        if score >= best?.score ?? 0 { best = (score, rule.color) }
      }

      return best?.color
    }

    let picked = (pick(light), pick(dark))
    guard let lightColor = picked.0 ?? picked.1, let darkColor = picked.1 ?? picked.0 else { return nil }

    return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor }
  }
}
