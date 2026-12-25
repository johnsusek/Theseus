import Foundation
import TheseusCore
import TheseusStorage
import Triggers

/// Runs the applets in the Dock from the agent, so none needs Theseus. An applet's shell asks for its listener, connects and says hello;
/// from then on the host builds the applet's sources, loads each build into its process, serves its data files and what its code asks
/// for, and keeps its versions. Its Claude conversations hear what happens through `conversations`, and Theseus hears how each applet
/// stands through `DockControl`.
@MainActor
package final class DockHost {
  package let decisions = AppletDecisions(library: LocalArtifacts.library)
  package let triggerStore = TriggerStore.standard
  let asks = AppletAsk()
  /// Each applet's fetches, by library id, made again when its granted hosts change.
  var fetchers: [String: (hosts: [String], fetcher: AppletFetcher)] = [:]
  /// Theseus's side, which holds the host.
  weak var control: DockControl?
  /// The applets' panels and turns.
  package weak var conversations: (any DockConversations)?
  /// Whether a turn runs in any applet's conversation, which Theseus waits on before it restarts the agent.
  package var isWorking = false {
    didSet { if isWorking != oldValue { control?.post(.working(isWorking)) } }
  }
  private let builds: AppletBuilds
  /// Every applet met since the agent started, by library id.
  private var applets: [String: DockApplet] = [:]
  private var listeners: [String: AppletListener] = [:]
  /// Listeners a re-signed bundle replaced, by library id. They stay open because invalidating a listener cancels the connections it
  /// took, and a running applet keeps the code hash it launched with, so it could not connect to the new one.
  private var replaced: [String: [AppletListener]] = [:]
  /// Each connected process with its applet's library id, by the number its messages are filed under.
  private var processes: [Int: (runner: ProcessRunner, applet: String)] = [:]
  private lazy var calls = RunnerHostCalls(
    log: { [weak self] slot, line in self?.applet(in: slot)?.logged(line) },
    write: { [weak self] slot, name, data, expected in await self?.write(slot, name, data, expected) ?? (nil, "The agent is quitting.") },
    keepDrafts: { [weak self] slot, drafts in self?.applet(in: slot)?.drafts = drafts.isEmpty ? nil : drafts },
    request: { [weak self] slot, _, request in
      guard let self, let applet = applet(in: slot) else { throw ToolFailure("The applet is not running.") }

      return try await answer(applet, request: request)
    },
    // A process that ends closes its connection, which `ended` takes.
    exited: { _ in }
  )

  /// `theseus` is the bundle the agent runs in, whose kit applets compile against.
  init(theseus: URL) {
    let contents = theseus.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = AppletSDK(modules: contents.appending(path: "Resources/AppletSDK", directoryHint: .isDirectory), frameworks: contents.appending(path: "Frameworks", directoryHint: .isDirectory))

    // A process that outlives the agent keeps the builds it loaded, so the next agent's builds are numbered past them.
    builds = AppletBuilds(sdk: sdk, directory: AppPaths.caches.appending(path: "DockBuilds", directoryHint: .isDirectory), moduleCache: AppletBuilds.moduleCache, after: Int(Date.now.timeIntervalSince1970))
  }

  /// Follows the trigger registry, which changes when the person approves or pauses a trigger.
  func start() {
    Task { [weak self, folder = triggerStore.folder] in
      for await _ in treeChanges(in: folder) {
        guard let self else { return }

        for applet in applets.values where applet.runner != nil { sendTriggers(applet) }
      }
    }
  }

  // MARK: Applets

  /// Whether `id` can be the name of a library entry: one path component that is no dot name.
  nonisolated static func isLibraryId(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= 64 && !id.contains("/") && id != "." && id != ".." }

  /// The folder of the applet in the Dock that `id` names, nil for any other id.
  private static func folder(for id: String) -> URL? {
    guard isLibraryId(id) else { return nil }

    let folder = LocalArtifact.canonicalFolder(LocalArtifacts.library.appending(path: "\(id)/applet", directoryHint: .isDirectory))

    return AppletBundle.isDocked(folder) ? folder : nil
  }

  /// The applet folder of the library entry `id` names, in the Dock or about to be.
  static func libraryFolder(of id: String) throws -> URL {
    guard isLibraryId(id) else { throw ToolFailure("\(id) is not the id of a library entry.") }

    let folder = LocalArtifact.canonicalFolder(LocalArtifacts.library.appending(path: "\(id)/applet", directoryHint: .isDirectory))
    guard LocalArtifact.isApplet(folder) else { throw ToolFailure("The library has no applet with the id \(id).") }

    return folder
  }

  /// The applet an id names, met now when no call named it before.
  func applet(_ id: String) throws -> DockApplet {
    if let applet = applets[id] { return applet }
    guard let folder = Self.folder(for: id) else { throw ToolFailure("No applet in the Dock has the id \(id).") }

    let applet = DockApplet(id: id, build: builds.build(for: folder))

    applets[id] = applet
    return applet
  }

  /// The applet whose connected process files its messages under `slot`, nil once that process is no longer the applet's.
  private func applet(in slot: Int) -> DockApplet? {
    guard let process = processes[slot], let applet = applets[process.applet], applet.runner === process.runner else { return nil }

    return applet
  }

  /// The manifest's name, or the library id when the manifest does not read.
  func name(of applet: DockApplet) -> String {
    do {
      return try LocalArtifact.read(applet.folder).manifest.name
    } catch {
      log.error("Applet manifest in \(applet.folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return applet.id
    }
  }

  /// What the applet may use now: each granted capability its manifest still declares.
  func grants(of applet: DockApplet) -> AppletGrants {
    do {
      let check = try ManifestCheck(folder: applet.folder)
      guard decisions.mayServe(applet.folder, check: check), let granted = decisions.readable?.appletGrants(of: applet.folder, manifest: check.manifest) else { return AppletGrants(declared: [:]) }

      return granted
    } catch {
      log.error("Grants of \(applet.folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return AppletGrants(declared: [:])
    }
  }

  /// Whether the applet's process is connected.
  package func isConnected(_ id: String) -> Bool { applets[id]?.runner != nil }

  /// Every applet whose process is connected, as Theseus is told of them when it connects.
  func statuses() -> [ControlStatus] {
    applets.values.filter { $0.runner != nil }.map { applet in
      let status = status(of: applet)

      applet.reported = status
      return status
    }
  }

  private func status(of applet: DockApplet) -> ControlStatus {
    ControlStatus(applet: applet.id, isConnected: applet.runner != nil, build: applet.buildState)
  }

  /// Tells Theseus how the applet stands when that changed.
  func report(_ applet: DockApplet) {
    let status = status(of: applet)
    guard applet.reported != status else { return }

    applet.reported = status
    control?.post(.status(status))
  }

  // MARK: Connections

  /// The endpoint of the applet's listener, made from its bundle's code hash as `bundle.json` records it now.
  func endpoint(for id: String) -> NSXPCListenerEndpoint? {
    guard let folder = Self.folder(for: id) else { return nil }

    do {
      guard let record = try AppletBundle.record(of: folder) else { return nil }

      if listeners[id]?.codeHash != record.codeHash { listen(id, folder: folder, codeHash: record.codeHash) }

      return listeners[id]?.listener.endpoint
    } catch {
      log.error("Bundle record of applet \(id, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private func listen(_ id: String, folder: URL, codeHash: String) {
    let events = AppletListener.Events(
      calls: calls,
      accepted: { [weak self] slot, connection in self?.processes[slot] = (ProcessRunner(folder: folder, connection: connection), id) },
      greeted: { [weak self] slot in self?.greeted(slot) },
      ended: { [weak self] slot in self?.ended(slot) },
      isCurrent: { [weak self] slot in self?.processes[slot]?.runner.isConnected == true },
      shell: { [weak self] slot, event in
        guard let self, let applet = applet(in: slot) else { return }

        handle(event, of: applet)
      },
      imported: { [weak self] slot, name, handle in
        guard let self, let applet = applet(in: slot) else { throw ToolFailure("The applet is not connected.") }

        let attachment = try await importAttachment(handle, named: name, into: applet)

        conversations?.handle(.imported(attachment.path), of: applet.folder)
        return try JSONEncoder().encode(Self.kitAttachment(attachment))
      }
    )

    if let old = listeners.removeValue(forKey: id) { replaced[id, default: []].append(old) }

    listeners[id] = AppletListener(codeHash: codeHash, events: events)
    log.info("Applet \(id, privacy: .public) listens for the bundle with code hash \(codeHash, privacy: .public)")
  }

  /// An applet's process said hello. Its builds load there from now on.
  private func greeted(_ slot: Int) {
    guard let process = processes[slot] else { return }

    do {
      let applet = try applet(process.applet)

      // A second process of the applet takes the first one's place, which is told nothing more.
      if applet.runner != nil { stopServing(applet) }

      applet.runner = process.runner
      applet.processChanged()
      trust(applet)
      serve(applet)
      sendTriggers(applet)
      Task { await sendVersions(applet) }
      report(applet)
      conversations?.handle(.connected, of: applet.folder)

      // A new applet has nothing to show but its Claude panel.
      if AppletSources.files(in: applet.folder).isEmpty { conversations?.handle(.showPanel(frame: nil), of: applet.folder) }

      log.info("Applet \(applet.id, privacy: .public) connected as process \(slot)")
    } catch {
      log.error("Applet \(process.applet, privacy: .public) not served: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The process quit or crashed, or sent too much; the next one to connect loads the newest build again.
  private func ended(_ slot: Int) {
    guard let process = processes.removeValue(forKey: slot) else { return }

    process.runner.stop()
    guard let applet = applets[process.applet], applet.runner === process.runner else { return }

    stopServing(applet)
    applet.runner = nil
    applet.processChanged()
    report(applet)
    conversations?.handle(.ended, of: applet.folder)
    Task { await commit(applet, AppletVersions.editsMessage) }
    log.info("Applet \(applet.id, privacy: .public) process \(slot) ended")
  }

  /// An applet in the Dock runs from the start with no grants, and keeps running through every later change to its manifest; what a
  /// change asks for waits for the person's click on its panel's card. Only a process whose code hash is the bundle's reaches here.
  private func trust(_ applet: DockApplet) {
    let key = ArtifactRegistry.key(for: applet.folder)
    guard decisions.readable?.artifacts[key]?.granted == nil else { return }

    let saved = decisions.edit { registry in
      if registry.artifacts[key]?.granted == nil { registry.artifacts[key, default: .init()].granted = [:] }
    }

    if !saved { applet.print(decisions.notice ?? "The applet's record could not be saved, so it does not run.") }
  }

  // MARK: Serving

  /// Follows the applet's folder, builds its sources and loads them into its process, while it is connected and may run.
  private func serve(_ applet: DockApplet) {
    guard applet.runner != nil else { return }

    if applet.watch == nil {
      let folder = applet.folder

      applet.watch = Task { [weak self, weak applet] in
        for await change in treeFileChanges(in: folder.deletingLastPathComponent(), matching: folder) {
          guard !Task.isCancelled, let self, let applet else { return }

          await folderChanged(applet, change)
          if case .unavailable = change { break }
        }

        guard !Task.isCancelled, let self, let applet else { return }

        await watchFailed(applet)
      }
    }

    guard decisions.mayServe(applet.folder), applet.store == nil else { return }

    applet.store = AppletDataStore(folder: applet.folder)
    applet.build.observe(applet) { [weak self, weak applet] in
      guard let self, let applet else { return }

      buildChanged(applet)
    }
    Task { await applet.build.current() }
    buildChanged(applet)
  }

  /// macOS refused or dropped the folder's watch, so it is made again while the applet runs.
  private func watchFailed(_ applet: DockApplet) async {
    applet.watch = nil
    applet.print("The applet's folder could not be watched, so changes to its files do not show until the watch starts again.")

    do {
      try await Task.sleep(for: .seconds(5))
    } catch {
      return
    }

    if applet.watch == nil { serve(applet) }
  }

  /// Stops the applet's builds, data and folder watch, as when its process ends.
  private func stopServing(_ applet: DockApplet) {
    applet.watch?.cancel()
    applet.watch = nil
    stopBuilding(applet)
  }

  private func stopBuilding(_ applet: DockApplet) {
    applet.store?.stop()
    applet.store = nil
    applet.build.stopObserving(applet)
  }

  /// Sends a new build to the applet's process as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ applet: DockApplet) {
    if decisions.mayServe(applet.folder), let runner = applet.runner, applet.build.isCurrent, case .built(let dylib, let generation) = applet.build.result,
       generation > applet.requested, let lease = applet.build.retain(dylib) {
      applet.requested = generation
      Task {
        defer { lease() }
        await send(applet, to: runner, dylib: dylib, generation: generation)
      }
    }

    showBanner(for: applet)
    report(applet)
  }

  private func send(_ applet: DockApplet, to runner: ProcessRunner, dylib: URL, generation: Int) async {
    let started = ContinuousClock.now

    do {
      let contents = try await runner.load(dylib: dylib, symbol: AppletSources.entrySymbol, generation: generation, capabilities: grants(of: applet).capabilities, drafts: applet.drafts) {
        guard applet.runner === runner, decisions.mayServe(applet.folder), let store = applet.store else { throw CancellationError() }

        let files = try await store.files()
        guard applet.store === store, decisions.mayServe(applet.folder) else { throw CancellationError() }

        return files
      }

      guard applet.runner === runner else { return }

      if generation > applet.generation {
        applet.loaded(contents, generation: generation)
        log.info("Applet \(applet.id, privacy: .public) build \(generation) loaded in \(started.duration(to: .now), privacy: .public)")
        await sendAttachments(applet)
      }
    } catch {
      guard applet.requested == generation else { return }

      if error is CancellationError {
        applet.requested = applet.generation
      } else {
        applet.build.reject(dylib)
        applet.failedToLoad(generation: generation, reason: error.localizedDescription)
        log.error("Applet \(applet.id, privacy: .public) build \(generation) did not load: \(error.localizedDescription, privacy: .public)")
      }
    }

    showBanner(for: applet)
    report(applet)
  }

  /// Apple's installer for the developer tools opened this launch.
  private var offeredTools = false

  /// Tells the applet's windows whether its newest sources fail to build while no turn runs. Missing developer tools open Apple's
  /// installer once a launch, since the user opened the applet.
  private func showBanner(for applet: DockApplet) {
    var problem: String?

    switch applet.build.result {
    case .failed(let diagnostics, let output) where !applet.build.isHeld:
      let errors = diagnostics.filter { $0.severity == .error }

      problem = errors.isEmpty ? output : errors.toolText
    case .toolsMissing:
      problem = AppletBuildResult.toolsMissingDetail
    default:
      break
    }

    guard let runner = applet.runner else { return }

    if applet.build.result == .toolsMissing, !offeredTools {
      offeredTools = true
      Task { await AppletBuilds.installDeveloperTools() }
    }

    guard applet.banner != problem else { return }

    applet.banner = problem
    runner.setBuildProblem(problem)
  }

  /// One watch handles source builds, data files, attachments and trigger files.
  private func folderChanged(_ applet: DockApplet, _ change: TreeFileChange) async {
    let names: Set<String>?

    switch change {
    case .paths(let files, let subtrees):
      let changed = files.union(subtrees)
      let prefix = ArtifactRoutes.dataFolderName + "/"

      // A change to `data` itself lists the folder again. Otherwise only the data files and records named change, and a collection
      // folder made, moved or removed is listed again.
      names = changed.contains(ArtifactRoutes.dataFolderName) ? nil : Set(changed.compactMap { path in
        guard path.hasPrefix(prefix), path.dropFirst(prefix.count).split(separator: "/").count <= 2 else { return nil }

        return String(path.dropFirst(prefix.count))
      })
      if !subtrees.isEmpty || files.contains(where: { $0.hasSuffix(".swift") }) { Task { await applet.build.current() } }

      if changed.contains(where: { $0.hasPrefix(".claude") }) { sendTriggers(applet) }
    case .watching, .rescan, .unavailable:
      names = nil
      Task { await applet.build.current() }
      sendTriggers(applet)
    }

    guard decisions.mayServe(applet.folder), let runner = applet.runner, let store = applet.store else { return }

    if names?.isEmpty != true {
      do {
        if let changes = try await store.changes(names: names), applet.store === store, applet.runner === runner { runner.setFileChanges(changes) }
      } catch is CancellationError {
        return
      } catch {
        applet.print(error.localizedDescription)
      }
    }

    // A new attachment, or a record that now names one, changes the attachments' unused flags.
    await sendAttachments(applet)
  }

  /// Writes a data file the applet set, or with nil data removes a record.
  private func write(_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?) {
    guard let applet = applet(in: slot), let store = applet.store, decisions.mayServe(applet.folder) else { return (nil, "This applet is stopped.") }

    do {
      let (change, failure) = try await store.write(name, data: data, expected: expected)
      guard applet.store === store, self.applet(in: slot) === applet else { return (nil, "This applet is stopped.") }

      if let failure { applet.print(failure) }

      return (change, failure)
    } catch {
      return (nil, error.localizedDescription)
    }
  }

  /// Sends the applet's process every data file that differs from what it has, after a restore or a batch changed many at once, and the
  /// attachments with their unused flags.
  func resendData(_ applet: DockApplet) async {
    guard let runner = applet.runner, let store = applet.store else { return }

    do {
      if let changes = try await store.changes(names: nil), applet.store === store, applet.runner === runner { runner.setFileChanges(changes) }
    } catch is CancellationError {
      return
    } catch {
      log.error("Data of \(applet.folder.path, privacy: .public) not sent: \(error.localizedDescription, privacy: .public)")
    }

    await sendAttachments(applet)
  }

  // MARK: Attachments

  /// Copies a file into the applet's `attachments/`, and tells its process.
  func importAttachment(_ handle: FileHandle, named name: String, into applet: DockApplet) async throws -> AppletAttachments.Attachment {
    let folder = applet.folder
    let attachment = try await Task.detached { try AppletAttachments(folder: folder).importFile(name: name, from: handle) }.value

    await sendAttachments(applet)
    return attachment
  }

  /// Sends the applet's process its attachments with their unused flags, when the list changed since the last send.
  func sendAttachments(_ applet: DockApplet) async {
    guard let runner = applet.runner, let store = applet.store else { return }

    do {
      let encoded = try JSONEncoder().encode(try await store.attachments().map(Self.kitAttachment))
      guard applet.runner === runner else { return }

      runner.setAttachments(encoded)
    } catch is CancellationError {
    } catch {
      log.error("Attachments of \(applet.folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func kitAttachment(_ attachment: AppletAttachments.Attachment) -> TheseusAttachment {
    TheseusAttachment(path: attachment.path, name: attachment.name, added: attachment.added, bytes: attachment.bytes, isImage: attachment.isImage, isUnused: attachment.isUnused)
  }

  // MARK: What the shell reports

  private func handle(_ event: AppletListener.ShellEvent, of applet: DockApplet) {
    switch event {
    case .activation(let active, let frame):
      if !frame.isEmpty { applet.frame = frame }

      conversations?.handle(.activation(active: active, frame: applet.frame), of: applet.folder)
    case .showPanel(let frame):
      conversations?.handle(.showPanel(frame: frame), of: applet.folder)
    case .fixBuild:
      guard let problem = applet.banner else { return }

      conversations?.handle(.fixBuild(problem), of: applet.folder)
    case .revert(let version):
      revert(applet, to: version)
    case .chooseTrigger(let path):
      chooseTrigger(path, in: applet)
    }
  }

  // MARK: What the conversations and Theseus ask

  /// A turn runs in one of the applet's conversations, so saved sources wait for `settle`; or the last one ended, and they build.
  package func hold(_ id: String, _ held: Bool) throws {
    let applet = try applet(id)

    applet.build.isHeld = held
    showBanner(for: applet)

    if !held { Task { await applet.build.current() } }
  }

  /// The applet's process, waiting up to 30 seconds for one that was just opened.
  private func process(of applet: DockApplet) async throws -> ProcessRunner {
    for _ in 0..<300 where applet.runner == nil {
      try await Task.sleep(for: .milliseconds(100))
    }

    guard let runner = applet.runner else { throw ToolFailure("The applet did not open.") }

    return runner
  }

  /// Waits until the applet's newest sources are built and that build is loaded in its process. Reports the compiler's errors when the
  /// build failed and the build before keeps running; throws when nothing runs at all.
  package func settle(_ id: String, evenIfHeld: Bool) async throws -> ControlSettled {
    let applet = try applet(id)
    let runner = try await process(of: applet)
    let check = {
      guard self.decisions.mayServe(applet.folder) else { throw ToolFailure("\(self.name(of: applet)) is turned off.") }
      guard applet.runner === runner else { throw ToolFailure("The applet quit.") }
    }

    try check()
    await applet.build.current(evenIfHeld: evenIfHeld)
    try check()

    var errors: [CompilerDiagnostic] = []

    switch applet.build.result {
    case .built(_, let generation):
      for _ in 0..<100 where applet.generation < generation && applet.failure?.generation != generation {
        try await Task.sleep(for: .milliseconds(50))
        try check()
      }

      if let failure = applet.failure, failure.generation == generation { throw ToolFailure("The newest build does not load: \(failure.reason)") }
      guard applet.generation == generation else { throw ToolFailure("The newest build has not loaded.") }
    case .failed(let diagnostics, let output):
      guard applet.contents != nil else { throw ToolFailure("The applet does not build:\n\(output)") }

      errors = diagnostics.filter { $0.severity == .error }
    case .unavailable(let reason):
      throw ToolFailure("The applet cannot be built: \(reason)")
    case .toolsMissing:
      throw ToolFailure(AppletBuildResult.toolsMissingReply)
    case nil:
      throw ToolFailure("The applet has not been built.")
    }

    guard let contents = applet.contents else { throw ToolFailure("The applet did not load.") }

    return ControlSettled(name: name(of: applet), contents: contents, errors: errors.toolText)
  }

  /// Runs one of Claude's tools on a scene of the applet's.
  package func act(_ id: String, scene: String, action: RunnerAction) async throws -> Data {
    let applet = try applet(id)
    guard let runner = applet.runner else { throw ToolFailure("The applet is not running.") }
    guard RunnerScene(id: scene)?.applet == applet.artifactId else { throw ToolFailure("The applet has no such window.") }

    return try await runner.act(action, on: scene)
  }

  package func console(_ id: String) throws -> [String] {
    let applet = try applet(id)

    if case .failed(_, let output) = applet.build.result { return applet.console + [output] }

    return applet.console
  }

  package func loadReport(_ id: String) async throws -> Data {
    guard let runner = try applet(id).runner else { throw ToolFailure("The applet is not running.") }

    return try await runner.loadReport()
  }

  /// Replaces data files as one change, in turn with the process's writes when the applet runs.
  package func saveBatch(_ id: String, _ changes: [ControlDataChange]) async throws {
    let applet = try applet(id)
    let saved = Dictionary(changes.map { ($0.name, $0.data) }) { $1 }
    let expected = Dictionary(changes.map { ($0.name, $0.expected) }) { $1 }

    if let store = applet.store {
      try await store.writeBatch(saved, replacing: expected)
    } else {
      try ArtifactRoutes.saveBatch(saved, replacing: expected, in: applet.folder)
    }

    await resendData(applet)
  }

  /// Copies a file the person attached in the Claude panel into the applet.
  package func importAttachment(_ id: String, at path: String) async throws -> ControlAttachment {
    let applet = try applet(id)
    let url = URL(filePath: path)
    let handle = try FileHandle(forReadingFrom: url)
    defer {
      do {
        try handle.close()
      } catch {
        log.error("Attachment source not closed: \(error.localizedDescription, privacy: .public)")
      }
    }

    let attachment = try await importAttachment(handle, named: url.lastPathComponent, into: applet)

    return ControlAttachment(path: attachment.path, isImage: attachment.isImage)
  }

  package func setIcon(_ id: String, _ icns: Data) throws { try applet(id).runner?.setIcon(icns) }

  package func setTriggerRunning(_ id: String, _ running: Bool) throws { try applet(id).runner?.setTriggerRunning(running) }

  /// The Projects window's Move to Trash: the applet quits, its listeners and state go, and its bundle, library entry and builds go to
  /// the Trash.
  func trash(_ id: String) async throws {
    guard let folder = Self.folder(for: id) else { throw ToolFailure("No applet in the Dock has the id \(id).") }

    let record = try AppletBundle.record(of: folder)

    await remove(id)

    if let record, FileManager.default.fileExists(atPath: record.bundle) { try FileManager.default.trashItem(at: record.bundleURL, resultingItemURL: nil) }

    try FileManager.default.trashItem(at: AppletBundle.entry(of: folder), resultingItemURL: nil)

    do {
      try FileManager.default.removeItem(at: AppletBundle.buildFolder(for: id))
    } catch CocoaError.fileNoSuchFile {
    } catch {
      log.error("Applet build folder not removed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func remove(_ id: String) async {
    for (slot, process) in processes where process.applet == id {
      await process.runner.quit()
      ended(slot)
    }

    listeners.removeValue(forKey: id)?.listener.invalidate()
    for old in replaced.removeValue(forKey: id) ?? [] { old.listener.invalidate() }

    applets[id] = nil
    fetchers[id] = nil
  }

  /// The registry was saved: an applet turned off stops, one turned on starts, and every running one gets its grants again.
  package func registryChanged() {
    for applet in applets.values {
      guard let runner = applet.runner else { continue }

      if decisions.mayServe(applet.folder) {
        serve(applet)
        runner.setCapabilities(grants(of: applet).capabilities)
      } else if applet.store != nil {
        stopBuilding(applet)
        applet.print("\(name(of: applet)) is turned off.")
      }
    }
  }
}
