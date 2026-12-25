import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusRenderer
import TheseusUI

/// The conversation as one read-only text view, so selection and Find span all of it.
/// The text is a list of elements; an update replaces only the ranges of the elements that changed.
package final class TranscriptView: NSView {
  package let textView = TranscriptTextView(usingTextLayoutManager: true)
  /// The cards and other views in the text, with the unanswered requests whose cards they are.
  package private(set) lazy var cards = TranscriptAttachments(textView: textView, style: renderer.style, fileItems: { [unowned self] in fileItems?($0) ?? [] }, hover: hover, toggle: { [unowned self] in toggle($0) }, relayout: { [unowned self] in relayout($0) }, openLink: { [unowned self] in onLink($0) }, transcript: { [unowned self] in input.transcript })
  /// A click on a link. Returns false to let the text view open it as usual.
  package var onLink: (Any) -> Bool = { _ in false }
  /// Opens a file row in the Viewer, with the file's path as the call gave it.
  package var onOpenFile: (String) -> Void = { _ in }
  /// The file a link or a file row's path points at, nil for a web link.
  package var fileOfLink: (Any) -> URL? = { _ in nil }
  /// The commands on the files the transcript names, in the menus of its file links, file rows and sent files.
  package var fileItems: ((URL) -> [NSMenuItem])?
  /// A prompt's Fork from Here: fork the conversation after the message with this uuid.
  var onFork: (_ messageId: String) -> Void = { _ in }
  /// A prompt's Edit: the turn it opened, the uuid of the last message before it, where the conversation resumes, and its text.
  var onEdit: (_ turn: Int, _ messageId: String, _ prompt: String) -> Void = { _, _, _ in }
  /// A step to another version of a prompt, by that version's uuid.
  var onShowVersion: (String) -> Void = { _ in }
  /// Shows the subagent the Agent call with this id started.
  var onOpenAgent: (String) -> Void = { _ in }
  /// A subagent's prompts have no place in a session to fork from.
  package var canFork = true
  /// The starred prompts a prompt's star and menu item toggle; nil where prompts offer no star, as in a subagent's conversation.
  var favorites: FavoritePrompts?
  /// Off while another process has the session open, since a prompt sent again restarts the session's process.
  package var canEdit = true
  /// Off while the session is busy, since another version shows only once the session's process is closed.
  package var canStep = true {
    didSet { cards.canStep = canStep }
  }
  /// The version the versions menu or a menu item asked for, which is kept in view once it shows.
  private var stepped: (turn: Int, promptId: String)?

  /// Space kept clear under the last line, for the prompt field floating over the bottom edge.
  var bottomInset = 0.0 {
    didSet {
      guard bottomInset != oldValue else { return }

      scrollView.setInsets(bottom: bottomInset)
    }
  }

  var level = TranscriptLevel.normal {
    didSet {
      guard level != oldValue else { return }

      cancelHistoryWork()
      guard suspendedScroll == nil, !text.isEmpty, level != pager.builder.level else { return }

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

  /// What of each turn shows. A change keeps the turn at the top of the view there, and each lens keeps the rows opened in it.
  package var lens = TranscriptLens.transcript {
    didSet {
      guard lens != oldValue else { return }

      applyLens(from: oldValue)
    }
  }

  /// The builders of the lenses switched away from, which hold the rows opened in each.
  private var shelved: [TranscriptLens: TranscriptBuilder] = [:]
  /// The lens changed while the document was released, so the next show places the window of turns again.
  private var isWindowStale = false
  /// What a lens says while it has nothing to show.
  private let emptyNote = NSTextField(labelWithString: "")

  private lazy var scrollView = TranscriptScrollView(textView: textView)
  private let layoutDelegate = TranscriptLayoutDelegate()
  private let pager = TranscriptPager()
  private var renderer = TranscriptRenderer()
  private var input = TranscriptInput()
  private var text = TranscriptText()
  private var fontSize = TranscriptSettings.shared.size
  private var imageSize = TranscriptSettings.shared.imageSize
  private lazy var hover = TranscriptHoverAccessories(textView: textView, frame: { [unowned self] in frame(of: $0) }, footer: { [unowned self] in footerPlace(of: $0) }) { [unowned self] element, prompt in
    let commands = promptCommands(for: element, prompt: prompt)
    // A prompt of attachments alone has no text to star.
    return PromptActionsView(elementId: element.id, text: prompt, favorites: prompt.allSatisfy(\.isWhitespace) ? nil : favorites, onEdit: commands.edit.map { command in { [unowned self] in run(command) } }, onFork: commands.fork.map { command in { [unowned self] in run(command) } })
  }
  private var suspendedScroll: SavedScroll?
  private var backfill: Task<Void, Never>?
  private var modeChange: Task<Void, Never>?
  private var search: Task<Void, Never>?

  /// A conversation's open rows and the reader's place among them.
  package struct Place {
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
  package var isLoading = false {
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

  package init() {
    super.init(frame: .zero)
    renderer.attachments = cards
    cards.onShowVersion = { [unowned self] turn, promptId in run(.version(turn: turn, promptId: promptId)) }
    textView.needsMoreHistory = { [weak self] in
      guard let self else { return false }

      return pager.hasMore || pager.builder.level != level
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

      toggle(id)
    }
    textView.contextItems = { [unowned self] offset in contextItems(at: offset) }
    textView.linkItems = { [unowned self] link in fileOfLink(link).flatMap { fileItems?($0) } ?? [] }
    textView.fileOfLink = { [unowned self] link in fileOfLink(link) }
    textView.onHover = { [unowned self] offset in hover.update(over: offset.flatMap { text.element(at: $0) }) }

    keepCurrent(self) { $0.restyle(TranscriptSettings.shared.size, imageSize: TranscriptSettings.shared.imageSize) }

    scrollView.onDocumentResize = { [weak self] in self?.documentResized() }
    scrollView.onApproachEdge = { [weak self] in self?.scheduleBackfill() }
    scrollView.onJumpToBottom = { [weak self] in self?.followBottom() }
    pager.onLaterTurns = { [unowned self] in scrollView.hasLaterTurns = $0 }
    addSubview(scrollView)

    spinner.style = .spinning
    spinner.isDisplayedWhenStopped = false
    spinner.isHidden = true
    spinner.translatesAutoresizingMaskIntoConstraints = false
    addSubview(spinner)
    // Tied to the safe area, the spinner centers below the toolbar and a change to the safe area runs `layout()`, which sets the top inset.
    NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)])

    emptyNote.textColor = .secondaryLabelColor
    emptyNote.isHidden = true
    emptyNote.translatesAutoresizingMaskIntoConstraints = false
    addSubview(emptyNote)
    NSLayoutConstraint.activate([emptyNote.centerXAnchor.constraint(equalTo: centerXAnchor), emptyNote.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)])

    NotificationCenter.default.addObserver(self, selector: #selector(fellBack), name: NSTextView.willSwitchToNSLayoutManagerNotification, object: textView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TranscriptView is built in code") }

  /// The text sits in a centered column at most `TranscriptStyle.columnWidth` wide, at least `TranscriptStyle.columnMargin` from the edges of what a legacy scroller leaves.
  /// The view runs under the toolbar; its first item starts `topGap` below it, while the scroller still reaches it. The scroll view
  /// puts its find bar at the top inset, so the gap goes while the bar shows and the bar sits against the toolbar.
  package override func layout() {
    super.layout()
    let gap = scrollView.isFindBarVisible ? 0 : Self.topGap
    let top = safeAreaInsets.top + gap

    if scrollView.contentInsets.top != top { scrollView.setInsets(top: top, scrollerTop: -gap) }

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

  package override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    fitColumn()
  }

  /// Shows the conversation as it is now. `requests` are the unanswered permission prompts, oldest first.
  package func show(_ input: TranscriptInput, requests: [PermissionRequest], projectName: String) {
    let known = Set(cards.requests.map(\.requestId))
    let arrived = requests.first { !known.contains($0.requestId) }
    let firstShow = self.input.transcript.turns.isEmpty && text.isEmpty

    self.input = input
    cards.show(requests, projectName: projectName)
    var firstTurn = suspendedScroll?.firstTurn ?? pager.builder.unloadedTurnCount

    let startsAtEnd: Bool

    switch suspendedScroll?.position {
    case nil: startsAtEnd = firstShow
    case .end?: startsAtEnd = suspendedScroll?.selection.allSatisfy { $0.rangeValue == NSRange(location: 0, length: 0) } == true
    case .line?: startsAtEnd = false
    }

    if startsAtEnd { firstTurn = moveWindow(around: nil) }

    let modeChanged = pager.builder.level != level || isWindowStale
    isWindowStale = false

    if firstShow || suspendedScroll != nil {
      if modeChanged {
        pager.setLevel(level)
        firstTurn = moveWindow(around: suspendedScroll?.anchor?.turn)
      } else {
        pager.reopen(endingBefore: startsAtEnd ? nil : suspendedScroll?.lastTurn)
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

    if let arrived, scrollView.isPinned { reveal(TranscriptAttachments.elementId(ofRequest: arrived.requestId)) }

    revealSteppedVersion()
    // The update above ran while the place was still suspended, which holds off backfill.
    scheduleBackfill()
  }

  package func showStreaming(_ blocks: [StreamingMessage.Block]) {
    guard blocks != input.streaming else { return }

    input.streaming = blocks
    update(keepsPosition: false, streamingOnly: true)
  }

  /// Releases the rendered document while keeping the reader's place and open rows.
  func suspend() {
    cancelHistoryWork()
    guard suspendedScroll == nil, let content = textView.textContentStorage, let storage = content.textStorage else { return }

    let position = scrollView.position
    let anchor = readingAnchor(at: position)
    let window = pager.suspend()
    suspendedScroll = SavedScroll(position: position, selection: textView.selectedRanges, firstTurn: window.firstTurn, lastTurn: window.lastTurn, anchor: anchor)
    input = TranscriptInput()
    text = TranscriptText()
    hover.updatePromptActions(for: nil)
    content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
    hover.updateCodeButtons()
    hover.updateFooter()
    emptyNote.isHidden = true
  }

  /// Releases the document and hands back its conversation's open rows and the reader's place, for a transcript that lists one
  /// conversation after another.
  package func takePlace() -> Place {
    suspend()
    return Place(builder: pager.builder, scroll: suspendedScroll)
  }

  /// Turns to another conversation after `takePlace`. One listed before comes back with its open rows where the reader left it;
  /// a new one starts with its rows as they open by default, at its end.
  package func resume(_ place: Place?) {
    pager.resume(place?.builder ?? TranscriptBuilder(lens: lens))
    shelved = [:]
    suspendedScroll = place?.scroll ?? SavedScroll(position: .end, selection: [], firstTurn: 0)
  }

  /// Builds every turn again, so rows that name files catch up with files since deleted.
  package func rebuild() {
    let firstTurn = pager.builder.unloadedTurnCount
    pager.discardCache()
    keepingPlace { update(keepsPosition: false, startingAt: firstTurn) }
  }

  private func scheduleBackfill() {
    guard backfill == nil, modeChange == nil, suspendedScroll == nil, pager.hasMore else { return }

    // Scroll notifications can arrive during TextKit layout. Edit the storage after the notification returns, and after a caller
    // that replaced the document has put the reader's place back, so the edges are read where the reader will be.
    backfill = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }

      backfill = nil
      let earlier = pager.builder.unloadedTurnCount
      let later = pager.lastTurn

      if scrollView.isNearTop, pager.hasEarlier { prependHistory() }
      if scrollView.isNearBottom, pager.hasLater { loadLater() }

      // Turns shorter than the view leave it at the edge, where no scroll can move it to ask for the next batch.
      if pager.builder.unloadedTurnCount != earlier || pager.lastTurn != later { scheduleBackfill() }
    }
  }

  private func applyLevel() {
    guard pager.builder.level != level, suspendedScroll == nil else { return }

    let position = scrollView.position
    let anchor = readingAnchor(at: position)
    pager.setLevel(level)
    let first = moveWindow(around: anchor?.turn)
    update(keepsPosition: false, startingAt: first, replacesDocument: true)
    restore(position, anchor: anchor)
  }

  /// Turns to the builder and look of the lens just set. On screen, the document is built again with the turn at the top of the view
  /// kept there, or the nearest later turn the lens shows anything of, or the end when there is none.
  private func applyLens(from old: TranscriptLens) {
    cancelHistoryWork()
    let isOnScreen = suspendedScroll == nil && !(text.isEmpty && input.transcript.turns.isEmpty)
    let position = scrollView.position
    let anchor = isOnScreen ? readingAnchor(at: position) : nil
    shelved[old] = pager.swap(to: shelved.removeValue(forKey: lens) ?? TranscriptBuilder(lens: lens))
    renderer.style = lens == .transcript ? .conversation : .lens
    cards.style = renderer.style
    emptyNote.stringValue = lens.emptyNote ?? ""

    guard isOnScreen else {
      isWindowStale = suspendedScroll != nil
      return
    }

    pager.setLevel(level)
    let first = moveWindow(around: anchor?.turn)
    update(keepsPosition: false, startingAt: first, replacesDocument: true)

    if let anchor, elementOffset(anchor) == nil {
      scrollView.restorePosition(.end)
    } else {
      restore(position, anchor: anchor)
    }
  }

  /// Puts the window of turns around `turn`, or over the latest ones when nil, and returns its first turn. A lens builds every turn,
  /// since most turns add nothing to it.
  private func moveWindow(around turn: Int?) -> Int {
    guard lens == .transcript else {
      pager.reopen(endingBefore: nil)
      return 0
    }

    return pager.moveWindow(around: turn, in: input.transcript)
  }

  private func loadLater() {
    guard let end = pager.extendLater(in: input.transcript) else { return }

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

    while pager.hasMore {
      do {
        try await Task.sleep(for: .milliseconds(1))
      } catch {
        return false
      }

      guard !Task.isCancelled, suspendedScroll == nil else { return false }

      if pager.hasLater {
        loadLater()
      } else {
        let first = pager.builder.unloadedTurnCount
        prependHistory()
        if pager.builder.unloadedTurnCount == first { return false }
      }
    }

    return !Task.isCancelled
  }

  /// Adds the turns just before the rendered ones to the top of the text.
  private func prependHistory() {
    guard let content = textView.textContentStorage, let storage = content.textStorage else { return }

    let earlier = pager.earlierElements(for: input)

    keepingPlace {
      let selected = textView.selectedRanges
      var inserted = 0
      content.performEditingTransaction {
        inserted = text.prepend(earlier, in: storage) { renderer.attributedString(for: $0) }
      }

      if inserted > 0 {
        textView.selectedRanges = selected.map { NSValue(range: NSRange(location: $0.rangeValue.location + inserted, length: $0.rangeValue.length)) }
      }

      if !input.pending.isEmpty || earlier.isEmpty && pager.builder.unloadedTurnCount == 0 {
        update(keepsPosition: false, startingAt: pager.builder.unloadedTurnCount)
      } else if inserted > 0 {
        layoutSubtreeIfNeeded()
        scrollView.contentChanged(wasEmpty: false)
        hover.updatePromptActions(for: nil)
        hover.updateCodeButtons()
        hover.updateFooter()
      }
    }
  }

  // MARK: Text

  /// Rebuilds the elements and replaces the text of those that changed. Text above a change is not touched, so a selection there stays.
  /// `keepsPosition` is for a change the user made by clicking, which should not move what is under the pointer.
  private func update(keepsPosition: Bool, streamingOnly: Bool = false, startingAt: Int? = nil, replacesDocument: Bool = false, extendingThrough end: Int? = nil) {
    guard let content = textView.textContentStorage, let storage = content.textStorage else { return assertionFailure("The transcript fell back to TextKit 1") }

    if keepsPosition { scrollView.beginPreservingPosition() }

    let (start, elements) = pager.elements(for: input, streamingOnly: streamingOnly, startingAt: startingAt, extendingThrough: end)
    let wasEmpty = replacesDocument || storage.length == 0
    var written: [NSRange] = []

    content.performEditingTransaction {
      if replacesDocument {
        storage.setAttributedString(NSAttributedString())
        text = TranscriptText()
      }

      written = text.update(to: elements, from: start, in: storage) { renderer.attributedString(for: $0) }
    }

    // A document released, or not shown yet, has no turns to have nothing of.
    emptyNote.isHidden = lens == .transcript || !text.isEmpty || input.transcript.turns.isEmpty

    // A lens with nothing to show writes nothing, and still takes the place of the document before it.
    if written.isEmpty, !keepsPosition, !replacesDocument { return }

    layoutSubtreeIfNeeded()
    // The prompt can move or go; the next pointer move puts the buttons back.
    hover.updatePromptActions(for: nil)

    if keepsPosition {
      scrollView.endPreservingPosition()
    } else {
      scrollView.contentChanged(wasEmpty: wasEmpty)
    }

    // A code block's buttons stay through a streaming reply, moved to where the block now is.
    hover.updateCodeButtons()
    hover.updateFooter()

    // Text that got shorter, or a window moved to other turns, can leave an edge of the loaded turns in view, where no scroll can
    // move to ask for more. The clip moves made here are placements, which the scroll view does not report.
    if !streamingOnly { scheduleBackfill() }
  }

  /// Opens or closes an element the reader clicked.
  private func toggle(_ id: String) {
    pager.toggle(id)
    update(keepsPosition: true)
  }

  /// Renders every element again at the sizes View > Font Size and, in a lens, View > Image Size set.
  private func restyle(_ fontSize: Double, imageSize: Int) {
    let changed = fontSize != self.fontSize || (renderer.style.followsImageSize && imageSize != self.imageSize)
    self.fontSize = fontSize
    self.imageSize = imageSize
    guard changed, let content = textView.textContentStorage, let storage = content.textStorage else { return }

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

    return anchor.turn.flatMap { text.firstElement(from: $0) }.flatMap { text.range(of: $0.id, in: length)?.location }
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

    hover.updateCodeButtons()
    hover.updateFooter()
    scheduleBackfill()
  }

  /// Lays an element out again after a card in it changed its height.
  private func relayout(_ id: String) {
    guard let layout = textView.textLayoutManager, let content = textView.textContentStorage, let range = text.range(of: id, in: textView.textStorage?.length ?? 0) else { return }
    guard let start = content.location(content.documentRange.location, offsetBy: range.location), let end = content.location(start, offsetBy: range.length), let textRange = NSTextRange(location: start, end: end) else { return }

    layout.invalidateLayout(for: textRange)
    layout.ensureLayout(for: textRange)
    textView.needsLayout = true
    textView.needsDisplay = true
    scrollView.contentChanged(wasEmpty: false)
    scheduleBackfill()
  }

  // MARK: Prompt commands

  /// What a prompt's buttons and menu items do beyond Copy.
  private enum PromptCommand {
    case edit(turn: Int, messageId: String, prompt: String)
    case fork(messageId: String)
    case version(turn: Int, promptId: String)
    case favorite(prompt: String)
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
    case .favorite(let prompt):
      do {
        try favorites?.toggle(prompt)
      } catch {
        showError(error, as: String(localized: .favoritesChangeFailed), on: window)
      }
    }
  }

  @objc private func runPromptCommand(_ sender: NSMenuItem) {
    if let command = sender.representedObject as? PromptCommand { run(command) }
  }

  /// A prompt's commands as menu items: Edit Prompt, Fork from Here, Add to or Remove from Favorites, and the versions on either side
  /// of the one shown.
  private func promptItems(for element: TranscriptElement, prompt: String) -> [NSMenuItem] {
    let commands = promptCommands(for: element, prompt: prompt)
    var entries: [(LocalizedStringResource, PromptCommand?)] = [(.transcriptEditPromptMenu, commands.edit), (.transcriptForkFromHere, commands.fork)]

    if let favorites, !prompt.allSatisfy(\.isWhitespace) { entries.append((favorites.contains(prompt) ? .favoritesRemove : .favoritesAdd, .favorite(prompt: prompt))) }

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

  /// Keeps the versions menu in view once the version it asked for shows.
  private func revealSteppedVersion() {
    guard let stepped, input.transcript.turns.first(where: { $0.id == stepped.turn })?.promptId == stepped.promptId else { return }

    self.stepped = nil
    reveal("\(stepped.turn)/versions")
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
    guard let url = file.flatMap(fileOfLink), let fileItems else { return items + promptItems }

    return items + [.separator()] + fileItems(url)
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
  package func showTurn(_ turn: Int) {
    guard hasTurn(turn) else { return NSSound.beep() }

    guard let frame = text.firstElement(of: turn).flatMap({ frame(of: $0.id) }) else { return NSSound.beep() }

    scrollView.showAtTop(frame.minY)
  }

  package func hasTurn(_ turn: Int) -> Bool {
    if pager.leavesOut(turn, in: input.transcript) {
      cancelHistoryWork()
      pager.setLevel(level)
      let first = moveWindow(around: turn)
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
    if pager.hasLater || pager.builder.level != level {
      cancelHistoryWork()
      pager.setLevel(level)
      let first = moveWindow(around: nil)
      update(keepsPosition: false, startingAt: first, replacesDocument: true)
    }

    scrollView.followBottom()
  }

  /// A turn's footer, and where it goes: at the column's left edge, centered in the gap between the turn's last line and the text after it.
  private func footerPlace(of turn: Int) -> (footer: TurnFooter, origin: NSPoint)? {
    guard let found = text.footer(of: turn), let above = frame(of: found.above) else { return nil }

    let below = found.below.flatMap { frame(of: $0) }?.minY ?? above.maxY + 18
    return (found.footer, NSPoint(x: textView.textContainerOrigin.x, y: ((above.maxY + below - 18) / 2).rounded()))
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
  package func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    guard let url = link as? URL, url.scheme == toggleScheme else { return onLink(link) }

    toggle(String(url.absoluteString.dropFirst(toggleScheme.count + 1)))
    return true
  }
}
