import SwiftUI
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
import TheseusCore
#endif

extension View {
  /// Takes files the user drops on this view, with their bytes, up to 32 MB together. `types` are the ones to take, any when empty, and
  /// `isTargeted` is true while files the view takes are over it. It works in a tab's own view, not in a sheet or popover.
  ///
  /// SwiftUI's `onDrop` and `dropDestination` get no files in an applet, whose sandbox cannot read a drag.
  public func onFileDrop(types: [UTType] = [], isTargeted: Binding<Bool>? = nil, perform: @escaping @MainActor ([PickedFile]) -> Void) -> some View {
    background(FileDropArea(types: types, isTargeted: isTargeted, perform: perform))
  }
}

private struct FileDropArea: NSViewRepresentable {
  let types: [UTType]
  let isTargeted: Binding<Bool>?
  let perform: @MainActor ([PickedFile]) -> Void

  func makeNSView(context: Context) -> FileDropView { FileDropView() }

  func updateNSView(_ view: FileDropView, context: Context) {
    view.types = types
    view.isEnabled = context.environment.isEnabled
    view.onTarget = { isTargeted?.wrappedValue = $0 }
    view.perform = perform
  }
}

/// Marks where a view takes files. Theseus gets the drag, since the runner's sandbox cannot read it, and asks the runner which of these
/// the pointer is over.
@_spi(Host)
public final class FileDropView: NSView {
  private static let live = NSHashTable<FileDropView>.weakObjects()

  public var types: [UTType] = []
  public var isEnabled = true
  public var onTarget: (Bool) -> Void = { _ in }
  public var perform: @MainActor ([PickedFile]) -> Void = { _ in }
  private var isTargeted = false {
    didSet { if isTargeted != oldValue { onTarget(isTargeted) } }
  }

  public init() {
    super.init(frame: .zero)
    setAccessibilityElement(false)
    Self.live.add(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FileDropView is built in code") }

  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The part of the view on screen, in its window. `visibleRect` alone can reach past the bounds of a view that does not clip.
  private var visibleArea: NSRect { convert(visibleRect.intersection(bounds), to: nil) }

  /// The view at a point of `window`, the smallest when one is inside another.
  private static func view(at point: NSPoint, in window: NSWindow) -> FileDropView? {
    live.allObjects.filter { view in
      view.window === window && view.isEnabled && !view.isHiddenOrHasHiddenAncestor && view.visibleArea.contains(point)
    }.min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
  }

  /// Marks the view under a drag of files of `dragged` types as targeted and returns the types it takes, empty for any. Nil when no view
  /// there takes one of them.
  public static func target(_ point: NSPoint, in window: NSWindow, dragged: [UTType]) -> [UTType]? {
    let found = view(at: point, in: window).flatMap { view in view.types.isEmpty || dragged.contains { type in view.types.contains(where: type.conforms) } ? view : nil }

    for view in live.allObjects where view.window === window { view.isTargeted = view === found }

    return found?.types
  }

  /// Ends the drag over `window`.
  public static func endDrag(in window: NSWindow) {
    for view in live.allObjects where view.window === window { view.isTargeted = false }
  }

  /// Hands the view at the point the files of types it takes, and returns whether it got any. Theseus chose the files by the view the
  /// pointer was over when it last asked, which can be another one than the view they land on.
  public static func drop(_ files: [PickedFile], at point: NSPoint, in window: NSWindow) -> Bool {
    guard let view = view(at: point, in: window) else { return false }

    let taken = files.filter { file in view.types.isEmpty || view.types.contains(where: file.type.conforms) }
    guard !taken.isEmpty else { return false }

    view.perform(taken)
    return true
  }
}
