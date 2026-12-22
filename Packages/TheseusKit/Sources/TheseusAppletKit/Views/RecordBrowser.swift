import SwiftUI
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// A collection's records in a sidebar, a table and an inspector, the first window of most applets. The sidebar lists All, each value of
/// `group` with its count, and New Files while unused attachments exist. Clicking a header sorts, cells and the inspector edit, the
/// toolbar adds and searches, Delete removes, and Edit > Undo takes back adds, deletes and edits. Records whose ids start `sample-`
/// show a bar that removes them.
///
/// ```swift
/// AppletWindow {
///   RecordBrowser($items, title: \.name, group: \.room) {
///     Column("Name", \.name)
///     Column("Category", \.category)
///     Column("Value", \.value)
///     Column("Photos", attachments: \.photos)
///   }
/// }
/// ```
public struct RecordBrowser<Record: AppletRecord>: View {
  @Environment(\.theseus) private var theseus
  @Environment(\.undoManager) private var undoManager
  @State private var scope: RecordScope? = .all
  @State private var selection = Set<String>()
  @State private var order: [RecordOrder<Record>] = []
  @State private var search = ""
  @State private var showsInspector = false
  @State private var undoTarget = UndoTarget()
  private let records: AppletCollection<Record>.Records
  private let title: KeyPath<Record, String>
  private let group: WritableKeyPath<Record, String>?
  private let columns: [Column<Record>]

  /// `title` names a record in search; `group` is the field the sidebar lists values of, which Add fills from the selected one.
  public init(_ records: AppletCollection<Record>.Records, title: KeyPath<Record, String>, group: WritableKeyPath<Record, String>? = nil, @ColumnBuilder<Record> columns: () -> [Column<Record>]) {
    self.records = records
    self.title = title
    self.group = group
    self.columns = columns().enumerated().map { index, column in
      var column = column
      column.index = index
      return column
    }
  }

  public var body: some View {
    let all = records.data.records(records.collection, as: Record.self)
    let unused = RecordBrowsing.unused(theseus.attachments)

    NavigationSplitView {
      sidebar(all, unused)
    } detail: {
      detail(all, unused)
        .inspector(isPresented: $showsInspector) { inspector(all) }
        .toolbar {
          ToolbarItem {
            Button(String(localized: .Kit.browserAdd), systemImage: "plus") { add() }
              .help(String(localized: .Kit.browserAdd))
          }

          ToolbarItem {
            Button(String(localized: .Kit.browserInspector), systemImage: "sidebar.trailing") { showsInspector.toggle() }
              .help(String(localized: .Kit.browserInspector))
          }
        }
    }
    .searchable(text: $search)
    .onChange(of: unused.isEmpty) { _, isEmpty in
      if isEmpty, scope == .newFiles { scope = .all }
    }
  }

  // MARK: Sidebar

  private func sidebar(_ all: [Record], _ unused: [TheseusAttachment]) -> some View {
    List(selection: $scope) {
      Label(String(localized: .Kit.browserAll), systemImage: "tray.full")
        .badge(all.count)
        .tag(RecordScope.all)

      if let group {
        Section {
          ForEach(RecordBrowsing.groups(all, by: group), id: \.name) { value in
            Label(value.name.isEmpty ? String(localized: .Kit.browserNone) : value.name, systemImage: "folder")
              .badge(value.count)
              .tag(RecordScope.group(value.name))
          }
        }
      }

      if !unused.isEmpty {
        Section {
          Label(String(localized: .Kit.browserNewFiles), systemImage: "photo.on.rectangle.angled")
            .badge(unused.count)
            .tag(RecordScope.newFiles)
        }
      }
    }
    .listStyle(.sidebar)
  }

  // MARK: Table

  @ViewBuilder private func detail(_ all: [Record], _ unused: [TheseusAttachment]) -> some View {
    if scope == .newFiles {
      NewFiles(attachments: unused.filter { search.isEmpty || $0.name.localizedStandardContains(search) })
    } else {
      table(all)
    }
  }

  private func table(_ all: [Record]) -> some View {
    let rows = RecordBrowsing.rows(all, scope: scope ?? .all, group: group, search: search, title: title, columns: columns, order: order)
    let samples = RecordBrowsing.samples(all)

    return Table(rows, selection: $selection, sortOrder: $order) {
      TableColumnForEach(columns) { column in
        TableColumn(Text(verbatim: column.title), sortUsing: RecordOrder(column)) { record in
          cell(column, record)
        }
      }
    }
    .contextMenu(forSelectionType: String.self) { ids in
      Button(String(localized: .Kit.browserDelete), role: .destructive) { delete(ids, from: all) }
        .disabled(ids.isEmpty)
    } primaryAction: { ids in
      if !ids.isEmpty { showsInspector = true }
    }
    .onDeleteCommand { delete(selection, from: all) }
    .safeAreaInset(edge: .top, spacing: 0) {
      if !samples.isEmpty {
        HStack {
          Text(.Kit.browserSamples)
          Spacer()
          Button(String(localized: .Kit.browserRemoveSamples)) { delete(Set(samples), from: all, action: .Kit.browserRemoveSamples) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
      }
    }
  }

  @ViewBuilder private func cell(_ column: Column<Record>, _ record: Record) -> some View {
    switch column.field {
    case .text(let key):
      TextField(column.title, value: binding(key, of: record.id, action: column.title), format: PlainText()).textFieldStyle(.plain).labelsHidden()
    case .number(let key):
      TextField(column.title, value: binding(key, of: record.id, action: column.title), format: .number).textFieldStyle(.plain).labelsHidden()
    case .integer(let key):
      TextField(column.title, value: binding(key, of: record.id, action: column.title), format: .number).textFieldStyle(.plain).labelsHidden()
    case .flag(let key):
      Toggle(column.title, isOn: binding(key, of: record.id, action: column.title)).labelsHidden()
    case .date(let key):
      DatePicker(column.title, selection: binding(key, of: record.id, action: column.title), displayedComponents: .date).datePickerStyle(.field).labelsHidden()
    case .attachment, .attachments:
      let paths = column.field.paths(in: record)

      HStack(spacing: 4) {
        ForEach(paths.prefix(3), id: \.self) { path in AttachmentImage(path, size: 22) }

        if paths.count > 3 { Text(verbatim: "+\(paths.count - 3)").foregroundStyle(.secondary) }
      }
    }
  }

  // MARK: Inspector

  @ViewBuilder private func inspector(_ all: [Record]) -> some View {
    if selection.count == 1, let id = selection.first, all.contains(where: { $0.id == id }) {
      Form {
        ForEach(columns) { column in field(column, id) }
      }
      .formStyle(.grouped)
      .inspectorColumnWidth(min: 240, ideal: 280)
    } else {
      ContentUnavailableView(String(localized: .Kit.browserNoSelection), systemImage: "sidebar.trailing")
        .inspectorColumnWidth(min: 240, ideal: 280)
    }
  }

  @ViewBuilder private func field(_ column: Column<Record>, _ id: String) -> some View {
    switch column.field {
    case .text(let key):
      TextField(column.title, value: binding(key, of: id, action: column.title), format: PlainText())
    case .number(let key):
      TextField(column.title, value: binding(key, of: id, action: column.title), format: .number)
    case .integer(let key):
      TextField(column.title, value: binding(key, of: id, action: column.title), format: .number)
    case .flag(let key):
      Toggle(column.title, isOn: binding(key, of: id, action: column.title))
    case .date(let key):
      DatePicker(column.title, selection: binding(key, of: id, action: column.title), displayedComponents: .date)
    case .attachment(let key):
      attachments(column, paths: binding(key, of: id, action: column.title).paths)
    case .attachments(let key):
      attachments(column, paths: binding(key, of: id, action: column.title))
    }
  }

  /// An attachment field's pictures, each with Remove, and a menu that adds one of the applet's attachments.
  private func attachments(_ column: Column<Record>, paths: Binding<[String]>) -> some View {
    let held = Set(paths.wrappedValue)

    return Section(column.title) {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 96))], spacing: 8) {
        ForEach(paths.wrappedValue, id: \.self) { path in
          AttachmentImage(path, size: 96)
            .contextMenu {
              Button(String(localized: .Kit.browserRemoveAttachment)) { paths.wrappedValue.removeAll { $0 == path } }
            }
        }
      }

      Menu(String(localized: .Kit.browserAddAttachment)) {
        ForEach(theseus.attachments.filter { !held.contains($0.path) }) { attachment in
          Button(attachment.name) { paths.wrappedValue.append(attachment.path) }
        }
      }
      .disabled(theseus.attachments.allSatisfy { held.contains($0.path) })
    }
  }

  // MARK: Changes

  /// A field of the record with `id`, read fresh on every get, whose sets write the record with an undo named `action`.
  private func binding<Value>(_ key: WritableKeyPath<Record, Value>, of id: String, action: String) -> Binding<Value> {
    let records = records

    return Binding(get: { records.data.record(id, in: records.collection, as: Record.self)[keyPath: key] }, set: { value in
      let old = records.data.record(id, in: records.collection, as: Record.self)
      var new = old

      new[keyPath: key] = value
      commit(from: [id: old], to: [id: new], action: action)
    })
  }

  private func add() {
    var record = Record()

    if let group, case .group(let name)? = scope { record[keyPath: group] = name }

    record.id = records.insert(record)
    register(from: [record.id: nil], to: [record.id: record], action: String(localized: .Kit.browserAdd))

    if scope == .newFiles { scope = .all }

    search = ""
    selection = [record.id]
    showsInspector = true
  }

  private func delete(_ ids: Set<String>, from all: [Record], action: LocalizedStringResource = .Kit.browserDelete) {
    let old = Dictionary(uniqueKeysWithValues: all.filter { ids.contains($0.id) }.map { ($0.id, Optional($0)) })
    guard !old.isEmpty else { return }

    commit(from: old, to: old.mapValues { _ in Record?.none }, action: String(localized: action))
    selection.subtract(ids)
  }

  /// Writes `new` (nil removes a record) and registers the undo that writes `old` back.
  private func commit(from old: [String: Record?], to new: [String: Record?], action: String) {
    apply(new)
    register(from: old, to: new, action: action)
  }

  private func apply(_ changes: [String: Record?]) {
    for (id, record) in changes {
      if let record {
        records.insert(record)
      } else {
        records.remove(id)
      }
    }
  }

  /// Undo writes `old` and registers the redo that writes `new` again.
  private func register(from old: [String: Record?], to new: [String: Record?], action: String) {
    guard let undoManager else { return }

    undoManager.registerUndo(withTarget: undoTarget) { _ in
      MainActor.assumeIsolated {
        apply(old)
        register(from: new, to: old, action: action)
      }
    }
    undoManager.setActionName(action)
  }
}

/// What the window's undo manager holds the browser's undos under.
private final class UndoTarget {}

/// A text field's string as it is, so a cell or inspector field writes once when editing ends instead of on every keystroke.
private struct PlainText: ParseableFormatStyle, ParseStrategy {
  var parseStrategy: PlainText { self }

  func format(_ value: String) -> String { value }

  func parse(_ value: String) throws -> String { value }
}

private extension Binding where Value == String {
  /// One attachment path as a list of none or one.
  var paths: Binding<[String]> {
    Binding<[String]>(get: { wrappedValue.isEmpty ? [] : [wrappedValue] }, set: { wrappedValue = $0.last ?? "" })
  }
}

/// The attachments no record holds yet, as pictures with their names.
private struct NewFiles: View {
  @Environment(\.theseus) private var theseus
  let attachments: [TheseusAttachment]

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 16)], spacing: 16) {
        ForEach(attachments) { attachment in
          VStack(spacing: 6) {
            AttachmentImage(attachment.path, size: 112)
            Text(attachment.name).lineLimit(1).truncationMode(.middle).font(.caption)
          }
          .contextMenu {
            Button(String(localized: .Kit.browserMoveToTrash), role: .destructive) { theseus.trash(attachment: attachment.path) }
          }
        }
      }
      .padding()
    }
  }
}
