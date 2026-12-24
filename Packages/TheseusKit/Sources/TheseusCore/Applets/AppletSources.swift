import Foundation

/// One message from the compiler, with the place in the source it points at.
public struct CompilerDiagnostic: Equatable, Sendable {
  /// How serious a compiler message is.
  public enum Severity: String, Sendable {
    case error, warning, note
  }

  /// The source file the message points at; nil when it names no file or one outside the build.
  public var file: URL?
  /// The 1-based line in `file`, nil when the message names no line.
  public var line: Int?
  /// Whether the message is an error, a warning or a note.
  public var severity: Severity
  /// The compiler's text, without its location.
  public var message: String

  /// Makes a diagnostic.
  public init(file: URL? = nil, line: Int? = nil, severity: Severity, message: String) {
    self.file = file
    self.line = line
    self.severity = severity
    self.message = message
  }
}

/// Where the applet compiler finds the kit: the module copied out of Theseus's bundle and the framework Theseus embeds.
public struct AppletSDK: Sendable {
  /// The folder holding the kit's Swift module, passed to the compiler with `-I`.
  public var modules: URL
  /// The folder holding the kit's framework, passed to the compiler with `-F`.
  public var frameworks: URL

  /// Makes an SDK from the module and framework folders.
  public init(modules: URL, frameworks: URL) {
    self.modules = modules
    self.frameworks = frameworks
  }
}

/// The Swift files of an applet's folder, and what Theseus adds to compile them.
public enum AppletSources {
  /// The type an applet declares for Theseus to load.
  public static let entryType = "Main"
  /// The name of the file Theseus writes with ``entrySource`` beside an applet's sources to compile.
  public static let entryFilename = "AppletEntry.swift"
  /// The one function Theseus calls in a compiled applet.
  public static let entrySymbol = "theseusApplet"
  /// The module and framework every applet imports.
  public static let kitName = "TheseusAppletKit"

  /// The folder's Swift files and those of its subfolders, sorted by path; hidden files, dependencies, build output and the files the
  /// person handed an applet are left out.
  public static func files(in folder: URL) -> [URL] {
    var found: [URL] = []

    walkTree(folder, skipping: skippedFolders.union(["attachments"])) { url in
      if url.pathExtension == "swift" { found.append(url.standardizedFileURL) }
    }

    return found.sorted { $0.path < $1.path }
  }

  /// The visible folders in `parent`, sorted by name. Files beside them, such as the library's registry, are left out.
  public static func folders(in parent: URL) -> [URL] {
    let found: [URL]

    do {
      found = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Applets in \(parent.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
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

  /// The function Theseus calls in a compiled folder, which hands it the type of the applet's `Main`.
  public static let entrySource = """
    import \(kitName)

    @MainActor @_cdecl("\(entrySymbol)")
    public func \(entrySymbol)() -> UnsafeMutableRawPointer {
      Unmanaged.passRetained(AppletBox(\(entryType).self)).toOpaque()
    }

    """

  /// A module name no other build loaded in this launch has, so the types of two builds never share a name: the applet's id with
  /// everything but letters and digits made an underscore, and the build's number.
  public static func moduleName(id: String, generation: Int) -> String {
    "Applet_\(String(id.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }))_\(generation)"
  }

  /// The sandbox every compile runs in: reads of the system, the developer tools, the kit and the sources; writes to the build folder
  /// and the module cache; no network.
  public static let compileProfile = """
    (version 1)
    (deny default)
    (import "system.sb")
    (allow process-fork)
    (allow process-exec)
    (allow sysctl-read)
    (allow mach-lookup)
    (allow ipc-posix-shm)
    (allow file-read-metadata)
    (allow file-read* (subpath "/System") (subpath "/usr") (subpath "/private/var/db") (subpath "/private/etc") (subpath "/dev")
      (subpath (param "TOOLS")) (subpath (param "KIT")) (subpath (param "FRAMEWORKS")) (subpath (param "SOURCES"))
      (subpath (param "OUT")) (subpath (param "CACHE")))
    (allow file-write* (subpath (param "OUT")) (subpath (param "CACHE")) (literal "/dev/null") (literal "/dev/dtracehelper"))
    (deny network*)
    """

  /// The arguments `sandbox-exec` takes to compile `files` into `output` with the profile in `profile`. swiftc runs its macro plugins
  /// in a sandbox of its own, which cannot start inside this one, so `-disable-sandbox` turns that off; the plugins stay inside this
  /// sandbox. The compile runs in `sources` and names each file by its path there, so neither `#filePath` nor the build holds the
  /// folder's path.
  public static func compilerArguments(files: [URL], entry: URL, output: URL, module: String, sdk: AppletSDK, toolchain: Toolchain, profile: URL, sources: URL, cache: URL) -> [String] {
    // Sandbox rules match real paths, so /var/folders must be named as /private/var/folders.
    let real = { (url: URL) in realpath(url.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? url.path }
    let relative = files.map { file -> String in "./" + file.path.dropFirst(sources.path.count + 1) }

    return ["-f", profile.path, "-D", "TOOLS=\(real(toolchain.root))", "-D", "KIT=\(real(sdk.modules))", "-D", "FRAMEWORKS=\(real(sdk.frameworks))", "-D", "SOURCES=\(real(sources))",
     "-D", "OUT=\(real(output.deletingLastPathComponent()))", "-D", "CACHE=\(real(cache))",
     toolchain.swiftc.path, "-sdk", toolchain.sdk.path, "-emit-library", "-disable-sandbox", "-parse-as-library", "-Onone", "-module-name", module, "-module-cache-path", cache.path,
     "-I", sdk.modules.path, "-F", sdk.frameworks.path, "-framework", kitName, "-diagnostic-style", "llvm", "-no-color-diagnostics", "-o", output.path] + relative + [entry.path]
  }

  /// The compiler and SDK `xcrun` finds, looked up outside the sandbox, since `xcrun` writes a cache the sandbox refuses.
  public struct Toolchain: Equatable, Sendable {
    /// The `swiftc` binary.
    public var swiftc: URL
    /// The macOS SDK folder.
    public var sdk: URL

    /// Makes a toolchain from the compiler and SDK paths.
    public init(swiftc: URL, sdk: URL) {
      self.swiftc = swiftc
      self.sdk = sdk
    }

    /// The developer folder that holds both: the Xcode app, or the Command Line Tools.
    public var root: URL {
      let path = swiftc.path

      if let app = path.range(of: ".app/") { return URL(filePath: String(path[..<app.lowerBound]) + ".app", directoryHint: .isDirectory) }

      return URL(filePath: "/Library/Developer", directoryHint: .isDirectory)
    }
  }

  /// The errors, warnings and notes in the compiler's output, in its order, with relative paths taken from `folder`. A message keeps
  /// its file only when that is one of `files`, since a source can name any path with `#sourceLocation`. A message about the entry
  /// file means the folder declares no `Main`, and says so.
  public static func diagnostics(in output: String, folder: URL, files: [URL], entry: URL? = nil) -> [CompilerDiagnostic] {
    let compiled = Set(files.map(\.standardizedFileURL.path))

    return output.split(separator: "\n").compactMap { line -> CompilerDiagnostic? in
      if let match = line.firstMatch(of: /^(.+?):(\d+):\d+: (error|warning|note): (.*)$/), let severity = CompilerDiagnostic.Severity(rawValue: String(match.3)) {
        let named = String(match.1)
        let file = (named.hasPrefix("/") ? URL(filePath: named) : folder.appending(path: named)).standardizedFileURL

        if let entry, file.path == entry.standardizedFileURL.path {
          return severity == .error ? CompilerDiagnostic(severity: .error, message: "No file declares struct \(entryType): Applet.") : nil
        }

        guard compiled.contains(file.path) else { return CompilerDiagnostic(severity: severity, message: String(match.4)) }

        return CompilerDiagnostic(file: file, line: Int(match.2), severity: severity, message: String(match.4))
      }

      if let match = line.firstMatch(of: /^(?:<unknown>:0: )?(error|warning): (.*)$/), let severity = CompilerDiagnostic.Severity(rawValue: String(match.1)) {
        return CompilerDiagnostic(severity: severity, message: String(match.2))
      }

      return nil
    }
  }
}
