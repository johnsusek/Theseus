import AppKit
import ClaudeWorkspace
import TheseusCore

/// Makes the view attachments a transcript's text holds: its cards, running marks and clocks, images and file tiles.
@MainActor
public protocol AttachmentSource: AnyObject {
  func taskCard(_ steps: [PlanStep]) -> NSTextAttachment
  func pageCard(_ page: PageCard) -> NSTextAttachment
  /// A widget, whose element `id` is laid out again when its height changes.
  func widgetCard(_ widget: Widget, id: String) -> NSTextAttachment
  func sendNowCard() -> NSTextAttachment
  func footer(_ footer: TurnFooter, turn: Int?) -> NSTextAttachment
  /// The menu of a prompt's versions over the prompt of `turn`.
  func versionsMenu(_ versions: PromptVersions, turn: Int?) -> NSTextAttachment
  /// A next-step card, which closes by toggling its element `id`.
  func nextStepCard(_ step: NextStep, id: String) -> NSTextAttachment
  func permissionCard(requestId: String) -> NSTextAttachment
  /// The moving mark of something running.
  func mark(_ running: RunningMark) -> NSTextAttachment
  /// The running turn's timer, with a chevron after it when it heads a group that is open (true) or closed (false).
  func clock(since: Date, chevron: Bool?) -> NSTextAttachment
  func thumbnail(_ thumbnail: Thumbnail, size: NSSize) -> NSTextAttachment
  /// A prompt's image at `index` among its images.
  func promptImage(_ images: [Thumbnail], at index: Int) -> NSTextAttachment
  /// A file attached to a prompt, the tile the prompt field showed for it.
  func promptFile(_ url: URL) -> NSTextAttachment
  /// An image SendUserFile showed, drawn no wider than the column.
  func picture(_ image: SentFile, columnWidth: CGFloat) -> NSTextAttachment
  /// A file SendUserFile attached, as a card.
  func sentFileCard(_ file: SentFile) -> NSTextAttachment
}
