import Foundation

/// The conversation's strings that Theseus's menus and windows show too, as `.Shared.name`. A catalog's generated symbols are internal
/// to their module.
package extension LocalizedStringResource {
  enum Shared {
    package static var conversationNew: LocalizedStringResource { .conversationNew }
    package static var conversationLoadFailed: LocalizedStringResource { .conversationLoadFailed }
    package static var conversationPlaceholderReply: LocalizedStringResource { .conversationPlaceholderReply }
    package static var conversationSendFailed: LocalizedStringResource { .conversationSendFailed }
    package static var conversationStopFailed: LocalizedStringResource { .conversationStopFailed }
    package static var menuConversationAllow: LocalizedStringResource { .menuConversationAllow }
    package static var menuConversationCompact: LocalizedStringResource { .menuConversationCompact }
    package static var menuConversationDeny: LocalizedStringResource { .menuConversationDeny }
    package static var menuConversationEffort: LocalizedStringResource { .menuConversationEffort }
    package static var menuConversationFastMode: LocalizedStringResource { .menuConversationFastMode }
    package static var menuConversationModel: LocalizedStringResource { .menuConversationModel }
    package static var menuConversationShowAllHistory: LocalizedStringResource { .menuConversationShowAllHistory }
    package static var menuViewTranscript: LocalizedStringResource { .menuViewTranscript }
    package static var menuViewTranscriptEverything: LocalizedStringResource { .menuViewTranscriptEverything }
    package static var menuViewTranscriptNormal: LocalizedStringResource { .menuViewTranscriptNormal }
    package static var menuViewTranscriptVerbose: LocalizedStringResource { .menuViewTranscriptVerbose }
    package static var modelsLoadFailed: LocalizedStringResource { .modelsLoadFailed }
    package static var promptSend: LocalizedStringResource { .promptSend }
    package static var requestAllow: LocalizedStringResource { .requestAllow }
    package static var requestDeny: LocalizedStringResource { .requestDeny }
    package static var sidebarFolderFailed: LocalizedStringResource { .sidebarFolderFailed }
    package static var transcriptShowInViewer: LocalizedStringResource { .transcriptShowInViewer }
  }
}
