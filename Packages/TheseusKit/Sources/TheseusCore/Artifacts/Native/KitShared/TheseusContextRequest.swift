import Foundation

// TheseusCore and the extension kit both compile this file, so Theseus checks a request against the capability the kit names for it.

extension ContextRequest {
  /// The member that made the request, for the console, and the capability the request needs, nil for one every artifact may make.
  var member: (name: String, capability: ArtifactCapability?) {
    switch self {
    case .transcript: ("transcript(of:)", .conversations)
    case .send: ("send(_:to:)", .conversations)
    case .startConversation: ("startConversation(prompt:)", .conversations)
    case .insertIntoPrompt: ("insertIntoPrompt(_:)", .conversations)
    // A file is the project's, which only an app that reads the project knows of.
    case .open(let url): ("open(_:)", url.isFileURL ? .conversations : .open)
    case .openConversation: ("open(conversation:)", .conversations)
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
