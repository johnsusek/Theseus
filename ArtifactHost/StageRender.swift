import AppKit
import ArtifactWire

extension Stage {
  /// Draws at display rate until 30 frames in a row come out unchanged, then stops. Nothing is drawn while nobody can see the tab.
  func wake() {
    guard isVisible else { return }

    stillFrames = 0
    look?.invalidate()
    look = nil
    guard timer == nil else { return }

    // Common modes, so frames keep coming while a control tracks the mouse.
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func show(_ visible: Bool) {
    guard visible != isVisible else { return }

    isVisible = visible
    guard visible else {
      timer?.invalidate()
      timer = nil
      look?.invalidate()
      look = nil
      return
    }

    render(force: true)
    wake()
  }

  /// Runs each time the app goes back to sleep. A view only changes when something wakes the app, such as its own timer, an
  /// animation, a load or the mouse, so while no frames run that wake gets one look a moment later, and a still view costs nothing.
  func settle() {
    let isOwn = isOwnWake
    isOwnWake = false
    guard !isOwn, isVisible, timer == nil, look == nil else { return }

    let look = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        self.look = nil
        self.isOwnWake = true
        guard self.render(force: false) else { return }

        self.wake()
        // What a look finds is often a single frame, such as a caret's blink, so it gets a short run.
        self.stillFrames = 24
      }
    }
    RunLoop.main.add(look, forMode: .common)
    self.look = look
  }

  private func tick() {
    isOwnWake = true

    if render(force: false) {
      stillFrames = 0
      return
    }

    stillFrames += 1
    guard stillFrames >= 30 else { return }

    timer?.invalidate()
    timer = nil
  }

  /// Draws the view as it is now for whoever asked, seen or not.
  func capture(_ request: Int) {
    guard let frame = draw(force: true) else { return report("The view could not be drawn for a capture.") }

    send(.captured(request: request, frame: frame))
  }

  /// Draws the view and announces the frame when it differs from the last one announced.
  @discardableResult
  func render(force: Bool) -> Bool {
    guard let frame = draw(force: force) else { return false }

    send(.frame(frame))
    return true
  }

  /// Draws the view into the slot the last frame is not in. Nil when it came out the same as that frame and `force` is off.
  private func draw(force: Bool) -> Frame? {
    backdrop.layoutSubtreeIfNeeded()
    backdrop.displayIfNeeded()

    let size = backdrop.bounds.size
    let width = min(Int(size.width * scale), FrameMemory.maxPixelWidth)
    let height = min(Int(size.height * scale), FrameMemory.maxPixelHeight)
    guard width > 0, height > 0 else { return nil }

    let slot = (frameNumber + 1) % 2
    let pixels = memory.slot(slot)
    let bytes = width * height * 4

    memset(pixels, 0, bytes)
    var plane: UnsafeMutablePointer<UInt8>? = pixels.assumingMemoryBound(to: UInt8.self)
    // AppKit writes premultiplied ARGB, big-endian, whatever byte order the format asks for.
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: &plane, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bitmapFormat: [.alphaFirst], bytesPerRow: width * 4, bitsPerPixel: 32) else {
      report("A \(width) x \(height) frame could not be made.")
      return nil
    }

    bitmap.size = size
    backdrop.cacheDisplay(in: backdrop.bounds, to: bitmap)

    let isUnchanged = lastSize == (width, height) && memcmp(pixels, memory.slot(frameNumber % 2), bytes) == 0
    if isUnchanged, !force { return nil }

    frameNumber += 1
    lastSize = (width, height)
    return Frame(number: frameNumber, slot: slot, width: width, height: height, scale: scale, generation: generation)
  }
}
