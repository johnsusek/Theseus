import AppKit
import ClaudeEngine
import TheseusCore
import ToolPages
import WebKit

/// Reading a tab's page: requests to the page script, code run in the page, and pictures of it.
extension LivePage {
  /// Sends the page script a request, as SafariPilot's protocol.ts and webview/index.ts define them. A request the script refuses throws its reason.
  @discardableResult
  func ask(_ request: [String: Any]) async throws -> JSONValue {
    let name = request["op"] as? String ?? "the request"
    guard openDialogs == 0 else { throw ToolFailure("The page is showing a dialog in the Viewer and cannot answer \(name) until the user answers it.") }

    // A page whose script is busy never answers, and the call cannot be canceled, so a deadline settles it instead.
    let reply: Data = try await withCheckedThrowingContinuation { continuation in
      let reply = PageReply(continuation)
      let timeout = Task {
        do {
          try await Task.sleep(for: .seconds(20))
        } catch {
          return
        }

        reply.resume(with: .failure(ToolFailure("The page did not answer \(name) within 20 s, so its script may be stuck.")))
      }

      Task {
        defer { timeout.cancel() }

        do {
          let arguments = ["request": request]
          var value = try await webView.callAsyncJavaScript("return globalThis.safaripilot ? await safaripilot(request) : 'reader-missing'", arguments: arguments, in: nil, contentWorld: Self.world)

          if value as? String == "reader-missing", reply.isPending {
            // Another request may have installed the reader while this one was waiting for WebKit.
            value = try await webView.callAsyncJavaScript(Self.requestWithReader, arguments: arguments, in: nil, contentWorld: Self.world)
          }

          guard let value, JSONSerialization.isValidJSONObject(value) else {
            reply.resume(with: .failure(ToolFailure("The page answered \(name) with nothing.")))
            return
          }

          reply.resume(with: Result { try JSONSerialization.data(withJSONObject: value) })
        } catch {
          reply.resume(with: .failure(ToolFailure("The page did not answer \(name): \(Self.scriptMessage(error))")))
        }
      }
    }

    let value = try JSONDecoder().decode(JSONValue.self, from: reply)
    guard value["ok"]?.bool == true else { throw ToolFailure(value["error"]?.string ?? "The page refused \(name).") }

    return value
  }

  /// Runs code in the page's own world the way a console does: the last expression is the result, and `await` works at the top level.
  func run(_ code: String) async throws -> String {
    let body = try await ask(["op": "replBody", "code": code])["body"]?.string ?? code
    // A promise that never settles would hold the tool call for good.
    let wrapped = """
      let late = new Promise((resolve, reject) => setTimeout(() => reject(new Error("the code did not finish within 15 s")), 15000));
      let value = await Promise.race([(async function () {\n\(body)\n}).call(globalThis), late]);
      return typeof value === "string" ? value : JSON.stringify(value, null, 2) ?? String(value);
      """

    do {
      return try await webView.callAsyncJavaScript(wrapped, arguments: [:], in: nil, contentWorld: .page) as? String ?? "undefined"
    } catch {
      throw ToolFailure("The code threw: \(Self.scriptMessage(error))")
    }
  }

  private static func scriptMessage(_ error: any Error) -> String {
    (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
  }

  /// The page as shown, or `region` of it in page points, as a PNG one pixel per point times `scale`.
  func picture(of region: CGRect? = nil, scale: Double = 1) async throws -> (image: HostToolImage, size: NSSize, scale: Double) {
    let configuration = WKSnapshotConfiguration()
    let zoom = webView.pageZoom
    let area = region.map { CGRect(x: $0.minX * zoom, y: $0.minY * zoom, width: $0.width * zoom, height: $0.height * zoom) } ?? webView.bounds

    // Page px, which are fewer view points while an emulated viewport is scaled down.
    configuration.rect = area
    configuration.snapshotWidth = NSNumber(value: area.width / zoom)

    return try PageTools.png(try await webView.takeSnapshot(configuration: configuration), scale: scale)
  }
}

/// The answer to one page request, resumed by whichever of the page and the deadline comes first.
@MainActor
private final class PageReply {
  private var continuation: CheckedContinuation<Data, any Error>?
  var isPending: Bool { continuation != nil }

  init(_ continuation: CheckedContinuation<Data, any Error>) { self.continuation = continuation }

  func resume(with result: Result<Data, any Error>) {
    continuation?.resume(with: result)
    continuation = nil
  }
}
