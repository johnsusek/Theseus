import Foundation

// TheseusCore and the applet kit both compile this file, so Theseus and the runner read a context's requests as the same types;
// the kit shows its host parts only to its host.

/// What a context asks of Theseus on behalf of a view in one window.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public enum ContextRequest: Codable, Sendable {
  case insertIntoPrompt(String)
  case open(URL)
  case openTab(String)
  case showList(String)
  case openWindow(String)
  case fetch(TheseusRequest)
  case ask(String)
  case copy(String)
  /// JPEG data of an applet's attachment, at most `size` pixels on the long edge.
  case thumbnail(path: String, size: Int)
  case trashAttachment(String)
}

/// An HTTPS request an applet makes through `theseus.fetch`, to a host its applet.json lists under `fetch`'s `hosts`.
public struct TheseusRequest: Codable, Sendable {
  public var url: URL
  public var method: String
  public var headers: [String: String]
  public var body: Data?

  public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
    self.url = url
    self.method = method
    self.headers = headers
    self.body = body
  }
}

/// What a `theseus.fetch` request got back.
public struct TheseusResponse: Codable, Sendable {
  public var status: Int
  public var headers: [String: String]
  public var body: Data

  public init(status: Int, headers: [String: String], body: Data) {
    self.status = status
    self.headers = headers
    self.body = body
  }
}
