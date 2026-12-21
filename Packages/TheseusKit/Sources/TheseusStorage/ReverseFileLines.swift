import Foundation

/// Reads newline-delimited files from the end in chunks, carrying incomplete lines into the next chunk.
package struct ReverseFileLines {
  private let handle: FileHandle
  package private(set) var offset: UInt64
  private var partial = Data()

  package init(_ handle: FileHandle) throws {
    self.handle = handle
    offset = try handle.seekToEnd()
  }

  package mutating func nextChunk() throws -> [Data] {
    guard offset > 0 else { return [] }

    let count = min(offset, 65_536)
    offset -= count
    try handle.seek(toOffset: offset)
    var chunk = try handle.read(upToCount: Int(count)) ?? Data()
    chunk.append(partial)
    let lines = chunk.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)

    if offset == 0 { return Array(lines.reversed()) }

    partial = lines.first ?? Data()
    return Array(lines.dropFirst().reversed())
  }
}
