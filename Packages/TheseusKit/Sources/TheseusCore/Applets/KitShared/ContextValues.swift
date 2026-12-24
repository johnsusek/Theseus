import Foundation

// TheseusCore and the applet kit both compile this file, so Theseus and the runner read a context's requests as the same types;
// the kit shows its host parts only to its host.

/// What a context asks of Theseus on behalf of a view in one window.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public enum ContextRequest: Codable, Sendable {
  /// Adds text to the shown conversation's prompt without sending it.
  case insertIntoPrompt(String)
  /// Shows an http or https page in the Viewer; needs ``AppletCapability/open``.
  case open(URL)
  /// Opens the applet's own Viewer tab with this mount id.
  case openTab(String)
  /// Shows the applet's own sidebar list with this mount id.
  case showList(String)
  /// Opens the applet's window with this mount id.
  case openWindow(String)
  /// Sends an HTTPS request; needs ``AppletCapability/fetch``.
  case fetch(TheseusRequest)
  /// Asks Claude a short question with no tools; needs ``AppletCapability/ask``.
  case ask(String)
  /// Puts text on the clipboard.
  case copy(String)
  /// JPEG data of an applet's attachment, at most `size` pixels on the long edge.
  case thumbnail(path: String, size: Int)
  /// Moves the attachment at this path to the Trash.
  case trashAttachment(String)
}

/// An HTTPS request an applet makes through `theseus.fetch`, to a host its applet.json lists under `fetch`'s `hosts`.
public struct TheseusRequest: Codable, Sendable {
  /// The HTTPS address to fetch.
  public var url: URL
  /// The HTTP method.
  public var method: String
  /// The request headers by name; Theseus drops cookie, origin, host and other headers it sets itself.
  public var headers: [String: String]
  /// The request body, dropped for `HEAD`.
  public var body: Data?

  /// Makes a request; the defaults are a `GET` with no headers or body.
  public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
    self.url = url
    self.method = method
    self.headers = headers
    self.body = body
  }
}

/// What a `theseus.fetch` request got back.
public struct TheseusResponse: Codable, Sendable {
  /// The HTTP status code.
  public var status: Int
  /// The response headers by name.
  public var headers: [String: String]
  /// The response body.
  public var body: Data

  /// Makes a response from its parts.
  public init(status: Int, headers: [String: String], body: Data) {
    self.status = status
    self.headers = headers
    self.body = body
  }
}
