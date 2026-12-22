import Foundation
import Testing
@testable import TheseusApp
import TheseusCore

@Suite struct RunnerCallTests {
  @Test func everyGrantedCapabilityReachesTheRunnerByName() throws {
    let granted = Set(TheseusCore.AppletCapability.allCases)
    let post = try RunnerPost(message: RunnerPost.setCapabilities(applet: "a", capabilities: granted.forRunner).message())
    guard case .setCapabilities(_, let capabilities) = post else { Issue.record("setCapabilities did not round-trip"); return }

    #expect(capabilities.map(\.rawValue) == ["ask", "conversations", "fetch", "open"])
  }

  @Test func eachRequestNeedsTheCapabilityTheAppletChecks() throws {
    let page = try #require(URL(string: "https://example.com"))

    #expect(ContextRequest.insertIntoPrompt("a").capability == .conversations)
    #expect(ContextRequest.open(URL(filePath: "/tmp/notes.md")).capability == .conversations)
    #expect(ContextRequest.open(page).capability == .open)
    #expect(ContextRequest.fetch(TheseusRequest(url: page)).capability == .fetch)
    #expect(ContextRequest.ask("a").capability == .ask)
    #expect(ContextRequest.copy("a").capability == nil)
    #expect(ContextRequest.openTab("a").capability == nil)
  }

  @Test func callsWithoutValuesOrWithNilValuesRoundTrip() throws {
    guard case .probe = try RunnerCall(message: RunnerCall.probe.message()) else { Issue.record("probe did not round-trip"); return }
    guard case .setWindow(let id, let snapshot) = try RunnerPost(message: RunnerPost.setWindow(id: "w1", snapshot: nil).message()) else { Issue.record("setWindow did not round-trip"); return }

    #expect(id == "w1")
    #expect(snapshot == nil)
  }

  @Test func dataTravelsAsRawBytes() throws {
    let file = Data(repeating: 7, count: 64 << 10)
    let message = try HostCall.write(name: "notes.json", data: file, expected: nil).message()
    guard case .write(let name, let data, let expected) = try HostCall(message: message) else { Issue.record("write did not round-trip"); return }

    #expect(name == "notes.json")
    #expect(data == file)
    #expect(expected == nil)
    #expect(message.count < file.count + 1_024)
  }

  @Test func actionsRoundTripInsideAnAct() throws {
    let call = RunnerCall.act(scene: "scene", action: .setValue(ref: 3, value: "On"))
    guard case .act(let scene, .setValue(let ref, let value)) = try RunnerCall(message: call.message()) else { Issue.record("act did not round-trip"); return }

    #expect(scene == "scene")
    #expect(ref == 3)
    #expect(value == "On")
  }

  @Test func unknownMalformedAndMisroutedCallsAreRefused() throws {
    let unknown = try PropertyListSerialization.data(fromPropertyList: ["shutdown": [String: String]()], format: .binary, options: 0)
    let twoKeys = try PropertyListSerialization.data(fromPropertyList: ["log": ["_0": "a"], "keepDrafts": ["_0": Data()]], format: .binary, options: 0)

    #expect(throws: (any Error).self) { try HostCall(message: unknown) }
    #expect(throws: (any Error).self) { try HostPost(message: twoKeys) }
    #expect(throws: (any Error).self) { try HostCall(message: Data("not a call".utf8)) }
    #expect(throws: (any Error).self) { try HostCall(message: RunnerCall.probe.message()) }
    #expect(throws: (any Error).self) { try HostCall(message: HostPost.log("line").message()) }
    #expect(throws: (any Error).self) { try HostPost(message: HostCall.request(window: "w", request: Data()).message()) }
  }

  @Test func eachFieldLimitHoldsAtItsBoundary() {
    let file = ArtifactRoutes.fileLimit
    let name = String(repeating: "n", count: 255)

    #expect(HostCall.write(name: name, data: Data(count: file), expected: Data(count: file)).isWithinLimits)
    #expect(!HostCall.write(name: name + "n", data: Data(), expected: nil).isWithinLimits)
    #expect(!HostCall.write(name: "a", data: Data(count: file + 1), expected: nil).isWithinLimits)
    #expect(!HostCall.write(name: "a", data: Data(), expected: Data(count: file + 1)).isWithinLimits)
    #expect(HostCall.remove(name: name, expected: Data(count: file)).isWithinLimits)
    #expect(!HostCall.remove(name: name + "n", expected: nil).isWithinLimits)
    #expect(!HostCall.remove(name: "a", expected: Data(count: file + 1)).isWithinLimits)
    #expect(HostCall.request(window: String(repeating: "w", count: 64), request: Data(count: 1 << 20)).isWithinLimits)
    #expect(!HostCall.request(window: String(repeating: "w", count: 65), request: Data()).isWithinLimits)
    #expect(!HostCall.request(window: "w", request: Data(count: (1 << 20) + 1)).isWithinLimits)
    #expect(HostPost.log(String(repeating: "l", count: 8 << 10)).isWithinLimits)
    #expect(!HostPost.log(String(repeating: "l", count: (8 << 10) + 1)).isWithinLimits)
    #expect(HostPost.keepDrafts(Data(count: HostPost.draftsLimit)).isWithinLimits)
    #expect(!HostPost.keepDrafts(Data(count: HostPost.draftsLimit + 1)).isWithinLimits)
  }

  @Test func aFullSetOfDraftsFitsTheMessageLimit() throws {
    #expect(try HostPost.keepDrafts(Data(count: HostPost.draftsLimit)).message().count <= RunnerHost.messageLimit)
  }

  @Test func eachCallHasItsTimeoutAndReplyLimit() {
    let load = RunnerCall.load(RunnerLoad(applet: "a", dylib: "d", symbol: "s", generation: 1, capabilities: [], wipe: false, files: Data()))

    #expect(load.timeout == .seconds(20))
    #expect(RunnerCall.loadReport(applet: "a").timeout == .seconds(10))
    #expect(RunnerCall.act(scene: "s", action: .read).timeout == .seconds(10))
    #expect(load.replyLimit(.runner) == (256 << 10, "The applet declared too many tabs or lists."))
    #expect(load.replyLimit(.applet) == (256 << 10, "The applet declared too many tabs, lists or windows."))
    #expect(RunnerCall.loadReport(applet: "a").replyLimit(.applet) == (1 << 20, "The load report is larger than 1 MB."))
    #expect(RunnerCall.act(scene: "s", action: .copySelection(cut: false)).replyLimit(.applet) == (512 << 10, "The clipboard reply is larger than 512 KB."))
    #expect(RunnerCall.act(scene: "s", action: .picture).replyLimit(.runner) == (32 << 20, "The runner's reply is larger than 32 MB."))
    #expect(RunnerCall.act(scene: "s", action: .picture).replyLimit(.applet) == (32 << 20, "The applet's reply is larger than 32 MB."))
  }
}
