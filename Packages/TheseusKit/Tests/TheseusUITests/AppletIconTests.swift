import AppKit
import ImageIO
import Testing
import TheseusCore
@testable import TheseusUI

@Suite struct AppletIconTests {
  private func sizes(of icns: Data) throws -> [Int] {
    let source = try #require(CGImageSourceCreateWithData(icns as CFData, nil))

    return try (0..<CGImageSourceGetCount(source)).map { index in try #require(CGImageSourceCreateImageAtIndex(source, index, nil)).width }.sorted()
  }

  @Test func theIcnsHoldsEverySizeAnAppletNeeds() throws {
    let (look, problems) = AppletIcon.look(for: .init(name: "Pantry", symbol: "carrot.fill", tint: "orange"))

    #expect(problems.isEmpty)
    #expect(look == .tile(symbol: "carrot.fill", tint: .orange))
    #expect(try sizes(of: AppletIcon.icns(look)) == [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024])
  }

  @Test func theTemplateWritesAnIcnsToo() throws {
    #expect(try sizes(of: AppletIcon.icns(.template)).count == AppletIcon.slots.count)
  }

  @Test func aTintAloneAndASymbolAloneStillDraw() {
    #expect(AppletIcon.look(for: .init(name: "A", tint: "teal")).look == .tile(symbol: AppletTint.standardSymbol, tint: .teal))
    #expect(AppletIcon.look(for: .init(name: "A", symbol: "star.fill")).look == .tile(symbol: "star.fill", tint: .standard))
  }

  @Test func noSymbolAndNoTintGiveTheTemplate() {
    let (look, problems) = AppletIcon.look(for: .init(name: "Pantry"))

    #expect(look == .template)
    #expect(problems.isEmpty)
  }

  @Test func anUnknownSymbolGivesTheTemplateAndIsReported() {
    let (look, problems) = AppletIcon.look(for: .init(name: "A", symbol: "no.such.symbol.here", tint: "red"))

    #expect(look == .template)
    #expect(problems.count == 1)
    #expect(problems.first?.contains("no.such.symbol.here") == true)
  }

  @Test func anUnknownTintGivesTheTemplateAndIsReported() {
    let (look, problems) = AppletIcon.look(for: .init(name: "A", symbol: "star.fill", tint: "chartreuse"))

    #expect(look == .template)
    #expect(problems.count == 1)
    #expect(problems.first?.contains("chartreuse") == true)
  }

  @Test func aFolderGivesItsManifestsLookAndAnUnreadableOneTheTemplate() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "AppletIconTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #expect(AppletIcon.look(of: folder) == .template)

    try Data(#"{"name": "Pantry", "symbol": "carrot.fill", "tint": "orange"}"#.utf8).write(to: folder.appending(path: LocalArtifact.appletManifest))
    #expect(AppletIcon.look(of: folder) == .tile(symbol: "carrot.fill", tint: .orange))
  }

  @Test func everyTintDrawsADistinctTile() throws {
    let colors = try AppletTint.allCases.map { tint in
      let image = try AppletIcon.tile(.tile(symbol: "star.fill", tint: tint), pixels: 64)
      let bitmap = NSBitmapImageRep(cgImage: image)

      return try #require(bitmap.colorAt(x: 8, y: 32)).description
    }

    #expect(Set(colors).count == AppletTint.allCases.count)
  }

  @MainActor @Test func oneImageIsKeptPerLookAndSize() {
    let first = AppletIcon.image(.tile(symbol: "star.fill", tint: .red), points: 16)

    #expect(first === AppletIcon.image(.tile(symbol: "star.fill", tint: .red), points: 16))
    #expect(first !== AppletIcon.image(.tile(symbol: "star.fill", tint: .red), points: 32))
    #expect(first.size == NSSize(width: 16, height: 16))
  }
}
