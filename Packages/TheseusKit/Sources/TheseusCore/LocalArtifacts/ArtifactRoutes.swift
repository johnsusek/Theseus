import Foundation
import UniformTypeIdentifiers

/// What the app does with a request: answer it, or keep it open as a change-event stream.
public enum ArtifactReply: Equatable, Sendable {
  case response(status: Int, type: String, body: Data)
  case events

  private static let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 500: "Internal Server Error"]

  public static func status(_ code: Int) -> ArtifactReply { .response(status: code, type: "text/plain; charset=utf-8", body: code == 204 ? Data() : Data((reasons[code] ?? "").utf8)) }
}

/// Routes requests for one artifact folder: its files, and the data bridge under `/_data/`.
///
/// - `GET /_data/<name>.json` reads a JSON file at the top of the folder, `PUT` replaces it with a valid JSON body.
/// - `GET /_data/events` streams a `change` event whenever a file in the folder changes.
public enum ArtifactRoutes {
  public static func reply(method: String, path: String, body: Data, folder: URL) -> ArtifactReply {
    if path.hasPrefix("/_data/") { return data(method: method, name: String(path.dropFirst("/_data/".count)), body: body, folder: folder) }

    guard ["GET", "HEAD"].contains(method) else { return .status(405) }

    let relative = path.hasSuffix("/") ? path + "index.html" : path
    let parts = relative.split(separator: "/")
    guard !parts.contains(where: { $0.hasPrefix(".") }) else { return .status(404) }

    let file = parts.reduce(folder) { $0.appending(path: String($1)) }
    let contents: Data

    do {
      contents = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      return .status(404)
    } catch {
      log.error("Artifact file not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .status(404)
    }

    let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    return .response(status: 200, type: type.hasPrefix("text/") ? type + "; charset=utf-8" : type, body: method == "HEAD" ? Data() : contents)
  }

  /// The JSON file at the top of `folder` that a data name such as `notes.json` names: letters, digits, `_` and `-` before `.json`.
  public static func dataFile(_ name: String, in folder: URL) -> URL? {
    guard name.hasSuffix(".json"), name.count > 5, name.dropLast(5).allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) else { return nil }

    return folder.appending(path: name)
  }

  /// Every data file at the top of `folder`, by name. One that cannot be read is logged and left out.
  public static func dataFiles(in folder: URL) -> [String: Data] {
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch {
      log.error("Artifact data not listed in \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return [:]
    }

    var files: [String: Data] = [:]

    for name in names {
      guard let file = dataFile(name, in: folder) else { continue }

      do {
        files[name] = try Data(contentsOf: file)
      } catch {
        log.error("Artifact data not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return files
  }

  /// Writes a data file after checking its name and that `body` is JSON.
  public static func writeData(_ name: String, _ body: Data, in folder: URL) throws {
    guard let file = dataFile(name, in: folder) else { throw ToolFailure("\(name) is not a data file name.") }

    _ = try JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)
    try body.write(to: file, options: .atomic)
  }

  private static func data(method: String, name: String, body: Data, folder: URL) -> ArtifactReply {
    if name == "events" { return method == "GET" ? .events : .status(405) }

    guard let file = dataFile(name, in: folder) else { return .status(404) }

    switch method {
    case "GET":
      do {
        return .response(status: 200, type: "application/json", body: try Data(contentsOf: file))
      } catch CocoaError.fileReadNoSuchFile {
        return .status(404)
      } catch {
        log.error("Artifact data not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return .status(404)
      }
    case "PUT":
      do {
        _ = try JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)
      } catch {
        return .status(400)
      }

      do {
        try body.write(to: file, options: .atomic)
      } catch {
        log.error("Artifact data not written to \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return .status(500)
      }

      return .status(204)
    default:
      return .status(405)
    }
  }
}
