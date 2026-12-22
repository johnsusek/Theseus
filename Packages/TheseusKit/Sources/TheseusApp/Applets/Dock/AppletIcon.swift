import AppKit
import ImageIO
import TheseusCore
import UniformTypeIdentifiers

/// An applet's icon: a rounded tile in the manifest's tint with its symbol in white, written as an `.icns`.
enum AppletIcon {
  /// The icns's ten images, 16 to 512 points at 1x and 2x. ImageIO files an image under the point size its pixels and DPI give.
  static let slots: [(pixels: Int, dpi: Double)] = [(16, 72), (32, 144), (32, 72), (64, 144), (128, 72), (256, 144), (256, 72), (512, 144), (512, 72), (1024, 144)]

  struct Drawn {
    /// Nil when the manifest asks for no icon or a bad one, so the template shows.
    var icns: Data?
    var problems: [String]
  }

  /// Draws the manifest's icon. An unknown symbol or tint is reported in `problems` and gives the template look.
  static func draw(for manifest: LocalArtifact.Manifest) -> Drawn {
    guard manifest.hasIcon else { return Drawn(icns: nil, problems: []) }

    var problems: [String] = []
    let tint = manifest.tint.flatMap { AppletTint(rawValue: $0) } ?? AppletTint.standard
    let symbol = manifest.symbol ?? AppletTint.standardSymbol

    if let name = manifest.tint, AppletTint(rawValue: name) == nil {
      problems.append("Tint \"\(name)\" is not one of \(AppletTint.allCases.map(\.rawValue).joined(separator: ", ")).")
    }

    if NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil { problems.append("\"\(symbol)\" is not an SF Symbol.") }

    guard problems.isEmpty else { return Drawn(icns: nil, problems: problems) }

    do {
      return Drawn(icns: try icns(symbol: symbol, tint: tint), problems: [])
    } catch {
      return Drawn(icns: nil, problems: ["The icon could not be written: \(error.localizedDescription)"])
    }
  }

  static func icns(symbol: String, tint: AppletTint) throws -> Data {
    let data = NSMutableData()

    guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,UTType.icns.identifier as CFString, slots.count, nil) else { throw ToolFailure("ImageIO cannot write icns.") }

    for slot in slots {
      let properties = [kCGImagePropertyDPIWidth: slot.dpi, kCGImagePropertyDPIHeight: slot.dpi] as CFDictionary

      CGImageDestinationAddImage(destination, try tile(symbol: symbol, tint: tint, pixels: slot.pixels), properties)
    }

    guard CGImageDestinationFinalize(destination) else { throw ToolFailure("ImageIO could not finish the icns.") }

    return data as Data
  }

  static func tile(symbol: String, tint: AppletTint, pixels: Int) throws -> CGImage {
    guard
      let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    else { throw ToolFailure("The icon could not be drawn at \(pixels) pixels.") }

    let canvas = CGFloat(pixels)
    // The macOS icon grid leaves a tenth of the canvas around the tile.
    let rect = CGRect(x: canvas * 0.1, y: canvas * 0.1, width: canvas * 0.8, height: canvas * 0.8)
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    let color = Self.color(tint)
    let configuration = NSImage.SymbolConfiguration(pointSize: canvas * 0.4, weight: .medium).applying(.init(paletteColors: [.white]))

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    defer { NSGraphicsContext.restoreGraphicsState() }

    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)

    NSGradient(starting: color.blended(withFraction: 0.18, of: .white) ?? color, ending: color)?.draw(in: path, angle: -90)

    guard let symbolImage = base.withSymbolConfiguration(configuration) else { throw ToolFailure("\(symbol) could not be configured.") }

    let fitted = min(rect.width * 0.6 / symbolImage.size.width, rect.height * 0.6 / symbolImage.size.height)
    let size = NSSize(width: symbolImage.size.width * fitted, height: symbolImage.size.height * fitted)

    symbolImage.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))

    guard let image = context.makeImage() else { throw ToolFailure("The icon could not be drawn at \(pixels) pixels.") }

    return image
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
