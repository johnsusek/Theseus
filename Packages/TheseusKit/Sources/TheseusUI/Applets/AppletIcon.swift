import AppKit
import ImageIO
import TheseusCore
import UniformTypeIdentifiers

/// An applet's icon: a rounded tile in the manifest's tint with its symbol in white, or the gray template with a dashed outline when
/// the manifest names neither or a bad one. The Dock bundle's `.icns` and every list that shows the applet draw it the same way.
package enum AppletIcon {
  package enum Look: Hashable, Sendable {
    case tile(symbol: String, tint: AppletTint)
    case template
  }

  private struct Key: Hashable {
    var look: Look
    var points: Double
  }

  /// The icns's ten images, 16 to 512 points at 1x and 2x. ImageIO files an image under the point size its pixels and DPI give.
  static let slots: [(pixels: Int, dpi: Double)] = [(16, 72), (32, 144), (32, 72), (64, 144), (128, 72), (256, 144), (256, 72), (512, 144), (512, 72), (1024, 144)]
  static let templateSymbol = "app.dashed"

  @MainActor private static var images: [Key: NSImage] = [:]

  /// The look the manifest asks for, and what is wrong with its symbol or tint, which then gives the template.
  package static func look(for manifest: LocalArtifact.Manifest) -> (look: Look, problems: [String]) {
    guard manifest.symbol != nil || manifest.tint != nil else { return (.template, []) }

    var problems: [String] = []
    let symbol = manifest.symbol ?? AppletTint.standardSymbol

    if let name = manifest.tint, AppletTint(rawValue: name) == nil {
      problems.append("Tint \"\(name)\" is not one of \(AppletTint.allCases.map(\.rawValue).joined(separator: ", ")).")
    }

    if NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil { problems.append("\"\(symbol)\" is not an SF Symbol.") }

    guard problems.isEmpty else { return (.template, problems) }

    return (.tile(symbol: symbol, tint: manifest.tint.flatMap(AppletTint.init(rawValue:)) ?? .standard), [])
  }

  /// The look of the applet in `folder`. A manifest that does not read gives the template and is logged.
  package static func look(of folder: URL) -> Look {
    do {
      return look(for: try LocalArtifact.read(folder).manifest).look
    } catch {
      log.error("Applet manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return .template
    }
  }

  /// The icon of the applet in `folder`, `points` square.
  @MainActor package static func image(of folder: URL, points: Double) -> NSImage { image(look(of: folder), points: points) }

  @MainActor package static func image(for manifest: LocalArtifact.Manifest, points: Double) -> NSImage { image(look(for: manifest).look, points: points) }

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

  package static func icns(_ look: Look) throws -> Data {
    let data = NSMutableData()

    guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.icns.identifier as CFString, slots.count, nil) else { throw ToolFailure("ImageIO cannot write icns.") }

    for slot in slots {
      let properties = [kCGImagePropertyDPIWidth: slot.dpi, kCGImagePropertyDPIHeight: slot.dpi] as CFDictionary

      CGImageDestinationAddImage(destination, try tile(look, pixels: slot.pixels), properties)
    }

    guard CGImageDestinationFinalize(destination) else { throw ToolFailure("ImageIO could not finish the icns.") }

    return data as Data
  }

  static func tile(_ look: Look, pixels: Int) throws -> CGImage {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw ToolFailure("The icon could not be drawn at \(pixels) pixels.")
    }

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
    let fill: NSGradient?
    let symbol: String
    let ink: NSColor

    switch look {
    case .tile(let name, let tint):
      let color = Self.color(tint)
      fill = NSGradient(starting: color.blended(withFraction: 0.18, of: .white) ?? color, ending: color)
      symbol = name
      ink = .white
    case .template:
      fill = NSGradient(starting: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1), ending: NSColor(srgbRed: 0.89, green: 0.89, blue: 0.9, alpha: 1))
      symbol = templateSymbol
      ink = NSColor(srgbRed: 0.53, green: 0.53, blue: 0.55, alpha: 1)
    }

    fill?.draw(in: path, angle: -90)

    let configuration = NSImage.SymbolConfiguration(pointSize: canvas.width * 0.4, weight: .medium).applying(.init(paletteColors: [ink]))
    guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration), image.size.width > 0, image.size.height > 0 else { return }

    let fitted = min(rect.width * 0.6 / image.size.width, rect.height * 0.6 / image.size.height)
    let size = NSSize(width: image.size.width * fitted, height: image.size.height * fitted)

    image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
  }

  /// The system's standard color in the light appearance, so an icon looks the same whatever the appearance when it is drawn.
  static func color(_ tint: AppletTint) -> NSColor {
    let system: NSColor = switch tint {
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
    var resolved = system

    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { resolved = system.usingColorSpace(.sRGB) ?? system }
    return resolved
  }
}
