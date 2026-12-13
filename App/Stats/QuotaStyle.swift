import AppKit
import ClaudeWorkspace
import SwiftUI

/// Series colors and names for the quota charts. Hues come from a palette checked for color-blind separation, in a fixed order, with
/// their own steps for dark mode, so a model or waste kind keeps its color on every page.
enum QuotaStyle {
  private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    })
  }

  static let slots = [color(0x2A78D6, 0x3987E5), color(0xEB6834, 0xD95926), color(0x1BAF7A, 0x199E70), color(0xEDA100, 0xC98500), color(0xE87BA4, 0xD55181)]
  /// The sequential blue ramp's ends, for the 5-hour window strip.
  static let rampLow = color(0xCDE2FB, 0x184F95)
  static let rampHigh = color(0x1C5CAB, 0x86B6EF)

  static func color(_ family: ModelFamily) -> Color { slots[ModelFamily.allCases.firstIndex(of: family) ?? 0] }
  static func color(_ kind: WasteKind) -> Color { slots[WasteKind.allCases.firstIndex(of: kind) ?? 0] }

  static func title(_ family: ModelFamily) -> LocalizedStringResource {
    switch family {
    case .opus: .statsModelOpus
    case .fable: .statsModelFable
    case .sonnet: .statsModelSonnet
    case .haiku: .statsModelHaiku
    case .other: .statsModelOther
    }
  }

  static func title(_ kind: WasteKind) -> LocalizedStringResource {
    switch kind {
    case .coldResume: .statsWasteColdResume
    case .retryLoop: .statsWasteRetryLoop
    case .failedBuild: .statsWasteFailedBuild
    case .largeContext: .statsWasteLargeContext
    }
  }
}
