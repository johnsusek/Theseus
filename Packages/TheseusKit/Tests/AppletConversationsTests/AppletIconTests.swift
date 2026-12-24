import AppKit
import ImageIO
import Testing
@testable import AppletConversations
import TheseusCore

@Suite struct AppletIconTests {
  private func sizes(of icns: Data) throws -> [Int] {
    let source = try #require(CGImageSourceCreateWithData(icns as CFData, nil))

    return try (0..<CGImageSourceGetCount(source)).map { index in try #require(CGImageSourceCreateImageAtIndex(source, index, nil)).width }.sorted()
  }

  @Test func theIcnsHoldsEverySizeAnAppletNeeds() throws {
    let drawn = AppletIcon.draw(for: .init(name: "Pantry", symbol: "carrot.fill", tint: "orange"))
    let icns = try #require(drawn.icns)

    #expect(drawn.problems.isEmpty)
    #expect(try sizes(of: icns) == [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024])
  }

  @Test func aTintAloneAndASymbolAloneStillDraw() throws {
    #expect(AppletIcon.draw(for: .init(name: "A", tint: "teal")).icns != nil)
    #expect(AppletIcon.draw(for: .init(name: "A", symbol: "star.fill")).icns != nil)
  }

  @Test func noSymbolAndNoTintGiveTheTemplate() {
    let drawn = AppletIcon.draw(for: .init(name: "Pantry"))

    #expect(drawn.icns == nil)
    #expect(drawn.problems.isEmpty)
  }

  @Test func anUnknownSymbolFallsBackAndIsReported() {
    let drawn = AppletIcon.draw(for: .init(name: "A", symbol: "no.such.symbol.here", tint: "red"))

    #expect(drawn.icns == nil)
    #expect(drawn.problems.count == 1)
    #expect(drawn.problems[0].contains("no.such.symbol.here"))
  }

  @Test func anUnknownTintFallsBackAndIsReported() {
    let drawn = AppletIcon.draw(for: .init(name: "A", symbol: "star.fill", tint: "chartreuse"))

    #expect(drawn.icns == nil)
    #expect(drawn.problems.count == 1)
    #expect(drawn.problems[0].contains("chartreuse"))
  }

  @Test func everyTintDrawsADistinctTile() throws {
    let colors = try AppletTint.allCases.map { tint in
      let image = try AppletIcon.tile(symbol: "star.fill", tint: tint, pixels: 64)
      let bitmap = NSBitmapImageRep(cgImage: image)

      return try #require(bitmap.colorAt(x: 8, y: 32)).description
    }

    #expect(Set(colors).count == AppletTint.allCases.count)
  }
}
