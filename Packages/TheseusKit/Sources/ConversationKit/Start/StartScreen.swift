import AppKit
import TheseusCore
import TheseusUI

/// What a blank conversation shows above its prompt: a panel for each handoff found, then the Commands panel, then the favorite prompts,
/// centered while they fit and scrolling when not. It hides itself while it has nothing to show.
final class StartScreen: NSScrollView {
  private static let maxWidth = 520.0
  private static let margin = 24.0
  private let stack = NSStackView()
  /// Opens a handoff's file.
  var onOpen: (URL) -> Void = { _ in }
  /// Sends a prompt as if typed.
  var onSend: (String) -> Void = { _ in }

  /// The store the favorites' Rename… and Remove from Favorites change.
  var favoriteStore: FavoritePrompts?
  /// The store a command's Remove Bookmark and Browse…'s checkboxes change.
  var bookmarkStore: BookmarkStore?
  /// The project Browse…'s checkboxes bookmark commands in.
  var project: URL?

  /// The prompt's text, which Tab leaves the last command field for and Shift-Tab the first.
  var promptView: NSView?

  /// What the panels come from, in the order the screen stacks them.
  private enum Source: Int, CaseIterable { case handoffs, commands, favorites }
  private var panels: [Source: [StartPanel]] = [:]
  private var commandRows: [CommandRow] = []
  private lazy var commandsPanel = StartPanel(browse: { [unowned self] in browse(from: $0) })
  private lazy var browser = CommandBrowser(isAdded: { [unowned self] in isAdded($0) }, toggle: { [unowned self] in toggleBookmark($0) })
  private let browsePopover = ControlPopover()

  /// Every command the project can run, which Browse… lists.
  var catalog: [Skill] = [] {
    didSet {
      guard catalog != oldValue else { return }

      browser.commands = catalog
      showCommands()
    }
  }

  var handoffs: [Handoff] = [] {
    didSet {
      guard handoffs != oldValue else { return }

      show(handoffs.map { StartPanel(handoff: $0, open: { [unowned self] in onOpen($0) }, send: { [unowned self] in onSend($0) }) }, from: .handoffs)
    }
  }

  /// A row that still shows the same command with the same arguments keeps what its fields held, and the keyboard when it had it.
  var commands: [BookmarkedCommand] = [] {
    didSet {
      guard commands != oldValue else { return }

      let earlier = commandRows
      let editing = earlier.lazy.flatMap(\.fields).first { $0.currentEditor() != nil }
      let selection = editing?.currentEditor()?.selectedRange
      var focused: NSTextField?
      commandRows = commands.map { command in CommandRow(command, send: { [unowned self] in onSend($0) }, remove: { [unowned self] in removeBookmark(command.link) }) }

      for row in commandRows {
        guard let kept = earlier.first(where: { $0.skill.name == row.skill.name && $0.skill.arguments == row.skill.arguments }) else { continue }

        for (field, old) in zip(row.fields, kept.fields) {
          field.stringValue = old.stringValue

          if old === editing { focused = field }
        }
      }

      commandsPanel.setRows(commandRows)
      showCommands()

      // The prompt's next key view is the first field, so Shift-Tab there reaches the prompt as Tab does from the last.
      let fields = commandRows.flatMap(\.fields)

      for (field, next) in zip(fields, fields.dropFirst()) { field.nextKeyView = next }

      fields.last?.nextKeyView = promptView
      promptView?.nextKeyView = fields.first

      guard let focused, window?.makeFirstResponder(focused) == true, let selection else { return }

      focused.currentEditor()?.selectedRange = selection
    }
  }

  var favorites: [FavoritePrompt] = [] {
    didSet {
      guard favorites != oldValue else { return }

      guard !favorites.isEmpty else { return show([], from: .favorites) }

      let panel = StartPanel(favorites: favorites, send: { [unowned self] in onSend($0) }, rename: { [unowned self] in rename($0) }, remove: { [unowned self] favorite in change { try $0.remove(favorite.id) } })
      show([panel], from: .favorites)
    }
  }

  init() {
    super.init(frame: .zero)
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
    isHidden = true

    let document = FlippedView()
    document.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(stack)
    documentView = document

    // Below every split view holding priority, so the panels never decide how wide the conversation is.
    let fill = stack.widthAnchor.constraint(equalToConstant: Self.maxWidth)
    fill.priority = .init(1)
    // The document is only as tall as the panels need, and never shorter than the visible area.
    let fit = document.heightAnchor.constraint(equalTo: contentView.heightAnchor)
    fit.priority = .defaultLow

    NSLayoutConstraint.activate([
      document.topAnchor.constraint(equalTo: contentView.topAnchor),
      document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      document.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      document.heightAnchor.constraint(greaterThanOrEqualTo: contentView.heightAnchor),
      stack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: document.centerYAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: Self.margin),
      stack.topAnchor.constraint(greaterThanOrEqualTo: document.topAnchor, constant: Self.margin),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -Self.margin),
      fill,
      fit
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("StartScreen is built in code") }

  /// Replaces one source's panels and leaves the others' as they are, so text typed in a command's fields outlives a change elsewhere.
  private func show(_ shown: [StartPanel], from source: Source) {
    for panel in panels[source] ?? [] { panel.removeFromSuperview() }

    panels[source] = shown
    let start = Source.allCases.prefix(source.rawValue).reduce(0) { $0 + (panels[$1]?.count ?? 0) }

    for (offset, panel) in shown.enumerated() {
      stack.insertArrangedSubview(panel, at: start + offset)
      panel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    isHidden = panels.values.allSatisfy(\.isEmpty)
  }

  /// The Commands panel shows while there is a command to browse or a bookmarked one, and stays in place while it does, so an open
  /// Browse… keeps its anchor.
  private func showCommands() {
    let wanted = !catalog.isEmpty || !commandRows.isEmpty
    guard wanted != (panels[.commands]?.isEmpty == false) else { return }

    if !wanted { browsePopover.popover?.close() }

    show(wanted ? [commandsPanel] : [], from: .commands)
  }

  private func browse(from button: NSButton) {
    browsePopover.open(browser) { popover in
      browser.reload()
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }
  }

  private func isAdded(_ skill: Skill) -> Bool {
    guard let project, let bookmarkStore else { return false }

    return bookmarkStore.isBookmarked(.command, project: project, key: skill.name)
  }

  private func toggleBookmark(_ skill: Skill) {
    guard let project else { return }

    do {
      try bookmarkStore?.toggleBookmark([ItemLink.command(skill, project: project)])
    } catch {
      showError(error, as: String(localized: .commandsAddFailed), on: window)
    }
  }

  private func rename(_ favorite: FavoritePrompt) {
    guard let window else { return }

    Task {
      let title = String(localized: .favoritesRenameTitle)
      guard let name = await askText(title, initial: favorite.title, confirm: String(localized: .favoritesRename), width: 300, on: window) else { return }

      change { try $0.rename(favorite.id, to: name) }
    }
  }

  private func removeBookmark(_ link: ItemLink) {
    do {
      try bookmarkStore?.removeBookmark(link)
    } catch {
      showError(error, as: String(localized: .commandsRemoveFailed), on: window)
    }
  }

  private func change(_ edit: (FavoritePrompts) throws -> Void) {
    guard let favoriteStore else { return }

    do {
      try edit(favoriteStore)
    } catch {
      showError(error, as: String(localized: .favoritesChangeFailed), on: window)
    }
  }
}

/// Keeps the panels' top in view when they overflow and scroll.
private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}
