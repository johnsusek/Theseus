import Foundation

/// One message from the compiler, with the place in the source it points at.
public struct CompilerDiagnostic: Equatable, Sendable {
  public enum Severity: String, Sendable {
    case error, warning, note
  }

  public var file: URL?
  public var line: Int?
  public var severity: Severity
  public var message: String

  public init(file: URL? = nil, line: Int? = nil, severity: Severity, message: String) {
    self.file = file
    self.line = line
    self.severity = severity
    self.message = message
  }
}

/// The Swift files of a native artifact, and what Theseus adds to compile them.
public enum NativeArtifactSources {
  /// The view an artifact declares for the app to show.
  public static let entryType = "ArtifactView"
  public static let entryFilename = "ArtifactEntry.swift"

  /// Folders whose Swift files are not the artifact's own: dependencies and build output.
  private static let skippedFolders: Set = ["node_modules", "build", "DerivedData", "Pods", "vendor", "dist"]

  /// The folder's Swift files and those of its subfolders, sorted by path; hidden files, dependencies and build output are left out.
  /// `limit` ends the search early.
  public static func files(in folder: URL, limit: Int = .max) -> [URL] {
    guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }

    var found: [URL] = []

    for case let url as URL in walk {
      if skippedFolders.contains(url.lastPathComponent) {
        walk.skipDescendants()
      } else if url.pathExtension == "swift" {
        found.append(url.standardizedFileURL)
      }

      if found.count >= limit { break }
    }

    return found.sorted { $0.path < $1.path }
  }

  /// Changes whenever a file is added, removed or saved.
  public static func stamp(of files: [URL]) -> String {
    files.map { url in
      var values: URLResourceValues?

      // A file removed since the listing counts as changed.
      do { values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) } catch {}

      return "\(url.path)@\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)+\(values?.fileSize ?? -1)"
    }.joined(separator: "|")
  }

  /// The one function a helper calls in a compiled artifact. `AnyView` keeps the hosting view's class the same in every build loaded.
  public static let entrySource = """
    import AppKit
    import SwiftUI

    @MainActor @_cdecl("makeRootView")
    public func makeRootView() -> UnsafeMutableRawPointer {
      let view = NSHostingView(rootView: AnyView(\(entryType)()))
      view.sizingOptions = []
      return Unmanaged.passRetained(view).toOpaque()
    }

    """

  /// The arguments `xcrun` takes to compile `files` into `output`. Each build gets a module name of its own, so the classes of two
  /// builds loaded in one helper never share a name.
  public static func compilerArguments(files: [URL], entry: URL, output: URL, generation: Int) -> [String] {
    ["--sdk", "macosx", "swiftc", "-emit-library", "-parse-as-library", "-Onone", "-module-name", "Artifact\(generation)", "-diagnostic-style", "llvm", "-no-color-diagnostics", "-o", output.path] + files.map(\.path) + [entry.path]
  }

  /// The errors, warnings and notes in the compiler's output, in its order. A message about the entry file means the artifact
  /// declares no entry view, and says so.
  public static func diagnostics(in output: String, entry: URL? = nil) -> [CompilerDiagnostic] {
    output.split(separator: "\n").compactMap { line -> CompilerDiagnostic? in
      if let match = line.firstMatch(of: /^(\/.+?):(\d+):\d+: (error|warning|note): (.*)$/), let severity = CompilerDiagnostic.Severity(rawValue: String(match.3)) {
        let file = URL(filePath: String(match.1))

        if let entry, file.standardizedFileURL == entry.standardizedFileURL {
          return severity == .error ? CompilerDiagnostic(severity: .error, message: "No file declares struct \(entryType): View.") : nil
        }

        return CompilerDiagnostic(file: file, line: Int(match.2), severity: severity, message: String(match.4))
      }

      if let match = line.firstMatch(of: /^(?:<unknown>:0: )?(error|warning): (.*)$/), let severity = CompilerDiagnostic.Severity(rawValue: String(match.1)) {
        return CompilerDiagnostic(severity: severity, message: String(match.2))
      }

      return nil
    }
  }
}
