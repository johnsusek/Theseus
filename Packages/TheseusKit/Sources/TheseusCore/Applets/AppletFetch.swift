import Foundation

/// What `theseus.fetch` may reach: HTTPS to a host the manifest lists, never an address on this Mac or its local network.
public enum FetchRules {
  /// Why a fetch was refused, as the applet sees it.
  public struct Refusal: LocalizedError, Equatable {
    /// The refusal's message.
    public let errorDescription: String?

    init(_ message: String) { errorDescription = message }
  }

  /// Whether `host` is one of `hosts`, or a subdomain of a `*.` entry.
  public static func allows(_ host: String, in hosts: [String]) -> Bool {
    let host = host.lowercased()

    return hosts.contains { entry in
      guard entry.hasPrefix("*.") else { return entry == host }

      return host.hasSuffix(entry.dropFirst())
    }
  }

  /// Refuses a URL that is not HTTPS to a listed host.
  @discardableResult
  public static func check(_ url: URL, hosts: [String]) throws -> String {
    guard url.scheme?.lowercased() == "https" else { throw Refusal("fetch(_:) takes only https addresses, not \(url.absoluteString).") }
    guard url.user() == nil, url.password() == nil, let host = url.host(percentEncoded: false), !host.isEmpty else { throw Refusal("\(url.absoluteString) is not an address fetch(_:) takes.") }
    guard AppletGrants.isHostName(Substring(host.lowercased())), allows(host, in: hosts) else { throw Refusal("\(host) is not listed under fetch's hosts in applet.json.") }
    guard url.port.map({ (1...65535).contains($0) }) ?? true else { throw Refusal("Invalid fetch port.") }
    return host
  }

  /// Whether a numeric address is on the public internet: not loopback, private, link-local, site-local, unique-local, shared,
  /// benchmarking, documentation, protocol assignment, Teredo, discard, multicast or unspecified.
  public static func isPublic(_ address: String) -> Bool {
    var v4 = in_addr()
    var v6 = in6_addr()

    if inet_pton(AF_INET, address, &v4) == 1 { return isPublic(v4: [UInt8](withUnsafeBytes(of: v4.s_addr) { Array($0) })) }

    guard inet_pton(AF_INET6, address.split(separator: "%").first.map(String.init) ?? address, &v6) == 1 else { return false }

    let bytes = withUnsafeBytes(of: v6) { Array($0) }

    // An IPv4 address carried in IPv6 is judged as IPv4: mapped (::ffff:0:0/96), translated (::ffff:0:0:0/96), compatible (::/96, which
    // holds :: and ::1), NAT64 (64:ff9b::/96) and 6to4 (2002::/16). Local-use NAT64 (64:ff9b:1::/48) reaches only the local network's
    // translator.
    if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return isPublic(v4: Array(bytes[12..<16])) }
    if bytes[0..<8].allSatisfy({ $0 == 0 }), bytes[8..<12] == [0xff, 0xff, 0, 0] { return isPublic(v4: Array(bytes[12..<16])) }
    if bytes[0..<12].allSatisfy({ $0 == 0 }) { return isPublic(v4: Array(bytes[12..<16])) }
    if bytes[0..<4] == [0, 0x64, 0xff, 0x9b], bytes[4..<12].allSatisfy({ $0 == 0 }) { return isPublic(v4: Array(bytes[12..<16])) }
    if bytes[0..<6] == [0, 0x64, 0xff, 0x9b, 0, 1] { return false }
    if bytes[0] == 0x20, bytes[1] == 0x02 { return isPublic(v4: Array(bytes[2..<6])) }

    // Teredo (2001::/32), documentation (2001:db8::/32), discard (100::/64), unique-local (fc00::/7), link-local (fe80::/10),
    // site-local (fec0::/10) and multicast (ff00::/8).
    if bytes[0..<4] == [0x20, 0x01, 0, 0] || bytes[0..<4] == [0x20, 0x01, 0x0d, 0xb8] { return false }
    if bytes[0] == 1, bytes[1..<8].allSatisfy({ $0 == 0 }) { return false }
    if bytes[0] & 0xfe == 0xfc { return false }
    if bytes[0] == 0xfe, bytes[1] & 0x80 == 0x80 { return false }
    if bytes[0] == 0xff { return false }

    return true
  }

  private static func isPublic(v4 bytes: [UInt8]) -> Bool {
    switch (bytes[0], bytes[1], bytes[2]) {
    case (0, _, _), (10, _, _), (127, _, _), (169, 254, _), (192, 168, _): false
    case (172, 16...31, _), (100, 64...127, _), (198, 18...19, _): false
    case (192, 0, 0), (192, 0, 2), (198, 51, 100), (203, 0, 113): false
    case (224...255, _, _): false
    default: true
    }
  }

  /// The addresses `host` resolves to now.
  public static func resolve(_ host: String) async throws -> [String] {
    try await Task.detached {
      var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
      var first: UnsafeMutablePointer<addrinfo>?

      guard getaddrinfo(host, "443", &hints, &first) == 0, let first else { throw Refusal("\(host) did not resolve.") }
      defer { freeaddrinfo(first) }

      var found: [String] = []
      var next: UnsafeMutablePointer<addrinfo>? = first

      while let info = next {
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))

        if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
          found.append(String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        }

        next = info.pointee.ai_next
      }

      return found
    }.value
  }

  /// Returns the addresses the transport may use for this request.
  static func publicAddresses(of host: String) async throws -> [String] {
    let addresses: [String]

    do {
      addresses = try await resolve(host)
    } catch {
      throw Refusal("Could not connect to the fetch host.")
    }

    guard !addresses.isEmpty, addresses.allSatisfy({ !$0.contains("%") && isPublic($0) }) else {
      throw Refusal("Could not connect to the fetch host.")
    }

    return addresses
  }
}

/// One applet's fetches, with at most four requests at a time and no shared cookies, credentials or cache.
public actor AppletFetcher {
  /// A fetch's final response, after any redirects.
  public struct Response: Sendable {
    /// The HTTP status code.
    public var status: Int
    /// The response headers by name.
    public var headers: [String: String]
    /// The response body.
    public var body: Data
  }

  /// The largest response body a fetch takes, 10 MB.
  public static let byteLimit = 10 << 20
  /// How many fetches may run at once for one applet.
  public static let concurrentLimit = 4
  private let hosts: [String]
  private var running = 0

  /// Makes a fetcher that reaches only `hosts`, as the manifest lists them.
  public init(hosts: [String]) { self.hosts = hosts }

  /// Sends one request and follows up to 10 redirects, checking every hop's host against the list and its addresses against this
  /// Mac's networks. Gives up after 30 seconds in all; refuses a call while ``concurrentLimit`` others run.
  public func fetch(_ url: URL, method: String, headers: [String: String], body: Data?) async throws -> Response {
    guard running < Self.concurrentLimit else { throw FetchRules.Refusal("Four fetches are already running for this applet.") }

    running += 1
    defer { running -= 1 }

    let deadline = ContinuousClock.now + .seconds(30)
    var request = try FetchRequest(url: url, method: method, headers: headers, body: body)

    for hop in 0...10 {
      try Task.checkCancellation()
      let host = try FetchRules.check(request.url, hosts: hosts)
      let addresses = try await FetchRules.publicAddresses(of: host)
      let remaining = (deadline - ContinuousClock.now).components
      let milliseconds = remaining.seconds * 1_000 + remaining.attoseconds / 1_000_000_000_000_000

      guard milliseconds > 0 else { throw FetchRules.Refusal("Could not connect to the fetch host.") }

      let result = try await AppletFetchTransport.perform(request, host: host, addresses: addresses, milliseconds: Int(milliseconds))

      guard let location = result.redirect else { return result.response }
      guard hop < 10, let target = URL(string: location) else { throw FetchRules.Refusal("The fetch redirect could not be followed.") }

      request.follow(target, status: result.response.status)
    }

    throw FetchRules.Refusal("The fetch redirect could not be followed.")
  }
}

struct FetchRequest: Sendable {
  var url: URL
  var method: String
  var headers: [String: String]
  var body: Data?

  init(url: URL, method: String, headers: [String: String], body: Data?) throws {
    let excluded = ["cookie", "origin", "host", "connection", "content-length", "transfer-encoding", "proxy-authorization"]

    guard Self.isToken(method), !method.isEmpty, method.uppercased() != "CONNECT" else { throw FetchRules.Refusal("Invalid fetch method.") }

    var fields: [String: String] = [:]

    for (name, value) in headers {
      let key = name.lowercased()
      guard !excluded.contains(key) else { continue }
      guard Self.isToken(name), !name.isEmpty, value.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }), fields[key] == nil else {
        throw FetchRules.Refusal("Invalid fetch header.")
      }

      fields[key] = value
    }

    self.url = url
    self.method = method
    self.headers = fields
    self.body = method.uppercased() == "HEAD" ? nil : body
  }

  mutating func follow(_ target: URL, status: Int) {
    // Any header an applet sets can carry a credential, such as x-api-key, so another origin gets only the ones that describe the request.
    if url.host()?.lowercased() != target.host()?.lowercased() || (url.port ?? 443) != (target.port ?? 443) {
      headers = headers.filter { ["accept", "accept-language", "content-language", "content-type", "content-encoding", "user-agent"].contains($0.key) }
    }

    if (status == 303 && method.uppercased() != "HEAD") || ([301, 302].contains(status) && method.uppercased() == "POST") {
      method = "GET"
      body = nil
      headers["content-type"] = nil
      headers["content-encoding"] = nil
    }

    url = target
  }

  private static func isToken(_ value: String) -> Bool {
    value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "!#$%&'*+-.^_`|~".utf8.contains($0) }
  }
}
