import AppKit
import TheseusCore
import UniformTypeIdentifiers

/// Takes file drags over an applet's scene. The runner's sandbox has no pasteboard, so it cannot read a drag itself. This view lies over
/// the remote view, where AppKit offers it the drag first, and passes clicks through. The applet says over its connection which types it
/// takes at a point, so a drag starts refused and each answer applies from the next update on.
final class AppletDropView: NSView {
  /// The types the applet takes at a point from its scene's top left corner, empty for any and nil for none, for files of these types.
  var onDrag: (CGPoint, [UTType]) async -> [UTType]? = { _, _ in nil }
  var onDragEnd: () -> Void = {}
  var onDrop: (CGPoint, [URL]) -> Void = { _, _ in }

  private struct Drag {
    let id = UUID()
    let files: [(url: URL, type: UTType)]
    var accepted: [UTType]?
    var isAsking = false

    /// The dragged files the applet takes where the pointer is.
    var taken: [URL] {
      guard let accepted else { return [] }

      return files.filter { file in accepted.isEmpty || accepted.contains(where: file.type.conforms) }.map(\.url)
    }
  }

  private var drag: Drag?

  init() {
    super.init(frame: .zero)
    setAccessibilityElement(false)
    registerForDraggedTypes([.fileURL])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AppletDropView is built in code") }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []

    drag = Drag(files: urls.map { ($0, Self.type(of: $0)) })
    return draggingUpdated(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard let drag, sender.draggingSourceOperationMask.contains(.copy) else { return [] }

    ask(at: convert(sender.draggingLocation, from: nil))
    return drag.taken.isEmpty ? [] : .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard let files = drag?.taken, !files.isEmpty else { return false }

    onDrop(convert(sender.draggingLocation, from: nil), files)
    return true
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { end() }
  override func draggingEnded(_ sender: any NSDraggingInfo) { end() }

  private func end() {
    guard drag != nil else { return }

    drag = nil
    onDragEnd()
  }

  /// Asks the applet about a point, one question at a time. AppKit updates a drag that rests too, so its last point is asked about.
  private func ask(at point: CGPoint) {
    guard let asked = drag, !asked.isAsking else { return }

    drag?.isAsking = true
    Task {
      // A type made up for an unknown extension spells the extension out, which is part of a name the applet has no right to yet.
      let accepted = await onDrag(point, asked.files.map { $0.type.isDynamic ? .data : $0.type })
      guard drag?.id == asked.id else { return }

      drag?.accepted = accepted
      drag?.isAsking = false
    }
  }

  private static func type(of url: URL) -> UTType {
    do {
      return try url.resourceValues(forKeys: [.contentTypeKey]).contentType ?? .data
    } catch {
      log.error("The type of a dragged file could not be read: \(error.localizedDescription, privacy: .public)")
      return .data
    }
  }
}
