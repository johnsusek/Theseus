import AppKit
import ArtifactWire
import os
import TheseusCore

/// One running `ArtifactHost` process: the pipe Theseus writes its messages to, and the messages, frames and printed lines that come back.
/// Artifact code runs only there, so a crash in it ends the helper and not Theseus.
@MainActor
final class ArtifactHelper {
  static let executable = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ArtifactHost")

  private let process = Process()
  private let input = Pipe()
  private let memory: FrameMemory
  private let memoryFile: URL
  private var isStopping = false
  private var hasExited = false
  var onMessage: (HelperMessage) -> Void = { _ in }
  var onFrame: (CGImage, Frame) -> Void = { _, _ in }
  /// The frame a capture request asked for.
  var onCapture: (Int, CGImage, Frame) -> Void = { _, _, _ in }
  /// A line the helper or the artifact printed.
  var onLine: (String) -> Void = { _ in }
  /// The helper quit without being asked; the text says how.
  var onExit: (String) -> Void = { _ in }

  init() throws {
    let output = Pipe()
    let errors = Pipe()

    memoryFile = FileManager.default.temporaryDirectory.appending(path: "ArtifactFrames-\(UUID().uuidString)")
    memory = try FrameMemory(path: memoryFile.path)
    process.executableURL = Self.executable
    process.arguments = [memoryFile.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    // A write to a helper that has quit fails instead of ending Theseus.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

    do {
      try process.run()
    } catch {
      releaseMemory()
      throw error
    }

    // Holds the helper until its output ends, so `exited` always runs and unmaps the frame memory, even after its page let go of it.
    Task { [self] in
      for await line in Self.lines(from: output.fileHandleForReading) where !isStopping { received(line) }

      exited()
    }

    Task { [weak self] in
      for await line in Self.lines(from: errors.fileHandleForReading) { self?.onLine(line) }
    }
  }

  /// A pipe's lines as they arrive, until its other end closes. `FileHandle.bytes` is no use for two pipes: it reads every handle in
  /// the process on one serial queue, where a read waiting on a quiet pipe holds up all the others.
  private static func lines(from handle: FileHandle) -> AsyncStream<String> {
    AsyncStream { continuation in
      let unfinished = OSAllocatedUnfairLock(initialState: Data())

      handle.readabilityHandler = { handle in
        let chunk = handle.availableData
        guard !chunk.isEmpty else {
          handle.readabilityHandler = nil
          return continuation.finish()
        }

        unfinished.withLock { pending in
          pending.append(chunk)

          while let end = pending.firstIndex(of: 10) {
            continuation.yield(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...end)
          }
        }
      }
    }
  }

  func send(_ message: HostMessage) {
    guard !isStopping, !hasExited else { return }

    do {
      try input.fileHandleForWriting.write(contentsOf: try wireLine(message))
    } catch {
      log.error("A message to an artifact helper could not be written: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Closes the helper's input, which it takes as the word to quit, and ends it if it has not gone a second later.
  func stop() {
    guard !isStopping else { return }

    isStopping = true

    do {
      try input.fileHandleForWriting.close()
    } catch {
      log.error("An artifact helper's input could not be closed: \(error.localizedDescription, privacy: .public)")
    }

    Task { [process] in
      do {
        try await Task.sleep(for: .seconds(1))
      } catch {
        return
      }

      if process.isRunning { process.terminate() }
    }
  }

  private func received(_ line: String) {
    let message: HelperMessage

    do {
      message = try JSONDecoder().decode(HelperMessage.self, from: Data(line.utf8))
    } catch {
      log.error("An artifact helper sent an unreadable message: \(error.localizedDescription, privacy: .public)")
      return
    }

    switch message {
    case .ready:
      // Both processes have the memory mapped, so its file can go.
      removeMemoryFile()
      onMessage(message)
    case .frame(let frame):
      if let image = image(of: frame) { onFrame(image, frame) }
    case .captured(let request, let frame):
      if let image = image(of: frame) { onCapture(request, image, frame) }
    default:
      onMessage(message)
    }
  }

  /// A copy of the frame's slot, so the helper can draw there again while this image shows.
  private func image(of frame: Frame) -> CGImage? {
    guard !hasExited, (0...1).contains(frame.slot), frame.width > 0, frame.height > 0, frame.width <= FrameMemory.maxPixelWidth, frame.height <= FrameMemory.maxPixelHeight else { return nil }

    let pixels = Data(bytes: memory.slot(frame.slot), count: frame.width * frame.height * 4)
    guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }

    // AppKit draws premultiplied ARGB, big-endian, into the helper's bitmap.
    let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

    return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: frame.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  private func exited() {
    process.waitUntilExit()
    hasExited = true
    releaseMemory()
    guard !isStopping else { return }

    let how = process.terminationReason == .uncaughtSignal ? "signal \(process.terminationStatus)" : "status \(process.terminationStatus)"

    onExit(how)
  }

  private func releaseMemory() {
    memory.unmap()
    removeMemoryFile()
  }

  private func removeMemoryFile() {
    do {
      try FileManager.default.removeItem(at: memoryFile)
    } catch CocoaError.fileNoSuchFile {
    } catch {
      log.error("Could not remove \(self.memoryFile.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
