import Foundation

/// What the agent says to the person on an applet's behalf. The agent runs inside Theseus's bundle, which carries this module's strings
/// and none of the agent's own package.
package enum AppletHostText {
  package static func linkQuestion(name: String) -> String { String(localized: .appletHostLinkQuestion(name: name)) }
  package static var linkOpen: String { String(localized: .appletHostLinkOpen) }
  package static var linkCancel: String { String(localized: .appletHostLinkCancel) }
  package static var restoreFailed: String { String(localized: .appletHostRestoreFailed) }
  package static var triggerFailed: String { String(localized: .appletHostTriggerFailed) }
  package static var theseusMissing: String { String(localized: .appletHostTheseusMissing) }
  package static var theseusMissingDetail: String { String(localized: .appletHostTheseusMissingDetail) }
}
