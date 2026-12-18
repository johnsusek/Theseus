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

/// Where the extension compiler finds the kit: the module copied out of the app bundle and the framework the app embeds.
public struct ExtensionSDK: Sendable {
  public var modules: URL
  public var frameworks: URL

  public init(modules: URL, frameworks: URL) {
    self.modules = modules
    self.frameworks = frameworks
  }
}

/// The Swift files of an extension folder, and what Theseus adds to compile them.
public enum ExtensionSources {
  /// The type an extension declares for the app to load.
  public static let entryType = "Main"
  public static let entryFilename = "ExtensionEntry.swift"
  /// The one function the app calls in a compiled extension.
  public static let entrySymbol = "theseusExtension"
  public static let kitName = "TheseusExtensionKit"

  /// Folders whose Swift files are not the extension's own: its stored values, dependencies and build output.
  private static let skippedFolders: Set = ["data", "node_modules", "build", "DerivedData", "Pods", "vendor", "dist"]

  /// The folder's Swift files and those of its subfolders, sorted by path; hidden files, `data/`, dependencies and build output are
  /// left out.
  public static func files(in folder: URL) -> [URL] {
    guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }

    var found: [URL] = []

    for case let url as URL in walk {
      if skippedFolders.contains(url.lastPathComponent) {
        walk.skipDescendants()
      } else if url.pathExtension == "swift" {
        found.append(url.standardizedFileURL)
      }
    }

    return found.sorted { $0.path < $1.path }
  }

  /// The extension folders in one of the places extensions live, sorted by name. Every visible folder there is one; files beside them,
  /// such as the app-wide folder's registry, are not.
  public static func folders(in parent: URL) -> [URL] {
    let found: [URL]

    do {
      found = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Extensions in \(parent.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
      return []
    }

    let folders = found.filter { url in
      do {
        return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
      } catch {
        return false
      }
    }

    return folders.map(\.standardizedFileURL).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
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

  /// What a folder compiles to: an extension, whose `Main` declares contributions, or a native artifact, whose `Main` is its one view.
  public enum Kind: Sendable {
    case `extension`, artifact

    /// The protocol `Main` conforms to.
    public var entryProtocol: String {
      switch self {
      case .extension: "TheseusExtension"
      case .artifact: "Artifact"
      }
    }
  }

  /// The one tab of a native artifact, which runs as an extension with that tab only.
  public static let artifactTab = "main"

  /// The function the app calls in a compiled folder, which hands it the type of an extension's `Main`. A native artifact's `Main`
  /// is wrapped in an extension with one Viewer tab, so the runner loads both kinds the same way.
  public static func entrySource(_ kind: Kind) -> String {
    let wrapper = """

      struct ArtifactMain: TheseusExtension {
        let name = ""

        var body: some Contribution {
          ViewerTab("", systemImage: "", id: "\(artifactTab)") { \(entryType)() }
        }
      }

      """
    let type = kind == .artifact ? "ArtifactMain" : entryType

    return """
      import \(kitName)
      \(kind == .artifact ? wrapper : "")
      @MainActor @_cdecl("\(entrySymbol)")
      public func \(entrySymbol)() -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(ExtensionBox(\(type).self)).toOpaque()
      }

      """
  }

  /// A module name no other build loaded in this launch has, so the types of two builds never share a name: the extension's id with
  /// everything but letters and digits made an underscore, and the build's number.
  public static func moduleName(id: String, generation: Int) -> String {
    "Ext_\(String(id.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }))_\(generation)"
  }

  /// The arguments `xcrun` takes to compile `files` into `output`.
  public static func compilerArguments(files: [URL], entry: URL, output: URL, module: String, sdk: ExtensionSDK) -> [String] {
    ["--sdk", "macosx", "swiftc", "-emit-library", "-parse-as-library", "-Onone", "-module-name", module, "-I", sdk.modules.path, "-F", sdk.frameworks.path, "-framework", kitName,
     "-diagnostic-style", "llvm", "-no-color-diagnostics", "-o", output.path] + files.map(\.path) + [entry.path]
  }

  /// The errors, warnings and notes in the compiler's output, in its order. A message about the entry file means the folder declares
  /// no `Main`, and says so.
  public static func diagnostics(in output: String, entry: URL? = nil, kind: Kind = .extension) -> [CompilerDiagnostic] {
    output.split(separator: "\n").compactMap { line -> CompilerDiagnostic? in
      if let match = line.firstMatch(of: /^(\/.+?):(\d+):\d+: (error|warning|note): (.*)$/), let severity = CompilerDiagnostic.Severity(rawValue: String(match.3)) {
        let file = URL(filePath: String(match.1))

        if let entry, file.standardizedFileURL == entry.standardizedFileURL {
          return severity == .error ? CompilerDiagnostic(severity: .error, message: "No file declares struct \(entryType): \(kind.entryProtocol).") : nil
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
