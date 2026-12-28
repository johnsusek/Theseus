import AppKit
import TheseusCore

/// An applet's icon: a rounded tile with an SF Symbol on it, as the manifest's `icon` describes, or the gray template with a dashed
/// outline when the manifest has no icon or a bad one. Every list that shows the applet draws it the same way.
package enum AppletIcon {
  package enum Look: Hashable, Sendable {
    case tile(Tile)
    case template
  }

  package enum Rendering: String, CaseIterable, Sendable {
    case monochrome, hierarchical, palette, multicolor
  }

  package enum VariableMode: String, CaseIterable, Sendable {
    case color, draw
  }

  /// A checked `icon`: every value known and in range.
  package struct Tile: Hashable, Sendable {
    var symbol: String
    var rendering = Rendering.monochrome
    /// Empty for the standard ink, white or near-black by the background.
    var colors: [AppletColor] = []
    var gradient = false
    var variable: Double?
    var variableMode: VariableMode?
    /// One color, or two for a top-to-bottom gradient.
    var background = [AppletColor.standard]
    var scale = 1.0
  }

  private struct Key: Hashable {
    var look: Look
    var points: Double
  }

  static let templateSymbol = "app.dashed"
  /// The symbol of an icon that names none.
  static let standardSymbol = "app.fill"
  static let scales = 0.5...1.5

  @MainActor private static var images: [Key: NSImage] = [:]

  /// The look the manifest asks for, and what is wrong with its icon, which then gives the template.
  package static func look(for manifest: Library.Item.Manifest) -> (look: Look, problems: [String]) {
    guard let icon = manifest.icon else { return (.template, []) }

    var problems: [String] = []
    var tile = Tile(symbol: icon.symbol ?? standardSymbol, gradient: icon.gradient ?? false)

    func parse(_ names: [String]) -> [AppletColor] {
      names.compactMap { name in
        if let color = AppletColor(name) { return color }

        problems.append("Color \"\(name)\" is not one of \(AppletColor.names.joined(separator: ", ")) or #RRGGBB.")
        return nil
      }
    }

    if let name = icon.rendering {
      if let rendering = Rendering(rawValue: name) {
        tile.rendering = rendering
      } else {
        problems.append("Rendering \"\(name)\" is not one of \(Rendering.allCases.map(\.rawValue).joined(separator: ", ")).")
      }
    }

    if let colors = icon.colors {
      if colors.count > 3 {
        problems.append("colors lists \(colors.count) colors; a symbol takes at most three.")
      } else if colors.count > 1, [.monochrome, .hierarchical].contains(tile.rendering) {
        problems.append("colors lists \(colors.count) colors; \(tile.rendering.rawValue) takes one, palette up to three.")
      }

      tile.colors = parse(colors)
    }

    if let background = icon.background {
      if !(1...2).contains(background.count) { problems.append("background takes one color or two.") }

      tile.background = parse(background)
    }

    if let variable = icon.variable {
      if (0...1).contains(variable) { tile.variable = variable } else { problems.append("variable \(variable) is not between 0 and 1.") }
    }

    if let name = icon.variableMode {
      if let mode = VariableMode(rawValue: name) {
        tile.variableMode = mode
      } else {
        problems.append("variableMode \"\(name)\" is not one of \(VariableMode.allCases.map(\.rawValue).joined(separator: ", ")).")
      }
    }

    if let scale = icon.scale {
      if scales.contains(scale) { tile.scale = scale } else { problems.append("scale \(scale) is not between 0.5 and 1.5.") }
    }

    if NSImage(systemSymbolName: tile.symbol, accessibilityDescription: nil) == nil { problems.append("\"\(tile.symbol)\" is not an SF Symbol.") }

    guard problems.isEmpty else { return (.template, problems) }

    return (.tile(tile), [])
  }

  /// The look of the applet in `folder`. A manifest that does not read gives the template and is logged.
  package static func look(of folder: URL) -> Look {
    do {
      return look(for: try Library.Item.read(folder).manifest).look
    } catch {
      log.error("Applet manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return .template
    }
  }

  /// The icon of the applet in `folder`, `points` square.
  @MainActor package static func image(of folder: URL, points: Double) -> NSImage { image(look(of: folder), points: points) }

  @MainActor package static func image(for manifest: Library.Item.Manifest, points: Double) -> NSImage { image(look(for: manifest).look, points: points) }

  /// The icon `points` square, drawn at whatever scale it is shown, one image per look and size.
  @MainActor package static func image(_ look: Look, points: Double) -> NSImage {
    let key = Key(look: look, points: points)

    if let image = images[key] { return image }

    let image = NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
      draw(look, in: rect)
      return true
    }

    images[key] = image
    return image
  }

  static func tile(_ look: Look, pixels: Int) throws -> CGImage {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ToolFailure("The icon could not be drawn at \(pixels) pixels.") }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw(look, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()

    guard let image = context.makeImage() else { throw ToolFailure("The icon could not be drawn at \(pixels) pixels.") }

    return image
  }

  /// Draws the icon into the current graphics context, filling `canvas`.
  static func draw(_ look: Look, in canvas: CGRect) {
    // The macOS icon grid leaves a tenth of the canvas around the tile.
    let rect = canvas.insetBy(dx: canvas.width * 0.1, dy: canvas.height * 0.1)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)

    switch look {
    case .tile(let tile):
      fill(tile.background.map(color))?.draw(in: path, angle: -90)
      drawSymbol(tile, in: rect)
    case .template:
      NSGradient(starting: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1), ending: NSColor(srgbRed: 0.89, green: 0.89, blue: 0.9, alpha: 1))?.draw(in: path, angle: -90)
      drawSymbol(Tile(symbol: templateSymbol, colors: [.rgb(red: 0.53, green: 0.53, blue: 0.55)]), in: rect)
    }
  }

  /// Two colors run top to bottom. One color gets a light top, or for a near-white tile a slightly darker foot, as stock icons have.
  private static func fill(_ colors: [NSColor]) -> NSGradient? {
    guard let top = colors.first else { return nil }
    guard colors.count == 1 else { return NSGradient(starting: top, ending: colors[1]) }
    guard luminance(top) < 0.9 else { return NSGradient(starting: top, ending: top.blended(withFraction: 0.1, of: .black) ?? top) }

    return NSGradient(starting: top.blended(withFraction: 0.18, of: .white) ?? top, ending: top)
  }

  private static func luminance(_ color: NSColor) -> Double { 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent }

  static func symbolImage(_ tile: Tile, pointSize: Double) -> NSImage? {
    let background = tile.background.map(color)
    let light = background.map(luminance).reduce(0, +) / Double(max(background.count, 1)) > 0.8
    let standardInk = light ? NSColor(srgbRed: 0.15, green: 0.15, blue: 0.17, alpha: 1) : .white
    let ink = tile.colors.isEmpty ? [standardInk] : tile.colors.map(color)
    var configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)

    switch tile.rendering {
    // AppKit draws no gradient for a palette of one color, so a single color fills every layer's slot.
    case .monochrome: configuration = configuration.applying(.init(paletteColors: Array(repeating: ink[0], count: 3)))
    case .hierarchical: configuration = configuration.applying(.init(hierarchicalColor: ink[0]))
    case .palette: configuration = configuration.applying(.init(paletteColors: ink.count == 1 ? Array(repeating: ink[0], count: 3) : ink))
    case .multicolor: configuration = configuration.applying(.preferringMulticolor())
    }

    if tile.gradient { configuration = configuration.applying(.init(colorRenderingMode: .gradient)) }

    if let mode = tile.variableMode { configuration = configuration.applying(.init(variableValueMode: mode == .draw ? .draw : .color)) }

    var image = NSImage(systemSymbolName: tile.symbol, accessibilityDescription: nil)

    if let variable = tile.variable { image = NSImage(systemSymbolName: tile.symbol, variableValue: variable, accessibilityDescription: nil) }

    return image?.withSymbolConfiguration(configuration)
  }

  private static func drawSymbol(_ tile: Tile, in rect: CGRect) {
    guard let context = NSGraphicsContext.current?.cgContext, let image = symbolImage(tile, pointSize: 128), image.size.width > 0, image.size.height > 0 else { return }

    // A large symbol scaled down as a bitmap, because AppKit rounds a small symbol's size and place to whole points and pixels.
    var source = CGRect(x: 0, y: 0, width: image.size.width * 2, height: image.size.height * 2)
    guard let glyph = image.cgImage(forProposedRect: &source, context: nil, hints: nil) else { return }

    // The image has some padding, so at 0.9 of the tile the glyph itself reaches about three quarters of it.
    let fitted = min(0.9 * tile.scale, 1.1) * rect.width / max(image.size.width, image.size.height)
    let size = NSSize(width: image.size.width * fitted, height: image.size.height * fitted)

    context.interpolationQuality = .high
    context.draw(glyph, in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
  }

  /// The color in the light appearance, so an icon looks the same whatever the appearance when it is drawn.
  static func color(_ color: AppletColor) -> NSColor {
    let system: NSColor

    switch color {
    case .rgb(let red, let green, let blue): return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    case .system(let name):
      system = switch name {
      case .red: .systemRed
      case .orange: .systemOrange
      case .yellow: .systemYellow
      case .green: .systemGreen
      case .mint: .systemMint
      case .teal: .systemTeal
      case .cyan: .systemCyan
      case .blue: .systemBlue
      case .indigo: .systemIndigo
      case .purple: .systemPurple
      case .pink: .systemPink
      case .brown: .systemBrown
      case .gray: .systemGray
      }
    }

    var resolved = system

    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { resolved = system.usingColorSpace(.sRGB) ?? system }
    return resolved
  }
}
