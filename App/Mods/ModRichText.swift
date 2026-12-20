import AppKit
import ClaudeEngine
import ClaudeWorkspace
import SwiftUI
import TheseusCore
import TheseusRenderer

/// Text elements merged into one attributed string, each run styled by its own props on top of its parents'.
@MainActor
enum ModRichText {
  static let textTypes: Set<String> = ["Text", "span", "b", "div"]

  @MainActor
  struct Style {
    var size = ModStyle.font.pointSize
    var weight = Font.Weight.regular
    var mono = false
    var italic = false
    var tabular = false
    var color: Color?
    var background: Color?
    var underline = false
    var strikethrough = false
    var dim = false
    var inverse = false

    mutating func apply(_ node: ModNode) {
      if node.type == "b" || node["bold"]?.bool == true { weight = .bold }

      if let named = node["weight"]?.string { weight = Self.weights[named] ?? weight }

      if let size = node["size"] { self.size = size.number ?? size.string.flatMap { ModStyle.textSizes[$0] } ?? self.size }

      mono = node["mono"]?.bool ?? mono
      italic = node["italic"]?.bool ?? italic
      tabular = node["tabular"]?.bool ?? tabular
      underline = node["underline"]?.bool ?? underline
      strikethrough = node["strikethrough"]?.bool ?? strikethrough
      dim = node["dimColor"]?.bool ?? dim
      inverse = node["inverse"]?.bool ?? inverse
      color = ModStyle.color(node["color"]) ?? color
      background = ModStyle.color(node["backgroundColor"]) ?? background
    }

    static let weights: [String: Font.Weight] = ["thin": .thin, "light": .light, "normal": .regular, "regular": .regular, "medium": .medium, "semibold": .semibold, "bold": .bold, "heavy": .heavy, "black": .black]

    var attributes: AttributeContainer {
      var container = AttributeContainer()
      var font = Font.system(size: size, weight: weight, design: mono ? .monospaced : .default)

      if italic { font = font.italic() }

      if tabular { font = font.monospacedDigit() }

      container.font = font
      let foreground = dim ? Color(nsColor: .secondaryLabelColor) : color

      if inverse {
        container.foregroundColor = background ?? Color(nsColor: .windowBackgroundColor)
        container.backgroundColor = foreground ?? Color(nsColor: .labelColor)
      } else {
        container.foregroundColor = foreground
        container.backgroundColor = background
      }

      if underline { container.underlineStyle = .single }

      if strikethrough { container.strikethroughStyle = .single }

      return container
    }
  }

  /// Whether a node holds only strings and nested text elements.
  static func isText(_ node: ModNode) -> Bool {
    textTypes.contains(node.type) && node.children.allSatisfy { child in
      if case .node(let inner) = child { isText(inner) } else { true }
    }
  }

  static func attributed(_ node: ModNode, style: Style) -> AttributedString {
    var style = style
    style.apply(node)
    var result = AttributedString()

    for child in node.children {
      switch child {
      case .text(let text): result += AttributedString(text, attributes: style.attributes)
      case .node(let inner): result += attributed(inner, style: style)
      }
    }

    return result
  }
}

/// Selectable AppKit text, for Markdown and code that the transcript's renderer styles. Links go to `onLink`.
struct ModTextView: NSViewRepresentable {
  let text: NSAttributedString
  var wraps = true
  var onLink: (URL) -> Void = ModTextView.open

  /// Opens a web or mail link in its app. A mod's link with another scheme, such as file: or an app's own, could run something on one click.
  nonisolated static func open(_ url: URL) {
    guard externalLinkSchemes.contains(url.scheme?.lowercased() ?? "") else { return NSSound.beep() }

    NSWorkspace.shared.open(url)
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var onLink: (URL) -> Void = { _ in }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }

      onLink(url)
      return true
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSTextView {
    let view = NSTextView()

    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.delegate = context.coordinator
    return view
  }

  func updateNSView(_ view: NSTextView, context: Context) {
    context.coordinator.onLink = onLink

    if view.textStorage?.isEqual(to: text) != true { view.textStorage?.setAttributedString(text) }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
    let width = wraps ? proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? .greatestFiniteMagnitude : .greatestFiniteMagnitude
    let bounds = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    let height = ceil(bounds.height)

    nsView.textContainer?.containerSize = CGSize(width: wraps ? width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    return CGSize(width: wraps && width < .greatestFiniteMagnitude ? width : ceil(bounds.width), height: height)
  }
}

struct ModMarkdown: View {
  let node: ModNode
  let context: ModContext

  var body: some View {
    let color: NSColor = node["dimColor"]?.bool == true ? .secondaryLabelColor : .labelColor
    let pressable = node["pressableLinks"]

    ModTextView(text: ModText.markdown(node["text"]?.string ?? node.text, font: ModStyle.font, color: color)) { url in
      // With a press, the mod handles the links `pressableLinks` lists, or every link when it lists none.
      let presses = node.press != nil && (pressable?.array?.contains(.string(url.absoluteString)) ?? true)

      if presses, let surface = context.surface { surface.press(node, href: url.absoluteString) } else { ModTextView.open(url) }
    }
  }
}

struct ModCode: View {
  let node: ModNode

  var body: some View {
    let source = node["source"]?.string ?? node.text
    let path = node["path"]?.string
    let language = node["language"]?.string ?? path.map { URL(filePath: $0).pathExtension }
    let wraps = node["wrap"]?.bool ?? false
    let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    let text = node["format"]?.string == "diff" ? diff(source, font: font) : ModText.code(source, language: language, font: font)

    VStack(alignment: .leading, spacing: 4) {
      if let path { Text(path).font(.caption).foregroundStyle(.secondary) }

      if wraps {
        ModTextView(text: text)
      } else {
        ScrollView(.horizontal) { ModTextView(text: text, wraps: false) }
      }
    }
    .padding(8)
    .background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 6))
  }

  /// Added lines in green, removed lines in red, each on a tint of its color; the rest plain.
  private func diff(_ source: String, font: NSFont) -> NSAttributedString {
    let result = NSMutableAttributedString()

    for (index, line) in source.components(separatedBy: "\n").enumerated() {
      let color: NSColor = line.hasPrefix("+") ? .systemGreen : line.hasPrefix("-") ? .systemRed : .labelColor
      var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]

      if color != .labelColor { attributes[.backgroundColor] = color.withAlphaComponent(0.15) }

      if index > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: font])) }

      result.append(NSAttributedString(string: line, attributes: attributes))
    }

    return result
  }
}
