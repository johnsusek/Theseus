import Foundation

/// What the agent says to the person on an applet's behalf, from this module's strings, since AppletHost has no catalog of its own.
package enum AppletHostText {
  package static func linkQuestion(name: String) -> String { String(localized: .appletHostLinkQuestion(name: name)) }
  package static var linkOpen: String { String(localized: .appletHostLinkOpen) }
  package static var linkCancel: String { String(localized: .appletHostLinkCancel) }
  package static var restoreFailed: String { String(localized: .appletHostRestoreFailed) }
  package static var triggerFailed: String { String(localized: .appletHostTriggerFailed) }
}
