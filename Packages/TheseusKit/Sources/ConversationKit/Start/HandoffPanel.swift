import AppKit
import TheseusCore

extension StartPanel {
  /// The panel for one handoff: its file, which opens in the Viewer, when it last changed, and a button that starts each open task, or
  /// Continue Work when it lists none.
  convenience init(handoff: Handoff, open: @escaping (URL) -> Void, send: @escaping (String) -> Void) {
    let file = NSButton(title: handoff.file.lastPathComponent, target: nil, action: nil)
    file.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
    file.isBordered = false
    file.imagePosition = .imageLeading
    file.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    file.setContentHuggingPriority(.required, for: .horizontal)
    file.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let date = NSTextField(labelWithString: handoff.modified?.formatted(.relative(presentation: .named)) ?? "")
    date.textColor = .secondaryLabelColor
    date.setContentCompressionResistancePriority(.required, for: .horizontal)

    self.init(label: String(localized: .startHandoff), header: [file, NSView(), date])
    bind(file) { open(handoff.file) }

    let path = handoff.file.path
    let tasks = handoff.tasks.prefix(Handoff.shownTasks)

    if tasks.isEmpty {
      let prompt = String(localized: .startPromptContinue(path: path))
      addButton(String(localized: .startContinueWork), detail: nil) { send(prompt) }
      return
    }

    for task in tasks {
      let prompt = String(localized: .startPromptTask(path: path, task: task.text))
      addButton(task.title, detail: task.text) { send(prompt) }
    }
  }
}
