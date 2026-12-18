import ClaudeEngine
import Foundation

enum TestModels {
  static func model(_ value: String, _ name: String, efforts: [String]?, resolved: String? = nil) throws -> InitializeInfo.Model {
    var json: [String: Any] = ["value": value, "displayName": name, "description": ""]
    json["supportedEffortLevels"] = efforts
    json["resolvedModel"] = resolved
    return try JSONDecoder().decode(InitializeInfo.Model.self, from: JSONSerialization.data(withJSONObject: json))
  }
}
