import SwiftUI

/// What an applet declares in the one type named `Main`: the places its views show. The folder's `applet.json` names it.
///
/// ```swift
/// struct Main: Applet {
///   var body: some Contribution {
///     ViewerTab(systemImage: "basket") { PantryView() }
///     SidebarList("Pantry", systemImage: "basket") { PantryList() }
///   }
/// }
/// ```
@MainActor
public protocol Applet {
  /// The type of the contributions `body` lists.
  associatedtype Body: Contribution

  /// Makes the applet with no arguments, which is how Theseus makes `Main`.
  init()

  /// The applet's Viewer tabs, sidebar lists and windows, in the order they show.
  @ContributionBuilder var body: Body { get }
}

/// What a compiled applet hands Theseus: the type of its `Main`. Theseus writes the function that returns it, so an applet never
/// makes one itself.
public final class AppletBox {
  /// The applet's `Main` type.
  public let type: any Applet.Type

  /// Wraps the applet's `Main` type.
  public init(_ type: any Applet.Type) { self.type = type }
}

/// A value kept in a JSON file in the `data` subfolder of the applet's folder, such as `data/notes.json`. Setting it writes the file,
/// making `data` if needed, and an edit to the file from outside, by Claude or anyone, updates every view that reads it. A missing file,
/// or one that does not decode as `Value`, reads as the initial value.
@MainActor @propertyWrapper
public struct AppletFile<Value: Codable>: DynamicProperty {
  @Environment(\.theseus) private var theseus
  private let name: String
  private let initial: Value

  /// `name` is the file's name, with or without `.json`: letters, digits, `_` and `-`.
  public init(wrappedValue: Value, _ name: String) {
    initial = wrappedValue
    self.name = name.hasSuffix(".json") ? name : name + ".json"
  }

  /// The file's value with any unsaved edit. Setting it saves the new value to the file.
  public var wrappedValue: Value {
    get { theseus.data.value(name, initial: initial) }
    nonmutating set { theseus.data.set(newValue, name) }
  }

  /// A binding to the value, for a control that edits it.
  public var projectedValue: Binding<Value> {
    let data = theseus.data
    let name = name
    let initial = initial

    return Binding(get: { data.value(name, initial: initial) }, set: { data.set($0, name) })
  }
}

/// The text of a markdown file in the `data` subfolder of the applet's folder, such as `data/notes.md`. It works like `AppletFile`:
/// setting it writes the file, and an edit to the file from outside updates every view that reads it. A missing file reads as empty text.
@MainActor @propertyWrapper
public struct AppletText: DynamicProperty {
  @Environment(\.theseus) private var theseus
  private let name: String

  /// `name` is the file's name, with or without `.md`: letters, digits, `_` and `-`.
  public init(_ name: String) { self.name = name.hasSuffix(".md") ? name : name + ".md" }

  /// The file's text with any unsaved edit. Setting it saves the new text to the file.
  public var wrappedValue: String {
    get { theseus.data.text(name) }
    nonmutating set { theseus.data.setText(newValue, name) }
  }

  /// A binding to the text, for a `TextEditor` or `TextField`.
  public var projectedValue: Binding<String> {
    let data = theseus.data
    let name = name

    return Binding(get: { data.text(name) }, set: { data.setText($0, name) })
  }
}
