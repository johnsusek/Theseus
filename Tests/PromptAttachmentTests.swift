import AppKit
import Testing
@testable import ClaudeEngine

struct PromptAttachmentTests {
  @Test func filesSendAsPathsRelativeToTheProject() {
    let inside = PromptAttachment(url: URL(filePath: "/work/app/Sources/A.swift"))
    let outside = PromptAttachment(url: URL(filePath: "/tmp/notes.txt"))
    let blocks = PromptAttachment.blocks(text: "Compare these", attachments: [inside, outside], base: URL(filePath: "/work/app"))

    #expect(inside.content == .path)
    #expect(blocks == [.text("Sources/A.swift /tmp/notes.txt\n\nCompare these")])
  }

  @Test func sentPathsReadBackAsFiles() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: "PromptAttachmentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = base.appending(path: "My \"ps\" folder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: base.appending(path: "A.swift"))
    defer { try? FileManager.default.removeItem(at: base) }

    let sent = PromptAttachment.text("Compare these\n\nfully", paths: ["A.swift", folder.path])
    let files = try #require(PromptAttachment.files(in: sent, base: base))

    #expect(files.urls.map(\.path) == [base.appending(path: "A.swift").path, folder.path])
    #expect(files.text == "Compare these\n\nfully")
    #expect(PromptAttachment.files(in: PromptAttachment.text("", paths: [folder.path]), base: base)?.urls.map(\.path) == [folder.path])
    #expect(PromptAttachment.files(in: "A.swift and more\n\ntext", base: base) == nil)
    #expect(PromptAttachment.files(in: "Missing.swift\n\ntext", base: base) == nil)
  }

  @Test func imagesGoAheadOfTheText() throws {
    let png = try #require(Self.png(width: 4, height: 4))
    let image = try #require(PromptAttachment(imageData: png, type: .png))
    let blocks = PromptAttachment.blocks(text: "", attachments: [image], base: nil)

    #expect(blocks == [.image(png, mediaType: "image/png")])
  }

  @Test func tiffBecomesPNG() throws {
    let png = try #require(Self.png(width: 4, height: 4))
    let tiff = try #require(NSBitmapImageRep(data: png)?.tiffRepresentation)
    let image = try #require(PromptAttachment(imageData: tiff, type: .tiff))
    let data = try #require(image.imageData)

    #expect(image.content == .image(data, mediaType: "image/png"))
    #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
  }

  @Test func pastedTextWinsOverItsImage() throws {
    let board = NSPasteboard(name: NSPasteboard.Name("PromptAttachmentTests"))
    board.clearContents()
    board.setString("hello", forType: .string)
    board.setData(try #require(Self.png(width: 4, height: 4)), forType: .png)

    #expect(PromptAttachment.read(from: board, textWins: true).isEmpty)
    #expect(PromptAttachment.read(from: board, textWins: false).count == 1)
    board.releaseGlobally()
  }

  static func png(width: Int, height: Int) -> Data? {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    return rep?.representation(using: .png, properties: [:])
  }
}
