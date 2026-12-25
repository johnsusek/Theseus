import AppKit
import ConversationKit
import TheseusUI

/// The jump bar across the top of the conversation: the project, then the conversation on screen.
final class ConversationJumpBar: JumpBar {
  var project: JumpBarSegment { segments[0] }
  var session: JumpBarSegment { segments[1] }

  func show(project name: String, icon: NSImage, session title: String) {
    let projectItem = NSMenuItem(title: name, action: nil, keyEquivalent: "")
    projectItem.image = icon
    show([projectItem, NSMenuItem(title: title, action: nil, keyEquivalent: "")])
    project.toolTip = withShortcut(String(localized: .toolbarSwitchProject), #selector(ProjectWindowController.switchProject(_:)))
    session.toolTip = withShortcut(String(localized: .toolbarSwitchSession), #selector(ProjectWindowController.switchSession(_:)))
  }
}
