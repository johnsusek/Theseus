import AppKit
import StagehandShared

/// The Private Desktop's setup checklist, in a small window sized by its rows: each item with its check, what to do about a failed
/// one, and Check Again.
@MainActor
final class DesktopSetupWindowController: NSWindowController {
  private let desktop: PrivateDesktop
  private let checklist = NSStackView()
  private var rows: [DesktopItem: (icon: NSImageView, fix: NSTextField)] = [:]
  private let checkAgain = NSButton(title: String(localized: .desktopCheckAgain), target: nil, action: nil)

  init(desktop: PrivateDesktop) {
    self.desktop = desktop
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
    super.init(window: window)

    buildChecklist()
    window.title = String(localized: .desktopSetupTitle)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.contentView = checklist
    window.layoutIfNeeded()
    window.center()
    window.setFrameAutosaveName("PrivateDesktopSetup")
    keepCurrent(self) { $0.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("DesktopSetupWindowController is built in code") }

  private func buildChecklist() {
    checklist.orientation = .vertical
    checklist.alignment = .leading
    checklist.spacing = 14
    checklist.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    checklist.widthAnchor.constraint(equalToConstant: 380).isActive = true
    // Above the priority a window keeps its size with, so the window's height follows the rows as fixes show and hide.
    checklist.setHuggingPriority(.defaultHigh, for: .vertical)

    for item in DesktopItem.allCases {
      let icon = NSImageView()
      icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
      let title = NSTextField(labelWithString: item.title)
      title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
      let fix = NSTextField(wrappingLabelWithString: "")
      fix.textColor = .secondaryLabelColor
      fix.preferredMaxLayoutWidth = 300
      fix.isSelectable = true
      let text = NSStackView(views: [title, fix])
      text.orientation = .vertical
      text.alignment = .leading
      text.spacing = 2
      text.setHuggingPriority(.defaultHigh, for: .vertical)
      let row = NSStackView(views: [icon, text])
      row.alignment = .firstBaseline
      row.spacing = 8
      row.setHuggingPriority(.defaultHigh, for: .vertical)
      checklist.addArrangedSubview(row)
      rows[item] = (icon, fix)
    }

    checkAgain.target = self
    checkAgain.action = #selector(checkAgain(_:))
    checkAgain.keyEquivalent = "\r"
    checklist.addArrangedSubview(checkAgain)
    checklist.setCustomSpacing(20, after: checklist.arrangedSubviews[DesktopItem.allCases.count - 1])
  }

  private func update() {
    let published = FileManager.default.fileExists(atPath: sharedRoot + "/install.sh")

    checkAgain.isEnabled = !desktop.isChecking

    for (item, row) in rows {
      let status = desktop.statuses[item] ?? .unchecked
      let symbol = switch status {
      case .passed: ("checkmark.circle.fill", NSColor.systemGreen, String(localized: .desktopCheckPassed))
      case .failed: ("xmark.circle.fill", NSColor.systemRed, String(localized: .desktopCheckFailed))
      case .unchecked: ("circle", NSColor.tertiaryLabelColor, String(localized: .desktopCheckUnchecked))
      }

      row.icon.image = NSImage(systemSymbolName: symbol.0, accessibilityDescription: symbol.2)
      row.icon.contentTintColor = symbol.1
      row.fix.stringValue = item.fix(user: desktop.user, agentPublished: published)
      row.fix.isHidden = status != .failed
    }
  }

  @objc private func checkAgain(_ sender: Any?) {
    Task { await desktop.check() }
  }
}
