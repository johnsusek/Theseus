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
  /// The menu open now, which holds the main thread in its own tracking loop until it closes.
  var trackingMenu: NSMenu?
  /// The item form_input asked a pop-up button's menu for, picked as soon as the menu opens.
  var menuPick: MenuPick?
  /// A right click from the tab waits to hear whether it opened a menu.
  var isAwaitingContextMenu = false
  /// The window a press went to, which gets the drags and the release that follow it.
  var mouseTarget: NSWindow?
  private var observers: [any NSObjectProtocol] = []

  init(memory: FrameMemory, send: @escaping (HelperMessage) -> Void) {
    self.memory = memory
    self.send = send
    // The window sits unseen over the tab, so the menus, popovers and sheets it opens land on the tab. Clicks pass through it to
    // Theseus, which sends them back as the tab's input. Its content hides in a layer with no opacity, which a drawing of the
    // backdrop leaves out; the window's own alpha would hide its sheets too.
    let stand = NSView(frame: NSRect(origin: .zero, size: window.frame.size))

    stand.wantsLayer = true
    stand.layer?.opacity = 0
    backdrop.frame = stand.bounds
    backdrop.autoresizingMask = [.width, .height]
    stand.addSubview(backdrop)
    window.contentView = stand
    window.acceptsMouseMovedEvents = true
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = false
    window.ignoresMouseEvents = true
    // A background app cannot order a window above the active app's, so it floats; Theseus parks it whenever its window is not
    // the frontmost one of the active app.
    window.level = .floating
    // In every Space, since Theseus parks it whenever its own window is not in the active one.
    window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
    // A window that was never ordered in drops every event sent to it.
    park()
    window.orderFrontRegardless()

    let sleeping = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.settle() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), sleeping, .commonModes)

    for (name, opened) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        nonisolated(unsafe) let menu = note.object as? NSMenu
        MainActor.assumeIsolated {
          guard let menu else { return }

          if opened { self?.menuOpened(menu) } else { self?.menuClosed(menu) }
        }
      })
    }

    (NSApp as? HelperApplication)?.onMarker = { [weak self] in self?.answerContextMenu(shown: false) }

    // A click in a popover, sheet or alert makes the helper the active app, which would park the helper window and leave the
    // Theseus window looking inactive, so the front goes back to Theseus and the keys that follow reach the window through it. The
    // app's own notification never comes, since the app claims to be active all along.
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
      let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      guard activated?.processIdentifier == getpid() else { return }

      MainActor.assumeIsolated { self?.yieldFront() }
    })
  }

  func announce() { send(.ready) }

  func handle(_ message: HostMessage) {
    switch message {
    case .load(let dylib, let generation):
      load(dylib, generation: generation)
    case .resize(let width, let height, let scale):
      self.scale = scale
      // The top left corner stays where the tab put it.
      let frame = window.frame
      window.setFrame(NSRect(x: frame.minX, y: frame.maxY - max(height, 1), width: max(width, 1), height: max(height, 1)), display: false)
    case .appearance(let isDark):
      NSApp.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    case .visible(let isVisible):
      return show(isVisible)
    case .place(let placement):
      return place(placement)
    case .dismiss:
      dismiss()
    case .press(let request, let ref):
      press(ref, request: request)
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
