import Foundation

/// What `theseus.fetch` may reach: HTTPS to a host the manifest lists, never an address on this Mac or its local network.
public enum FetchRules {
  public struct Refusal: LocalizedError, Equatable {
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
  public static func check(_ url: URL, hosts: [String]) throws {
    guard url.scheme?.lowercased() == "https" else { throw Refusal("fetch(_:) takes only https addresses, not \(url.absoluteString).") }
    guard url.user() == nil, url.password() == nil, let host = url.host(percentEncoded: false), !host.isEmpty else { throw Refusal("\(url.absoluteString) is not an address fetch(_:) takes.") }
    guard allows(host, in: hosts) else { throw Refusal("\(host) is not listed under fetch's hosts in artifact.json.") }
  }

  /// Whether a numeric address is on the public internet: not loopback, private, link-local, unique-local, shared, multicast or
  /// unspecified.
  public static func isPublic(_ address: String) -> Bool {
    var v4 = in_addr()
    var v6 = in6_addr()

    if inet_pton(AF_INET, address, &v4) == 1 { return isPublic(v4: [UInt8](withUnsafeBytes(of: v4.s_addr) { Array($0) })) }

    guard inet_pton(AF_INET6, address.split(separator: "%").first.map(String.init) ?? address, &v6) == 1 else { return false }

    let bytes = withUnsafeBytes(of: v6) { Array($0) }

    // An IPv4 address mapped into IPv6 is judged as IPv4.
    if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return isPublic(v4: Array(bytes[12..<16])) }

    if bytes.allSatisfy({ $0 == 0 }) { return false }
    if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return false }
    if bytes[0] & 0xfe == 0xfc { return false }
    if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return false }
    if bytes[0] == 0xff { return false }

    return true
  }

  private static func isPublic(v4 bytes: [UInt8]) -> Bool {
    switch (bytes[0], bytes[1]) {
    case (0, _), (10, _), (127, _), (169, 254), (192, 168): false
    case (172, 16...31), (100, 64...127): false
    case (224...255, _): false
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

        if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 { found.append(String(cString: name)) }

        next = info.pointee.ai_next
      }

      return found
    }.value
  }

  /// Refuses `host` when it resolves to no address or to any address that is not public.
  public static func checkAddresses(of host: String) async throws {
    let addresses = try await resolve(host)

    guard !addresses.isEmpty else { throw Refusal("\(host) did not resolve.") }

    if let local = addresses.first(where: { !isPublic($0) }) { throw Refusal("\(host) resolves to \(local), which fetch(_:) does not reach.") }
  }
}

/// One app's fetches: an ephemeral session with no cookies, credentials or cache, at most four requests at a time, each checked
/// before it connects, at every redirect, and against the address it connected to.
public actor AppFetcher {
  public struct Response: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
  }

  public static let byteLimit = 10 << 20
  public static let concurrentLimit = 4
  private let hosts: [String]
  private let session: URLSession
  private var running = 0

  public init(hosts: [String]) {
    self.hosts = hosts

    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForResource = 30
    configuration.connectionProxyDictionary = [:]
    session = URLSession(configuration: configuration)
  }

  deinit { session.invalidateAndCancel() }

  public func fetch(_ url: URL, method: String, headers: [String: String], body: Data?) async throws -> Response {
    guard running < Self.concurrentLimit else { throw FetchRules.Refusal("Four fetches are already running for this app.") }

    running += 1
    defer { running -= 1 }

    try FetchRules.check(url, hosts: hosts)
    try await FetchRules.checkAddresses(of: url.host(percentEncoded: false) ?? "")

    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = method
    request.httpBody = body

    for (name, value) in headers where !["cookie", "origin", "host"].contains(name.lowercased()) { request.setValue(value, forHTTPHeaderField: name) }

    let watch = Watch(hosts: hosts)
    let (bytes, response) = try await session.bytes(for: request, delegate: watch)
    var data = Data()

    for try await byte in bytes {
      data.append(byte)

      guard data.count <= Self.byteLimit else { throw FetchRules.Refusal("The response from \(url.host() ?? "") passed 10 MB.") }
    }

    if let refusal = watch.refusal { throw refusal }

    guard let remote = watch.remoteAddresses, !remote.isEmpty else { throw FetchRules.Refusal("The address \(url.host() ?? "") connected to is unknown, so the response was dropped.") }

    if let local = remote.first(where: { !FetchRules.isPublic($0) }) { throw FetchRules.Refusal("\(url.host() ?? "") connected to \(local), which fetch(_:) does not reach.") }

    guard let http = response as? HTTPURLResponse else { throw FetchRules.Refusal("\(url.absoluteString) did not answer over HTTP.") }

    let fields = http.allHeaderFields.reduce(into: [String: String]()) { fields, field in fields["\(field.key)"] = "\(field.value)" }

    return Response(status: http.statusCode, headers: fields, body: data)
  }

  /// Checks each redirect against the same rules and records the addresses the task connected to.
  private final class Watch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let hosts: [String]
    private let lock = NSLock()
    private var _refusal: FetchRules.Refusal?
    private var _remote: [String]?

    init(hosts: [String]) { self.hosts = hosts }

    var refusal: FetchRules.Refusal? { lock.withLock { _refusal } }
    var remoteAddresses: [String]? { lock.withLock { _remote } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
      guard let url = request.url else { return nil }

      do {
        try FetchRules.check(url, hosts: hosts)
        try await FetchRules.checkAddresses(of: url.host(percentEncoded: false) ?? "")
        return request
      } catch let refusal as FetchRules.Refusal {
        lock.withLock { _refusal = FetchRules.Refusal("A redirect to \(url.absoluteString) was refused: \(refusal.errorDescription ?? "")") }
        return nil
      } catch {
        lock.withLock { _refusal = FetchRules.Refusal("A redirect to \(url.absoluteString) was refused: \(error.localizedDescription)") }
        return nil
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
      let addresses = metrics.transactionMetrics.compactMap(\.remoteAddress)
      lock.withLock { _remote = addresses }
    }
  }
}
