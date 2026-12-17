import AppKit
import ArtifactWire
import TheseusCore

/// A native artifact running in a Viewer tab: the build that compiles its folder, the helper process that runs it, and the view that
/// shows the helper's frames and sends it the tab's input. Claude's browser tools call it a tab, as they do a web page.
@MainActor
final class NativePage: NSObject, ViewerPage {
  /// A helper holds every build it loaded, so one that has loaded this many gives way to a new one.
  private static let loadsPerHelper = 20

  let id: String
  let itemId: String
  var lastUsed = 0
  let artifact: LocalArtifact
  let view = NativePageView()
  private unowned let viewer: Viewer
  private let build: NativeArtifactBuild
  private var helper: ArtifactHelper?
  private var isReady = false
  /// The build the running helper was last told to load.
  private var sentGeneration = 0
  private var loads = 0
  /// The build whose frames show.
  private(set) var shownGeneration = 0
  /// What the helper and the artifact printed, the newest last.
  private(set) var console: [String] = []
  private var thumbnail: Task<Void, Never>?
  /// The build the running helper holds.
  private var loadedGeneration = 0
  /// The build the helper last failed to load, and why; it keeps running the one before.
  private var failedLoad: (generation: Int, reason: String)?
  private var requests = 0
  private var answers: [Int: CheckedContinuation<Answer, any Error>] = [:]
  private var loadWaiters: [CheckedContinuation<Void, Never>] = []

  /// What the helper sends back for a request.
  enum Answer {
    case tree([TreeElement])
    case value(String)
    case picture(CGImage, scale: Double)
  }

  init(id: String, itemId: String, artifact: LocalArtifact, viewer: Viewer, builds: NativeArtifactBuilds) {
    self.id = id
    self.itemId = itemId
    self.artifact = artifact
    self.viewer = viewer
    build = builds.build(for: artifact)
    super.init()

    view.send = { [weak self] in self?.helper?.send($0) }
    view.onRestart = { [weak self] in self?.restart() }
    view.onOpen = { [weak self] file, line in self?.viewer.show(.file(file, line: line)) }
    view.menuItems = { [weak self] in self.map { $0.viewer.menuItems(for: $0) } ?? [] }
    build.observe(self) { [weak self] in self?.buildChanged() }
    start()
    buildChanged()
  }

  /// A picture of the tab as last drawn.
  var picture: NSImage? { view.image.map { NSImage(cgImage: $0, size: NSSize(width: Double($0.width) / view.imageScale, height: Double($0.height) / view.imageScale)) } }

  /// Compiles the folder again and runs it in a new helper.
  func restart() {
    stopHelper()
    start()
    build.rebuild()
  }

  /// Quits the helper and stops following the folder, as when the tab closes or goes cold.
  func stop() {
    thumbnail?.cancel()
    build.stopObserving(self)
    stopHelper()
  }

  private func stopHelper() {
    helper?.stop()
    helper = nil
    isReady = false
    loadedGeneration = 0
    abandonRequests()
  }

  /// Nobody will answer what was asked of a helper that is gone.
  private func abandonRequests() {
    for waiting in answers.values { waiting.resume(throwing: ToolFailure("The artifact stopped before it answered.")) }

    answers = [:]
    loadWaiters.forEach { $0.resume() }
    loadWaiters = []
  }

  private func start() {
    do {
      let helper = try ArtifactHelper()

      helper.onMessage = { [weak self, weak helper] message in
        guard let self, let helper, self.helper === helper else { return }

        received(message)
      }
      helper.onFrame = { [weak self, weak helper] image, frame in
        guard let self, let helper, self.helper === helper else { return }

        show(image, frame)
      }
      helper.onCapture = { [weak self, weak helper] request, image, frame in
        guard let self, let helper, self.helper === helper else { return }

        answers.removeValue(forKey: request)?.resume(returning: .picture(image, scale: frame.scale))
      }
      helper.onLine = { [weak self] line in self?.printed(line) }
      helper.onExit = { [weak self, weak helper] how in
        guard let self, let helper, self.helper === helper else { return }

        quit(how)
      }
      self.helper = helper
      sentGeneration = 0
      loads = 0
    } catch {
      log.error("Could not start \(ArtifactHelper.executable.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      view.status = .stopped(title: String(localized: .nativeArtifactCannotRun), detail: "\(ArtifactHelper.executable.path)\n\(error.localizedDescription)")
    }
  }

  private func received(_ message: HelperMessage) {
    switch message {
    case .ready:
      isReady = true
      view.announce()
      load()
    case .loaded(let generation, let failure?):
      failedLoad = (generation, failure)
      view.status = .stopped(title: String(localized: .nativeArtifactCannotRun), detail: failure)
      loadWaiters.forEach { $0.resume() }
      loadWaiters = []
    case .loaded(let generation, nil):
      loadedGeneration = generation
      loadWaiters.forEach { $0.resume() }
      loadWaiters = []
    case .tree(let request, let elements):
      answers.removeValue(forKey: request)?.resume(returning: .tree(elements))
    case .valueSet(let request, let value, let failure):
      answers.removeValue(forKey: request)?.resume(with: failure.map { .failure(ToolFailure($0)) } ?? .success(.value(value)))
    case .contextMenu(let shown):
      view.contextMenu(shown: shown)
    case .yieldedFront:
      NSApp.activate()
    case .frame, .captured:
      break
    }
  }

  /// Sends the helper a request and waits for its answer, five seconds at most.
  func ask(_ make: (Int) -> HostMessage) async throws -> Answer {
    guard let helper, isReady else { throw ToolFailure("The artifact is not running.") }

    requests += 1
    let request = requests
    let deadline = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(5))
      } catch {
        return
      }

      self?.answers.removeValue(forKey: request)?.resume(throwing: ToolFailure("The artifact did not answer within 5 s, so its code may be stuck."))
    }
    defer { deadline.cancel() }

    return try await withCheckedThrowingContinuation { waiting in
      answers[request] = waiting
      helper.send(make(request))
    }
  }

  /// Waits until the newest files are built and the helper runs that build. Returns the compiler's errors when the build failed, in
  /// which case the helper still runs the build before; throws when nothing runs at all.
  func settle() async throws -> [CompilerDiagnostic] {
    await build.current()

    switch build.result {
    case .built(_, let generation):
      if helper == nil { start() }

      // The helper answers a load within a second. An answer for an older build wakes the wait too, so it waits again.
      if loadedGeneration != generation {
        let started = ContinuousClock.now
        let limit = Task { [weak self] in
          do {
            try await Task.sleep(for: .seconds(5))
          } catch {
            return
          }

          self?.loadWaiters.forEach { $0.resume() }
          self?.loadWaiters = []
        }
        defer { limit.cancel() }

        while loadedGeneration != generation, failedLoad?.generation != generation, helper != nil, ContinuousClock.now - started < .seconds(5) {
          await withCheckedContinuation { loadWaiters.append($0) }
        }
      }

      guard helper != nil, isReady else { throw ToolFailure("The artifact is not running: \(console.suffix(6).joined(separator: "\n"))") }

      if let failedLoad, failedLoad.generation == generation { throw ToolFailure("The newest build does not load: \(failedLoad.reason)") }

      guard loadedGeneration == generation else { throw ToolFailure("The artifact did not load its newest build within 5 s.") }

      return []
    case .failed(let diagnostics, let output):
      guard helper != nil, isReady, loadedGeneration > 0 else { throw ToolFailure("The artifact does not build:\n\(output)") }

      return diagnostics.filter { $0.severity == .error }
    case .unavailable(let reason):
      throw ToolFailure("The artifact cannot be built: \(reason)")
    case nil:
      throw ToolFailure("The artifact has not been built.")
    }
  }

  private func show(_ image: CGImage, _ frame: Frame) {
    view.show(image, scale: frame.scale)
    guard frame.generation != shownGeneration else { return }

    shownGeneration = frame.generation

    if case .built = build.result { view.status = .running }

    // The picture for the start page waits for the view to settle after its first frame.
    thumbnail?.cancel()
    thumbnail = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(600))
      } catch {
        return
      }

      guard let self, let picture else { return }

      viewer.thumbnails.setSnapshot(picture, for: itemId)
    }
  }

  private func printed(_ line: String) {
    console.append(line)

    if console.count > 500 { console.removeFirst(console.count - 500) }
  }

  private func quit(_ how: String) {
    helper = nil
    isReady = false
    loadedGeneration = 0
    abandonRequests()

    let tail = console.suffix(12).joined(separator: "\n")

    view.status = .stopped(title: String(localized: .nativeArtifactQuit), detail: tail.isEmpty ? how : "\(tail)\n\(how)")
  }

  private func buildChanged() {
    switch build.result {
    case .built:
      // A build made after the helper quit runs in a new one.
      if helper == nil { start() }

      load()
    case .failed(let diagnostics, let output):
      view.status = .errors(diagnostics.filter { $0.severity == .error }, output: output)
    case .unavailable(let reason):
      view.status = .stopped(title: String(localized: .nativeArtifactCannotBuild), detail: reason)
    case nil:
      view.status = .building
    }
  }

  /// Hands the helper the newest build, in a new helper once this one holds too many.
  private func load() {
    guard isReady, case .built(let dylib, let generation) = build.result, generation != sentGeneration else { return }

    if loads >= Self.loadsPerHelper {
      stopHelper()
      return start()
    }

    sentGeneration = generation
    failedLoad = nil
    loads += 1
    helper?.send(.load(dylib: dylib.path, generation: generation))
  }
}
