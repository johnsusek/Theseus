import AppKit
import TheseusCore
import TheseusUI

/// What a blank conversation shows above its prompt: a panel for each handoff found, then the favorite prompts, centered while they fit
/// and scrolling when not. It hides itself while it has nothing to show.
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

  var handoffs: [Handoff] = [] {
    didSet {
      if handoffs != oldValue { rebuild() }
    }
  }

  var favorites: [FavoritePrompt] = [] {
    didSet {
      if favorites != oldValue { rebuild() }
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

  private func rebuild() {
    for view in stack.arrangedSubviews { view.removeFromSuperview() }

    var panels = handoffs.map { StartPanel(handoff: $0, open: { [unowned self] in onOpen($0) }, send: { [unowned self] in onSend($0) }) }

    if !favorites.isEmpty {
      panels.append(StartPanel(favorites: favorites, send: { [unowned self] in onSend($0) }, rename: { [unowned self] in rename($0) }, remove: { [unowned self] favorite in change { try $0.remove(favorite.id) } }))
    }

    for panel in panels {
      stack.addArrangedSubview(panel)
      panel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    isHidden = panels.isEmpty
  }

  private func rename(_ favorite: FavoritePrompt) {
    guard let window else { return }

    Task {
      let title = String(localized: .favoritesRenameTitle)
      guard let name = await askText(title, initial: favorite.title, confirm: String(localized: .favoritesRename), width: 300, on: window) else { return }

      change { try $0.rename(favorite.id, to: name) }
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
