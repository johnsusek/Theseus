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

  @Test func aNameTypedInFullListsNothing() {
    #expect(SlashCompletion.rows(for: "/clear", in: commands).isEmpty)
    #expect(SlashCompletion.rows(for: "/reset", in: commands).isEmpty)
    #expect(SlashCompletion.rows(for: "/__remote-workflow", in: commands).isEmpty)
  }

  @Test func labelsTruncateTheDescriptionAndCarryTheHint() throws {
    let loop = try #require(SlashCompletion.rows(for: "/loo", in: commands).first)
    #expect(loop.label == "loop  Run a prompt or slash command on a recurring interval (e.g.…")
    #expect(loop.hint == "[interval] [prompt]")

    let component = try #require(SlashCompletion.rows(for: "/front", in: commands).first)
    #expect(component.label == "frontend:component")
    #expect(component.hint.isEmpty)
  }
}
