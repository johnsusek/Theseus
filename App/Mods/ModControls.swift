import AppKit
import ClaudeEngine
import ClaudeWorkspace
import SwiftUI
import TheseusCore

struct ModButton: View {
  let node: ModNode
  let context: ModContext

  var body: some View {
    let label = node["label"]?.string ?? node.text
    let role: ButtonRole? = node["role"]?.string == "destructive" ? .destructive : nil
    let button = Button(label, role: role) { context.surface?.press(node) }
      .keyboardShortcut(node["role"]?.string == "dismiss" ? .cancelAction : node["hotkey"]?.string.flatMap(Self.shortcut))
      .foregroundStyle(node["dimColor"]?.bool == true ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))

    if node["plain"]?.bool == true || node["variant"]?.string == "plain" {
      button.buttonStyle(.plain)
    } else if node["variant"]?.string == "primary" {
      button.buttonStyle(.borderedProminent)
    } else {
      button
    }
  }

  /// A shortcut from text such as `cmd+k`, `ctrl+shift+r` or `return`. Nil for text it can't read.
  static func shortcut(_ text: String) -> KeyboardShortcut? {
    let modifierNames: [String: EventModifiers] = ["cmd": .command, "command": .command, "meta": .command, "ctrl": .control, "control": .control, "alt": .option, "option": .option, "opt": .option, "shift": .shift]
    let keyNames: [String: KeyEquivalent] = ["return": .return, "enter": .return, "escape": .escape, "esc": .escape, "space": .space, "tab": .tab, "delete": .delete, "backspace": .delete, "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow]
    let parts = text.lowercased().split(separator: "+").map(String.init)
    guard let last = parts.last else { return nil }

    var modifiers: EventModifiers = []

    for part in parts.dropLast() {
      guard let modifier = modifierNames[part] else { return nil }

      modifiers.insert(modifier)
    }

    if let key = keyNames[last] { return KeyboardShortcut(key, modifiers: modifiers) }

    guard last.count == 1, let character = last.first else { return nil }

    return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
  }
}

/// A text field that keeps what the user types while the mod draws again: a new tree replaces the text only when its `value`
/// differs from the last value sent or taken.
struct ModInput: View {
  let node: ModNode
  let context: ModContext
  @State private var text = ""
  @State private var known: String?
  @FocusState private var focused: Bool

  var body: some View {
    let rows = node["rows"]?.int ?? 1
    let placeholder = node["placeholder"]?.string ?? ""
    let label = node["label"]?.string

    VStack(alignment: .leading, spacing: 4) {
      if let label { Text(label) }

      HStack {
        TextField(placeholder, text: $text, axis: rows > 1 ? .vertical : .horizontal)
          .lineLimit(rows > 1 ? rows...rows : 1...1)
          .focused($focused)
          .onSubmit(submit)
          .accessibilityLabel(label ?? placeholder)

        if let submitLabel = node["submitLabel"]?.string { Button(submitLabel, action: submit) }
      }
    }
    .onAppear {
      take(node["value"]?.string)
      if node["autoFocus"]?.bool == true { focused = true }
    }
    .onChange(of: node["value"]?.string) { _, value in if value != known { take(value) } }
    .onChange(of: text) { _, value in
      guard value != known else { return }

      known = value
      context.surface?.input(node, submit: false, value: value, paneId: context.paneId)
    }
  }

  private func take(_ value: String?) {
    known = value ?? ""
    text = value ?? ""
  }

  private func submit() { context.surface?.input(node, submit: true, value: text, paneId: context.paneId) }
}

struct ModSelect: View {
  let node: ModNode
  let context: ModContext
  @State private var value = ""

  var body: some View {
    let options = (node["options"]?.array ?? []).compactMap { option in option["value"]?.string.map { ($0, option["label"]?.string ?? $0) } }
    let label = node["label"]?.string

    Picker(label ?? "", selection: $value) {
      ForEach(options, id: \.0) { option in Text(option.1).tag(option.0) }
    }
    .pickerStyle(.menu)
    .labelsHidden(label == nil)
    .fixedSize()
    .onAppear { value = node["value"]?.string ?? options.first?.0 ?? "" }
    .onChange(of: node["value"]?.string) { _, new in if let new { value = new } }
    .onChange(of: value) { old, new in
      guard old != new, new != node["value"]?.string else { return }

      context.surface?.select(node, value: new, paneId: context.paneId)
    }
  }
}

private extension View {
  @ViewBuilder func labelsHidden(_ hides: Bool) -> some View {
    if hides { labelsHidden() } else { self }
  }
}

struct ModLink: View {
  let node: ModNode
  let context: ModContext

  var body: some View {
    let href = node["href"]?.string ?? ""
    let label = node["label"]?.string ?? (node.text.isEmpty ? href : node.text)

    if node.press != nil {
      Button(label) { context.surface?.press(node, href: href) }.buttonStyle(.link)
    } else if let url = URL(string: href), externalLinkSchemes.contains(url.scheme?.lowercased() ?? "") {
      Link(label, destination: url)
    } else {
      Text(label)
    }
  }
}

struct ModProgress: View {
  let node: ModNode

  var body: some View {
    let total = max(node["max"]?.number ?? 1, .leastNonzeroMagnitude)
    let value = min(max(node["value"]?.number ?? 0, 0), total)

    let progress = ProgressView(value: value, total: total) {
      if let label = node["label"]?.string { Text(label) }
    } currentValueLabel: {
      if let text = node["valueText"]?.string { Text(text) }
    }

    // A nil tint takes the bar's track away with it.
    if let color = ModStyle.color(node["color"]) { progress.tint(color) } else { progress }
  }
}

struct ModSvg: View {
  let node: ModNode

  var body: some View {
    let width: CGFloat? = node.props["width"]?.number.map { CGFloat($0) }
    let height: CGFloat? = node.props["height"]?.number.map { CGFloat($0) }

    if let image = NSImage(data: Data((node["source"]?.string ?? "").utf8)) {
      Image(nsImage: image)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: width, height: height)
        .accessibilityLabel(node["alt"]?.string ?? "")
    } else {
      ModPlaceholder(type: node.type)
    }
  }
}
