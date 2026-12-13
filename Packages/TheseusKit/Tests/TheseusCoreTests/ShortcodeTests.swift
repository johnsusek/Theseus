import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

struct ShortcodeTests {
  static let levels = ["low", "medium", "high", "xhigh", "max"]
  /// The shape the CLI reports: `default`, the family aliases, then versions under their own ids.
  let models = [
    FavoritesTests.model("default", "Default (recommended)", efforts: levels, resolved: "claude-opus-5-5"),
    FavoritesTests.model("opus", "Opus 5.5", efforts: levels, resolved: "claude-opus-5-5"),
    FavoritesTests.model("fable", "Fable 5.2", efforts: levels, resolved: "claude-fable-5-2"),
    FavoritesTests.model("sonnet", "Sonnet 5.5", efforts: ["low", "medium", "high"], resolved: "claude-sonnet-5-5"),
    FavoritesTests.model("haiku", "Haiku 5.5", efforts: nil, resolved: "claude-haiku-5-5"),
    FavoritesTests.model("claude-opus-4-8", "Opus 4.8", efforts: levels, resolved: "claude-opus-4-8"),
    FavoritesTests.model("claude-haiku-4-5-20251001", "Haiku 4.5", efforts: nil)
  ]
  var codes: [Shortcode] { Shortcode.all(for: models) }

  @Test func currentModelsAreTheAliases() {
    #expect(models.current.map(\.value) == ["opus", "fable", "sonnet", "haiku"])
    #expect(models.older.map(\.value) == ["claude-opus-4-8", "claude-haiku-4-5-20251001"])
  }

  @Test func defaultShowsAsTheModelItResolvesTo() {
    #expect(models.shown(for: models[0])?.value == "opus")
    #expect(models.shown(for: models[5])?.value == "claude-opus-4-8")
    #expect(models.shown(for: FavoritesTests.model("default", "Default (recommended)", efforts: nil, resolved: "claude-next-1")) == nil)
  }

  @Test func modelLookupsKeepTheirOwnPrecedence() {
    let id = "claude-opus-5-5"
    let exact = FavoritesTests.model(id, "Opus 5.5 Exact", efforts: nil)
    let catalog = models + [exact]

    #expect(catalog.model(value: id) == exact)
    #expect(catalog.model(matching: id)?.value == "default")
    #expect(catalog.model(restoring: id) == exact)
    #expect(models.model(restoring: id)?.value == "opus")
    #expect(catalog.model(applied: id, preferredValue: "sonnet")?.value == "default")
    #expect(catalog.model(applied: id, preferredValue: "opus")?.value == "opus")
    #expect(catalog.model(applied: id, preferredValue: id) == exact)
  }

  @Test func defaultMenuAndRowKeepTheirOwnFallbacks() {
    let id = "claude-haiku-4-5-20251001"
    let model = FavoritesTests.model("default", "Default (recommended)", efforts: nil, resolved: id)

    #expect(models.shown(for: model)?.value == id)
    #expect(modelName(model, id: id, among: models) == "Default (recommended)")
  }

  @Test func familyNamesDropTheVersion() {
    #expect(models[1].familyName == "Opus")
    #expect(models[0].familyName == "Default (recommended)")
    #expect(FavoritesTests.model("opus", "Opus", efforts: nil).familyName == "Opus")
  }

  @Test func everyCurrentModelGetsALetterAndACodePerEffort() {
    #expect(codes.filter { $0.model == "opus" }.map(\.code) == ["o", "ol", "om", "oh", "oe", "omax"])
    #expect(codes.filter { $0.model == "fable" }.map(\.code) == ["f", "fl", "fm", "fh", "fe", "fmax"])
    #expect(codes.filter { $0.model == "sonnet" }.map(\.code) == ["s", "sl", "sm", "sh"])
    #expect(codes.filter { $0.model == "haiku" }.map(\.code) == ["h"])
    #expect(Set(codes.map(\.model)) == ["opus", "fable", "sonnet", "haiku"])
    #expect(Set(codes.map(\.code)).count == codes.count)
  }

  @Test func codesCarryTheirEffort() {
    #expect(codes.first { $0.code == "omax" }?.effort == "max")
    #expect(codes.first { $0.code == "fe" }?.effort == "xhigh")
    #expect(codes.first { $0.code == "o" }?.effort == nil)
  }

  @Test func aLetterTakenByAnEarlierModelGetsNoCodes() {
    let twins = [FavoritesTests.model("opus", "Opus 5.5", efforts: ["low"], resolved: "claude-opus-5-5"), FavoritesTests.model("orca", "Orca 1", efforts: ["low"], resolved: "claude-orca-1")]

    #expect(Shortcode.all(for: twins).map(\.code) == ["o", "ol"])
  }

  @Test func prefixMatchesKnownCodeAndSpaces() throws {
    let match = try #require(Shortcode.prefix(of: "fe:  do a thing", among: models, keeping: nil))

    #expect(match.shortcode.code == "fe")
    #expect(match.length == 5)
  }

  @Test func prefixIgnoresCase() {
    #expect(Shortcode.prefix(of: "OMAX: hi", among: models, keeping: nil)?.shortcode.code == "omax")
  }

  @Test func prefixNeedsColonAndSpace() {
    for draft in ["om hi", "om:hi", "om:", "om", "say om: hi", ": hi", "xx: hi", "omx: hi"] {
      #expect(Shortcode.prefix(of: draft, among: models, keeping: nil) == nil, "\(draft)")
    }
  }

  @Test func prefixStopsAtNewline() {
    #expect(Shortcode.prefix(of: "om:\nhi", among: models, keeping: nil)?.length == 3)
  }

  @Test func aLetterAloneKeepsAnEffortTheModelTakes() throws {
    let sonnet = try #require(Shortcode.prefix(of: "s:  hi", among: models, keeping: "high"))

    #expect(sonnet.length == 4)
    #expect(sonnet.shortcode.favorite == Favorite(model: "sonnet", effort: "high"))
    #expect(Shortcode.prefix(of: "s: hi", among: models, keeping: "max")?.shortcode.effort == nil)
    #expect(Shortcode.prefix(of: "s: hi", among: models, keeping: nil)?.shortcode.effort == nil)
    #expect(Shortcode.prefix(of: "h: hi", among: models, keeping: "high")?.shortcode.effort == nil)
  }

  @Test func aCodeWithAnEffortKeepsItsOwn() throws {
    let match = try #require(Shortcode.prefix(of: "ol: hi", among: models, keeping: "max"))

    #expect(match.shortcode.favorite == Favorite(model: "opus", effort: "low"))
  }
}
