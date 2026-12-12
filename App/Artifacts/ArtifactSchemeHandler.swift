import AppKit
import TheseusCore
import WebKit

/// Serves `artifact://<id>/` from the artifact's folder to any web view in the app. A data request must come from a page of the same
/// artifact, so another site open in the Viewer cannot read or write its files. Change-event streams stay open, one folder watch per
/// artifact while any page listens.
@MainActor
final class ArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
  static let shared = ArtifactSchemeHandler()

  private var streams: [ObjectIdentifier: (folder: String, task: any WKURLSchemeTask)] = [:]
  private var watches: [String: Task<Void, Never>] = [:]

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, let id = url.host(), let folder = (NSApp.delegate as? AppDelegate)?.localArtifacts.folder(id: id) else { return send(.status(404), to: task) }

    let path = url.path(percentEncoded: false).isEmpty ? "/" : url.path(percentEncoded: false)

    if path.hasPrefix("/_data/"), task.request.mainDocumentURL.map({ $0.scheme != LocalArtifact.scheme || $0.host() != id }) ?? true { return send(.status(403), to: task) }

    let reply = ArtifactRoutes.reply(method: task.request.httpMethod ?? "GET", path: path, body: task.request.httpBody ?? Data(), folder: folder)

    guard reply == .events else { return send(reply, to: task) }

    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-store"])!)
    streams[ObjectIdentifier(task)] = (folder.path, task)

    if watches[folder.path] == nil {
      watches[folder.path] = Task { [weak self] in
        for await _ in treeChanges(in: folder) { self?.broadcast(folder.path) }
      }
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    guard let folder = streams.removeValue(forKey: ObjectIdentifier(task))?.folder, !streams.values.contains(where: { $0.folder == folder }) else { return }

    watches.removeValue(forKey: folder)?.cancel()
  }

  private func broadcast(_ folder: String) {
    for stream in streams.values where stream.folder == folder { stream.task.didReceive(Data("event: change\ndata: {}\n\n".utf8)) }
  }

  private func send(_ reply: ArtifactReply, to task: any WKURLSchemeTask) {
    guard case .response(let status, let type, let body) = reply, let url = task.request.url else { return }

    task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Cache-Control": "no-store"])!)
    task.didReceive(body)
    task.didFinish()
  }
}
