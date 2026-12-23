import AppKit
import MarkdownEngine
import Testing
@testable import TheseusUI

@MainActor
struct ViewerMarkdownImagesTests {
  @Test func recheckShowsAnImageRewrittenOnDisk() async throws {
    try await withImages { images, loads, picture in
      try write(width: 10, to: picture)
      #expect(shown(by: images) == nil)
      for await _ in loads { break }
      #expect(shown(by: images)?.size.width == 10)

      try write(width: 200, to: picture)
      await images.recheck().value
      #expect(shown(by: images)?.size.width == 200)
    }
  }

  @Test func recheckKeepsTheImageWhileItsFileDoesNotDecode() async throws {
    try await withImages { images, loads, picture in
      try write(width: 10, to: picture)
      _ = shown(by: images)
      for await _ in loads { break }

      try Data("<svg".utf8).write(to: picture)
      await images.recheck().value
      #expect(shown(by: images)?.size.width == 10)

      try write(width: 200, to: picture)
      await images.recheck().value
      #expect(shown(by: images)?.size.width == 200)
    }
  }

  @Test func recheckFollowsAnImageThatIsRemovedAndWrittenAgain() async throws {
    try await withImages { images, loads, picture in
      try write(width: 10, to: picture)
      _ = shown(by: images)
      for await _ in loads { break }

      try FileManager.default.removeItem(at: picture)
      await images.recheck().value
      #expect(shown(by: images) == nil)

      try write(width: 200, to: picture)
      await images.recheck().value
      #expect(shown(by: images)?.size.width == 200)
    }
  }

  @Test func recheckShowsAnImageRewrittenBehindALink() async throws {
    try await withImages { images, loads, picture in
      let target = picture.deletingLastPathComponent().appending(path: "target.svg")
      try write(width: 10, to: target)
      try FileManager.default.createSymbolicLink(at: picture, withDestinationURL: target)
      _ = shown(by: images)
      for await _ in loads { break }

      try write(width: 200, to: target)
      await images.recheck().value
      #expect(shown(by: images)?.size.width == 200)
    }
  }

  private func shown(by images: ViewerMarkdownImages) -> NSImage? {
    ViewerMarkdownImages.Provider(images: images, revision: 0).image(for: EmbeddedImageRequest(name: "picture.svg"))
  }

  private func write(width: Int, to picture: URL) throws {
    try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"10\"><rect width=\"\(width)\" height=\"10\"/></svg>".utf8).write(to: picture)
  }

  /// Runs `use` with the images of a Markdown file in a folder of its own, the loads they report and the picture the file shows.
  private func withImages(_ use: (ViewerMarkdownImages, AsyncStream<Void>, URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerMarkdownImagesTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    let (loads, loaded) = AsyncStream<Void>.makeStream()
    let images = ViewerMarkdownImages(file: folder.appending(path: "README.md")) { loaded.yield() }
    try await use(images, loads, folder.appending(path: "picture.svg"))
  }
}
