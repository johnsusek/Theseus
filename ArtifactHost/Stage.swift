import AppKit
import ArtifactWire

/// Owns the off-screen window: loads the artifact's view into it, draws it into the frame memory and replays the tab's input.
@MainActor
final class Stage {
  let window = HelperWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.borderless], backing: .buffered, defer: false)
  let memory: FrameMemory
  let send: (HelperMessage) -> Void
  let backdrop = Backdrop()
  var scale = 2.0
  var generation = 0
  var frameNumber = 0
  var lastSize = (width: 0, height: 0)
  var stillFrames = 0
  var isVisible = true
  var timer: Timer?
  /// The one look a wake from outside gets while no frames run.
  var look: Timer?
  /// The app woke for this stage's own drawing, which changes nothing a look would find.
  var isOwnWake = false
  /// The elements the trees read so far have named, which a load forgets.
  var elements: [Int: AXUIElement] = [:]
  var refs: [ElementKey: Int] = [:]
  private var menuObserver: (any NSObjectProtocol)?

  init(memory: FrameMemory, send: @escaping (HelperMessage) -> Void) {
    self.memory = memory
    self.send = send
    backdrop.frame = NSRect(origin: .zero, size: window.frame.size)
    backdrop.autoresizingMask = [.width, .height]
    window.contentView = backdrop
    window.acceptsMouseMovedEvents = true
    // A window that was never ordered in drops every event sent to it.
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFrontRegardless()

    let sleeping = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.settle() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), sleeping, .commonModes)

    // A menu opens in a window of its own, which no frame shows, and holds the app until something is picked.
    menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
      nonisolated(unsafe) let menu = note.object as? NSMenu
      MainActor.assumeIsolated { menu?.cancelTracking() }
    }
  }

  func announce() { send(.ready) }

  func handle(_ message: HostMessage) {
    switch message {
    case .load(let dylib, let generation):
      load(dylib, generation: generation)
    case .resize(let width, let height, let scale):
      self.scale = scale
      window.setContentSize(NSSize(width: max(width, 1), height: max(height, 1)))
    case .appearance(let isDark):
      NSApp.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    case .visible(let isVisible):
      return show(isVisible)
    case .mouse(let input):
      mouse(input)
      // A move changes the view only where something reacts to hover, which the look after it finds.
      if input.phase == .moved { return }
    case .key(let input):
      key(input)
    case .scroll(let input):
      scroll(input)
    case .readTree(let request):
      return send(.tree(request: request, elements: readTree()))
    case .setValue(let request, let ref, let value):
      setValue(value, of: ref, request: request)
    case .capture(let request):
      return capture(request)
    }

    wake()
  }

  // MARK: Loading

  private struct LoadFailure: Error, CustomStringConvertible {
    let description: String
  }

  /// Each build loads from a path of its own, since dlopen returns the image it already holds for a path it knows. Images are never unloaded.
  private func load(_ dylib: String, generation: Int) {
    do {
      guard let handle = dlopen(dylib, RTLD_NOW | RTLD_LOCAL) else { throw LoadFailure(description: String(cString: dlerror())) }
      guard let symbol = dlsym(handle, "makeRootView") else { throw LoadFailure(description: "\(dylib) has no makeRootView.") }

      let make = unsafeBitCast(symbol, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
      let view = Unmanaged<NSView>.fromOpaque(make()).takeRetainedValue()

      backdrop.subviews.forEach { $0.removeFromSuperview() }
      view.frame = backdrop.bounds
      view.autoresizingMask = [.width, .height]
      backdrop.addSubview(view)
      self.generation = generation
      elements = [:]
      refs = [:]
      send(.loaded(generation: generation, failure: nil))

      if isVisible { render(force: true) }
    } catch {
      send(.loaded(generation: generation, failure: String(describing: error)))
    }
  }
}

/// Stands in for the window's own background, which a drawing of the content view leaves out.
final class Backdrop: NSView {
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

  override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
