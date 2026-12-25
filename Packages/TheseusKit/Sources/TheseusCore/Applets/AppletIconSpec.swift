import Foundation

extension LocalArtifact.Manifest {
  /// What `applet.json`'s `icon` asks for, as written; `AppletIcon` checks the values and reports what is wrong with them.
  public struct Icon: Codable, Equatable, Hashable, Sendable {
    /// An SF Symbol name.
    public var symbol: String?
    /// monochrome, hierarchical, palette or multicolor.
    public var rendering: String?
    /// The symbol's colors: one for monochrome or hierarchical, up to three for palette.
    public var colors: [String]?
    /// Whether the symbol's colors are drawn as gradients.
    public var gradient: Bool?
    /// A variable value from 0 to 1, for symbols that have one.
    public var variable: Double?
    /// color or draw.
    public var variableMode: String?
    /// The tile's color, or two colors for a top-to-bottom gradient; written as one string or a list.
    public var background: [String]?
    /// A factor from 0.5 to 1.5 on the symbol's standard size.
    public var scale: Double?

    public init(symbol: String? = nil, rendering: String? = nil, colors: [String]? = nil, gradient: Bool? = nil, variable: Double? = nil, variableMode: String? = nil, background: [String]? = nil, scale: Double? = nil) {
      self.symbol = symbol
      self.rendering = rendering
      self.colors = colors
      self.gradient = gradient
      self.variable = variable
      self.variableMode = variableMode
      self.background = background
      self.scale = scale
    }

    private enum CodingKeys: String, CodingKey { case symbol, rendering, colors, gradient, variable, variableMode, background, scale }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
      rendering = try container.decodeIfPresent(String.self, forKey: .rendering)
      colors = try container.decodeIfPresent([String].self, forKey: .colors)
      gradient = try container.decodeIfPresent(Bool.self, forKey: .gradient)
      variable = try container.decodeIfPresent(Double.self, forKey: .variable)
      variableMode = try container.decodeIfPresent(String.self, forKey: .variableMode)
      scale = try container.decodeIfPresent(Double.self, forKey: .scale)

      do {
        background = try container.decodeIfPresent(String.self, forKey: .background).map { [$0] }
      } catch DecodingError.typeMismatch {
        background = try container.decode([String].self, forKey: .background)
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encodeIfPresent(symbol, forKey: .symbol)
      try container.encodeIfPresent(rendering, forKey: .rendering)
      try container.encodeIfPresent(colors, forKey: .colors)
      try container.encodeIfPresent(gradient, forKey: .gradient)
      try container.encodeIfPresent(variable, forKey: .variable)
      try container.encodeIfPresent(variableMode, forKey: .variableMode)
      try container.encodeIfPresent(scale, forKey: .scale)

      if let background, background.count == 1 {
        try container.encode(background[0], forKey: .background)
      } else {
        try container.encodeIfPresent(background, forKey: .background)
      }
    }
  }
}
