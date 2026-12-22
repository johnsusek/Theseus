import AppKit
import ClaudeEngine
import Testing
import TheseusCore
@testable import TheseusUI

/// Serialized because the paste tests share one named pasteboard.
@Suite(.serialized) struct PromptAttachmentTests {
  @Test func filesSendAsPathsRelativeToTheProject() {
    let inside = PromptAttachment(url: URL(filePath: "/work/app/Sources/A.swift"))
    let outside = PromptAttachment(url: URL(filePath: "/tmp/notes.txt"))
    let blocks = PromptAttachment.blocks(text: "Compare these", attachments: [inside, outside], base: URL(filePath: "/work/app"))

    #expect(inside.content == .path)
    #expect(blocks == [.text("Sources/A.swift /tmp/notes.txt\n\nCompare these")])
  }

  @Test func onlyFilesSentAsPathsHavePaths() throws {
    let png = try #require(Self.png(width: 4, height: 4))
    let image = try #require(PromptAttachment(imageData: png, type: .png))
    let file = PromptAttachment(url: URL(filePath: "/work/app/Sources/A.swift"))

    #expect(PromptAttachment.paths(of: [image, file], base: URL(filePath: "/work/app")) == ["Sources/A.swift"])
    #expect(PromptAttachment.paths(of: [image, file], base: nil) == ["/work/app/Sources/A.swift"])
  }

  @Test func pathWithASpaceOrQuoteIsQuoted() {
    #expect(PromptAttachment.text("Compare these", paths: ["A.swift", "/work/My \"ps\" folder"]) == "A.swift \"/work/My \\\"ps\\\" folder\"\n\nCompare these")
    #expect(PromptAttachment.text("", paths: ["A.swift"]) == "A.swift")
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

  @Test func longPastedTextBecomesAnAttachmentSentAheadOfTheText() throws {
    let board = NSPasteboard(name: NSPasteboard.Name("PromptAttachmentTests"))
    board.clearContents()
    board.setString("short", forType: .string)
    #expect(PromptAttachment.read(from: board, textWins: true).isEmpty)

    let long = String(repeating: "x", count: PromptAttachment.pastedTextLimit + 1)
    board.clearContents()
    board.setString(long, forType: .string)
    let pasted = try #require(PromptAttachment.read(from: board, textWins: true).first)
    board.releaseGlobally()

    let file = PromptAttachment(url: URL(filePath: "/work/app/A.swift"))
    #expect(pasted.pastedText == long)
    #expect(PromptAttachment.paths(of: [pasted, file], base: nil) == ["/work/app/A.swift"])
    #expect(PromptAttachment.blocks(text: "Explain", attachments: [pasted, file], base: nil) == [.text(long), .text("/work/app/A.swift\n\nExplain")])
  }

  static func png(width: Int, height: Int) -> Data? {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    return rep?.representation(using: .png, properties: [:])
  }
}
