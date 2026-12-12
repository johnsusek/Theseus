import Foundation
import UniformTypeIdentifiers

/// One parsed HTTP request to an artifact's port.
public struct ArtifactRequest: Equatable, Sendable {
  public var method: String
  public var path: String
  public var headers: [String: String]
  public var body: Data

  /// Parses a request once its head and `Content-Length` body have all arrived; nil while more bytes are needed.
  public static func parse(_ data: Data) -> ArtifactRequest? {
    guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
    guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }

    let lines = head.components(separatedBy: "\r\n")
    let start = lines[0].split(separator: " ")
    guard start.count == 3 else { return nil }

    var headers: [String: String] = [:]

    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }

    // A negative length reads as no body, as one that is not a number does.
    let length = max(Int(headers["content-length"] ?? "0") ?? 0, 0)
    let body = data[end.upperBound...]
    guard body.count >= length else { return nil }

    let path = String(start[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
    return ArtifactRequest(method: String(start[0]), path: path.removingPercentEncoding ?? path, headers: headers, body: Data(body.prefix(length)))
  }

  public init(method: String, path: String, headers: [String: String], body: Data) {
    self.method = method
    self.path = path
    self.headers = headers
    self.body = body
  }
}

/// What the server does with a request: answer it, or hold the connection open as a change-event stream.
public enum ArtifactReply: Equatable, Sendable {
  case response(status: Int, type: String, body: Data)
  case events

  private static let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 500: "Internal Server Error"]

  public static func status(_ code: Int) -> ArtifactReply { .response(status: code, type: "text/plain; charset=utf-8", body: code == 204 ? Data() : Data((reasons[code] ?? "").utf8)) }

  public var head: Data {
    guard case .response(let status, let type, let body) = self else {
      return Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: keep-alive\r\n\r\n".utf8)
    }

    return Data("HTTP/1.1 \(status) \(Self.reasons[status] ?? "")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
  }
}

/// Routes requests for one artifact folder: its files, and the data bridge under `/_data/`.
///
/// - `GET /_data/<name>.json` reads a JSON file at the top of the folder, `PUT` replaces it with a valid JSON body.
/// - `GET /_data/events` streams a `change` event whenever a file in the folder changes.
///
/// Every request must name localhost on this port as its `Host`, which stops DNS rebinding. Bridge requests carrying an `Origin` must
/// come from this port, and a `PUT` must carry one, so other sites open in a browser cannot call the bridge.
public enum ArtifactRoutes {
  public static func reply(to request: ArtifactRequest, folder: URL, port: Int) -> ArtifactReply {
    let hosts = ["localhost:\(port)", "127.0.0.1:\(port)"]
    guard let host = request.headers["host"], hosts.contains(host) else { return .status(403) }

    if request.path.hasPrefix("/_data/") {
      let origin = request.headers["origin"]

      if let origin, !hosts.contains(where: { origin == "http://\($0)" }) { return .status(403) }

      return data(request, folder: folder, hasOrigin: origin != nil)
    }

    guard ["GET", "HEAD"].contains(request.method) else { return .status(405) }

    let relative = request.path.hasSuffix("/") ? request.path + "index.html" : request.path
    let parts = relative.split(separator: "/")
    guard !parts.contains(where: { $0.hasPrefix(".") }) else { return .status(404) }

    let file = parts.reduce(folder) { $0.appending(path: String($1)) }
    guard let body = try? Data(contentsOf: file) else { return .status(404) }

    let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    return .response(status: 200, type: type.hasPrefix("text/") ? type + "; charset=utf-8" : type, body: request.method == "HEAD" ? Data() : body)
  }

  private static func data(_ request: ArtifactRequest, folder: URL, hasOrigin: Bool) -> ArtifactReply {
    let name = String(request.path.dropFirst("/_data/".count))

    if name == "events" { return request.method == "GET" ? .events : .status(405) }

    guard name.hasSuffix(".json"), name.dropLast(5).allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }), name.count > 5 else { return .status(404) }

    let file = folder.appending(path: name)

    switch request.method {
    case "GET":
      guard let body = try? Data(contentsOf: file) else { return .status(404) }

      return .response(status: 200, type: "application/json", body: body)
    case "PUT":
      guard hasOrigin else { return .status(403) }
      guard (try? JSONSerialization.jsonObject(with: request.body, options: .fragmentsAllowed)) != nil else { return .status(400) }
      guard (try? request.body.write(to: file, options: .atomic)) != nil else { return .status(500) }

      return .status(204)
    default:
      return .status(405)
    }
  }
}
