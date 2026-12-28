import AppKit
import SwiftUI
import TheseusCore
import TheseusStorage
import TheseusUI

/// Asks for the values the task's variables need, starting from the ones it last ran with, and saves all but passwords for the next run.
/// Empty for a task without variables, nil on Cancel or when another sheet is in the way.
@MainActor
func askTaskValues(_ name: String, in project: URL, on window: NSWindow?) async throws -> [String: String]? {
  let variables = try LaunchFiles(project).tasks().first { $0.name == name }?.variables ?? []
  guard !variables.isEmpty else { return [:] }

  guard let window else { throw ToolFailure("\(name) needs values, and there is no window to ask for them in.") }

  window.makeKeyAndOrderFront(nil)
  guard window.attachedSheet == nil else {
    NSSound.beep()
    return nil
  }

  var saved: [String: [String: [String: String]]] = AppSettings.shared.read(.taskValues) ?? [:]
  let path = project.standardizedFileURL.path
  let previous = saved[path]?[name] ?? [:]
  let initial = Dictionary(uniqueKeysWithValues: variables.map { ($0.key, $0.initialValue(previous: previous[$0.key])) })

  guard let values = await askInSheet(name, variables, initial, on: window) else { return nil }

  // Another window's task may have saved while this one asked.
  saved = AppSettings.shared.read(.taskValues) ?? [:]
  saved[path, default: [:]][name] = values.filter { value in variables.contains { $0.key == value.key && $0.kind != .password } }
  AppSettings.shared.write(saved, .taskValues)
  return values
}

@MainActor
private func askInSheet(_ title: String, _ variables: [TaskVariable], _ values: [String: String], on window: NSWindow) async -> [String: String]? {
  var entered: [String: String]?
  let sheet = NSWindow()

  sheet.contentViewController = NSHostingController(rootView: TaskValuesView(title: title, variables: variables, values: values) { [weak window, weak sheet] result in
    guard let window, let sheet else { return }

    entered = result
    window.endSheet(sheet, returnCode: result == nil ? .cancel : .OK)
  })

  let response = await runSheet(sheet, on: window) { await window.beginSheet(sheet) }
  return response == .OK ? entered : nil
}

/// One field or picker for each variable of a task, with Cancel and Start.
private struct TaskValuesView: View {
  let title: String
  let variables: [TaskVariable]
  @State var values: [String: String]
  @FocusState private var focused: String?
  /// Gets the values on Start and nil on Cancel.
  let finish: ([String: String]?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title).font(.headline)

      Form {
        ForEach(variables, id: \.key) { variable in field(variable) }
      }
      .formStyle(.columns)

      HStack {
        Spacer()
        Button(.commonCancel) { finish(nil) }.keyboardShortcut(.cancelAction)
        Button(.serverStart) { finish(values) }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 420)
    .onAppear { focused = variables.first { [.text, .password].contains($0.kind) }?.key }
  }

  @ViewBuilder
  private func field(_ variable: TaskVariable) -> some View {
    let value = Binding { values[variable.key] ?? "" } set: { values[variable.key] = $0 }
    // A long description wraps instead of squeezing the fields.
    let label = Text(variable.label).multilineTextAlignment(.trailing).frame(maxWidth: 140, alignment: .trailing).fixedSize(horizontal: false, vertical: true)

    switch variable.kind {
    case .text: TextField(text: value) { label }.accessibilityLabel(variable.label).focused($focused, equals: variable.key)
    case .password: SecureField(text: value) { label }.accessibilityLabel(variable.label).focused($focused, equals: variable.key)
    case .choice(let options):
      let picker = Picker(selection: value) {
        ForEach(options, id: \.value) { option in Text(option.label).tag(option.value) }
      } label: { label }

      // Longer labels would not fit side by side.
      if options.count <= 4, options.map(\.label.count).reduce(0, +) <= 30 {
        picker.pickerStyle(.segmented)
      } else {
        picker.pickerStyle(.menu)
      }
    }
  }
}
