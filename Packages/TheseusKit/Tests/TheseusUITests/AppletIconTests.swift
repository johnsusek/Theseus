import AppKit
import ImageIO
import Testing
import TheseusCore
@testable import TheseusUI

@Suite struct AppletIconTests {
  typealias Icon = LocalArtifact.Manifest.Icon

  private func sizes(of icns: Data) throws -> [Int] {
    let source = try #require(CGImageSourceCreateWithData(icns as CFData, nil))

    return try (0..<CGImageSourceGetCount(source)).map { index in try #require(CGImageSourceCreateImageAtIndex(source, index, nil)).width }.sorted()
  }

  private func look(_ icon: Icon) -> (look: AppletIcon.Look, problems: [String]) { AppletIcon.look(for: .init(name: "A", icon: icon)) }

  @Test func theIcnsHoldsEverySizeAnAppletNeeds() throws {
    let (look, problems) = look(Icon(symbol: "carrot.fill", background: ["orange"]))

    #expect(problems.isEmpty)
    #expect(look == .tile(.init(symbol: "carrot.fill", background: [.system(.orange)])))
    #expect(try sizes(of: AppletIcon.icns(look)) == [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024])
  }

  @Test func theTemplateWritesAnIcnsToo() throws {
    #expect(try sizes(of: AppletIcon.icns(.template)).count == AppletIcon.slots.count)
  }

  @Test func anIconTakesEveryOption() {
    let icon = Icon(symbol: "wifi", rendering: "palette", colors: ["white", "#FFD60A"], gradient: true, variable: 0.5, variableMode: "draw", background: ["purple", "black"], scale: 1.2)
    let tile = AppletIcon.Tile(symbol: "wifi", rendering: .palette, colors: [.rgb(red: 1, green: 1, blue: 1), .rgb(red: 1, green: 214.0 / 255, blue: 10.0 / 255)], gradient: true, variable: 0.5, variableMode: .draw, background: [.system(.purple), .rgb(red: 0, green: 0, blue: 0)], scale: 1.2)

    #expect(look(icon) == (.tile(tile), []))
  }

  @Test func anEmptyIconDrawsTheStandardTile() {
    #expect(look(Icon()).look == .tile(.init(symbol: AppletIcon.standardSymbol)))
  }

  @Test func noIconGivesTheTemplate() {
    let (look, problems) = AppletIcon.look(for: .init(name: "Pantry"))

    #expect(look == .template)
    #expect(problems.isEmpty)
  }

  @Test(arguments: [
    (Icon(symbol: "no.such.symbol.here"), "no.such.symbol.here"),
    (Icon(colors: ["chartreuse"]), "chartreuse"),
    (Icon(background: ["#12345"]), "#12345"),
    (Icon(background: ["red", "green", "blue"]), "one color or two"),
    (Icon(colors: ["red", "green", "blue", "pink"]), "at most three"),
    (Icon(colors: ["red", "green"]), "monochrome takes one"),
    (Icon(rendering: "sparkly"), "sparkly"),
    (Icon(variable: 1.5), "variable"),
    (Icon(variableMode: "fill"), "fill"),
    (Icon(scale: 2), "scale"),
  ])
  func aBadValueGivesTheTemplateAndIsReported(icon: Icon, named: String) {
    let (look, problems) = look(icon)

    #expect(look == .template)
    #expect(problems.count == 1)
    #expect(problems.first?.contains(named) == true)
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

    try Data(#"{"name": "Pantry", "icon": {"symbol": "carrot.fill", "background": "orange"}}"#.utf8).write(to: folder.appending(path: LocalArtifact.appletManifest))
    #expect(AppletIcon.look(of: folder) == .tile(.init(symbol: "carrot.fill", background: [.system(.orange)])))
  }

  @Test func everySystemColorDrawsADistinctTile() throws {
    let colors = try AppletColor.SystemName.allCases.map { name in
      let image = try AppletIcon.tile(.tile(.init(symbol: "star.fill", background: [.system(name)])), pixels: 64)
      let bitmap = NSBitmapImageRep(cgImage: image)

      return try #require(bitmap.colorAt(x: 8, y: 32)).description
    }

    #expect(Set(colors).count == AppletColor.SystemName.allCases.count)
  }

  @Test func theGlyphFillsMostOfTheTile() throws {
    let image = try AppletIcon.tile(.tile(.init(symbol: "hammer.fill")), pixels: 100)
    let bitmap = NSBitmapImageRep(cgImage: image)
    let white = (10..<90).filter { column in (10..<90).contains { row in (bitmap.colorAt(x: column, y: row)?.blueComponent ?? 0) > 0.97 && (bitmap.colorAt(x: column, y: row)?.redComponent ?? 0) > 0.97 } }

    // The tile is 80 pixels wide; a sparse glyph's longer side reaches about 80% of it.
    #expect((60...68).contains(white.count))
  }

  @Test func aDrawnVariableValueKeepsTheFullGlyphsBounds() {
    let full = AppletIcon.ink(.init(symbol: "wifi"))

    #expect(AppletIcon.ink(.init(symbol: "wifi", variable: 0.1, variableMode: .draw)) == full)
  }

  @Test func aLightTileGetsDarkInk() throws {
    let image = try AppletIcon.tile(.tile(.init(symbol: "square.fill", background: [.rgb(red: 1, green: 1, blue: 1)])), pixels: 64)
    let center = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 32, y: 32))

    #expect(center.redComponent < 0.3)
  }

  @Test(arguments: [AppletIcon.Rendering.monochrome, .hierarchical, .palette])
  func gradientShadesTheSymbol(rendering: AppletIcon.Rendering) throws {
    func shades(gradient: Bool) throws -> Int {
      let tile = AppletIcon.Tile(symbol: "heart.fill", rendering: rendering, colors: [.system(.pink)], gradient: gradient, background: [.rgb(red: 1, green: 1, blue: 1)])
      let bitmap = NSBitmapImageRep(cgImage: try AppletIcon.tile(.tile(tile), pixels: 128))

      return Set((40..<88).compactMap { row in bitmap.colorAt(x: 64, y: row)?.description }).count
    }

    #expect(try shades(gradient: true) > shades(gradient: false) + 4)
  }

  @MainActor @Test func oneImageIsKeptPerLookAndSize() {
    let look = AppletIcon.Look.tile(.init(symbol: "star.fill", background: [.system(.red)]))
    let first = AppletIcon.image(look, points: 16)

    #expect(first === AppletIcon.image(look, points: 16))
    #expect(first !== AppletIcon.image(look, points: 32))
    #expect(first.size == NSSize(width: 16, height: 16))
  }
}
