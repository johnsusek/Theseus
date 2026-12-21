import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusRenderer

/// The conversation as one read-only text view, so selection and Find span all of it.
/// The text is a list of elements; an update replaces only the ranges of the elements that changed.
final class TranscriptView: NSView {
  let textView = TranscriptTextView(usingTextLayoutManager: true)
  /// Answers a permission request from its card or from the Conversation menu.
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
  /// A prompt's Fork from Here: fork the conversation after the message with this uuid.
  var onFork: (_ messageId: String) -> Void = { _ in }
  /// A prompt's Edit: the turn it opened, the uuid of the last message before it, where the conversation resumes, and its text.
  var onEdit: (_ turn: Int, _ messageId: String, _ prompt: String) -> Void = { _, _, _ in }
  /// A step to another version of a prompt, by that version's uuid.
  var onShowVersion: (String) -> Void = { _ in }
  /// Shows the subagent the Agent call with this id started.
  var onOpenAgent: (String) -> Void = { _ in }
  /// A subagent's prompts have no place in a session to fork from.
  var canFork = true
  /// Off while another process has the session open, since a prompt sent again restarts the session's process.
  var canEdit = true
  /// Off while the session is busy, since another version shows only once the session's process is closed.
  var canStep = true
  /// The version a step button asked for, whose buttons come back once it shows: the pointer was on them when the text changed.
  private var stepped: (turn: Int, promptId: String)?
  /// Send Now under the queued prompts.
  var onSendNow: () -> Void = {}
  /// Edit beside Send Now.
  var onEditQueued: () -> Void = {}
  /// Esc in a question card, or answering it from the keyboard, hands focus back to the prompt.
  var onLeaveCard: () -> Void = {}
  /// The next-step card's close button.
  var onCloseNextStep: () -> Void = {}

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

      scrollView.setBottomInset(bottomInset)
    }
  }

  var level = TranscriptLevel.normal {
    didSet {
      guard level != oldValue else { return }

      cancelHistoryWork()
      guard suspendedScroll == nil, !text.isEmpty, level != builder.level else { return }

      modeChange = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(25))
        } catch {
          return
        }

        guard let self, !Task.isCancelled else { return }

        modeChange = nil
        applyLevel()
      }
    }
  }

  var isEmpty: Bool { text.isEmpty }

  /// The kind of the oldest unanswered request, which Conversation > Allow and Deny answer.
  var oldestRequestKind: RequestKind? { requests.first.map(RequestKind.init) }

  private lazy var scrollView = TranscriptScrollView(textView: textView)
  private let layoutDelegate = TranscriptLayoutDelegate()
  /// Makes the builder for a conversation shown for the first time: one for the whole conversation, or one for only what it did.
  private let makeBuilder: () -> TranscriptBuilder
  private var builder: TranscriptBuilder
  private var renderer = TranscriptRenderer()
  private var input = TranscriptInput()
  private var projectName = ""
  /// Unanswered requests, oldest first.
  private var requests: [PermissionRequest] = []
  private var cardStates: [String: PermissionCardState] = [:]
  private var questionStates: [String: QuestionFormState] = [:]
  private var text = TranscriptText()
  private var fontSize = TranscriptSettings.shared.size
  private var imageSize = TranscriptSettings.shared.imageSize
  /// The turn under the pointer, whose footer shows.
  private var hoveredTurn: Int?
  /// The buttons under the prompt bubble the pointer is on.
  private var promptActions: PromptActionsView?
  /// The buttons on the code block the pointer is on.
  private var codeButtons: CodeButtonsView?
  private var suspendedScroll: SavedScroll?
  private var backfill: Task<Void, Never>?
  private var modeChange: Task<Void, Never>?
  private var search: Task<Void, Never>?
  private var isReplacingDocument = false
  private var lastTurn: Int? {
    didSet { scrollView.hasLaterTurns = lastTurn != nil }
  }
  private static let initialTurns = 12
  private static let backfillTurns = 16

  /// A conversation's open rows and the reader's place among them.
  struct Place {
    fileprivate var builder: TranscriptBuilder
    fileprivate var scroll: SavedScroll?
  }

  fileprivate struct SavedScroll {
    var position: TranscriptScrollView.Position
    var selection: [NSValue]
    var firstTurn: Int
    var lastTurn: Int? = nil
    var anchor: ReadingAnchor? = nil
  }

  fileprivate struct ReadingAnchor {
    var id: String
    var within: Int
    var turn: Int?
  }

  private let spinner = NSProgressIndicator()
  private var spinnerDelay: Task<Void, Never>?

  /// While a conversation's history loads. The spinner waits a moment, so a quick load shows none.
  var isLoading = false {
    didSet {
      guard isLoading != oldValue else { return }

      spinnerDelay?.cancel()
      spinner.stopAnimation(nil)
      spinner.isHidden = true
      guard isLoading else { return }

      spinnerDelay = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(300))
        } catch {
          return
        }

        guard let self, !Task.isCancelled else { return }

        spinner.isHidden = false
        spinner.startAnimation(nil)
      }
    }
  }

  init(builder makeBuilder: @escaping () -> TranscriptBuilder = { TranscriptBuilder() }, style: RenderStyle = .conversation) {
    self.makeBuilder = makeBuilder
    builder = makeBuilder()
    super.init(frame: .zero)
    renderer.style = style
    renderer.attachments = self
    textView.needsMoreHistory = { [weak self] in
      guard let self else { return false }

      return hasMoreHistory || builder.level != level
    }
    textView.loadWholeDocument = { [weak self] in await self?.finishBackfill() ?? false }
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
    textView.fileOfLink = { [unowned self] link in fileOfLink(link) }
    fileActions.quickLook = { [unowned self] urls in textView.quickLook(urls.map { $0 as NSURL }, at: 0) }
    textView.onHover = { [unowned self] offset in
      let element = offset.flatMap { text.element(at: $0) }
      hover(element?.turn)
      hoverPrompt(element)
      hoverCode()
    }

    keepCurrent(self) { $0.restyle(TranscriptSettings.shared.size, imageSize: TranscriptSettings.shared.imageSize) }

    scrollView.onDocumentResize = { [weak self] in self?.documentResized() }
    scrollView.onApproachEdge = { [weak self] in self?.scheduleBackfill() }
    scrollView.onJumpToBottom = { [weak self] in self?.followBottom() }
    addSubview(scrollView)

    spinner.style = .spinning
    spinner.isDisplayedWhenStopped = false
    spinner.isHidden = true
    spinner.translatesAutoresizingMaskIntoConstraints = false
    addSubview(spinner)
    // Tied to the safe area, the spinner centers below the toolbar and a change to the safe area runs `layout()`, which sets the top inset.
    NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)])

    NotificationCenter.default.addObserver(self, selector: #selector(fellBack), name: NSTextView.willSwitchToNSLayoutManagerNotification, object: textView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TranscriptView is built in code") }

  /// The text sits in a centered column at most `TranscriptStyle.columnWidth` wide, at least `TranscriptStyle.columnMargin` from the edges of what a legacy scroller leaves.
  /// The view runs under the toolbar; its first item starts `topGap` below it, while the scroller still reaches it. The scroll view
  /// puts its find bar at the top inset, so the gap goes while the bar shows and the bar sits against the toolbar.
  override func layout() {
    super.layout()
    let gap = scrollView.isFindBarVisible ? 0 : Self.topGap
    let top = safeAreaInsets.top + gap

    if scrollView.contentInsets.top != top {
      scrollView.contentInsets.top = top
      scrollView.scrollerInsets.top = -gap
    }

    let inset = NSSize(width: max(TranscriptStyle.columnMargin, floor((scrollView.contentSize.width - TranscriptStyle.columnWidth) / 2)), height: 20)

    if textView.textContainerInset != inset { scrollView.keepingReadingLine { textView.textContainerInset = inset } }

    guard inLiveResize else { return fitColumn() }

    // Refitting renders every reply with a code block or table again, at a width the markdown cache has not seen,
    // so a drag refits a few times a second rather than on every frame, and once more when it ends.
    guard !isFitPending else { return }

    isFitPending = true
    Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(150))
      } catch {
        return
      }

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
    let firstShow = self.input.transcript.turns.isEmpty && text.isEmpty

    self.input = input
    self.requests = requests
    self.projectName = projectName
    cardStates = cardStates.filter { state in requests.contains { $0.requestId == state.key } }
    questionStates = questionStates.filter { state in requests.contains { $0.requestId == state.key } }
    var firstTurn = suspendedScroll?.firstTurn ?? builder.unloadedTurnCount

    let startsAtEnd: Bool

    switch suspendedScroll?.position {
    case nil: startsAtEnd = firstShow
    case .end?: startsAtEnd = suspendedScroll?.selection.allSatisfy { $0.rangeValue == NSRange(location: 0, length: 0) } == true
    case .line?: startsAtEnd = false
    }

    if builder.startsAtLatestTurns, startsAtEnd { firstTurn = setRenderWindow(around: nil) }

    let modeChanged = builder.level != level

    if firstShow || suspendedScroll != nil {
      if modeChanged {
        builder.level = level
        firstTurn = setRenderWindow(around: suspendedScroll?.anchor?.turn)
      } else {
        lastTurn = startsAtEnd ? nil : suspendedScroll?.lastTurn
      }
    }

    update(keepsPosition: false, startingAt: firstTurn)

    if let saved = suspendedScroll {
      suspendedScroll = nil
      restore(saved.position, anchor: saved.anchor)

      let length = textView.textStorage?.length ?? 0
      let selection = saved.selection.filter { NSMaxRange($0.rangeValue) <= length }

      if !modeChanged, !selection.isEmpty { textView.selectedRanges = selection }
    }

    if let arrived, scrollView.isPinned { reveal("permission/\(arrived.requestId)") }

    keepPromptActions()
  }

  func showStreaming(_ blocks: [StreamingMessage.Block]) {
    guard blocks != input.streaming else { return }

    input.streaming = blocks
    update(keepsPosition: false, streamingOnly: true)
  }

  /// Releases the rendered document while keeping the reader's place and open rows.
  func suspend() {
    cancelHistoryWork()
    guard suspendedScroll == nil, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    let position = scrollView.position
    suspendedScroll = SavedScroll(position: position, selection: textView.selectedRanges, firstTurn: builder.unloadedTurnCount, lastTurn: lastTurn, anchor: readingAnchor(at: position))
    lastTurn = nil
    input = TranscriptInput()
    builder.discardCache()
    text = TranscriptText()
    hoverPrompt(nil)
    content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
    hoverCode()
  }

  /// Releases the document and hands back its conversation's open rows and the reader's place, for a transcript that lists one
  /// conversation after another.
  func takePlace() -> Place {
    suspend()
    return Place(builder: builder, scroll: suspendedScroll)
  }

  /// Turns to another conversation after `takePlace`. One listed before comes back with its open rows where the reader left it;
  /// a new one starts with its rows as they open by default, at its end.
  func resume(_ place: Place?) {
    builder = place?.builder ?? makeBuilder()
    suspendedScroll = place?.scroll ?? SavedScroll(position: .end, selection: [], firstTurn: 0)
  }

  /// Builds every turn again, so rows that name files catch up with files since deleted.
  func rebuild() {
    let firstTurn = builder.unloadedTurnCount
    builder.discardCache()
    keepingPlace { update(keepsPosition: false, startingAt: firstTurn) }
  }

  private func scheduleBackfill() {
    guard backfill == nil, modeChange == nil, suspendedScroll == nil, !isReplacingDocument, hasMoreHistory else { return }

    // Scroll notifications can arrive during TextKit layout. Edit the storage after the notification returns.
    backfill = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }

      backfill = nil
      if scrollView.isNearTop, builder.unloadedTurnCount > 0 { loadEarlier() }
      if scrollView.isNearBottom, lastTurn != nil { loadLater() }
    }
  }

  private var hasMoreHistory: Bool { builder.unloadedTurnCount > 0 || lastTurn != nil }

  private func applyLevel() {
    guard builder.level != level, suspendedScroll == nil else { return }

    let position = scrollView.position
    let anchor = readingAnchor(at: position)
    builder.level = level
    let first = setRenderWindow(around: anchor?.turn)
    update(keepsPosition: false, startingAt: first, replacesDocument: true)
    restore(position, anchor: anchor)
  }

  private func setRenderWindow(around turn: Int?) -> Int {
    let transcript = input.transcript
    let turns = transcript.turns

    if let turn, let index = turns.firstIndex(where: { $0.id == turn }) {
      let older = (0..<index).reversed().prefix(Self.initialTurns / 3)
      let newer = (index..<turns.count).prefix(Self.initialTurns - older.count)
      let candidates = Array(newer) + older
      let count = TranscriptRenderWindow.batchCount(in: transcript, indices: candidates, limit: Self.initialTurns)
      let end = index + min(count, newer.count)
      lastTurn = end < turns.count ? end : nil
      return index - max(0, count - newer.count)
    }

    lastTurn = nil
    return turns.count - TranscriptRenderWindow.batchCount(in: transcript, indices: turns.indices.reversed(), limit: Self.initialTurns)
  }

  private func loadEarlier() {
    let first = builder.unloadedTurnCount
    let count = TranscriptRenderWindow.batchCount(in: input.transcript, indices: (0..<first).reversed(), limit: Self.backfillTurns)
    prependHistory(count)
  }

  private func loadLater() {
    guard let lastTurn else { return }

    let total = input.transcript.turns.count
    let count = TranscriptRenderWindow.batchCount(in: input.transcript, indices: min(lastTurn, total)..<total, limit: Self.backfillTurns)
    let end = lastTurn + count
    self.lastTurn = end < total ? end : nil
    keepingPlace { update(keepsPosition: false, extendingThrough: end) }
  }

  private func cancelHistoryWork() {
    modeChange?.cancel()
    modeChange = nil
    backfill?.cancel()
    backfill = nil
    search?.cancel()
    search = nil
    textView.cancelDocumentAction()
  }

  private func finishBackfill() async -> Bool {
    guard !Task.isCancelled, suspendedScroll == nil else { return false }

    modeChange?.cancel()
    modeChange = nil
    applyLevel()

    while hasMoreHistory {
      do {
        try await Task.sleep(for: .milliseconds(1))
      } catch {
        return false
      }

      guard !Task.isCancelled, suspendedScroll == nil else { return false }

      if lastTurn != nil {
        loadLater()
      } else {
        let first = builder.unloadedTurnCount
        loadEarlier()
        if builder.unloadedTurnCount == first { return false }
      }
    }

    return !Task.isCancelled
  }

  private func prependHistory(_ count: Int) {
    guard let content = textView.textContentStorage, let storage = content.textStorage else { return }

    let earlier = builder.earlierElements(count, for: input)

    keepingPlace {
      let selected = textView.selectedRanges
      var inserted = 0
      content.performEditingTransaction {
        inserted = text.prepend(earlier, in: storage) { renderer.attributedString(for: $0) }
      }

      if inserted > 0 {
        textView.selectedRanges = selected.map { NSValue(range: NSRange(location: $0.rangeValue.location + inserted, length: $0.rangeValue.length)) }
      }

      if !input.pending.isEmpty || earlier.isEmpty && builder.unloadedTurnCount == 0 {
        update(keepsPosition: false, startingAt: builder.unloadedTurnCount)
      } else if inserted > 0 {
        layoutSubtreeIfNeeded()
        scrollView.contentChanged(wasEmpty: false)
        hoverPrompt(nil)
        hoverCode()
      }
    }
  }

  /// Conversation > Allow and Deny answer the oldest request as its card's buttons would. For a question they are Answer,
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

  /// Moves focus into the oldest question's card. Returns false when no question card is shown.
  func focusQuestion() -> Bool { views(QuestionCardView.self).first?.focus() ?? false }

  // MARK: Text

  /// Rebuilds the elements and replaces the text of those that changed. Text above a change is not touched, so a selection there stays.
  /// `keepsPosition` is for a change the user made by clicking, which should not move what is under the pointer.
  private func update(keepsPosition: Bool, streamingOnly: Bool = false, startingAt: Int? = nil, replacesDocument: Bool = false, extendingThrough end: Int? = nil) {
    guard let content = textView.textContentStorage, let storage = content.textStorage else { return assertionFailure("The transcript fell back to TextKit 1") }

    isReplacingDocument = replacesDocument
    defer { isReplacingDocument = false }

    if keepsPosition { scrollView.beginPreservingPosition() }

    if let lastTurn, lastTurn >= input.transcript.turns.count { self.lastTurn = nil }

    let appended = end.flatMap { builder.laterElements(for: input, endingBefore: $0) }
    let (start, elements) = appended ?? (streamingOnly ? builder.streamingElements(for: input) : nil)
      ?? (0, builder.elements(for: input, startingAt: startingAt ?? builder.unloadedTurnCount, endingBefore: lastTurn))
    let wasEmpty = replacesDocument || storage.length == 0
    var written: [NSRange] = []

    content.performEditingTransaction {
      if replacesDocument {
        storage.setAttributedString(NSAttributedString())
        text = TranscriptText()
      }

      written = text.update(to: elements, from: start, in: storage) { renderer.attributedString(for: $0) }
    }

    if written.isEmpty, !keepsPosition { return }

    layoutSubtreeIfNeeded()
    // The prompt can move or go; the next pointer move puts the buttons back.
    hoverPrompt(nil)

    if keepsPosition {
      scrollView.endPreservingPosition()
    } else {
      scrollView.contentChanged(wasEmpty: wasEmpty)
    }

    // A code block's buttons stay through a streaming reply, moved to where the block now is.
    hoverCode()
  }

  /// Renders every element again at the sizes View > Font Size and, in the Activity panel, View > Image Size set.
  private func restyle(_ fontSize: Double, imageSize: Int) {
    guard fontSize != self.fontSize || (renderer.style.followsImageSize && imageSize != self.imageSize), let content = textView.textContentStorage, let storage = content.textStorage else { return }

    self.fontSize = fontSize
    self.imageSize = imageSize

    keepingPlace {
      content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
      text = TranscriptText()
      update(keepsPosition: false)
    }
  }

  /// Runs a change to rows the reader did not click, such as every row rendered again. The end stays followed, or the line at
  /// the top stays there, found again by its element since the text before it may change.
  private func keepingPlace(_ change: () -> Void) {
    guard !scrollView.isPinned else { return change() }

    scrollView.keepingReadingLine(change, anchor: elementAnchor, find: elementOffset)
  }

  private func readingAnchor(at position: TranscriptScrollView.Position) -> ReadingAnchor? {
    guard case .line(let offset, _) = position else { return nil }

    return elementAnchor(offset)
  }

  private func restore(_ position: TranscriptScrollView.Position, anchor: ReadingAnchor?) {
    if case .line(_, let below) = position, let anchor, let offset = elementOffset(anchor) {
      scrollView.restorePosition(.line(offset: offset, below: below))
    } else {
      scrollView.restorePosition(position)
    }
  }

  private func elementAnchor(_ offset: Int) -> ReadingAnchor? {
    guard let element = text.element(at: offset), let range = text.range(of: element.id, in: textView.textStorage?.length ?? 0) else { return nil }

    return ReadingAnchor(id: element.id, within: offset - range.location, turn: element.turn)
  }

  private func elementOffset(_ anchor: ReadingAnchor) -> Int? {
    let length = textView.textStorage?.length ?? 0

    if let range = text.range(of: anchor.id, in: length), range.length > 0 {
      return range.location + min(anchor.within, range.length - 1)
    }

    return anchor.turn.flatMap { text.firstElement(of: $0) }.flatMap { text.range(of: $0.id, in: length)?.location }
  }

  /// A bubble starts where its widest line ends at the column's edge, which moves when the column's width does, and tables wrap to fit it.
  private func fitColumn() {
    let width = textView.bounds.width - textView.textContainerInset.width * 2
    guard width > 0, width != renderer.columnWidth, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    renderer.columnWidth = width

    // Tables render again at new lengths, so the line at the top is kept by its element rather than its place in the whole text.
    scrollView.keepingReadingLine {
      content.performEditingTransaction {
        text.rerender(having: .fitsColumn, in: storage) { renderer.attributedString(for: $0) }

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
    } anchor: { elementAnchor($0) } find: { elementOffset($0) }

    hoverCode()
  }

  // MARK: Cards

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
    let commands = promptCommands(for: element, prompt: prompt)
    let actions = PromptActionsView(elementId: element.id, text: prompt, versions: commands.versions, onVersion: commands.steps ? { [unowned self] promptId in run(.version(turn: commands.turn, promptId: promptId)) } : nil, onEdit: commands.edit.map { command in { [unowned self] in run(command) } }, onFork: commands.fork.map { command in { [unowned self] in run(command) } })
    // The bubble pads its text by `bubbleInset` on the right and 12 points below; the buttons sit 4 points under it, flush with its right edge.
    actions.frame.origin = NSPoint(x: bubble.maxX + Decoration.bubbleInset - actions.frame.width, y: bubble.maxY + 16)

    // Send Now sits under the last queued prompt, where the buttons would cover it.
    if let sendNow = frame(of: "sendNow"), sendNow.intersects(actions.frame) { return }

    textView.addSubview(actions)
    promptActions = actions
  }

  /// What a prompt's buttons and menu items do beyond Copy.
  private enum PromptCommand {
    case edit(turn: Int, messageId: String, prompt: String)
    case fork(messageId: String)
    case version(turn: Int, promptId: String)
  }

  /// The commands a prompt offers, and its place among its versions.
  private struct PromptCommands {
    var turn = 0
    var versions: (ids: [String], index: Int)?
    /// Whether the other versions can be shown now.
    var steps = false
    var edit: PromptCommand?
    var fork: PromptCommand?
  }

  /// Only a turn's opening prompt has a place in the session to edit or fork from; a prompt taken mid-turn or still being sent offers
  /// no commands. With an earlier version of a prompt on screen, the session resumes only up to that prompt: it and the prompts
  /// before it can be sent again, and only the turns before it can be forked from.
  private func promptCommands(for element: TranscriptElement, prompt: String) -> PromptCommands {
    guard element.id.hasSuffix("/prompt"), canFork, let turn = element.turn else { return PromptCommands() }

    let points = input.transcript.forkPoints(of: turn)
    let resumable = input.transcript.earlierVersionTurn ?? .max
    let edit = canEdit && turn <= resumable ? points.before.map { PromptCommand.edit(turn: turn, messageId: $0, prompt: prompt) } : nil
    let fork = turn < resumable ? points.after.map { PromptCommand.fork(messageId: $0) } : nil
    return PromptCommands(turn: turn, versions: input.transcript.versions(of: turn), steps: canStep, edit: edit, fork: fork)
  }

  private func run(_ command: PromptCommand) {
    switch command {
    case .edit(let turn, let messageId, let prompt):
      onEdit(turn, messageId, prompt)
    case .fork(let messageId):
      onFork(messageId)
    case .version(let turn, let promptId):
      stepped = (turn, promptId)
      onShowVersion(promptId)
    }
  }

  @objc private func runPromptCommand(_ sender: NSMenuItem) {
    if let command = sender.representedObject as? PromptCommand { run(command) }
  }

  /// A prompt's commands as menu items: Edit Prompt, Fork from Here, and the versions on either side of the one shown.
  private func promptItems(for element: TranscriptElement, prompt: String) -> [NSMenuItem] {
    let commands = promptCommands(for: element, prompt: prompt)
    var entries: [(LocalizedStringResource, PromptCommand?)] = [(.transcriptEditPromptMenu, commands.edit), (.transcriptForkFromHere, commands.fork)]

    if let versions = commands.versions, commands.steps {
      let earlier = versions.index > 0 ? versions.ids[versions.index - 1] : nil
      let later = versions.index < versions.ids.count - 1 ? versions.ids[versions.index + 1] : nil
      entries.append((.transcriptPreviousVersion, earlier.map { .version(turn: commands.turn, promptId: $0) }))
      entries.append((.transcriptNextVersion, later.map { .version(turn: commands.turn, promptId: $0) }))
    }

    return entries.compactMap { title, command in
      guard let command else { return nil }

      let item = NSMenuItem(title: String(localized: title), action: #selector(runPromptCommand(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = command
      return item
    }
  }

  /// Shows a prompt's buttons again under the version a step button asked for.
  private func keepPromptActions() {
    guard let stepped, input.transcript.turns.first(where: { $0.id == stepped.turn })?.promptId == stepped.promptId else { return }

    self.stepped = nil
    let id = "\(stepped.turn)/prompt"
    guard let range = text.range(of: id, in: textView.textStorage?.length ?? 0), let element = text.element(at: range.location) else { return }

    reveal(id)
    hoverPrompt(element)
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
    var promptItems: [NSMenuItem] = []
    let element = text.element(at: offset)

    switch element?.kind {
    case .prompt(let text, _, _, let sent, _):
      source = CopySource(title: String(localized: .transcriptCopyPrompt), text: sent ?? text)
      promptItems = element.map { self.promptItems(for: $0, prompt: sent ?? text) } ?? []
    case .notice(_, _, let text, _, _, _) where !text.isEmpty: source = CopySource(title: String(localized: .transcriptCopyPrompt), text: text)
    case .reply(let text): source = CopySource(title: String(localized: .transcriptCopyReply), text: element?.source ?? text)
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
    guard let url = file.flatMap(fileOfLink) else { return items + promptItems }

    return items + [.separator()] + fileActions.menuItems(for: [url], keeping: Self.fileCommands)
  }

  @objc private func showFile(_ sender: NSMenuItem) {
    if let path = sender.representedObject as? String { onOpenFile(path) }
  }

  @objc private func copySource(_ sender: NSMenuItem) {
    if let text = sender.representedObject as? String { copyToPasteboard(text) }
  }

  // MARK: Scrolling

  /// Scrolls an element into view when the pinned bottom does not already show it.
  private func reveal(_ id: String) {
    if let frame = frame(of: id) { scrollView.reveal(frame.minY) }
  }

  /// Puts a turn's first line at the top and lets go of the bottom, for a Viewer item's Show in Conversation.
  func showTurn(_ turn: Int) {
    guard hasTurn(turn) else { return NSSound.beep() }

    guard let frame = text.firstElement(of: turn).flatMap({ frame(of: $0.id) }) else { return NSSound.beep() }

    scrollView.showAtTop(frame.minY)
  }

  func hasTurn(_ turn: Int) -> Bool {
    if let index = input.transcript.turns.firstIndex(where: { $0.id == turn }),
       index < builder.unloadedTurnCount || index >= (lastTurn ?? input.transcript.turns.count) {
      cancelHistoryWork()
      if builder.level != level { builder.level = level }

      let first = setRenderWindow(around: turn)
      update(keepsPosition: false, startingAt: first, replacesDocument: true)
    }

    return text.firstElement(of: turn) != nil
  }

  /// Selects the first match of `query` from the start of `turn` and opens the Find bar with that match as its search string, so the
  /// bar counts and highlights every match and Find Next walks on from there. A query that only matched as separate words opens nothing.
  func find(_ query: String, from turn: Int) {
    search?.cancel()
    textView.cancelDocumentAction()
    search = Task { [weak self] in
      guard let self, await finishBackfill(), !Task.isCancelled else { return }

      search = nil
      selectMatch(query, from: turn)
    }
  }

  private func selectMatch(_ query: String, from turn: Int) {
    let string = textView.string as NSString
    guard let element = text.firstElement(of: turn), let start = text.range(of: element.id, in: string.length)?.location else { return }

    let match = string.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: start, length: string.length - start))
    guard match.location != NSNotFound else { return }

    textView.setSelectedRange(match)

    for action in [NSTextFinder.Action.setSearchString, .showFindInterface] {
      let item = NSMenuItem()
      item.tag = action.rawValue
      textView.performTextFinderAction(item)
    }
  }

  /// Pins the view to the bottom again, for a prompt the user just sent.
  func followBottom() {
    if lastTurn != nil || builder.level != level {
      cancelHistoryWork()
      if builder.level != level { builder.level = level }

      let first = setRenderWindow(around: nil)
      update(keepsPosition: false, startingAt: first, replacesDocument: true)
    }

    scrollView.followBottom()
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

  /// Something asked the text view for its TextKit 1 layout manager. The transcript's bubbles, tints and updates all need TextKit 2.
  @objc private func fellBack() {
    log.error("The transcript is switching to TextKit 1 and will stop updating")
  }

  /// A legacy scroller appearing or disappearing moves the column without resizing the transcript.
  private func documentResized() {
    if textView.bounds.width - textView.textContainerInset.width * 2 != renderer.columnWidth { needsLayout = true }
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

extension TranscriptView: AttachmentSource {
  func taskCard(_ steps: [PlanStep]) -> NSTextAttachment { ViewAttachment { TaskCardView(steps: steps) } }

  func pageCard(_ page: PageCard) -> NSTextAttachment {
    ViewAttachment { [unowned self] in PageCardView(page: page) { [unowned self] in onOpenPage(page.address) } }
  }

  func widgetCard(_ widget: Widget, id: String) -> NSTextAttachment {
    ViewAttachment { [unowned self] in
      WidgetView(widget, onReply: { [unowned self] in onReply($0) }, onLink: { [unowned self] url in
        if !onLink(url) { NSWorkspace.shared.open(url) }
      }, onResize: { [unowned self] in relayout(id) })
    }
  }

  func sendNowCard() -> NSTextAttachment {
    ViewAttachment { [unowned self] in SendNowView(onSend: { [unowned self] in onSendNow() }, onEdit: { [unowned self] in onEditQueued() }) }
  }

  func footer(_ footer: TurnFooter, turn: Int?) -> NSTextAttachment {
    guard let turn else { return NSTextAttachment() }

    return ViewAttachment { [unowned self] in TurnFooterView(footer: footer, turn: turn, isShown: turn == hoveredTurn) }
  }

  func nextStepCard(_ step: NextStep, id: String) -> NSTextAttachment {
    ViewAttachment { [unowned self] in
      NextStepCardView(step: step, canReply: canReply, reply: { [unowned self] in onReply($0) }, close: { [unowned self] in
        builder.toggle(id)
        update(keepsPosition: true)
        onCloseNextStep()
      })
    }
  }

  func permissionCard(requestId: String) -> NSTextAttachment {
    guard let request = requests.first(where: { $0.requestId == requestId }) else { return NSTextAttachment() }

    if RequestKind(request) == .question {
      let state = questionStates[requestId] ?? QuestionFormState()
      questionStates[requestId] = state

      return ViewAttachment { [unowned self] in
        QuestionCardView(questions: request.questions, state: state, leave: { [unowned self] in onLeaveCard() }) { [unowned self] answers in
          onDecision(request, answers.map { .answer($0, to: request) } ?? .deny(message: "The user declined to answer."))
        }
      }
    }

    let prompt = PermissionPrompt(request, projectName: projectName)
    let body = TranscriptRenderer.permissionBody(prompt.body, style: renderer.style)
    let state = cardStates[requestId] ?? PermissionCardState()
    cardStates[requestId] = state

    return ViewAttachment { [unowned self] in
      // A plan is read in full before it is approved, so it gets more room than a command or a diff.
      PermissionCardView(prompt: prompt, body: body, bodyLimit: prompt.isPlan ? 360 : 320, layoutDelegate: layoutDelegate, state: state) { [unowned self] allow in answer(request, allow: allow) }
    }
  }

  func mark(_ running: RunningMark) -> NSTextAttachment {
    let mark = running.mark
    let size = mark.image?.size ?? .zero
    return ViewAttachment(size: NSSize(width: max(ceil(size.width), 18), height: max(ceil(size.height), 14))) { MarkView(mark) }
  }

  func clock(since: Date, chevron: Bool?) -> NSTextAttachment { ViewAttachment(size: ClockView.size) { ClockView(since: since, chevron: chevron) } }

  func thumbnail(_ thumbnail: Thumbnail, size: NSSize) -> NSTextAttachment {
    ViewAttachment(size: size) { [unowned self] in
      ThumbnailView(thumbnail, size: size) { [unowned self] in
        // Every image the main thread's tool calls returned, in order, so Quick Look's arrow keys step through them. Ids match the rows'.
        let images = input.transcript.turns.flatMap(\.toolCallIds).flatMap { callId in thumbnails(input.transcript.toolCall(callId)?.result ?? [], id: callId) }
        let shown = images.contains(thumbnail) ? images : [thumbnail]
        textView.quickLook(shown.map { ImagePreview($0) }, at: shown.firstIndex(of: thumbnail) ?? 0)
      }
    }
  }

  func promptImage(_ images: [Thumbnail], at index: Int) -> NSTextAttachment {
    let size = TranscriptStyle.promptImageSize(images[index])
    return ViewAttachment(size: size) { [unowned self] in ThumbnailView(images[index], size: size) { [unowned self] in textView.quickLook(images.map { ImagePreview($0) }, at: index) } }
  }

  func promptFile(_ url: URL) -> NSTextAttachment {
    ViewAttachment(size: NSSize(width: TranscriptStyle.promptFileSide, height: TranscriptStyle.promptFileSide)) { AttachmentTile(url: url, imageData: nil, side: TranscriptStyle.promptFileSide) }
  }

  func picture(_ image: SentFile, columnWidth: CGFloat) -> NSTextAttachment {
    let size = SentImageView.size(of: image, columnWidth: columnWidth)
    return ViewAttachment(size: size) { [unowned self] in SentImageView(image, size: size) { [unowned self] in textView.quickLook([URL(filePath: $0) as NSURL], at: 0) } }
  }

  func sentFileCard(_ file: SentFile) -> NSTextAttachment {
    ViewAttachment(size: SentFileView.size) { [unowned self] in SentFileView(file) { [unowned self] in fileActions.menuItems(for: [$0], keeping: Self.fileCommands) } }
  }
}
