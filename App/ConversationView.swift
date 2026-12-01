import AppKit

/// A conversation window's content: the transcript and the prompt field floating over its bottom edge, with a blank conversation's picks just above the prompt.
/// The history covers it all on the window's own background.
final class ConversationView: NSView {
  let transcript = TranscriptView()
  let prompt = PromptField()
  let picks = NewConversationView()
  let historyPage = HistoryPage()
  private let backdrop = NSBox()
  var showsHistory: Bool {
    get { !historyPage.isHidden }
    set {
      historyPage.isHidden = !newValue
      backdrop.isHidden = !newValue
    }
  }

  init() {
    super.init(frame: .zero)
    prompt.textView.finder = transcript.textView
    backdrop.boxType = .custom
    backdrop.borderWidth = 0
    backdrop.fillColor = .windowBackgroundColor
    showsHistory = false

    for view in [transcript, picks, prompt, backdrop, historyPage] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      widthAnchor.constraint(greaterThanOrEqualToConstant: 500),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      transcript.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      transcript.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      transcript.leadingAnchor.constraint(equalTo: leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: trailingAnchor),
      backdrop.topAnchor.constraint(equalTo: topAnchor),
      backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
      backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
      backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
      prompt.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      prompt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      prompt.bottomAnchor.constraint(equalTo: transcript.bottomAnchor),
      historyPage.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      historyPage.leadingAnchor.constraint(equalTo: leadingAnchor),
      historyPage.trailingAnchor.constraint(equalTo: trailingAnchor),
      historyPage.bottomAnchor.constraint(equalTo: bottomAnchor),
      picks.leadingAnchor.constraint(equalTo: prompt.leadingAnchor, constant: 8),
      picks.trailingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: -8),
      picks.bottomAnchor.constraint(equalTo: prompt.topAnchor, constant: -10)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationView is built in code") }

  /// The transcript's last lines scroll clear of the field, however tall the draft makes it.
  override func layout() {
    super.layout()
    transcript.bottomInset = prompt.frame.height + 8
  }
}
