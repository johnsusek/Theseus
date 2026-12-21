import AppKit
import TheseusCore
import WebKit

/// Serves `artifact://<id>/` from eligible local web artifacts. A data request must come from a page of the same
/// artifact, so another site open in the Viewer cannot read or write its files. Change-event streams stay open, one folder watch per
/// artifact while any page listens.
@MainActor
final class ArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
  nonisolated private static let fileQueue = DispatchQueue(label: "Theseus.ArtifactFiles", qos: .utility, attributes: .concurrent)
  private let runtime: ArtifactRuntime
  private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]
  private var streams: [ObjectIdentifier: (folder: String, task: any WKURLSchemeTask)] = [:]
  private var watches: [String: Task<Void, Never>] = [:]

  init(runtime: ArtifactRuntime) { self.runtime = runtime }

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, let host = url.host(), let access = runtime.trust.webArtifactAccess(id: host) else { return send(.status(404), to: task) }

    let path = url.path(percentEncoded: false).isEmpty ? "/" : url.path(percentEncoded: false)

    if path.hasPrefix("/_data/"), task.request.mainDocumentURL.map({ $0.scheme != LocalArtifact.scheme || $0.host() != host }) ?? true { return send(.status(403), to: task) }

    let method = task.request.httpMethod ?? "GET"
    let body = task.request.httpBody ?? Data()
    let id = ObjectIdentifier(task)
    loads[id] = Task {
      defer { loads[id] = nil }

      do {
        let folder = try await Self.fileIO { access.validatedFolder() }
        try Task.checkCancellation()
        guard let folder, runtime.trust.webArtifactAccess(id: host)?.hasSameApproval(as: access, for: folder) == true else {
          return send(.status(404), to: task)
        }

        let reply = try await Self.fileIO { ArtifactRoutes.reply(method: method, path: path, body: body, folder: folder) }
        try Task.checkCancellation()
        switch reply {
        case .response:
          send(reply, to: task)
        case .asset(let type, let size, let handle):
          try await streamAsset(type: type, size: size, handle: handle, url: url, to: task)
        case .events:
          startEvents(in: folder, url: url, task: task)
        }
      } catch {
        if !Task.isCancelled { task.didFailWithError(error) }
      }
    }
  }

  private func startEvents(in folder: URL, url: URL, task: any WKURLSchemeTask) {
    let id = ObjectIdentifier(task)
    streams[id] = (folder.path, task)
    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-store"])!)

    if streams[id] != nil, watches[folder.path] == nil {
      watches[folder.path] = Task { [weak self] in
        for await event in treeFileChanges(in: folder, matching: ArtifactRoutes.dataFolder(of: folder)) {
          guard let self, !Task.isCancelled else { return }

          switch event {
          case .watching: continue
          case .paths, .rescan: broadcast(folder.path)
          case .unavailable:
            watches[folder.path] = nil

            for id in streams.keys.filter({ streams[$0]?.folder == folder.path }) {
              streams.removeValue(forKey: id)?.task.didFailWithError(URLError(.resourceUnavailable))
            }

            return
          }
        }
      }
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    let id = ObjectIdentifier(task)
    loads.removeValue(forKey: id)?.cancel()
    guard let folder = streams.removeValue(forKey: id)?.folder, !streams.values.contains(where: { $0.folder == folder }) else { return }

    watches.removeValue(forKey: folder)?.cancel()
  }

  private func broadcast(_ folder: String) {
    for stream in streams.values where stream.folder == folder { stream.task.didReceive(Data("event: change\ndata: {}\n\n".utf8)) }
  }

  private func send(_ reply: ArtifactReply, to task: any WKURLSchemeTask) {
    guard case .response(let status, let type, let body) = reply, let url = task.request.url else { return }

    task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Cache-Control": "no-store"])!)
    guard !Task.isCancelled else { return }

    task.didReceive(body)
    if !Task.isCancelled { task.didFinish() }
  }

  private func streamAsset(type: String, size: Int64, handle: FileHandle?, url: URL, to task: any WKURLSchemeTask) async throws {
    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": String(size), "Cache-Control": "no-store"])!)

    if let handle {
      var remaining = size

      while remaining > 0 {
        try Task.checkCancellation()
        let count = Int(min(remaining, 128 << 10))
        let chunk = try await Self.fileIO { try handle.read(upToCount: count) }
        try Task.checkCancellation()
        guard let chunk, !chunk.isEmpty else { throw URLError(.cannotDecodeContentData) }

        task.didReceive(chunk)
        remaining -= Int64(chunk.count)
      }
    }

    if !Task.isCancelled { task.didFinish() }
  }

  nonisolated private static func fileIO<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      fileQueue.async { continuation.resume(with: Result(catching: work)) }
    }
  }
}
