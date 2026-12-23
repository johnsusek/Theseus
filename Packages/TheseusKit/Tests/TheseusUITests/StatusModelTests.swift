import ClaudeEngine
import Foundation
import Testing
import TestSupport
import TheseusCore
@testable import TheseusUI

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

  @Test func contextLevelFollowsTheFill() {
    #expect(ContextMeter(used: 49, max: 100).level == .normal)
    #expect(ContextMeter(used: 50, max: 100).level == .warning)
    #expect(ContextMeter(used: 79, max: 100).level == .warning)
    #expect(ContextMeter(used: 80, max: 100).level == .critical)
    #expect(ContextMeter(used: 80, max: 100).rows([]).first?.level == .critical)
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

  @Test func activityShowsARetryUntilTheReplyStreams() throws {
    let retrying = try transcript([prompt("Go"), ["type": "system", "subtype": "api_retry", "attempt": 2, "max_retries": 10, "retry_delay_ms": 4000, "error_status": 529, "error": "overloaded"]])

    #expect(activityLine(summary: "Reading files", isWaiting: false, transcript: retrying) == "API error, retrying (2 of 10)")
    #expect(activityLine(summary: "Reading files", isWaiting: false, isStreaming: true, transcript: retrying) == "Reading files")
  }
}
