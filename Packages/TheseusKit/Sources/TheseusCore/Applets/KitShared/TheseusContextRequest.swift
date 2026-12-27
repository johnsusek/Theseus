import Foundation

// TheseusCore and the applet kit both compile this file, so Theseus checks a request against the capability the kit names for it.

extension ContextRequest {
  /// The member that made the request, for the console, and the capability the request needs, nil for one every applet may make.
  var member: (name: String, capability: AppletCapability?) {
    switch self {
    case .insertIntoPrompt: ("insertIntoPrompt(_:)", nil)
    case .sendToClaude: ("sendToClaude(_:)", nil)
    case .open: ("open(_:)", nil)
    case .openTab: ("open(tab:)", nil)
    case .ask: ("ask(_:)", .ask)
    case .copy: ("copy(_:)", nil)
    case .pickFiles: ("pickFiles(types:multiple:)", nil)
    }
  }
}
