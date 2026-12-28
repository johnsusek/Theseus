import Foundation

/// Starts the toggle id of a row whose click shows its file in the Viewer, before the file's path.
public let openFilePrefix = "open-file:"
/// Starts the toggle id of an Agent row, whose click shows its subagent's conversation, before the Agent call's id.
public let openAgentPrefix = "open-agent:"
/// A link to the session a prompt @-mentions, by its title.
public let sessionLinkScheme = "theseus-session"
/// The scheme of a link that toggles the element id after it, as a reply's `<details>` summary does.
public let toggleScheme = "theseus-toggle"
/// The scheme of a lens heading's link, which shows the turn whose number follows in the whole transcript.
public let turnLinkScheme = "theseus-turn"
/// The scheme of the link under a running background command, which shows its output in the bottom panel; the tool call's id follows.
public let shellLinkScheme = "theseus-shell"
/// The link at the end of the CLI's notice of a switch to another model, which switches back. The model cannot write it.
public let switchBackLink = "theseus-model:switch-back"
/// The schemes a link written by the model or a mod may hand to another app. Any other scheme could run an app's URL action on one click.
public let externalLinkSchemes: Set = ["http", "https", "mailto"]

/// Whether a link the model wrote stays clickable: a web or mail address, a file path, or one of Theseus's own links.
public func isAllowedLink(_ url: URL) -> Bool {
  guard let scheme = url.scheme?.lowercased() else { return true }

  // `Package.swift:12` parses as a URL with the scheme `package.swift`.
  if url.absoluteString.wholeMatch(of: /[^:\/]+:\d+(:\d+)?/) != nil { return true }

  return externalLinkSchemes.contains(scheme) || ["file", sessionLinkScheme, toggleScheme, turnLinkScheme, shellLinkScheme].contains(scheme)
}
