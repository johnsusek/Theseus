import AppKit
import ClaudeEngine
import ClaudeWorkspace

/// The conversation as one read-only text view, so selection and Find span all of it.
/// The text is a list of elements; an update replaces only the ranges of the elements that changed.
final class TranscriptView: NSView {
  let textView = TranscriptTextView(usingTextLayoutManager: true)
  /// Answers a permission request from its card or from the Session menu.
  var onDecision: (PermissionRequest, PermissionDecision) -> Void = { _, _ in }
  /// A click on a link. Returns false to let the text view open it as usual.
  var onLink: (Any) -> Bool = { _ in false }
  /// A next-step card's button, whose title is the reply.
  var onReply: (String) -> Void = { _ in }
  /// A page card's Open button, with the page's address.
  var onOpenPage: (String) -> Void = { _ in }
  /// Opens a file row in the Viewer, with the file's path as the call gave it.
  var onOpenFile: (String) -> Void = { _ in }
  /// The file a link or a file row's path points at, nil for a web link.
  var fileOfLink: (Any) -> URL? = { _ in nil }
  /// The commands on the files the transcript names, in the menus of its file links, file rows and sent files.
  let fileActions = FileActions()
  private static let fileCommands: Set<Selector> = [#selector(FileActions.openFiles(_:)), #selector(FileActions.quickLookFiles(_:)), #selector(FileActions.revealFiles(_:)), #selector(FileActions.revealFilesInSidebar(_:)), #selector(FileActions.copyFilePaths(_:))]
  /// A prompt's Edit or Fork from Here: fork the conversation after the message with this uuid, with the prompt to edit for Edit.
  var onFork: (_ messageId: String, _ draft: String?) -> Void = { _, _ in }
  /// Shows the subagent the Agent call with this id started.
  var onOpenAgent: (String) -> Void = { _ in }
  /// A subagent's prompts have no place in a session to fork from.
  var canFork = true
  /// Send Now under the queued prompts.
  var onSendNow: () -> Void = {}

  /// Off while another process has the session open, which turns off the next-step card's buttons.
  var canReply = true {
    didSet {
      guard canReply != oldValue else { return }

      for card in views(NextStepCardView.self) { card.canReply = canReply }
    }
  }

  /// Space kept clear under the last line, for the prompt field floating over the bottom edge.
  var bottomInset = 0.0 {
    didSet {
      guard bottomInset != oldValue else { return }

      scrollView.contentInsets.bottom = bottomInset

      if isPinned { scrollToBottom() }
    }
  }

  var level: TranscriptLevel {
    get { builder.level }
    set {
      builder.level = newValue
      update(keepsPosition: true)
    }
  }

  /// The kind of the oldest unanswered request, which Session > Allow and Deny answer.
  var oldestRequestKind: RequestKind? { requests.first.map(RequestKind.init) }

  private let scrollView = TranscriptScrollView()
  private let layoutDelegate = TranscriptLayoutDelegate()
  private var builder = TranscriptBuilder()
  private var renderer = TranscriptRenderer()
  private var input = TranscriptInput()
  private var projectName = ""
  /// Unanswered requests, oldest first.
  private var requests: [PermissionRequest] = []
  private var cardStates: [String: PermissionCardState] = [:]
  private var questionStates: [String: QuestionFormState] = [:]
  private var text = TranscriptText()
  private var fontSize = TranscriptSettings.shared.size
  /// The view follows new text while it sits at the bottom; scrolling up lets go.
  private var isPinned = true
  private var isScrollingToBottom = false
  /// Eases the pinned view down to new text instead of jumping, and fades the lines just written while a turn runs.
  private var glide: CADisplayLink?
  private var glideTime: CFTimeInterval = 0
  /// Where the glide last put the clip. A move above it while gliding is the user scrolling up.
  private var glideOrigin: CGFloat = 0
  /// Where the newest text ends in the text view, and when it was written. The lines just above it start faint.
  private var fadeEdge: CGFloat?
  private var fadeWritten: CFTimeInterval = 0
  private let fadeMask = CAGradientLayer()
  private var clipSize = NSSize.zero
  /// The turn under the pointer, whose footer shows.
  private var hoveredTurn: Int?
  /// The buttons under the prompt bubble the pointer is on.
  private var promptActions: PromptActionsView?
  /// The buttons on the code block the pointer is on.
  private var codeButtons: CodeButtonsView?
  private var suspendedScroll: (origin: NSPoint, pinned: Bool, selection: [NSValue])?

  private var isActive: Bool { layoutDelegate.state.isActive }
  private var isAtBottom: Bool { scrollView.contentView.bounds.maxY >= textView.frame.maxY + scrollView.contentInsets.bottom - 4 }

  init() {
    super.init(frame: .zero)
    textView.isEditable = false
    textView.drawsBackground = false
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.lineFragmentPadding = 0
    textView.textLayoutManager?.delegate = layoutDelegate
    textView.setAccessibilityLabel("Transcript")
    // Markdown styles each link itself, so the text view only adds the cursor.
    textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
    textView.delegate = self
    textView.onToggle = { [unowned self] id in
      if id.hasPrefix(openFilePrefix) { return onOpenFile(String(id.dropFirst(openFilePrefix.count))) }

      if id.hasPrefix(openAgentPrefix) { return onOpenAgent(String(id.dropFirst(openAgentPrefix.count))) }

      builder.toggle(id)
      update(keepsPosition: true)
    }
    textView.contextItems = { [unowned self] offset in contextItems(at: offset) }
    textView.linkItems = { [unowned self] link in fileOfLink(link).map { fileActions.menuItems(for: [$0], keeping: Self.fileCommands) } ?? [] }
    fileActions.quickLook = { [unowned self] urls in textView.quickLook(urls.map { $0 as NSURL }, at: 0) }
    textView.onHover = { [unowned self] offset in
      let element = offset.flatMap { text.element(at: $0) }
      hover(element?.turn)
      hoverPrompt(element)
      hoverCode()
    }

    renderer.card = { [unowned self] element in card(for: element) }
    renderer.mark = { [unowned self] in
      ViewAttachment(size: NSSize(width: 18, height: 14)) { [state = layoutDelegate.state] in StatusMarkView(isActive: state.isActive) }
    }
    renderer.clock = { since, chevron in ViewAttachment(size: ClockView.size) { ClockView(since: since, chevron: chevron) } }
    renderer.thumbnail = { [unowned self] thumbnail, size in
      ViewAttachment(size: size) { [unowned self] in
        ThumbnailView(thumbnail, size: size) { [unowned self] in
          // Every image the main thread's tool calls returned, in order, so Quick Look's arrow keys step through them. Ids match the rows'.
          let images = input.transcript.turns.flatMap(\.toolCallIds).flatMap { callId in
            (input.transcript.toolCall(callId)?.result ?? []).enumerated().compactMap { index, block in
              guard case .image(.base64(let data, _)) = block else { return nil as Thumbnail? }

              return Thumbnail(id: "\(callId)/\(index)", data: data)
            }
          }
          let shown = images.contains(thumbnail) ? images : [thumbnail]
          textView.quickLook(shown.map { ImagePreview($0) }, at: shown.firstIndex(of: thumbnail) ?? 0)
        }
      }
    }
    renderer.promptImage = { images, index in
      let size = TranscriptStyle.promptImageSize(images[index])
      return ViewAttachment(size: size) { [unowned self] in ThumbnailView(images[index], size: size) { [unowned self] in textView.quickLook(images.map { ImagePreview($0) }, at: index) } }
    }
    renderer.promptFile = { url in
      ViewAttachment(size: NSSize(width: TranscriptStyle.promptFileSide, height: TranscriptStyle.promptFileSide)) { AttachmentTile(url: url, imageData: nil) }
    }
    renderer.picture = { image, width in
      let size = SentImageView.size(of: image, columnWidth: width)
      return ViewAttachment(size: size) { [unowned self] in SentImageView(image, size: size) { [unowned self] in textView.quickLook([URL(filePath: $0) as NSURL], at: 0) } }
    }

    renderer.sentFile = { file in
      ViewAttachment(size: SentFileView.size) { [unowned self] in SentFileView(file) { [unowned self] in fileActions.menuItems(for: [$0], keeping: Self.fileCommands) } }
    }

    keepCurrent(self) { $0.restyle(TranscriptSettings.shared.size) }

    scrollView.documentView = textView
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.autoresizingMask = [.width, .height]
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollView.wantsLayer = true
    addSubview(scrollView)

    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(documentResized), name: NSView.frameDidChangeNotification, object: textView)
    NotificationCenter.default.addObserver(self, selector: #selector(fellBack), name: NSTextView.willSwitchToNSLayoutManagerNotification, object: textView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TranscriptView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    windowActiveChanged()

    if window == nil { endGlide() }
  }

  /// The text sits in a centered column at most `TranscriptStyle.columnWidth` wide, at least `TranscriptStyle.columnMargin` from the edges of what a legacy scroller leaves.
  /// Its first item starts `topGap` below the toolbar, while the scroller still reaches the toolbar.
  override func layout() {
    super.layout()

    if scrollView.contentInsets.top != Self.topGap {
      scrollView.contentInsets.top = Self.topGap
      scrollView.scrollerInsets.top = -Self.topGap
    }

    let inset = NSSize(width: max(TranscriptStyle.columnMargin, floor((scrollView.contentSize.width - TranscriptStyle.columnWidth) / 2)), height: 20)

    if textView.textContainerInset != inset { textView.textContainerInset = inset }

    guard inLiveResize else { return fitColumn() }

    // Refitting renders every reply with a code block or table again, at a width the markdown cache has not seen,
    // so a drag refits a few times a second rather than on every frame, and once more when it ends.
    guard !isFitPending else { return }

    isFitPending = true
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      self?.isFitPending = false
      self?.fitColumn()
    }
  }

  private var isFitPending = false
  /// A bubble's fill reaches 12 points above its text, into the column's 20 point inset, which would leave the first prompt
  /// 8 points under the toolbar. This puts it about as far down as a prompt sits under the turn before it.
  private static let topGap = 16.0

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    fitColumn()
  }

  /// Shows the conversation as it is now. `requests` are the unanswered permission prompts, oldest first.
  func show(_ input: TranscriptInput, requests: [PermissionRequest], projectName: String) {
    let known = Set(self.requests.map(\.requestId))
    let arrived = requests.first { !known.contains($0.requestId) }

    self.input = input
    self.requests = requests
    self.projectName = projectName
    cardStates = cardStates.filter { state in requests.contains { $0.requestId == state.key } }
    questionStates = questionStates.filter { state in requests.contains { $0.requestId == state.key } }
    update(keepsPosition: false)

    if let saved = suspendedScroll {
      suspendedScroll = nil
      isPinned = saved.pinned

      if saved.pinned {
        scrollToBottom()
      } else {
        scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(NSRect(origin: saved.origin, size: scrollView.contentView.bounds.size)).origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
      }

      let length = textView.textStorage?.length ?? 0
      let selection = saved.selection.filter { NSMaxRange($0.rangeValue) <= length }

      if !selection.isEmpty { textView.selectedRanges = selection }
    }

    if let arrived, isPinned { reveal("permission/\(arrived.requestId)") }
  }

  func showStreaming(_ blocks: [StreamingMessage.Block]) {
    guard blocks != input.streaming else { return }

    input.streaming = blocks
    update(keepsPosition: false, streamingOnly: true)
  }

  /// Releases the rendered document while keeping the reader's place and open rows.
  func suspend() {
    guard suspendedScroll == nil, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    endGlide()
    suspendedScroll = (scrollView.contentView.bounds.origin, isPinned, textView.selectedRanges)
    input = TranscriptInput()
    builder.discardCache()
    text = TranscriptText()
    hoverPrompt(nil)
    content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
    hoverCode()
  }

  /// Session > Allow and Deny answer the oldest request as its card's buttons would. For a question they are Answer,
  /// with what is picked on its card, and Skip Question. Returns false when the question's card has no complete answer yet.
  @discardableResult func answerOldestRequest(allow: Bool) -> Bool {
    guard let request = requests.first else { return false }

    guard RequestKind(request) == .question else {
      answer(request, allow: allow)
      return true
    }

    guard let card = views(QuestionCardView.self).first else { return false }

    if !allow { card.skip() }

    return allow ? card.submit() : true
  }

  /// Colored marks are for the main window: diff tints, line counts, running and failed marks, and the cards' orange.
  func windowActiveChanged() {
    let isActive = window?.isMainWindow ?? false
    guard isActive != layoutDelegate.state.isActive, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    layoutDelegate.state.isActive = isActive
    content.performEditingTransaction { tint(storage, in: NSRange(location: 0, length: storage.length)) }
    refresh(textView)
  }

  /// Fragments draw into views of their own, which redraw only when told to.
  private func refresh(_ view: NSView) {
    (view as? any ActiveAppearing)?.isActive = isActive
    view.needsDisplay = true

    for child in view.subviews { refresh(child) }
  }

  private func tint(_ storage: NSTextStorage, in range: NSRange) {
    storage.enumerateAttribute(.activeTint, in: range) { value, subrange, _ in
      guard let color = value as? NSColor else { return }

      storage.addAttribute(.foregroundColor, value: isActive ? color : NSColor.secondaryLabelColor, range: subrange)
    }
  }

  // MARK: Text

  /// Rebuilds the elements and replaces the text of those that changed. Text above a change is not touched, so a selection there stays.
  /// `keepsPosition` is for a change the user made by clicking, which should not move what is under the pointer.
  private func update(keepsPosition: Bool, streamingOnly: Bool = false) {
    guard let content = textView.textContentStorage, let storage = content.textStorage else { return assertionFailure("The transcript fell back to TextKit 1") }

    // Letting go of the bottom first keeps the resize that follows from scrolling the clicked row away.
    // A glide still under way lands first, so the view counts as at the bottom when the click is done.
    if keepsPosition {
      if glide != nil {
        endGlide()
        scrollToBottom()
      }

      isPinned = false
    }

    let (start, elements) = (streamingOnly ? builder.streamingElements(for: input) : nil) ?? (0, builder.elements(for: input))
    var written: [NSRange] = []

    content.performEditingTransaction {
      written = text.update(to: elements, from: start, in: storage) { renderer.attributedString(for: $0) }

      if !isActive {
        for range in written { tint(storage, in: range) }
      }
    }

    if written.isEmpty, !keepsPosition { return }

    layoutSubtreeIfNeeded()
    // The prompt can move or go; the next pointer move puts the buttons back.
    hoverPrompt(nil)

    if keepsPosition {
      isPinned = isAtBottom
    } else if isPinned {
      follow(fading: written.last)
    }

    // A code block's buttons stay through a streaming reply, moved to where the block now is.
    hoverCode()
  }

  /// Renders every element again at the font size View > Font Size set.
  private func restyle(_ fontSize: Double) {
    guard fontSize != self.fontSize, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    self.fontSize = fontSize
    content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
    text = TranscriptText()
    update(keepsPosition: !isPinned)
  }

  /// A bubble starts where its widest line ends at the column's edge, which moves when the column's width does, and tables wrap to fit it.
  private func fitColumn() {
    let width = textView.bounds.width - textView.textContainerInset.width * 2
    guard width > 0, width != renderer.columnWidth, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    renderer.columnWidth = width

    content.performEditingTransaction {
      let written = text.rerender(having: .fitsColumn, in: storage) { renderer.attributedString(for: $0) }

      if !isActive {
        for range in written { tint(storage, in: range) }
      }

      storage.enumerateAttribute(.bubbleWidth, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
        guard let textWidth = value as? CGFloat else { return }

        let indent = TranscriptStyle.bubbleIndent(textWidth: textWidth, columnWidth: width)

        storage.enumerateAttribute(.paragraphStyle, in: range) { style, subrange, _ in
          guard let style = (style as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle, style.headIndent != indent else { return }

          style.headIndent = indent
          style.firstLineHeadIndent = indent
          storage.addAttribute(.paragraphStyle, value: style, range: subrange)
        }
      }
    }

    hoverCode()
  }

  // MARK: Cards

  private func card(for element: TranscriptElement) -> NSTextAttachment {
    switch element.kind {
    case .tasks(let tasks):
      return ViewAttachment { TaskCardView(steps: tasks) }
    case .page(let page):
      return ViewAttachment { [unowned self] in PageCardView(page: page) { [unowned self] in onOpenPage(page.address) } }
    case .widget(let widget):
      return ViewAttachment { [unowned self] in
        WidgetView(widget, onReply: { [unowned self] in onReply($0) }, onLink: { [unowned self] url in
          if !onLink(url) { NSWorkspace.shared.open(url) }
        }, onResize: { [unowned self] in relayout(element.id) })
      }
    case .sendNow:
      return ViewAttachment { [unowned self] in SendNowView { [unowned self] in onSendNow() } }
    case .footer(let footer):
      guard let turn = element.turn else { return NSTextAttachment() }

      return ViewAttachment { [unowned self] in TurnFooterView(footer: footer, turn: turn, isShown: turn == hoveredTurn) }
    case .nextStep(let step):
      return ViewAttachment { [unowned self] in
        NextStepCardView(step: step, canReply: canReply, reply: { [unowned self] in onReply($0) }, close: { [unowned self] in
          builder.dismissed.insert(element.id)
          update(keepsPosition: true)
        })
      }
    case .permission(let requestId):
      guard let request = requests.first(where: { $0.requestId == requestId }) else { return NSTextAttachment() }

      if RequestKind(request) == .question {
        let state = questionStates[requestId] ?? QuestionFormState()
        questionStates[requestId] = state

        return ViewAttachment { [unowned self] in
          QuestionCardView(questions: request.questions, state: state, isActive: isActive) { [unowned self] answers in
            onDecision(request, answers.map { .answer($0, to: request) } ?? .deny(message: "The user declined to answer."))
          }
        }
      }

      let prompt = PermissionPrompt(request, projectName: projectName)
      let body = renderer.permissionBody(prompt.body)
      let state = cardStates[requestId] ?? PermissionCardState()
      cardStates[requestId] = state

      return ViewAttachment { [unowned self] in
        // A plan is read in full before it is approved, so it gets more room than a command or a diff.
        PermissionCardView(prompt: prompt, body: body, bodyLimit: prompt.isPlan ? 360 : 320, layoutDelegate: layoutDelegate, state: state, isActive: isActive) { [unowned self] allow in answer(request, allow: allow) }
      }
    default:
      return NSTextAttachment()
    }
  }

  /// Lays an element out again after a card in it changed its height.
  private func relayout(_ id: String) {
    guard let layout = textView.textLayoutManager, let content = textView.textContentStorage, let range = text.range(of: id, in: textView.textStorage?.length ?? 0) else { return }
    guard let start = content.location(content.documentRange.location, offsetBy: range.location), let end = content.location(start, offsetBy: range.length), let textRange = NSTextRange(location: start, end: end) else { return }

    layout.invalidateLayout(for: textRange)
    layout.ensureLayout(for: textRange)
    textView.needsLayout = true
    textView.needsDisplay = true
  }

  /// Shows the footer of the turn under the pointer and hides the rest.
  private func hover(_ turn: Int?) {
    guard turn != hoveredTurn else { return }

    hoveredTurn = turn

    for footer in views(TurnFooterView.self) { footer.animator().alphaValue = footer.turn == turn ? 1 : 0 }
  }

  /// Shows the buttons under a prompt bubble while the pointer is on the bubble or on the buttons, and hides them otherwise.
  private func hoverPrompt(_ element: TranscriptElement?) {
    if let element, element.id == promptActions?.elementId { return }

    let pointer = window.map { textView.convert($0.mouseLocationOutsideOfEventStream, from: nil) }

    if let promptActions, let pointer, let bubble = frame(of: promptActions.elementId), bubble.union(promptActions.frame).insetBy(dx: -4, dy: -4).contains(pointer), element != nil {
      return
    }

    promptActions?.removeFromSuperview()
    promptActions = nil

    guard let element, case .prompt(let text, _, _, let source, _) = element.kind, let bubble = frame(of: element.id) else { return }

    let prompt = source ?? text

    // Only a turn's opening prompt has a place in the session to fork from; a prompt taken mid-turn or still being sent offers Copy alone.
    let turn = element.id.hasSuffix("/prompt") && canFork ? element.turn : nil
    let points = turn.map { input.transcript.forkPoints(of: $0) }
    let actions = PromptActionsView(elementId: element.id, text: prompt, onEdit: points?.before.map { messageId in { [unowned self] in onFork(messageId, prompt) } }, onFork: points?.after.map { messageId in { [unowned self] in onFork(messageId, nil) } })
    // The bubble pads its text by `bubbleInset` on the right and 12 points below; the buttons sit 4 points under it, flush with its right edge.
    actions.frame.origin = NSPoint(x: bubble.maxX + Decoration.bubbleInset - actions.frame.width, y: bubble.maxY + 16)

    // Send Now sits under the last queued prompt, where the buttons would cover it.
    if let sendNow = frame(of: "sendNow"), sendNow.intersects(actions.frame) { return }

    textView.addSubview(actions)
    promptActions = actions
  }

  /// Shows Copy, and Run for a shell block, at the end of the first line of the code block under the pointer, and hides them otherwise.
  /// The buttons are kept while the pointer stays on the same block, and moved to where its first line is now.
  private func hoverCode() {
    let pointer = window.map { textView.convert($0.mouseLocationOutsideOfEventStream, from: nil) }
    let place = pointer.flatMap { textView.visibleRect.contains($0) ? textView.paragraphOffset(at: $0) : nil }.flatMap(codeButtonsPlace)

    guard let place else {
      codeButtons?.removeFromSuperview()
      codeButtons = nil
      return
    }

    if codeButtons?.block != place.block {
      codeButtons?.removeFromSuperview()
      let buttons = CodeButtonsView(block: place.block)
      textView.addSubview(buttons)
      codeButtons = buttons
    }

    codeButtons?.frame.origin = place.origin
  }

  /// The code block whose line starts at `offset`, and where its buttons go: flush with its text's right edge, on its first line's baseline.
  private func codeButtonsPlace(_ offset: Int) -> (block: CodeBlockValue, origin: NSPoint)? {
    guard let storage = textView.textStorage, let content = textView.textContentStorage, let layout = textView.textLayoutManager, let width = textView.textContainer?.size.width, offset < storage.length else { return nil }
    guard let block = storage.attribute(.codeBlock, at: offset, effectiveRange: nil) as? CodeBlockValue else { return nil }

    let string = storage.string as NSString
    var start = offset

    func decoration(at offset: Int) -> Decoration? { (storage.attribute(.decoration, at: offset, effectiveRange: nil) as? DecorationValue)?.decoration }

    while start > 0, decoration(at: start)?.roundsTop != true { start = string.paragraphRange(for: NSRange(location: start - 1, length: 0)).location }

    guard let right = decoration(at: start)?.right, let location = content.location(content.documentRange.location, offsetBy: start) else { return nil }

    layout.ensureLayout(for: NSTextRange(location: location))
    guard let fragment = layout.textLayoutFragment(for: location), let line = fragment.textLineFragments.first else { return nil }

    // The buttons reach 3 points under the baseline, as an attachment of their height would.
    let baseline = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
    let origin = NSPoint(x: textView.textContainerOrigin.x + width - right - Decoration.codeInset - TranscriptStyle.codeButtonsWidth(language: block.language), y: textView.textContainerOrigin.y + baseline + 3 - 18)
    return (block, origin)
  }

  /// The cards of one kind now in the text view.
  private func views<Card: NSView>(_ kind: Card.Type, in view: NSView? = nil) -> [Card] {
    (view ?? textView).subviews.flatMap { ($0 as? Card).map { [$0] } ?? views(kind, in: $0) }
  }

  private func answer(_ request: PermissionRequest, allow: Bool) {
    onDecision(request, permissionDecision(for: request, allow: allow, always: cardStates[request.requestId]?.always ?? false))
  }

  // MARK: Context menu

  private func contextItems(at offset: Int) -> [NSMenuItem] {
    var source: CopySource?
    var file: String?
    let element = text.element(at: offset)

    switch element?.kind {
    case .prompt(let text, _, _, let sent, _): source = CopySource(title: "Copy Prompt", text: sent ?? text)
    case .notice(_, _, let text, _) where !text.isEmpty: source = CopySource(title: "Copy Prompt", text: text)
    case .reply(let text): source = CopySource(title: "Copy Reply", text: element?.source ?? text)
    case .tool(let row):
      source = row.copy
      file = row.file
    default: break
    }

    let entries = [(String(localized: .transcriptShowInViewer), #selector(showFile(_:)), file), (source?.title ?? "", #selector(copySource(_:)), source?.text)]
    let items = entries.compactMap { title, action, text -> NSMenuItem? in
      guard let text else { return nil }

      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = text
      return item
    }
    guard let url = file.flatMap(fileOfLink) else { return items }

    return items + [.separator()] + fileActions.menuItems(for: [url], keeping: Self.fileCommands)
  }

  @objc private func showFile(_ sender: NSMenuItem) {
    if let path = sender.representedObject as? String { onOpenFile(path) }
  }

  @objc private func copySource(_ sender: NSMenuItem) {
    guard let text = sender.representedObject as? String else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  // MARK: Scrolling

  /// Scrolls an element into view when the pinned bottom does not already show it.
  private func reveal(_ id: String) {
    if let frame = frame(of: id), frame.minY < scrollView.contentView.bounds.minY + scrollView.contentInsets.top { textView.scroll(NSPoint(x: 0, y: frame.minY - 8 - scrollView.contentInsets.top)) }
  }

  /// Puts a turn's first line at the top and lets go of the bottom, for a Viewer item's Show in Conversation.
  func showTurn(_ turn: Int) {
    guard let frame = text.firstElement(of: turn).flatMap({ frame(of: $0.id) }) else { return NSSound.beep() }

    isPinned = false
    textView.scroll(NSPoint(x: 0, y: max(0, frame.minY - 8) - scrollView.contentInsets.top))
  }

  func hasTurn(_ turn: Int) -> Bool { text.firstElement(of: turn) != nil }

  /// Opens the Find bar on `query` with the first match from the start of `turn` selected, so Find Next walks on from there.
  func find(_ query: String, from turn: Int) {
    guard let element = text.firstElement(of: turn), let range = text.range(of: element.id, in: textView.textStorage?.length ?? 0) else { return }

    let pasteboard = NSPasteboard(name: .find)
    pasteboard.clearContents()
    pasteboard.setString(query, forType: .string)
    textView.setSelectedRange(NSRange(location: range.location, length: 0))

    for action in [NSTextFinder.Action.showFindInterface, .nextMatch] {
      let item = NSMenuItem()
      item.tag = action.rawValue
      textView.performTextFinderAction(item)
    }
  }

  /// Pins the view to the bottom again, for a prompt the user just sent.
  func followBottom() {
    isPinned = true
    scrollToBottom()
  }

  /// Where an element's text is in the text view.
  private func frame(of id: String) -> CGRect? { text.range(of: id, in: textView.textStorage?.length ?? 0).flatMap { frame(of: $0) } }

  private func frame(of range: NSRange) -> CGRect? {
    guard let layout = textView.textLayoutManager, let content = textView.textContentStorage else { return nil }
    guard let start = content.location(content.documentRange.location, offsetBy: range.location), let end = content.location(start, offsetBy: range.length), let textRange = NSTextRange(location: start, end: end) else { return nil }

    var frame = CGRect.null
    layout.ensureLayout(for: textRange)
    layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, segment, _, _ in
      frame = frame.union(segment)
      return true
    }

    return frame.isNull ? nil : frame.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
  }

  /// The clip's origin with the last line at the bottom.
  private var bottomOrigin: CGFloat { max(textView.frame.maxY + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height, -scrollView.contentInsets.top) }

  private func scrollToBottom() {
    guard abs(scrollView.contentView.bounds.minY - bottomOrigin) > 0.5 else { return }

    scrollClip(to: bottomOrigin)
    layoutViewportLater()
  }

  private func scrollClip(to originY: CGFloat) {
    let clip = scrollView.contentView
    isScrollingToBottom = true
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: originY))
    scrollView.reflectScrolledClipView(clip)
    isScrollingToBottom = false
  }

  /// TextKit 2 grows an estimated document as the end comes into view, after the viewport was laid out for the shorter one,
  /// which leaves the last paragraphs undrawn until the next scroll.
  /// Scrolls run from frame and clip notifications that AppKit posts inside the text view's setFrameSize, which holds the old
  /// viewport range unretained and scrolls to it afterward, so laying out the viewport there frees that range: lay it out after.
  private func layoutViewportLater() {
    Task { [weak self] in self?.textView.textLayoutManager?.textViewportLayoutController.layoutViewport() }
  }

  /// Glides the pinned view down to text added at the end, and while a turn runs fades in the lines that end at `written`.
  /// A long way, such as a session just shown, jumps.
  private func follow(fading written: NSRange?) {
    let clip = scrollView.contentView

    guard window != nil, !inLiveResize, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, bottomOrigin - clip.bounds.minY < clip.bounds.height else {
      endGlide()
      return scrollToBottom()
    }

    if let written, written.length > 0, input.activity != nil || !input.streaming.isEmpty, let line = frame(of: NSRange(location: NSMaxRange(written) - 1, length: 1)) {
      fadeEdge = line.maxY
      fadeWritten = CACurrentMediaTime()
    }

    guard glide == nil else { return }

    glideTime = CACurrentMediaTime()
    glideOrigin = clip.bounds.minY
    glide = scrollView.displayLink(target: self, selector: #selector(glideStep))
    glide?.add(to: .main, forMode: .common)
  }

  /// Each frame covers part of the way left to the bottom, which keeps moving while text arrives, so the text slides up rather than stepping a line at a time.
  @objc private func glideStep(_ link: CADisplayLink) {
    guard isPinned else { return endGlide() }

    let elapsed = link.timestamp - glideTime
    let clip = scrollView.contentView
    let remaining = bottomOrigin - clip.bounds.minY
    glideTime = link.timestamp

    if abs(remaining) > 0.5 {
      let step = remaining < 0 ? remaining : remaining * (1 - exp(-elapsed / Self.glidePace))
      glideOrigin = abs(remaining - step) < 0.5 ? bottomOrigin : clip.bounds.minY + step
      scrollClip(to: glideOrigin)
    }

    let strength = fadeEdge == nil ? 0 : max(0, 1 - (link.timestamp - fadeWritten) / Self.fadeDuration)
    shade(strength)

    if strength == 0, abs(bottomOrigin - clip.bounds.minY) <= 0.5 { endGlide() }
  }

  /// Masks the band of text above `fadeEdge`, faintest at the edge, so newly written lines fade in as they rise. Everything else shows in full.
  private func shade(_ strength: CGFloat) {
    guard strength > 0, let edge = fadeEdge, let layer = scrollView.layer, scrollView.bounds.height > 0 else {
      scrollView.layer?.mask = nil
      return
    }

    // The scroll view's layer has the view's geometry, so a fraction of its height in view coordinates is a gradient location.
    let height = scrollView.bounds.height
    let up: CGFloat = scrollView.isFlipped ? -1 : 1
    let edgeY = scrollView.convert(NSPoint(x: 0, y: edge), from: textView).y
    let stops: [(CGFloat, CGFloat)] = [(0, 1), (edgeY + up * Self.fadeBand, 1), (edgeY, 1 - strength * 0.85), (edgeY - up, 1), (height, 1)]
      .map { (min(max($0.0 / height, 0), 1), $0.1) }
      .sorted { $0.0 < $1.0 }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = scrollView.bounds
    fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
    fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
    fadeMask.locations = stops.map { NSNumber(value: Double($0.0)) }
    fadeMask.colors = stops.map { NSColor.black.withAlphaComponent($0.1).cgColor }

    if layer.mask !== fadeMask { layer.mask = fadeMask }

    CATransaction.commit()
  }

  private func endGlide() {
    guard let glide else { return }

    glide.invalidate()
    self.glide = nil
    fadeEdge = nil
    scrollView.layer?.mask = nil
    layoutViewportLater()
  }

  /// Seconds for the glide to cover about two thirds of the way left.
  private static let glidePace = 0.08
  /// How long newly written lines take to reach full strength once text stops arriving.
  private static let fadeDuration = 0.3
  /// How far above the newest text's end the fade reaches, about two lines.
  private static let fadeBand = 44.0

  /// A resize keeps the pin; any other move of the clip is a scroll, which sets it.
  /// While gliding the view is short of the bottom on purpose, so only a move up lets go.
  @objc private func clipChanged() {
    let clip = scrollView.contentView

    if clip.bounds.size != clipSize {
      clipSize = clip.bounds.size

      if isPinned { scrollToBottom() }
    } else if !isScrollingToBottom {
      isPinned = glide == nil ? isAtBottom : clip.bounds.minY >= glideOrigin - 1
    }
  }

  /// Something asked the text view for its TextKit 1 layout manager. The transcript's bubbles, tints and updates all need TextKit 2.
  @objc private func fellBack() {
    log.error("The transcript is switching to TextKit 1 and will stop updating")
  }

  /// TextKit 2 settles the document's height during layout, after the edit that changed it.
  /// The width changes without this view resizing when a legacy scroller comes or goes, which moves the column.
  @objc private func documentResized() {
    if textView.bounds.width - textView.textContainerInset.width * 2 != renderer.columnWidth { needsLayout = true }

    if isPinned { follow(fading: nil) }
  }
}

extension TranscriptView: NSTextViewDelegate {
  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    guard let url = link as? URL, url.scheme == toggleScheme else { return onLink(link) }

    builder.toggle(String(url.absoluteString.dropFirst(toggleScheme.count + 1)))
    update(keepsPosition: true)
    return true
  }
}
