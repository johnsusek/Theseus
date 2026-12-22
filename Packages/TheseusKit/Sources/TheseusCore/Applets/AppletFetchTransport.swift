import Foundation
import PinnedHTTPS
import Synchronization

enum AppletFetchTransport {
  struct Result: Sendable {
    var response: AppletFetcher.Response
    var redirect: String?
  }

  private final class Cancellation: Sendable {
    let flag = Mutex(false)
  }

  private final class Transfer {
    let cancellation: Cancellation
    var response = AppletFetcher.Response(status: 0, headers: [:], body: Data())
    var redirect: String?

    init(cancellation: Cancellation) { self.cancellation = cancellation }
  }

  private static let ready = curl_global_init(Int(CURL_GLOBAL_DEFAULT)) == CURLE_OK
  private static let queue = DispatchQueue(label: "net.johnsolo.Theseus.applet-fetch", attributes: .concurrent)

  static func perform(_ request: FetchRequest, host: String, addresses: [String], milliseconds: Int) async throws -> Result {
    let cancellation = Cancellation()

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          continuation.resume(with: Swift.Result {
            try transfer(request, host: host, addresses: addresses, milliseconds: milliseconds, cancellation: cancellation)
          })
        }
      }
    } onCancel: {
      cancellation.flag.withLock { $0 = true }
    }
  }

  private static func transfer(_ request: FetchRequest, host: String, addresses: [String], milliseconds: Int, cancellation: Cancellation) throws -> Result {
    let failure = FetchRules.Refusal("Could not connect to the fetch host.")
    guard ready else { throw failure }

    var headers: UnsafeMutablePointer<curl_slist>?
    defer { curl_slist_free_all(headers) }

    for (name, value) in request.headers {
      let field = value.isEmpty ? "\(name);" : "\(name): \(value)"
      guard let updated = curl_slist_append(headers, field) else { throw failure }
      headers = updated
    }

    let transfer = Transfer(cancellation: cancellation)
    let context = Unmanaged.passUnretained(transfer).toOpaque()
    let port = String(request.url.port ?? 443)
    let mapping = addresses.map { $0.contains(":") ? "[\($0)]" : $0 }.joined(separator: ",")
    var status = 0
    let body = request.body ?? Data()

    let result = request.url.absoluteString.withCString { url in
      host.withCString { hostname in
        port.withCString { portNumber in
          mapping.withCString { pinnedAddresses in
            request.method.withCString { method in
              body.withUnsafeBytes { bytes in
                var input = PinnedHTTPSRequest(
                  url: url, host: hostname, port: portNumber, addresses: pinnedAddresses, method: method,
                  headers: headers.map { UnsafePointer($0) }, body: bytes.baseAddress, bodySize: bytes.count, hasBody: request.body != nil,
                  responseLimit: AppletFetcher.byteLimit, timeoutMilliseconds: milliseconds
                )
                return pinnedHTTPSPerform(&input, context, receiveBody, receiveHeader, receiveRedirect, isCancelled, &status)
              }
            }
          }
        }
      }
    }

    if cancellation.flag.withLock({ $0 }) { throw CancellationError() }

    guard result != PinnedHTTPSResponseTooLarge else { throw FetchRules.Refusal("The fetch response passed its size limit.") }
    guard result == PinnedHTTPSOK, status >= 100 else { throw failure }

    transfer.response.status = status
    return Result(response: transfer.response, redirect: transfer.redirect)
  }

  private static let receiveBody: PinnedHTTPSBody = { context, bytes, length in
    guard let context, let bytes, length > 0 else { return }
    let transfer = Unmanaged<Transfer>.fromOpaque(context).takeUnretainedValue()
    transfer.response.body.append(bytes.assumingMemoryBound(to: UInt8.self), count: length)
  }

  private static let receiveHeader: PinnedHTTPSHeader = { context, name, value in
    guard let context, let name, let value else { return }
    let transfer = Unmanaged<Transfer>.fromOpaque(context).takeUnretainedValue()
    let key = String(cString: name).lowercased()
    let field = String(cString: value)
    transfer.response.headers[key] = transfer.response.headers[key].map { "\($0), \(field)" } ?? field
  }

  private static let receiveRedirect: PinnedHTTPSRedirect = { context, location in
    guard let context, let location else { return }
    Unmanaged<Transfer>.fromOpaque(context).takeUnretainedValue().redirect = String(cString: location)
  }

  private static let isCancelled: PinnedHTTPSCancelled = { context in
    guard let context else { return true }
    return Unmanaged<Transfer>.fromOpaque(context).takeUnretainedValue().cancellation.flag.withLock { $0 }
  }
}
