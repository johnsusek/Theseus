import Foundation
import Testing
import TheseusCore

@MainActor
@Suite struct WidgetGuideTests {
  @Test func guideHasASectionForEveryModuleTheSchemaOffers() throws {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/TheseusApp/Widget/widget-guide.md")
    let guide = WidgetGuide(try String(contentsOf: url, encoding: .utf8))

    #expect(guide.core.hasPrefix("# Widgets in Theseus"))
    #expect(!guide.core.contains("## Module:"))
    #expect(Set(guide.modules.keys) == Set(WidgetGuide.moduleNames))
    #expect(guide.modules["diagram"]?.hasPrefix("## Module: diagram\n") == true)
  }
}
