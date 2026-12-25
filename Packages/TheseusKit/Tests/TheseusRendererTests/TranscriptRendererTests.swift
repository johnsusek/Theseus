import AppKit
import ClaudeWorkspace
import Testing
import TheseusCore
@testable import TheseusRenderer


@MainActor
struct TranscriptRendererTests {
  let renderer = TranscriptRenderer(columnWidth: 720)

  func paragraphStyle(_ text: NSAttributedString, at location: Int = 0) -> NSParagraphStyle? { text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle }

  @Test func elementsEndWithANewlineAndAnEmptyOneRendersNothing() {
    #expect(renderer.attributedString(for: TranscriptElement(id: "a", kind: .reply("Hello"))).string == "Hello\n")
    #expect(renderer.attributedString(for: TranscriptElement(id: "b", kind: .reply("```"))).length == 0)
  }

  @Test func blankFindingsAndEmptyQuestionsRender() {
    let finding = ReviewFinding(id: "r/0", file: "a.swift", title: "Blank", detail: "\n\n", isExpanded: true)
    #expect(renderer.attributedString(for: TranscriptElement(id: "r", kind: .review(ReviewCard(heading: "1 finding", findings: [finding])))).length > 0)
    _ = renderer.attributedString(for: TranscriptElement(id: "q", kind: .question([])))
  }

  @Test func promptIsABubbleThatHugsTheRightEdge() {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt("Short\n\nprompt", images: []), spacing: 22))
    let decorations = [0, 6, 7].map { (text.attribute(.decoration, at: $0, effectiveRange: nil) as? DecorationValue)?.decoration }
    let width = text.attribute(.bubbleWidth, at: 0, effectiveRange: nil) as? CGFloat ?? 0
    let style = paragraphStyle(text)

    #expect(text.string == "Short\n\nprompt\n")
    #expect(decorations.map { $0?.fill } == [.bubble, .bubble, .bubble])
    #expect(decorations.map { $0?.roundsTop } == [true, false, false])
    #expect(decorations.map { $0?.roundsBottom } == [false, false, true])
    #expect(width > 30 && width < 80)
    #expect(style?.headIndent == TranscriptStyle.bubbleIndent(textWidth: width, columnWidth: 720))
    #expect((style?.headIndent ?? 0) > 600)
    #expect(style?.paragraphSpacingBefore == CGFloat(30))
  }

  @Test func aBubblesTabsStopFromItsOwnEdge() {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt("List\n\t1.\tFirst", images: [])))
    let style = text.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as? NSParagraphStyle

    #expect(style?.tabStops.first?.location == (style?.headIndent ?? 0) + 28)
    #expect(style?.defaultTabInterval == 28)
  }

  @Test func aPromptsSessionMentionsAreChipsThatLink() {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt("Compare @[Fix footer] with `@[Not one]`", images: [])))
    let start = (text.string as NSString).range(of: "Fix footer").location

    #expect(!text.string.contains("@[Fix footer]"))
    #expect(text.attribute(.link, at: start, effectiveRange: nil) as? URL == URL(string: "theseus-session:Fix%20footer"))
    #expect(text.attribute(.inlineCode, at: start, effectiveRange: nil) != nil)
    #expect(text.string.contains("@[Not one]"))
  }

  @Test func aPromptsWebAddressesAreLinks() {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt("See https://github.com/bitomule/koubou and `https://example.com`", images: [])))
    let start = (text.string as NSString).range(of: "https").location
    var range = NSRange()

    #expect(text.attribute(.link, at: start, effectiveRange: &range) as? URL == URL(string: "https://github.com/bitomule/koubou"))
    #expect(range.length == "https://github.com/bitomule/koubou".count)
    #expect(text.attribute(.link, at: 0, effectiveRange: nil) == nil)
    #expect(text.attribute(.link, at: (text.string as NSString).range(of: "example").location, effectiveRange: nil) == nil)
  }

  @Test func aThumbnailIdReusedWithOtherBytesDecodesItsOwnImage() throws {
    func png(width: Int) throws -> Data {
      let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      return try #require(rep.representation(using: .png, properties: [:]))
    }

    #expect(Thumbnail(id: "3/prompt/0", data: try png(width: 20)).image?.width == 20)
    #expect(Thumbnail(id: "3/prompt/0", data: try png(width: 40)).image?.width == 40)
  }

  @Test func promptImagesSitAboveTheBubbleAtTheRightEdge() {
    let image = Thumbnail(id: "p/0", data: Data())
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt("Which?", images: [image, image]), spacing: 22))
    let alone = renderer.attributedString(for: TranscriptElement(id: "q", kind: .prompt("", images: [image])))
    let images = paragraphStyle(text)?.headIndent ?? 0

    #expect(text.string == "\u{FFFC} \u{FFFC}\nWhich?\n")
    #expect(images > 500 && images + 2 * TranscriptStyle.promptImageSize(image).width < 720)
    #expect(text.attribute(.decoration, at: 0, effectiveRange: nil) == nil)
    #expect((text.attribute(.decoration, at: 4, effectiveRange: nil) as? DecorationValue)?.decoration.fill == .bubble)
    #expect(alone.string == "\u{FFFC}\n")
  }

  @Test func promptFilesFollowItsImagesAboveTheBubble() {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt("Look", images: [Thumbnail(id: "p/0", data: Data())], files: [URL(filePath: "/tmp")]), spacing: 22))
    let indent = paragraphStyle(text)?.headIndent ?? 0

    #expect(text.string == "\u{FFFC} \u{FFFC}\nLook\n")
    #expect(indent > 500 && indent + 64 + 56 < 720)
    #expect(renderer.attributedString(for: TranscriptElement(id: "q", kind: .prompt("", images: [], files: [URL(filePath: "/tmp")]))).string == "\u{FFFC}\n")
  }

  @Test func longPromptStartsAfterTheLead() {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt(String(repeating: "word ", count: 80), images: [])))

    #expect(paragraphStyle(text)?.headIndent == CGFloat(Decoration.bubbleLead + Decoration.bubbleInset))
    #expect(paragraphStyle(text)?.tailIndent == CGFloat(-Decoration.bubbleInset))
  }

  @Test func aLongPromptFoldsAfterItsFirstLines() {
    let prompt = (1...5000).map { "Line \($0)" }.joined(separator: "\n")
    let folded = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt(prompt, images: []))).string
    let expanded = renderer.attributedString(for: TranscriptElement(id: "p", kind: .prompt(prompt, images: [], isExpanded: true))).string

    #expect(folded == (1...9).map { "Line \($0)\n" }.joined() + "Show more\n")
    #expect(expanded.hasPrefix(prompt + "\n"))
    #expect(expanded.hasSuffix("Show less\n"))
  }

  @Test func shellRunsHoldOnlyTheirCommandAndOutput() {
    let text = renderer.attributedString(for: TranscriptElement(id: "s", kind: .shell(command: "ls", output: "a.txt\nb.txt")))
    let output = (text.string as NSString).range(of: "a.txt").location
    let decoration = (text.attribute(.decoration, at: output, effectiveRange: nil) as? DecorationValue)?.decoration

    #expect(text.string == "ls\na.txt\nb.txt\n")
    #expect((text.attribute(.codeBlock, at: 0, effectiveRange: nil) as? CodeBlockValue)?.code == "ls")
    // The output draws its terminal symbol where a block's buttons go, and offers none.
    #expect(decoration?.symbol == "apple.terminal")
    #expect(text.attribute(.codeBlock, at: output, effectiveRange: nil) == nil)
  }

  @Test func toolRowTogglesAndTintsItsLineCounts() {
    let row = ToolRow(id: "t1", verb: "Edited", target: "A.swift", added: 12, removed: 3, isExpanded: false, tooltip: "/tmp/A.swift")
    let text = renderer.attributedString(for: TranscriptElement(id: "t1", kind: .tool(row)))
    let string = text.string as NSString

    #expect(text.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "@ Edited A.swift  +12 -3  @\n")
    #expect(text.attribute(.toggle, at: 0, effectiveRange: nil) as? String == "t1")
    #expect(text.attribute(.toggle, at: text.length - 1, effectiveRange: nil) as? String == "t1")
    #expect(text.attribute(.toolTip, at: 0, effectiveRange: nil) as? String == "/tmp/A.swift")
    #expect(text.attribute(.foregroundColor, at: string.range(of: "+12").location, effectiveRange: nil) as? NSColor == .systemGreen)
    #expect(text.attribute(.foregroundColor, at: string.range(of: "-3").location, effectiveRange: nil) as? NSColor == .systemRed)
  }

  @Test func runningRowsCarryAMarkAndFailedRowsSaySo() {
    var marks: [RunningMark] = []
    let source = StubAttachments()
    source.onMark = { marks.append($0) }
    var renderer = TranscriptRenderer()
    renderer.attachments = source

    let running = renderer.attributedString(for: TranscriptElement(id: "t1", kind: .tool(ToolRow(id: "t1", verb: "Running", target: "swift test", state: .running))))
    let waiting = renderer.attributedString(for: TranscriptElement(id: "t2", kind: .tool(ToolRow(id: "t2", verb: "Editing", target: "A.swift", state: .waiting))))
    let failed = renderer.attributedString(for: TranscriptElement(id: "t3", kind: .tool(ToolRow(id: "t3", verb: "Build the app", target: "", state: .failed))))
    let denied = renderer.attributedString(for: TranscriptElement(id: "t5", kind: .tool(ToolRow(id: "t5", verb: "Could not run", target: "rm", note: "Denied", state: .notDone))))
    let stopped = renderer.attributedString(for: TranscriptElement(id: "t4", kind: .tool(ToolRow(id: "t4", verb: "Running", target: "sleep 600", state: .stopped))))
    _ = renderer.attributedString(for: TranscriptElement(id: "t7", kind: .tool(ToolRow(id: "t7", verb: "Scanning", target: "", state: .running, agent: "t7"))))
    _ = renderer.attributedString(for: TranscriptElement(id: "working", kind: .status("1 subagent working")))

    let done = renderer.attributedString(for: TranscriptElement(id: "t6", kind: .tool(ToolRow(id: "t6", verb: "List the project folder", target: ""))))
    let check = done.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment

    #expect(marks == [.tool, .tool, .agent, .agentsTurn])
    // A finished row reads as written, after a checkmark.
    #expect(done.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "@ List the project folder  @\n")
    #expect(check === (TranscriptStyle.symbol("checkmark", pointSize: 11, weight: .medium).attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment))
    #expect(running.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "@ Running swift test  @\n")
    #expect(waiting.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "@ Editing A.swift  Needs Approval  @\n")
    #expect(failed.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "Build the app  Failed  @\n")
    #expect(failed.attribute(.foregroundColor, at: failed.string.count - 5, effectiveRange: nil) as? NSColor == .systemRed)
    #expect(denied.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "Could not run rm  Denied  @\n")
    #expect(stopped.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "Running sleep 600  Stopped  @\n")
  }

  @Test func liveGroupsShowTheActivityAndTimerAndRowsShowThumbnails() {
    var clocks: [Bool?] = []
    let source = StubAttachments()
    source.onClock = { clocks.append($0) }
    var renderer = TranscriptRenderer()
    renderer.columnWidth = 600
    renderer.attachments = source

    let live = renderer.attributedString(for: TranscriptElement(id: "g", kind: .group(GroupRow(id: "g", summary: "Ran 2 commands", added: 3, activity: Activity(text: "Building the app", since: .now)))))
    let row = renderer.attributedString(for: TranscriptElement(id: "t1", kind: .tool(ToolRow(id: "t1", verb: "Read", target: "a.png", thumbnails: [Thumbnail(id: "t1/0", data: Data())]))))

    #expect(clocks == [false])
    #expect(live.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "@ Building the app  @\n")
    #expect(row.string.replacingOccurrences(of: "\u{FFFC}", with: "@") == "@ Read a.png  @\t@\n")
    #expect((row.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.tabStops.map(\.location) == [566])
    #expect(row.attribute(.fitsColumn, at: 0, effectiveRange: nil) as? Bool == true)
  }

  @Test func boxedRowsAndDetailCarryTheBorder() {
    let row = TranscriptElement(id: "t1", kind: .tool(ToolRow(id: "t1", verb: "Ran", target: "ls")), spacing: 8, box: BoxSlot(isFirst: true))
    let detail = TranscriptElement(id: "t1/detail", kind: .detail([.command("$ ls"), .diff([" keep", "-old", "+new"])]), spacing: 0, box: BoxSlot(isLast: true))
    let rowText = renderer.attributedString(for: row)
    let plainText = renderer.attributedString(for: TranscriptElement(id: "t1", kind: .tool(ToolRow(id: "t1", verb: "Ran", target: "ls")), spacing: 8))
    let detailText = renderer.attributedString(for: detail)
    let boxed = (paragraphStyle(rowText)?.paragraphSpacingBefore ?? 0, paragraphStyle(rowText)?.paragraphSpacing ?? 0)
    let plain = (paragraphStyle(plainText)?.paragraphSpacingBefore ?? 0, paragraphStyle(plainText)?.paragraphSpacing ?? 0)
    let boxes = [0, 5, 10, 14].map { (detailText.attribute(.decoration, at: $0, effectiveRange: nil) as? DecorationValue)?.decoration.box }

    #expect((rowText.attribute(.decoration, at: 0, effectiveRange: nil) as? DecorationValue)?.decoration.box == Decoration.Box(isFirst: true, isLast: false, topGap: 8, hasDivider: false))
    #expect(paragraphStyle(rowText)?.headIndent == CGFloat(Decoration.boxInset))
    // The border adds its padding above and below the row, moved down a little to center the capitals between the dividers.
    #expect(abs(boxed.0 + boxed.1 - plain.0 - plain.1 - 2 * Decoration.boxPadding) < 0.001)
    #expect(boxed.0 < plain.0 + Decoration.boxPadding)
    #expect(detailText.string == "$ ls\nkeep\nold\nnew\n")
    #expect(boxes.map { $0?.isLast } == [false, false, false, true])
    #expect([0, 5, 10, 14].map { (detailText.attribute(.decoration, at: $0, effectiveRange: nil) as? DecorationValue)?.decoration.fill } == [.code, nil, .removed, .added])
    #expect(paragraphStyle(detailText, at: 14)?.paragraphSpacing == CGFloat(8))
  }

  @Test func cardsAreOneAttachment() {
    var asked: [String] = []
    let source = StubAttachments()
    source.onCard = { asked.append($0) }
    var renderer = TranscriptRenderer()
    renderer.attachments = source

    let text = renderer.attributedString(for: TranscriptElement(id: "permission/r1", kind: .permission(requestId: "r1"), spacing: 8))

    #expect(asked == ["permission/r1"])
    #expect(text.string == "\u{FFFC}\n")
    #expect(paragraphStyle(text)?.paragraphSpacingBefore == CGFloat(8))
  }

  @Test func permissionBodyTintsAnEdit() {
    let body = TranscriptRenderer.permissionBody(.diff([" keep", "-old", "+new"]))

    #expect(body.string == "keep\nold\nnew")
    #expect([0, 5, 9].map { (body.attribute(.decoration, at: $0, effectiveRange: nil) as? DecorationValue)?.decoration.fill } == [nil, .removed, .added])
  }

  @Test func hunkHeadersNumberTheLines() {
    let body = TranscriptRenderer.permissionBody(.diff(["@@ -3,2 +3,3 @@", " keep", "-old", "+new", "+more", "@@ -9,1 +10,1 @@", " ten"]))

    #expect(body.string == "\t3\tkeep\n\t4\told\n\t4\tnew\n\t5\tmore\n\t\t\u{22EF}\n\t10\tten")
    #expect(TranscriptRenderer.permissionBody(.diff(["+a", "+b"])).string == "\t1\ta\n\t2\tb")
  }

  @Test func patchesUnderAFileNameAreColored() {
    let detail = renderer.attributedString(for: TranscriptElement(id: "t1/detail", kind: .detail([.diff(["+let a = 1"], file: "A.swift")])))
    let keyword = detail.attribute(.foregroundColor, at: (detail.string as NSString).range(of: "let").location, effectiveRange: nil) as? NSColor

    #expect(detail.string == "A.swift\n\t1\tlet a = 1\n")
    #expect(keyword != nil && keyword != NSColor.labelColor)
  }

  @Test func decoratedTextCanBeArchived() throws {
    let text = renderer.attributedString(for: TranscriptElement(id: "p", kind: .reply("> quoted\n\n```swift\nlet code = 1\n```")))
    let data = try NSKeyedArchiver.archivedData(withRootObject: text, requiringSecureCoding: false)
    let copy = try #require(try NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSAttributedString.self, DecorationValue.self, CodeBlockValue.self, NSParagraphStyle.self, NSFont.self, NSColor.self, NSTextTab.self], from: data) as? NSAttributedString)

    #expect((copy.attribute(.decoration, at: copy.length - 2, effectiveRange: nil) as? DecorationValue)?.decoration.fill == .code)
    #expect((copy.attribute(.codeBlock, at: copy.length - 2, effectiveRange: nil) as? CodeBlockValue)?.code == "let code = 1")
  }
}

/// Makes every attachment empty, and reports the marks, clock chevrons and cards a renderer asks for.
@MainActor
final class StubAttachments: AttachmentSource {
  var onMark: (RunningMark) -> Void = { _ in }
  var onClock: (Bool?) -> Void = { _ in }
  /// Gets the id of the card's element.
  var onCard: (String) -> Void = { _ in }

  func taskCard(_ steps: [PlanStep]) -> NSTextAttachment { NSTextAttachment() }
  func pageCard(_ page: PageCard) -> NSTextAttachment { NSTextAttachment() }
  func widgetCard(_ widget: Widget, id: String) -> NSTextAttachment { NSTextAttachment() }
  func sendNowCard() -> NSTextAttachment { NSTextAttachment() }
  func footer(_ footer: TurnFooter, turn: Int?) -> NSTextAttachment { NSTextAttachment() }
  func versionsMenu(_ versions: PromptVersions, turn: Int?) -> NSTextAttachment { NSTextAttachment() }
  func nextStepCard(_ step: NextStep, id: String) -> NSTextAttachment { NSTextAttachment() }
  func thumbnail(_ thumbnail: Thumbnail, size: NSSize) -> NSTextAttachment { NSTextAttachment() }
  func promptImage(_ images: [Thumbnail], at index: Int) -> NSTextAttachment { NSTextAttachment() }
  func promptFile(_ url: URL) -> NSTextAttachment { NSTextAttachment() }
  func picture(_ image: SentFile, columnWidth: CGFloat) -> NSTextAttachment { NSTextAttachment() }
  func sentFileCard(_ file: SentFile) -> NSTextAttachment { NSTextAttachment() }

  func permissionCard(requestId: String) -> NSTextAttachment {
    onCard("permission/\(requestId)")
    return NSTextAttachment()
  }

  func mark(_ running: RunningMark) -> NSTextAttachment {
    onMark(running)
    return NSTextAttachment()
  }

  func clock(since: Date, chevron: Bool?) -> NSTextAttachment {
    onClock(chevron)
    return NSTextAttachment()
  }
}
