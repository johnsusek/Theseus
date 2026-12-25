/// What an applet may do beyond its own folder, declared by its raw value under `capabilities` in its applet.json. TheseusCore and
/// the applet kit both compile this file, so Theseus, the runner and the kit name every capability alike; the kit shows it only to
/// its host.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public enum AppletCapability: String, CaseIterable, Codable, Sendable {
  /// Opening http and https links in the Viewer.
  case open
  /// Its own connections to any host and port, this Mac and the local network included, through URLSession, AVPlayer, WKWebView or
  /// sockets.
  case internet
  /// Short questions to Claude with no tools, up to 50 a day.
  case ask
}
