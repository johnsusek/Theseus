import Foundation
import TheseusCore

/// One applet in the Dock as the agent runs it: its build, the process that shows it, what that process loaded and logged, and the work
/// queued on its versions.
@MainActor
final class DockApplet {
  /// The library id, which the applet's bundle and Theseus name it by.
  let id: String
  let build: AppletBuild
  /// The applet's connected process, nil while it is not open.
  var runner: ProcessRunner?
  /// The applet's data files and the watch on its folder, which exist while its process is connected and it may be served.
  var store: AppletDataStore?
  var watch: Task<Void, Never>?
  /// The newest build's windows, tabs and lists as the process read them, nil until a build loads in it.
  private(set) var contents: RunnerContents?
  private(set) var generation = 0
  /// The newest build sent to the process, loaded or not.
  var requested = 0
  /// The build that failed to load, and why; the build before it keeps running.
  private(set) var failure: (generation: Int, reason: String)?
  /// What the applet logged, the newest last.
  private(set) var console: [String] = []
  /// Lines logged in the current second, so a looping applet cannot flood the console.
  var logBudget = (second: 0, count: 0)
  /// The applet's unsaved edits as its process last reported them, handed to its next process.
  var drafts: Data?
  var isActive = false
  /// The applet's key window, in screen coordinates.
  var frame = CGRect.zero
  /// What the banner in the applet's windows says now, so a build's progress does not send it again.
  var banner: String?
  var askingToOpenLink = false
  /// The last piece of work queued on the applet's versions, which the next waits for, since git runs one command at a time.
  var versionWork: Task<Void, Never>?
  /// The version ids File > Revert To lists now. A choice from the menu has to be one of them.
  var listedVersions: Set<String> = []
  /// What File > Triggers lists now, so an unchanged list is not sent again.
  var triggers: [ShellMenuItem]?
  /// What Theseus was last told of the applet.
  var reported: ControlStatus?

  var folder: URL { build.folder }
  /// The id the applet's process knows it by.
  var artifactId: String { build.id }

  init(id: String, build: AppletBuild) {
    self.id = id
    self.build = build
  }

  func loaded(_ contents: RunnerContents, generation: Int) {
    self.contents = contents
    self.generation = generation
    failure = nil
  }

  func failedToLoad(generation: Int, reason: String) { failure = (generation, reason) }

  /// The process is new or gone, so nothing of the applet runs until a build loads in the next one.
  func processChanged() {
    contents = nil
    generation = 0
    requested = 0
    failure = nil
    banner = nil
    triggers = nil
  }

  func print(_ line: String) {
    console.append(line)

    if console.count > 500 { console.removeFirst(console.count - 500) }
  }

  /// A line the applet logged, cut to 2,000 characters, and at most 50 lines a second.
  func logged(_ line: String) {
    let second = Int(Date.now.timeIntervalSince1970)

    if logBudget.second != second { logBudget = (second, 0) }

    logBudget.count += 1

    if logBudget.count == 51 { print("(More than 50 lines in a second; the rest of this second's lines were dropped.)") }

    guard logBudget.count <= 50 else { return }

    print(String(line.prefix(2000)))
  }

  /// How the applet's build stands, for Theseus's list of applets.
  var buildState: ControlStatus.Build {
    guard runner != nil else { return .idle }

    switch build.result {
    case .failed, .unavailable:
      return .failed
    case .built(_, let generation):
      if failure?.generation == generation { return .failed }

      return contents == nil ? .building : .running
    case nil:
      return build.isBuilding ? .building : .idle
    }
  }
}
