import Foundation
import Testing

struct ControlPresentationTests {
  func control(_ id: String, group: String? = nil, params: [Control.Param] = []) -> Control {
    Control(id: id, title: id.capitalized, kind: .button, command: "make " + params.map { "{\($0.name)}" }.joined(separator: " "), group: group, params: params)
  }

  @Test func sectionsListUngroupedFirstThenGroupsInOrder() {
    let controls = [control("test", group: "Check"), control("build"), control("serve", group: "Run"), control("lint", group: "Check"), control("clean")]
    let sections = ControlSection.sections(controls)

    #expect(sections.map(\.title) == [nil, "Check", "Run"])
    #expect(sections.map { $0.controls.map(\.id) } == [["build", "clean"], ["test", "lint"], ["serve"]])
    #expect(ControlSection.sections([]).isEmpty)
  }

  @Test func statusWordsEachEnding() {
    func status(_ code: Int32, _ duration: Duration, stopped: Bool = false, _ kind: Control.Kind = .button) -> String {
      let status = ControlStatus(exitCode: code, duration: duration, wasStopped: stopped, kind: kind)
      return "\(status.tone): \(status.text)"
    }

    #expect(status(0, .milliseconds(2340)) == "succeeded: Done in 2.3s")
    #expect(status(0, .seconds(65), .toggle) == "succeeded: Ended after 1m 5s")
    #expect(status(2, .seconds(42)) == "failed: Exit 2 after 42s")
    #expect(status(15, .seconds(7384), stopped: true, .toggle) == "stopped: Stopped after 2h 3m")
  }

  @Test func durationsDropFractionsPastTenSeconds() {
    #expect(durationText(.milliseconds(40)) == "0.0s")
    #expect(durationText(.milliseconds(9940)) == "9.9s")
    #expect(durationText(.seconds(10)) == "10s")
    #expect(durationText(.seconds(3599)) == "59m 59s")
  }

  @Test func valuesPersistPerProjectAndControlAndDropStaleOnes() throws {
    let suite = "ControlValuesTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let build = control("build", params: [
      Control.Param(name: "config", type: .enum, options: ["Debug", "Release"]),
      Control.Param(name: "clean", type: .bool, text: "--clean"),
      Control.Param(name: "name", type: .string)
    ])
    let project = URL(filePath: "/tmp/project")
    let values = ControlValues(defaults: defaults)
    values.set("Release", for: "config", of: build, in: project)
    values.set("true", for: "clean", of: build, in: project)
    values.set("", for: "name", of: build, in: project)

    #expect(ControlValues(defaults: defaults).values(for: build, in: URL(filePath: "/tmp/project/")) == ["config": "Release", "clean": "true", "name": ""])
    #expect(values.values(for: build, in: URL(filePath: "/tmp/clone")).isEmpty)
    #expect(values.values(for: control("test", params: build.params), in: project).isEmpty)

    var narrowed = build
    narrowed.params[0].options = ["Debug"]
    narrowed.params.removeLast()
    #expect(values.values(for: narrowed, in: project) == ["clean": "true"])
  }
}

@Suite struct ControlActivityTests {
  private let now = Date(timeIntervalSinceReferenceDate: 1000)

  private func control(_ id: String, _ kind: Control.Kind = .button) -> Control { Control(id: id, title: id.capitalized, kind: kind, command: "true") }

  private func running() -> ControlRun { ControlRun(state: .running(since: now.addingTimeInterval(-60)), log: URL(filePath: "/tmp/log"), outputOffset: 0) }

  private func ended(_ exitCode: Int32, ago: TimeInterval, stopped: Bool = false, dismissed: Bool = false) -> ControlRun {
    ControlRun(state: .finished(exitCode: exitCode, duration: .milliseconds(400)), wasStopped: stopped, ended: now.addingTimeInterval(-ago), isDismissed: dismissed, log: URL(filePath: "/tmp/log"), outputOffset: 0)
  }

  @Test func listsRunningFailedAndJustEndedRuns() {
    let controls = [control("build"), control("test"), control("lint"), control("web", .toggle), control("api", .toggle), control("seed")]
    let runs = ["build": ended(0, ago: 2), "test": ended(1, ago: 900), "lint": ended(0, ago: 6), "web": running(), "api": ended(143, ago: 1, stopped: true), "seed": ended(1, ago: 1, dismissed: true)]
    let activity = ControlActivity(controls: controls, runs: runs, now: now)

    #expect(activity.entries.map(\.control.id) == ["build", "test", "web"])
    #expect(activity.runningCount == 1)
    #expect(activity.needsAttention)
    #expect(activity.nextChange == now.addingTimeInterval(3))
  }

  @Test func statusPrefersRunningButtonsThenFailuresThenSuccess() {
    let controls = [control("build"), control("test"), control("web", .toggle)]
    let status = { (runs: [String: ControlRun]) in ControlActivity(controls: controls, runs: runs, now: self.now).status }

    #expect(status(["web": running()]) == nil)
    #expect(status(["build": running(), "test": ended(1, ago: 9)]) == "Running Build…")
    #expect(status(["build": running(), "test": running()]) == "Running Build and Test…")
    #expect(status(["build": ended(0, ago: 1), "test": ended(2, ago: 9)]) == "Test failed, exit 2")
    #expect(status(["build": ended(1, ago: 1), "test": ended(2, ago: 9)]) == "2 controls failed")
    #expect(status(["web": ended(1, ago: 300)]) == "Web quit, exit 1")
    #expect(status(["build": ended(0, ago: 1)]) == "Build succeeded, 0.4s")
    #expect(status(["build": ended(0, ago: 6)]) == nil)
  }

  @Test func asksForValuesOnlyWhenATextParamHasNone() {
    var release = control("release")
    release.command = "release {version} {notes} {dry}"
    release.params = [Control.Param(name: "version", type: .string), Control.Param(name: "notes", type: .path, default: "NOTES.md"), Control.Param(name: "dry", type: .bool, text: "--dry-run")]

    #expect(release.lacksValues([:]))
    #expect(!release.lacksValues(["version": "1.2.0"]))
    #expect(!control("build").lacksValues([:]))
  }
}
