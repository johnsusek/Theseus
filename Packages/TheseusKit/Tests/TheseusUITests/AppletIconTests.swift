import AppKit
import Testing
import TheseusCore
@testable import TheseusUI

@Suite struct AppletIconTests {
  typealias Icon = Library.Item.Manifest.Icon

  private func look(_ icon: Icon) -> (look: AppletIcon.Look, problems: [String]) { AppletIcon.look(for: .init(name: "A", icon: icon)) }

  @Test func anIconNamesItsSymbolAndBackground() {
    let (look, problems) = look(Icon(symbol: "carrot.fill", background: ["orange"]))

    #expect(problems.isEmpty)
    #expect(look == .tile(.init(symbol: "carrot.fill", background: [.system(.orange)])))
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

    try Data(#"{"name": "Pantry", "icon": {"symbol": "carrot.fill", "background": "orange"}}"#.utf8).write(to: folder.appending(path: Library.Item.appletManifest))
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

  @Test(arguments: ["circle.fill", "square.fill", "plus"], [28, 32, 128])
  func theGlyphIsCentered(symbol: String, pixels: Int) throws {
    let black = AppletColor.rgb(red: 0, green: 0, blue: 0)
    let bitmap = NSBitmapImageRep(cgImage: try AppletIcon.tile(.tile(.init(symbol: symbol, background: [black, black])), pixels: pixels))
    var (sum, sumX, sumY) = (0.0, 0.0, 0.0)

    for row in 0..<pixels {
      for column in 0..<pixels {
        let value = bitmap.colorAt(x: column, y: row)?.redComponent ?? 0
        sum += value
        sumX += value * (Double(column) + 0.5)
        sumY += value * (Double(row) + 0.5)
      }
    }

    #expect(abs(sumX / sum - Double(pixels) / 2) < 0.25)
    #expect(abs(sumY / sum - Double(pixels) / 2) < 0.25)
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
