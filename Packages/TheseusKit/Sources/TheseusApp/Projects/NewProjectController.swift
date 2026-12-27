import AppKit
import ClaudeWorkspace

/// File > New Project…: a name, and Create to make a project of it with no folder to pick, or Open Folder… for a folder on disk. A name
/// that can't be used says why under the field.
final class NewProjectController: NSViewController {
  private let services: AppServices
  private let name = NSTextField()
  private let problem = NSTextField(wrappingLabelWithString: "")

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)
    title = String(localized: .projectNewTitle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NewProjectController is built in code") }

  override func loadView() {
    let heading = NSTextField(labelWithString: String(localized: .projectNewTitle))
    heading.font = .preferredFont(forTextStyle: .headline)
    name.placeholderString = String(localized: .projectNewName)
    name.setAccessibilityLabel(String(localized: .projectNewName))
    problem.textColor = .systemRed
    problem.isHidden = true

    let open = NSButton(title: String(localized: .projectNewOpenFolder), target: self, action: #selector(openFolder(_:)))
    let cancel = NSButton(title: String(localized: .commonCancel), target: self, action: #selector(cancelOperation(_:)))
    cancel.keyEquivalent = "\u{1b}"
    let create = NSButton(title: String(localized: .projectNewCreate), target: self, action: #selector(createProject(_:)))
    create.keyEquivalent = "\r"

    let buttons = NSStackView()
    buttons.addView(open, in: .leading)
    buttons.addView(cancel, in: .trailing)
    buttons.addView(create, in: .trailing)

    let content = NSStackView(views: [heading, name, problem, buttons])
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = 12
    content.setCustomSpacing(20, after: problem)
    content.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

    content.widthAnchor.constraint(equalToConstant: 420).isActive = true
    for view in [name, problem, buttons] as [NSView] { view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40).isActive = true }

    view = content
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    view.window?.initialFirstResponder = name
  }

  @objc private func createProject(_ sender: Any?) {
    do {
      let project = try services.workspace.createProject(named: name.stringValue)
      close()
      services.windows.openConversation(in: project.path)
    } catch {
      problem.stringValue = error.localizedDescription
      problem.isHidden = false
      view.window?.makeFirstResponder(name)
      NSAccessibility.post(element: problem, notification: .announcementRequested, userInfo: [.announcement: problem.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
  }

  @objc private func openFolder(_ sender: Any?) {
    close()
    services.windows.openProject()
  }

  override func cancelOperation(_ sender: Any?) { close() }

  /// Ends the sheet, or closes the window the controller has to itself.
  private func close() {
    if presentingViewController != nil { dismiss(nil) } else { view.window?.close() }
  }
}

extension FolderlessProjects.NameProblem: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .empty: String(localized: .projectNewNameEmpty)
    case .invalid: String(localized: .projectNewNameInvalid)
    case .taken: String(localized: .projectNewNameTaken)
    }
  }
}
