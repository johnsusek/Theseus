import AppKit
import TheseusCore

/// The Coach pane's Skills view: the text /skill-doctor printed, read-only and selectable.
final class CoachSkills: NSViewController {
  private let scroll = NSTextView.scrollableTextView()
  private var text: NSTextView { scroll.documentView as! NSTextView }

  override func loadView() {
    text.isEditable = false
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    text.textContainerInset = NSSize(width: 12, height: 10)
    view = scroll
  }

  func show(_ state: SkillUsage.State) {
    loadViewIfNeeded()

    switch state {
    case .idle, .running: text.string = String(localized: .projectsCoachSkillsRunning)
    case .report(let report): text.string = report
    case .failed(let reason): text.string = String(localized: .projectsCoachSkillsFailed(reason: reason))
    }

    text.textColor = state.isReport ? .labelColor : .secondaryLabelColor
  }
}

private extension SkillUsage.State {
  var isReport: Bool {
    if case .report = self { return true }

    return false
  }
}
