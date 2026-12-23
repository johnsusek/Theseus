import Foundation
import Testing
@testable import TheseusCore

struct SlashCompletionTests {
  private let commands: [SkillSnapshot.Command] = [
    .init(name: "loop", description: "Run a prompt or slash command on a recurring interval (e.g. /loop 5m /foo)", argumentHint: "[interval] [prompt]"),
    .init(name: "batch", description: "Research and plan a large-scale change", argumentHint: "<instruction>", builtin: true),
    .init(name: "clear", description: "Clear conversation history", aliases: ["reset", "new"], builtin: true),
    .init(name: "frontend:component", description: ""),
    .init(name: "__remote-workflow", description: "Run the workflow script", builtin: true)
  ]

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
    #expect(SlashCompletion.rows(for: "/", in: commands).map(\.insertion) == ["/batch ", "/clear ", "/frontend:component ", "/loop "])
    #expect(SlashCompletion.rows(for: "/LO", in: commands).map(\.insertion) == ["/loop "])
    #expect(SlashCompletion.rows(for: "/res", in: commands).map(\.insertion) == ["/clear "])
    #expect(SlashCompletion.rows(for: "/frontend:", in: commands).map(\.insertion) == ["/frontend:component "])
    #expect(SlashCompletion.rows(for: "/zz", in: commands).isEmpty)
  }

  @Test func namesThatMatchComeBeforeAliasesThatDo() {
    let commands: [SkillSnapshot.Command] = [.init(name: "config", description: "", aliases: ["settings"]), .init(name: "ship", description: ""), .init(name: "scale", description: "")]
    #expect(SlashCompletion.rows(for: "/s", in: commands).map(\.name) == ["scale", "ship", "config"])
  }

  @Test func aNameTypedInFullListsNothing() {
    #expect(SlashCompletion.rows(for: "/clear", in: commands).isEmpty)
    #expect(SlashCompletion.rows(for: "/reset", in: commands).isEmpty)
    #expect(SlashCompletion.rows(for: "/__remote-workflow", in: commands).isEmpty)
  }

  @Test func rowsCarryTheNameTheDescriptionsFirstLineAndTheHint() throws {
    let multiline = [SkillSnapshot.Command(name: "plate", description: "Plate a dish \nThen serve it", argumentHint: "<dish>")]
    let plate = try #require(SlashCompletion.rows(for: "/pl", in: multiline).first)
    #expect(plate.name == "plate")
    #expect(plate.description == "Plate a dish")
    #expect(plate.hint == "<dish>")

    let component = try #require(SlashCompletion.rows(for: "/front", in: commands).first)
    #expect(component.name == "frontend:component")
    #expect(component.description.isEmpty)
    #expect(component.hint.isEmpty)
  }

  private func caret(_ location: Int) -> NSRange { NSRange(location: location, length: 0) }

  @Test func typingOpensTheMenuAndFiltersIt() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/", selection: caret(1), typed: true) { commands }
    #expect(menu.rows.map(\.name) == ["batch", "clear", "frontend:component", "loop"])

    menu.update(text: "/c", selection: caret(2), typed: true) { commands }
    #expect(menu.rows.map(\.name) == ["clear"])

    menu.update(text: "/clear", selection: caret(6), typed: true) { commands }
    #expect(menu.rows.isEmpty)
  }

  @Test func aCaretMoveFiltersAnOpenMenuButOpensNone() {
    var menu = SlashCompletion.Menu()
    menu.update(text: "/lo", selection: caret(3), typed: false) { commands }
    #expect(menu.rows.isEmpty)

    menu.update(text: "/lo", selection: caret(3), typed: true) { commands }
    menu.update(text: "/lo", selection: caret(1), typed: false) { commands }
    #expect(menu.rows.count == 4)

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
    #expect(menu.rows.count == 4)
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
