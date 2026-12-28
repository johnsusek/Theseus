import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusRenderer
import TheseusUI

/// Makes the cards and other views the transcript's text holds, and keeps the unanswered requests with what each one's card has picked.
@MainActor
package final class TranscriptAttachments: AttachmentSource {
  /// Answers a permission request from its card or from the Conversation menu.
  var onDecision: (PermissionRequest, PermissionDecision) -> Void = { _, _ in }
  /// A next-step card's button, whose title is the reply.
  var onReply: (String) -> Void = { _ in }
  /// A page card's Open button, with the page's address.
  package var onOpenPage: (String) -> Void = { _ in }
  /// Send Now under the queued prompts.
  var onSendNow: () -> Void = {}
  /// Edit beside Send Now.
  var onEditQueued: () -> Void = {}
  /// Esc in a question card, or answering it from the keyboard, hands focus back to the prompt.
  var onLeaveCard: () -> Void = {}
  /// The next-step card's close button.
  package var onCloseNextStep: () -> Void = {}
  /// A pick in a prompt's versions menu: the prompt's turn and the uuid of the version to show.
  var onShowVersion: (_ turn: Int, _ promptId: String) -> Void = { _, _ in }

  /// Off while the session is busy, which turns off the versions menus.
  var canStep = true {
    didSet {
      guard canStep != oldValue else { return }

      for menu in versionMenus.allObjects { menu.canStep = canStep }
    }
  }
  /// The versions menus now made. Weak, since TextKit drops a menu's view with its element.
  private let versionMenus = NSHashTable<VersionsMenuView>.weakObjects()

  /// Off while another process has the session open, which turns off the next-step card's buttons.
  package var canReply = true {
    didSet {
      guard canReply != oldValue else { return }

      for card in cards.objectEnumerator()?.allObjects ?? [] { (card as? NextStepCardView)?.canReply = canReply }
    }
  }

  /// The kind of the oldest unanswered request, which Conversation > Allow and Deny answer.
  var oldestRequestKind: RequestKind? { oldestRequest.map(RequestKind.init) }

  /// The oldest unanswered request when a head gesture may answer it: a permission request, other than one to switch the permission
  /// mode, whose card is at least half in view.
  package var permissionRequestInView: PermissionRequest? {
    guard let request = oldestRequest, RequestKind(request) == .permission, ToolKind(name: request.toolName, input: request.input) != .permissionMode,
          let card = cards.object(forKey: Self.elementId(ofRequest: request.requestId) as NSString), card.window != nil, card.visibleRect.height >= card.bounds.height / 2 else { return nil }

    return request
  }

  /// Unanswered requests, oldest first.
  private(set) var requests: [PermissionRequest] = []
  private var projectName = ""
  /// What each unanswered request's card has picked, by request id.
  private var states: [String: RequestCardState] = [:]
  /// Requests answered while their cards fade out. A second click leaves one alone, and the menu commands and head gestures pass over
  /// it to the next.
  private var answering: Set<String> = []
  private var oldestRequest: PermissionRequest? { requests.first { !answering.contains($0.requestId) } }
  /// The next-step, question and permission cards now made, by element id. Weak, since TextKit drops a card's view with its element
  /// and when it scrolls far out of sight.
  private let cards = NSMapTable<NSString, NSView>.strongToWeakObjects()
  private let layoutDelegate = TranscriptLayoutDelegate()
  private unowned let textView: TranscriptTextView
  /// How the transcript is drawn now, which changes with its lens.
  var style: RenderStyle
  /// The commands on a file the transcript names, in the menus of its sent files.
  private let fileItems: (URL) -> [NSMenuItem]
  private unowned let hover: TranscriptHoverAccessories
  /// Opens or closes an element, for a next-step card's close button.
  private let toggle: (String) -> Void
  /// Lays an element out again after a card in it changed its height.
  private let relayout: (String) -> Void
  /// A click on a widget's link. Returns false to open it as usual.
  private let openLink: (Any) -> Bool
  /// The conversation shown, whose images Quick Look steps through.
  private let transcript: () -> Transcript

  init(textView: TranscriptTextView, style: RenderStyle, fileItems: @escaping (URL) -> [NSMenuItem], hover: TranscriptHoverAccessories, toggle: @escaping (String) -> Void, relayout: @escaping (String) -> Void, openLink: @escaping (Any) -> Bool, transcript: @escaping () -> Transcript) {
    self.textView = textView
    self.style = style
    self.fileItems = fileItems
    self.hover = hover
    self.toggle = toggle
    self.relayout = relayout
    self.openLink = openLink
    self.transcript = transcript
  }

  /// Takes the unanswered permission prompts, oldest first, and forgets what the cards of answered ones had picked.
  func show(_ requests: [PermissionRequest], projectName: String) {
    self.requests = requests
    self.projectName = projectName
    states = states.filter { state in requests.contains { $0.requestId == state.key } }
    answering.formIntersection(requests.map(\.requestId))
  }

  /// Shows the answer a head gesture under way would give on a request's card as its button pressed, or none with nil.
  package func lean(_ allow: Bool?, onRequest requestId: String) {
    (cards.object(forKey: Self.elementId(ofRequest: requestId) as NSString) as? PermissionCardView)?.leaning = allow
  }

  /// Conversation > Allow and Deny answer the oldest request as its card's buttons would. For a question they are Answer,
  /// with what is picked on its card, and Skip Question. Returns false when the question's card has no complete answer yet.
  @discardableResult package func answerOldestRequest(allow: Bool) -> Bool {
    guard let request = oldestRequest else { return false }

    guard RequestKind(request) == .question else {
      answer(request, allow: allow)
      return true
    }

    guard let card = questionCard(request) else { return false }

    if !allow { card.skip() }

    return allow ? card.submit() : true
  }

  /// Moves focus into the oldest question's card on screen. Returns false when no question card is shown.
  func focusQuestion() -> Bool { requests.lazy.compactMap { [self] in questionCard($0) }.first { $0.window != nil }?.focus() ?? false }

  /// The id of a request's element in the text.
  static func elementId(ofRequest requestId: String) -> String { "permission/\(requestId)" }

  private func questionCard(_ request: PermissionRequest) -> QuestionCardView? { cards.object(forKey: Self.elementId(ofRequest: request.requestId) as NSString) as? QuestionCardView }

  /// The card fades out before the answer takes it out of the transcript, so it leaves as the press ends and not in a cut.
  private func answer(_ request: PermissionRequest, allow: Bool) {
    guard answering.insert(request.requestId).inserted else { return }

    let decision = permissionDecision(for: request, allow: allow, always: states[request.requestId]?.always ?? false)
    guard let card = cards.object(forKey: Self.elementId(ofRequest: request.requestId) as NSString), card.window != nil else { return onDecision(request, decision) }

    Task { [weak self] in
      await NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        card.animator().alphaValue = 0
      }
      self?.onDecision(request, decision)
    }
  }

  package func taskCard(_ steps: [PlanStep]) -> NSTextAttachment { ViewAttachment { TaskCardView(steps: steps) } }

  package func pageCard(_ page: PageCard) -> NSTextAttachment {
    ViewAttachment { [unowned self] in PageCardView(page: page) { [unowned self] in onOpenPage(page.address) } }
  }

  package func widgetCard(_ widget: Widget, id: String) -> NSTextAttachment {
    ViewAttachment { [unowned self] in
      WidgetView(widget, onReply: { [unowned self] in onReply($0) }, onLink: { [unowned self] url in
        if !openLink(url) { NSWorkspace.shared.open(url) }
      }, onResize: { [unowned self] in relayout(id) })
    }
  }

  package func sendNowCard() -> NSTextAttachment {
    ViewAttachment { [unowned self] in SendNowView(onSend: { [unowned self] in onSendNow() }, onEdit: { [unowned self] in onEditQueued() }) }
  }

  package func footer(_ footer: TurnFooter, turn: Int?) -> NSTextAttachment {
    guard let turn else { return NSTextAttachment() }

    return ViewAttachment { [unowned self] in hover.footer(footer, turn: turn) }
  }

  package func versionsMenu(_ versions: PromptVersions, turn: Int?) -> NSTextAttachment {
    guard let turn else { return NSTextAttachment() }

    return ViewAttachment { [unowned self] in
      let menu = VersionsMenuView(versions: versions, canStep: canStep) { [unowned self] in onShowVersion(turn, $0) }
      versionMenus.add(menu)
      return menu
    }
  }

  package func nextStepCard(_ step: NextStep, id: String) -> NSTextAttachment {
    ViewAttachment { [unowned self] in
      let card = NextStepCardView(step: step, canReply: canReply, reply: { [unowned self] in onReply($0) }, close: { [unowned self] in
        toggle(id)
        onCloseNextStep()
      })
      cards.setObject(card, forKey: id as NSString)
      return card
    }
  }

  package func permissionCard(requestId: String) -> NSTextAttachment {
    guard let request = requests.first(where: { $0.requestId == requestId }) else { return NSTextAttachment() }

    let state = states[requestId] ?? RequestCardState()
    states[requestId] = state

    if RequestKind(request) == .question {
      return ViewAttachment { [unowned self] in
        let card = QuestionCardView(questions: request.questions, state: state, leave: { [unowned self] in onLeaveCard() }) { [unowned self] answers in
          onDecision(request, answers.map { .answer($0, to: request) } ?? .deny(message: "The user declined to answer."))
        }
        cards.setObject(card, forKey: Self.elementId(ofRequest: requestId) as NSString)
        return card
      }
    }

    let prompt = PermissionPrompt(request, projectName: projectName)
    let body = TranscriptRenderer.permissionBody(prompt.body, style: style)

    return ViewAttachment { [unowned self] in
      // A plan is read in full before it is approved, so it gets more room than a command or a diff.
      let card = PermissionCardView(prompt: prompt, body: body, bodyLimit: prompt.isPlan ? 360 : 320, layoutDelegate: layoutDelegate, state: state) { [unowned self] allow in answer(request, allow: allow) }
      cards.setObject(card, forKey: Self.elementId(ofRequest: requestId) as NSString)
      return card
    }
  }

  package func mark(_ running: RunningMark) -> NSTextAttachment {
    let mark = running.mark
    let size = mark.image?.size ?? .zero
    return ViewAttachment(size: NSSize(width: max(ceil(size.width), 18), height: max(ceil(size.height), 14))) { MarkView(mark) }
  }

  package func clock(since: Date, chevron: Bool?) -> NSTextAttachment { ViewAttachment(size: ClockView.size, descent: ClockView.descent) { ClockView(since: since, chevron: chevron) } }

  package func thumbnail(_ thumbnail: Thumbnail, size: NSSize) -> NSTextAttachment {
    ViewAttachment(size: size) { [unowned self] in
      ThumbnailView(thumbnail, size: size) { [unowned self] in
        // Every image the main thread's tool calls returned, in order, so Quick Look's arrow keys step through them. Ids match the rows'.
        let transcript = self.transcript()
        let images = transcript.turns.flatMap(\.toolCallIds).flatMap { callId in thumbnails(transcript.toolCall(callId)?.result ?? [], id: callId) }
        let shown = images.contains(thumbnail) ? images : [thumbnail]
        textView.quickLook(shown.map { ImagePreview($0) }, at: shown.firstIndex(of: thumbnail) ?? 0)
      }
    }
  }

  package func promptImage(_ images: [Thumbnail], at index: Int) -> NSTextAttachment {
    let size = TranscriptStyle.promptImageSize(images[index])
    return ViewAttachment(size: size) { [unowned self] in ThumbnailView(images[index], size: size) { [unowned self] in textView.quickLook(images.map { ImagePreview($0) }, at: index) } }
  }

  package func promptFile(_ url: URL) -> NSTextAttachment {
    ViewAttachment(size: NSSize(width: TranscriptStyle.promptFileSide, height: TranscriptStyle.promptFileSide)) { [unowned self] in
      AttachmentTile(url: url, imageData: nil, side: TranscriptStyle.promptFileSide, onOpen: { [unowned self] in textView.quickLook([url as NSURL], at: 0) })
    }
  }

  package func picture(_ image: SentFile, columnWidth: CGFloat) -> NSTextAttachment {
    let size = SentImageView.size(of: image, columnWidth: columnWidth)
    return ViewAttachment(size: size) { [unowned self] in SentImageView(image, size: size) { [unowned self] in textView.quickLook([URL(filePath: $0) as NSURL], at: 0) } }
  }

  package func sentFileCard(_ file: SentFile) -> NSTextAttachment {
    ViewAttachment(size: SentFileView.size) { [unowned self] in SentFileView(file) { [unowned self] in fileItems($0) } }
  }
}
