import Foundation
import Testing
import TheseusStorage

/// Every test shares one defaults suite, emptied before each, so a run leaves at most one empty preferences file.
@MainActor @Suite(.serialized)
struct AppSettingsTests {
  struct Style: Codable, Equatable {
    var grouping = 1
    var showsPrompt = true
  }

  private static let suite = "AppSettingsTests"
  private let defaults: UserDefaults
  private let settings: AppSettings

  init() throws {
    defaults = try #require(UserDefaults(suiteName: Self.suite))
    defaults.removePersistentDomain(forName: Self.suite)
    settings = AppSettings(defaults)
  }

  @Test(arguments: [
    (AppSettings.Key.promptSuggestions, "PromptSuggestions"),
    (.allowsBypassPermissions, "AllowsBypassPermissions"),
    (.usageThresholdColors, "UsageThresholdColors"),
    (.showsSidebarFilterBar, "ShowsSidebarFilterBar"),
    (.sidebarHiddenLists, "SidebarHiddenLists"),
    (.transcriptFontSize, "TranscriptFontSize"),
    (.activityImageSize, "ActivityImageSize"),
    (.viewerHomeIconSize, "ViewerHomeIconSize"),
    (.transcriptLevelOverrides, "TranscriptLevelOverrides"),
    (.projectView(path: "/Users/someone/Code/Pantry"), "ProjectViewSettings /Users/someone/Code/Pantry")
  ])
  func aPropertyListKeyKeepsItsNameAndValue(key: AppSettings.Key, name: String) {
    #expect(settings.read(key) as Int? == nil)

    settings.write(7, key)
    #expect(defaults.object(forKey: name) as? Int == 7)
    #expect(settings.read(key) == 7)
  }

  @Test(arguments: [(AppSettings.Key.sidebarStyle, "SidebarStyle"), (.projectsStyle, "ProjectsStyle"), (.projectsArtifactsOrder, "ProjectsArtifactsOrder"), (.windows, "Windows")])
  func aJSONKeyKeepsItsNameAndEncoding(key: AppSettings.Key, name: String) throws {
    #expect(settings.read(key) as Style? == nil)

    let style = Style(grouping: 2, showsPrompt: false)
    settings.write(style, key)
    let data = try #require(defaults.data(forKey: name))
    #expect(try JSONDecoder().decode(Style.self, from: data) == style)
    #expect(settings.read(key) == style)
  }

  @Test func eachValueReadsBackInTheShapeItWasWritten() {
    settings.write(true, .promptSuggestions)
    settings.write(17.0, .transcriptFontSize)
    settings.write(3, .activityImageSize)
    settings.write(["files", "skills"], .sidebarHiddenLists)
    settings.write(["session": 2], .transcriptLevelOverrides)
    settings.write(["changedFilesOnly": true, "transcriptLevel": 1], .projectView(path: "/tmp/Pantry"))

    #expect(defaults.object(forKey: "PromptSuggestions") as? Bool == true)
    #expect(defaults.object(forKey: "TranscriptFontSize") as? Double == 17)
    #expect(defaults.stringArray(forKey: "SidebarHiddenLists") == ["files", "skills"])
    #expect(defaults.dictionary(forKey: "TranscriptLevelOverrides") as? [String: Int] == ["session": 2])

    #expect(settings.read(.promptSuggestions) == true)
    #expect(settings.read(.transcriptFontSize) == 17.0)
    #expect(settings.read(.activityImageSize) == 3)
    #expect(settings.read(.sidebarHiddenLists) == ["files", "skills"])
    #expect(settings.read(.transcriptLevelOverrides) == ["session": 2])

    let project: [String: Any] = settings.read(.projectView(path: "/tmp/Pantry")) ?? [:]
    #expect(project["changedFilesOnly"] as? Bool == true)
    #expect(project["transcriptLevel"] as? Int == 1)
    #expect(settings.read(.projectView(path: "/tmp/Other")) as [String: Any]? == nil)
  }

  @Test func aValueOfAnotherTypeReadsAsNil() {
    defaults.set("large", forKey: "TranscriptFontSize")
    #expect(settings.read(.transcriptFontSize) as Double? == nil)
  }

  @Test func unreadableJSONReadsAsNilAndStaysUntilTheNextWrite() {
    defaults.set(Data("not json".utf8), forKey: "SidebarStyle")
    #expect(settings.read(.sidebarStyle) as Style? == nil)
    #expect(defaults.data(forKey: "SidebarStyle") == Data("not json".utf8))

    settings.write(Style(), .sidebarStyle)
    #expect(settings.read(.sidebarStyle) == Style())
  }
}
