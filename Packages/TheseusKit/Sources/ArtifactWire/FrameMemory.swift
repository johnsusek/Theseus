import Foundation

/// The memory a helper renders into and Theseus reads: two slots of 32-bit pixels in a sparse file both processes map. A frame is
/// written to the slot the last announced frame is not in, so the announced one stays whole while the next is drawn.
public struct FrameMemory: @unchecked Sendable {
  public static let maxPixelWidth = 4096
  public static let maxPixelHeight = 3072
  public static let slotBytes = maxPixelWidth * maxPixelHeight * 4

  public struct MapFailure: LocalizedError {
    public var errorDescription: String?
  }

  private let base: UnsafeMutableRawPointer

  /// Maps the file at `path`, creating it at full size when it is not there.
  public init(path: String) throws {
    let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else { throw MapFailure(errorDescription: "open \(path): \(String(cString: strerror(errno)))") }

    defer { close(descriptor) }
    guard ftruncate(descriptor, off_t(Self.slotBytes * 2)) == 0 else { throw MapFailure(errorDescription: "ftruncate \(path): \(String(cString: strerror(errno)))") }

    guard let mapped = mmap(nil, Self.slotBytes * 2, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0), mapped != MAP_FAILED else {
      throw MapFailure(errorDescription: "mmap \(path): \(String(cString: strerror(errno)))")
    }

    base = mapped
  }

  public func slot(_ index: Int) -> UnsafeMutableRawPointer { base + index * Self.slotBytes }

  public func unmap() { munmap(base, Self.slotBytes * 2) }
}
