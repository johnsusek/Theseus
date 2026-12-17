import AppKit
import JavaScriptCore
import TheseusCore

/// Colors code with highlight.js, run in JavaScriptCore, in Atom One colors that follow light and dark mode.
public final class CodeHighlighter {
  public typealias Run = (range: NSRange, color: NSColor)

  @MainActor private static let transcript = CodeHighlighter()
  private static let editor = EditorHighlighter()

  private actor EditorHighlighter {
    private let highlighter = CodeHighlighter()

    func runs(_ code: String, language: String) -> [Run] {
      guard !Task.isCancelled else { return [] }

      return highlighter.runs(code, language: language)
    }
  }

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

  private lazy var hljs = Self.load()
  private static let light = rules("atom-one-light.css")
  private static let dark = rules("atom-one-dark.css")
  /// Each span's color by the classes of it and its outer spans, nil where the theme leaves it plain.
  private var colors: [String: NSColor?] = [:]
  private var cache: [Key: [Run]] = [:]
  private var cachedBytes = 0

  private init() {}

  /// The editor's colors are computed off the main actor with the same grammar and theme as transcript code.
  public static func editorRuns(_ code: String, language: String) async -> [Run] {
    await editor.runs(code, language: language)
  }

  /// `lines` as text in `font`, colored as `language`, which highlight.js reads as a name or an alias. Without a language it knows, the lines are plain.
  @MainActor static func lines(_ lines: [String], language: String?, font: NSFont, color: NSColor) -> [NSMutableAttributedString] {
    let colored = lines.map { NSMutableAttributedString(string: $0, attributes: [.font: font, .foregroundColor: color]) }
    guard let language, !language.isEmpty else { return colored }

    let runs = transcript.runs(lines.joined(separator: "\n"), language: language)
    var starts: [Int] = []
    var offset = 0

    for line in colored {
      starts.append(offset)
      offset += line.length + 1
    }

    // Each run colors the lines it reaches, from the last line starting at or before it, found by halving.
    for run in runs {
      var lower = 0
      var upper = starts.count - 1

      while lower < upper {
        let middle = (lower + upper + 1) / 2

        if starts[middle] <= run.range.location { lower = middle } else { upper = middle - 1 }
      }

      for index in lower..<colored.count {
        guard starts[index] < NSMaxRange(run.range) else { break }

        let overlap = NSIntersectionRange(run.range, NSRange(location: starts[index], length: colored[index].length))

        if overlap.length > 0 { colored[index].addAttribute(.foregroundColor, value: run.color, range: NSRange(location: overlap.location - starts[index], length: overlap.length)) }
      }
    }

    return colored
  }

  /// Whether highlight.js knows `language` as a name or an alias.
  private func knows(_ language: String) -> Bool { hljs?.invokeMethod("getLanguage", withArguments: [language])?.isObject == true }

  private static let scripts: [String]? = {
    var scripts: [String] = []

    for name in ["highlight.min.js", "output-language.js"] {
      guard let url = Bundle.module.url(forResource: name, withExtension: nil) else {
        log.error("\(name, privacy: .public) is missing; code shows without colors")
        return nil
      }

      do {
        scripts.append(try String(contentsOf: url, encoding: .utf8))
      } catch {
        log.error("\(name, privacy: .public) not read; code shows without colors: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }

    return scripts
  }()

  private static func load() -> JSValue? {
    guard let scripts, let context = JSContext() else { return nil }

    for script in scripts { context.evaluateScript(script) }

    if let exception = context.exception { log.error("highlight.js did not load: \(exception.toString() ?? "", privacy: .public)") }

    return context.objectForKeyedSubscript("hljs").flatMap { $0.isObject ? $0 : nil }
  }

  /// A stylesheet's rules that set a color on highlight.js's classes.
  private static func rules(_ name: String) -> [Rule] {
    guard let url = Bundle.module.url(forResource: name, withExtension: nil) else {
      log.error("\(name, privacy: .public) is missing; code shows without colors")
      return []
    }

    let css: String

    do {
      css = try String(contentsOf: url, encoding: .utf8)
    } catch {
      log.error("\(name, privacy: .public) not read; code shows without colors: \(error.localizedDescription, privacy: .public)")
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
  private func runs(_ code: String, language: String) -> [Run] {
    let key = Key(code: code, language: language)

    if let cached = cache[key] { return cached }

    guard !code.isEmpty, let hljs, knows(language) else { return [] }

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
  private func runs(html: String) -> (runs: [Run], length: Int)? {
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
        let color = colors[path] ?? Self.spanColor(classes, outer: stack.map(\.classes))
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
