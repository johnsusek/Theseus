import Foundation

// TheseusCore and the applet kit both compile this file, so Theseus checks a request against the capability the kit names for it.

extension ContextRequest {
  /// The member that made the request, for the console, and the capability the request needs, nil for one every applet may make.
  var member: (name: String, capability: AppletCapability?) {
    switch self {
    case .insertIntoPrompt: ("insertIntoPrompt(_:)", nil)
    case .open: ("open(_:)", .open)
    case .openTab: ("open(tab:)", nil)
    case .showList: ("show(list:)", nil)
    case .openWindow: ("openWindow(id:)", nil)
    case .fetch: ("fetch(_:)", .fetch)
    case .ask: ("ask(_:)", .ask)
    case .copy: ("copy(_:)", nil)
    case .thumbnail: ("AttachmentImage", nil)
    case .trashAttachment: ("trash(attachment:)", nil)
    }
  }
}
