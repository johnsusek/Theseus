import SwiftUI

/// What an extension declares in the one type named `Main`: its display name and what it adds to Theseus.
///
/// ```swift
/// struct Main: TheseusExtension {
///   let name = "Serving Scaler"
///
///   var body: some Contribution {
///     ViewerTab("Scaler", systemImage: "scalemass") { ScalerView() }
///   }
/// }
/// ```
@MainActor
public protocol TheseusExtension {
  associatedtype Body: Contribution

  init()

  /// The name Theseus shows for the extension.
  var name: String { get }

  @ContributionBuilder var body: Body { get }
}

/// What a compiled extension hands Theseus: the type of its `Main`. Theseus writes the function that returns it, so an extension never
/// makes one itself.
public final class ExtensionBox {
  public let type: any TheseusExtension.Type

  public init(_ type: any TheseusExtension.Type) { self.type = type }
}
