import AppKit

/// The Settings window's sidebar: Models, then what Claude Code is configured with under its own header, each with its count.
final class SettingsSidebar: SidebarListController<SettingsSection> {
  private static let sectionKey = "SettingsSection"
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("SettingsSidebarRow")
  /// The row picked, Models the first time.
  private(set) var section = UserDefaults.standard.string(forKey: sectionKey).flatMap(SettingsSection.init) ?? .models
  /// The pick changed.
  var onPick: () -> Void = {}
  /// The count beside a section's row, nil for none.
  var badge: (SettingsSection) -> Int? = { _ in nil }

  init() {
    super.init(label: String(localized: .menuAppSettings), empty: "", headers: .open, opensOn: .selectionChange, id: \.self)
    outline.allowsEmptySelection = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SettingsSidebar is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    select(section, waits: false)
  }

  /// Picks `picked`'s row, as a click on it would.
  func pick(_ picked: SettingsSection) {
    guard picked != section else { return }

    select(picked, waits: false)
    open(picked)
  }

  override func sections() -> [Section] {
    [Section(rows: [.models]), Section(String(localized: .settingsClaudeCode), rows: SettingsSection.allCases.filter { $0 != .models })]
  }

  override func cell(for row: SettingsSection, shown: NSView?) -> NSView? {
    outline.countCell(Self.cellIdentifier, shown: shown, title: row.title, symbol: row.symbol, count: badge(row) ?? 0)
  }

  override func open(_ row: SettingsSection) {
    section = row
    UserDefaults.standard.set(row.rawValue, forKey: Self.sectionKey)
    onPick()
  }
}
