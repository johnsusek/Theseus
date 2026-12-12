import Foundation
import Testing
import TheseusCore

@MainActor
@Suite struct LocalArtifactTests {
  private let port = 4310

  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "LocalArtifactTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: ".hidden"), withIntermediateDirectories: true)
    try Data("<title>Page</title>".utf8).write(to: folder.appending(path: "index.html"))
    try Data("{\"a\":1}".utf8).write(to: folder.appending(path: "notes.json"))
    try Data("secret".utf8).write(to: folder.appending(path: ".hidden/key"))
    return folder
  }

  private func request(_ method: String, _ path: String, host: String? = "localhost:4310", origin: String? = nil, body: String = "") -> ArtifactRequest {
    var headers: [String: String] = [:]
    headers["host"] = host
    headers["origin"] = origin
    return ArtifactRequest(method: method, path: path, headers: headers, body: Data(body.utf8))
  }

  private func status(_ reply: ArtifactReply) -> Int? {
    guard case .response(let status, _, _) = reply else { return nil }
    return status
  }

  @Test func parsesOnlyCompleteRequests() {
    let head = "PUT /_data/notes.json?x=1 HTTP/1.1\r\nHost: localhost:4310\r\nContent-Length: 7\r\n\r\n"

    #expect(ArtifactRequest.parse(Data((head + "{\"a\"").utf8)) == nil)

    let parsed = ArtifactRequest.parse(Data((head + "{\"a\":2}").utf8))
    #expect(parsed?.method == "PUT")
    #expect(parsed?.path == "/_data/notes.json")
    #expect(parsed?.headers["host"] == "localhost:4310")
    #expect(parsed.map { String(decoding: $0.body, as: UTF8.self) } == "{\"a\":2}")
  }

  @Test func readsANegativeContentLengthAsNoBody() {
    let parsed = ArtifactRequest.parse(Data("PUT /_data/notes.json HTTP/1.1\r\nContent-Length: -1\r\n\r\n{}".utf8))

    #expect(parsed?.body.isEmpty == true)
  }

  @Test func servesFilesAndIndex() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }

    guard case .response(200, let type, let body) = ArtifactRoutes.reply(to: request("GET", "/"), folder: folder, port: port) else { Issue.record("no page"); return }

    #expect(type == "text/html; charset=utf-8")
    #expect(String(decoding: body, as: UTF8.self) == "<title>Page</title>")
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/missing.css"), folder: folder, port: port)) == 404)
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/.hidden/key"), folder: folder, port: port)) == 404)
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/../etc/passwd"), folder: folder, port: port)) == 404)
    #expect(status(ArtifactRoutes.reply(to: request("POST", "/index.html"), folder: folder, port: port)) == 405)
  }

  @Test func refusesOtherHostsAndOrigins() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(status(ArtifactRoutes.reply(to: request("GET", "/", host: "evil.example:4310"), folder: folder, port: port)) == 403)
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/", host: nil), folder: folder, port: port)) == 403)
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/_data/notes.json", origin: "https://evil.example"), folder: folder, port: port)) == 403)
    #expect(status(ArtifactRoutes.reply(to: request("PUT", "/_data/notes.json", body: "{}"), folder: folder, port: port)) == 403)
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/_data/notes.json", host: "127.0.0.1:4310", origin: "http://127.0.0.1:4310"), folder: folder, port: port)) == 200)
  }

  @Test func readsAndWritesData() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let origin = "http://localhost:4310"

    #expect(status(ArtifactRoutes.reply(to: request("PUT", "/_data/notes.json", origin: origin, body: "{\"a\":"), folder: folder, port: port)) == 400)
    #expect(status(ArtifactRoutes.reply(to: request("PUT", "/_data/notes.json", origin: origin, body: "{\"a\":2}"), folder: folder, port: port)) == 204)
    #expect(try String(contentsOf: folder.appending(path: "notes.json"), encoding: .utf8) == "{\"a\":2}")

    guard case .response(200, "application/json", let body) = ArtifactRoutes.reply(to: request("GET", "/_data/notes.json"), folder: folder, port: port) else { Issue.record("no data"); return }

    #expect(String(decoding: body, as: UTF8.self) == "{\"a\":2}")
    #expect(status(ArtifactRoutes.reply(to: request("GET", "/_data/other.json"), folder: folder, port: port)) == 404)
    #expect(status(ArtifactRoutes.reply(to: request("PUT", "/_data/..%2Fx.json", origin: origin, body: "{}"), folder: folder, port: port)) == 404)
    #expect(status(ArtifactRoutes.reply(to: request("PUT", "/_data/index.html", origin: origin, body: "{}"), folder: folder, port: port)) == 404)
    #expect(ArtifactRoutes.reply(to: request("GET", "/_data/events"), folder: folder, port: port) == .events)
  }

  @Test func adoptWritesAManifestOnce() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let artifact = try LocalArtifact.adopt(folder, taken: [])
    #expect(artifact.manifest.name == folder.lastPathComponent)
    #expect(artifact.url.absoluteString == "http://localhost:\(artifact.manifest.port)/")
    #expect(try LocalArtifact.adopt(folder, taken: [artifact.manifest.port]) == artifact)
  }

  @Test func findsManifestsBelowRootsButNotInHiddenOrDependencyFolders() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "FindArtifacts-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = { (name: String) in Data("{\"name\":\"\(name)\",\"port\":4400}".utf8) }

    for (path, name) in [("", "Root"), ("a/b", "Nested"), ("node_modules/x", "Dependency"), (".hidden", "Hidden"), ("a/b/c/d", "Too deep")] {
      let folder = root.appending(path: path, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try manifest(name).write(to: folder.appending(path: "artifact.json"))
    }

    #expect(findArtifacts(in: [root, root]).map(\.manifest.name) == ["Nested", "Root"])
    #expect(artifacts(findArtifacts(in: [root]), matching: "nest").map(\.manifest.name) == ["Nested"])
  }
}
