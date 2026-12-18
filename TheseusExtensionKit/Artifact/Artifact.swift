import Foundation
import SwiftUI

/// What a native artifact declares in the one type named `Main`: the view its Viewer tab shows. The folder's `artifact.webmanifest`
/// names it.
///
/// ```swift
/// struct Main: Artifact {
///   @ArtifactFile("notes") var notes: [String] = []
///
///   var body: some View {
///     List(notes, id: \.self) { Text($0) }
///   }
/// }
/// ```
public protocol Artifact: View {
  init()
}

/// A value kept in a JSON file at the top of a native artifact's folder, such as `notes.json`. Setting it writes the file, and an edit
/// to the file from outside, by Claude or anyone, updates every view that reads it. A missing file, or one that does not decode as
/// `Value`, reads as the initial value.
@MainActor @propertyWrapper
public struct ArtifactFile<Value: Codable>: DynamicProperty {
  @Environment(\.theseus) private var theseus
  private let name: String
  private let initial: Value

  /// `name` is the file's name, with or without `.json`: letters, digits, `_` and `-`.
  public init(wrappedValue: Value, _ name: String) {
    initial = wrappedValue
    self.name = name.hasSuffix(".json") ? name : name + ".json"
  }

  public var wrappedValue: Value {
    get { theseus.data.value(name, initial: initial) }
    nonmutating set { theseus.data.set(newValue, name) }
  }

  public var projectedValue: Binding<Value> {
    let data = theseus.data
    let name = name
    let initial = initial

    return Binding(get: { data.value(name, initial: initial) }, set: { data.set($0, name) })
  }
}
