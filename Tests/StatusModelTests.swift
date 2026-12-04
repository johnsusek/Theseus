import Foundation
import Testing
@testable import ClaudeEngine

struct StatusModelTests {
  let english = Locale(identifier: "en_US")

  @Test func contextTooltipShortensCounts() {
    let meter = ContextMeter(used: 54_800, max: 200_000)

    #expect(meter.tooltip(locale: english) == "Context: 54.8k of 200k tokens (27%)")
    #expect(meter.fraction == 0.274)
    #expect(ContextMeter(used: 950, max: 1_000_000).tooltip(locale: english) == "Context: 950 of 1M tokens (0%)")
    #expect(ContextMeter(used: 300, max: 200).fraction == 1)
    #expect(ContextMeter().fraction == 0)
  }

  @Test func timesReadAsSpans() {
    #expect(elapsedText(48) == "48s")
    #expect(elapsedText(124) == "2m 04s")
    #expect(elapsedText(3725) == "1h 02m")
    #expect(tokenCount(18_230, locale: english) == "18.2k tokens")
    #expect(tokenCount(412, locale: english) == "412 tokens")
  }

  @Test func namesForModelsEffortsAndModes() throws {
    func model(_ value: String, _ name: String, _ resolved: String) throws -> InitializeInfo.Model {
      try JSONValue.object(["value": .string(value), "displayName": .string(name), "description": "", "resolvedModel": .string(resolved)]).decode(InitializeInfo.Model.self)
    }

    let models = [try model("default", "Default (recommended)", "claude-opus-5-5"), try model("opus", "Opus 5.5", "claude-opus-5-5"), try model("haiku", "Haiku 5.5", "claude-haiku-5-5")]

    #expect(modelName(models[0], id: "claude-opus-5-5", among: models) == "Opus 5.5")
    #expect(modelName(models[2], id: "claude-haiku-5-5", among: models) == "Haiku 5.5")
    #expect(modelName(models[0], id: nil, among: [models[0]]) == "Default (recommended)")
    #expect(modelName(nil, id: "claude-custom", among: models) == "claude-custom")
    #expect(modelName(nil, id: nil, among: models) == "Unknown Model")
    #expect(["low", "medium", "high", "xhigh", "max"].map(effortName) == ["Low", "Medium", "High", "Extra High", "Max"])
    #expect([PermissionMode.default, .acceptEdits, .plan, .auto, .bypassPermissions].map(modeName) == ["Ask", "Accept Edits", "Plan", "Auto", "Bypass Permissions"])
  }

  @Test func activityPrefersApprovalThenSummaryThenTheRunningCall() throws {
    let idle = try transcript([prompt("Go"), said("Looking.")])
    let reading = try transcript([prompt("Go"), call("t1", "Read", ["file_path": "/tmp/a.swift"]), returned("t1", "ok"), call("t2", "Bash", ["command": "swift test"])])

    #expect(activityLine(summary: nil, isWaiting: false, transcript: idle) == "Thinking")
    #expect(activityLine(summary: nil, isWaiting: false, transcript: reading) == "Running swift test")
    #expect(activityLine(summary: "Running the tests", isWaiting: false, transcript: reading) == "Running the tests")
    #expect(activityLine(summary: "Running the tests", isWaiting: true, transcript: reading) == "Waiting for approval")
    #expect(activityLine(summary: "", isWaiting: false, transcript: reading) == "Running swift test")

    let described = try transcript([prompt("Go"), call("t1", "Bash", ["command": "cd /tmp/project && sed -n 1,40p a.swift", "description": "Read the header"])])
    #expect(activityLine(summary: "Running cd /tmp/project && sed -n 1,40p a.swift", isWaiting: false, transcript: described) == "Read the header")
  }

  @Test func changeRowsNameTheFolderBelowTheProject() throws {
    func write(_ id: String, _ path: String, lines: [String]) -> [JSONValue] {
      [call(id, "Edit", ["file_path": .string(path)]), returned(id, "ok", output: ["filePath": .string(path), "structuredPatch": [["lines": .array(lines.map(JSONValue.string))]]])]
    }

    let transcript = try transcript([prompt("Go")] + write("e1", "/tmp/repo/Sources/Theme/TerminalTheme.swift", lines: ["+a", "+b", "-c"]) + write("e2", "/tmp/repo/README.md", lines: ["+a"]) + write("e3", "/tmp/elsewhere/notes.txt", lines: ["-a"]) + write("e4", "/tmp/repo/README.md", lines: ["-b"]))
    let rows = changeRows(transcript.changedFiles, base: URL(filePath: "/tmp/repo/"))

    #expect(rows.map(\.name) == ["TerminalTheme.swift", "README.md", "notes.txt"])
    #expect(rows.map(\.folder) == ["Sources/Theme", "", "/tmp/elsewhere"])
    #expect(rows.map(\.added) == [2, 1, 0])
    #expect(rows.map(\.removed) == [1, 1, 1])
  }
}
