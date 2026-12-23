import Foundation
import Testing
@testable import TheseusCore

struct SlashCompletionTests {
  private let commands = SkillSnapshot(loadable: [], commands: [
    .init(name: "loop", description: "Run a prompt or slash command on a recurring interval (e.g. /loop 5m /foo)", argumentHint: "[interval] [prompt]", builtin: true),
    .init(name: "batch", description: "Research and plan a large-scale change", argumentHint: "<instruction>", builtin: true),
    .init(name: "wipe", description: "Wipe conversation history", aliases: ["reset", "new"], builtin: true),
    .init(name: "clear", description: "Theseus starts new conversations itself", builtin: true),
    .init(name: "frontend:component", description: ""),
    .init(name: "__remote-workflow", description: "Run the workflow script", builtin: true),
    .init(name: "heapdump", description: "Dump the JS heap", builtin: true)
  ])

  private func snapshot(_ commands: [SkillSnapshot.Command]) -> SkillSnapshot { SkillSnapshot(loadable: [], commands: commands) }

  @Test func rangeCoversTheFirstWordFromTheSlash() {
    #expect(SlashCompletion.range(in: "/", caret: 1) == NSRange(location: 0, length: 1))
    #expect(SlashCompletion.range(in: "/lo", caret: 3) == NSRange(location: 0, length: 3))
    #expect(SlashCompletion.range(in: "/loop", caret: 2) == NSRange(location: 0, length: 2))
  }

  @Test func noRangeOutsideTheFirstWord() {
    #expect(SlashCompletion.range(in: "text /lo", caret: 8) == nil)
    #expect(SlashCompletion.range(in: "/loop 5m", caret: 8) == nil)
    #expect(SlashCompletion.range(in: "/lo", caret: 0) == nil)
    #expect(SlashCompletion.range(in: "", caret: 0) == nil)
  }

  @Test func rowsMatchNamesAndAliasesByPrefixSortedByName() {
    #expect(SlashCompletion.rows(for: "/", in: commands).map(\.insertion) == ["/batch ", "/loop ", "/wipe "])
    #expect(SlashCompletion.rows(for: "/LO", in: commands).map(\.insertion) == ["/loop "])
    #expect(SlashCompletion.rows(for: "/res", in: commands).map(\.insertion) == ["/wipe "])
    #expect(SlashCompletion.rows(for: "/zz", in: commands).isEmpty)
  }

  @Test func skillsAreLeftOut() throws {
    let json = #"{"loadable": [{"name": "simplify", "source": "built-in"}], "commands": [{"name": "simplify", "description": "", "argumentHint": "", "aliases": [], "builtin": true}, {"name": "deslop", "description": "", "argumentHint": "", "aliases": [], "builtin": false}, {"name": "insights", "description": "", "argumentHint": "", "aliases": [], "builtin": true}]}"#
    let snapshot = try JSONDecoder().decode(SkillSnapshot.self, from: Data(json.utf8))
    #expect(SlashCompletion.rows(for: "/", in: snapshot).map(\.name) == ["insights"])
  }

  @Test func namesThatMatchComeBeforeAliasesThatDo() {
    let commands = snapshot([.init(name: "tune", description: "", aliases: ["settings"], builtin: true), .init(name: "ship", description: "", builtin: true), .init(name: "scale", description: "", builtin: true)])
    #expect(SlashCompletion.rows(for: "/s", in: commands).map(\.name) == ["scale", "ship", "tune"])
  }

  @Test func aNameTypedInFullListsNothing() {
    #expect(SlashCompletion.rows(for: "/wipe", in: commands).isEmpty)
    #expect(SlashCompletion.rows(for: "/reset", in: commands).isEmpty)
    #expect(SlashCompletion.rows(for: "/__remote-workflow", in: commands).isEmpty)
  }

  @Test func rowsCarryTheNameTheDescriptionsFirstLineAndTheHint() throws {
    let multiline = snapshot([.init(name: "plate", description: "Plate a dish \nThen serve it", argumentHint: "<dish>", builtin: true), .init(name: "plain", description: "", builtin: true)])
    let plate = try #require(SlashCompletion.rows(for: "/pla", in: multiline).first { $0.name == "plate" })
    #expect(plate.description == "Plate a dish")
    #expect(plate.hint == "<dish>")

    let plain = try #require(SlashCompletion.rows(for: "/pla", in: multiline).first { $0.name == "plain" })
    #expect(plain.description.isEmpty)
    #expect(plain.hint.isEmpty)
  }

  private func caret(_ location: Int) -> NSRange { NSRange(location: location, length: 0) }

  @Test func typingOpensTheMenuAndFiltersIt() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/", selection: caret(1), typed: true) { commands }
    #expect(menu.rows.map(\.name) == ["batch", "loop", "wipe"])

    menu.update(text: "/w", selection: caret(2), typed: true) { commands }
    #expect(menu.rows.map(\.name) == ["wipe"])

    menu.update(text: "/wipe", selection: caret(5), typed: true) { commands }
    #expect(menu.rows.isEmpty)
  }

  @Test func aCaretMoveFiltersAnOpenMenuButOpensNone() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/lo", selection: caret(3), typed: false) { commands }
    #expect(menu.rows.isEmpty)

    menu.update(text: "/lo", selection: caret(3), typed: true) { commands }
    menu.update(text: "/lo", selection: caret(1), typed: false) { commands }
    #expect(menu.rows.count == 3)

    menu.update(text: "/lo", selection: NSRange(location: 1, length: 2), typed: false) { commands }
    #expect(menu.rows.isEmpty)
  }

  @Test func leavingTheFirstWordClosesTheMenu() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/lo", selection: caret(3), typed: true) { commands }
    menu.update(text: "/lo ", selection: caret(4), typed: true) { commands }
    #expect(menu.rows.isEmpty)
  }

  @Test func aDismissedMenuStaysClosedUntilTheCaretLeavesTheFirstWord() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/l", selection: caret(2), typed: true) { commands }
    menu.dismiss()
    menu.update(text: "/lo", selection: caret(3), typed: true) { commands }
    #expect(menu.rows.isEmpty)

    menu.update(text: "", selection: caret(0), typed: true) { commands }
    menu.update(text: "/", selection: caret(1), typed: true) { commands }
    #expect(menu.rows.count == 3)
  }

  @Test func aClosedMenuOpensAgainOnTheNextTyping() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/l", selection: caret(2), typed: true) { commands }
    menu.close()
    menu.update(text: "/l", selection: caret(1), typed: false) { commands }
    #expect(menu.rows.isEmpty)

    menu.update(text: "/lo", selection: caret(3), typed: true) { commands }
    #expect(menu.rows.map(\.name) == ["loop"])
  }
}
