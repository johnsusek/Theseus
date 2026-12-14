import ClaudeEngine
import Foundation
import Testing
import TheseusCore

struct FavoritesTests {
  let models: [InitializeInfo.Model]
  let favorites = [Favorite(model: "opus", effort: "medium"), Favorite(model: "fable", effort: "xhigh"), Favorite(model: "haiku")]

  init() throws {
    models = [
      try Self.model("opus", "Opus", efforts: ["low", "medium", "high", "xhigh", "max"]),
      try Self.model("fable", "Fable", efforts: ["low", "medium", "high", "xhigh"]),
      try Self.model("haiku", "Haiku", efforts: nil)
    ]
  }

  static func model(_ value: String, _ name: String, efforts: [String]?, resolved: String? = nil) throws -> InitializeInfo.Model {
    var json: [String: Any] = ["value": value, "displayName": name, "description": ""]
    json["supportedEffortLevels"] = efforts
    json["resolvedModel"] = resolved
    return try JSONDecoder().decode(InitializeInfo.Model.self, from: JSONSerialization.data(withJSONObject: json))
  }

  @Test func titlesNameModelAndEffort() {
    #expect(favorites[1].title(among: models) == "Fable Extra High")
    #expect(favorites[2].title(among: models) == "Haiku")
    #expect(Favorite(model: "sonnet", effort: "high").title(among: models) == "Sonnet High")
  }

  @Test func problemsNameWhatIsMissing() {
    #expect(favorites[0].problem(among: models) == nil)
    #expect(favorites[2].problem(among: models) == nil)
    #expect(Favorite(model: "sonnet", effort: "high").problem(among: models) == .missingModel)
    #expect(Favorite(model: "fable", effort: "max").problem(among: models) == .missingEffort)
  }

  @Test func appliedMatchesResolvedModelAndEffort() throws {
    let models = [try Self.model("opus", "Opus", efforts: ["medium"], resolved: "claude-opus-5-5")]

    #expect(favorites[0].isApplied(model: "claude-opus-5-5", effort: "medium", among: models))
    #expect(!favorites[0].isApplied(model: "claude-opus-5-5", effort: "high", among: models))
    #expect(!favorites[0].isApplied(model: "opus", effort: "medium", among: models))
  }

  @Test func roundTripsThroughJSON() throws {
    let data = try JSONEncoder().encode(favorites)
    #expect(try JSONDecoder().decode([Favorite].self, from: data) == favorites)
  }

  @Test func readsFavoritesSavedWithCodes() throws {
    let saved = Data(#"[{"code":"fe","model":"fable","effort":"xhigh"},{"code":"","model":"haiku"}]"#.utf8)
    #expect(try JSONDecoder().decode([Favorite].self, from: saved) == [favorites[1], favorites[2]])
  }
}
