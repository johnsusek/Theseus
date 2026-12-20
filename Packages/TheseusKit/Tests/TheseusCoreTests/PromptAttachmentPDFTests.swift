import CoreGraphics
import Foundation
import Testing
import TheseusCore

struct PromptAttachmentPDFTests {
  func makePDF(pages: Int) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "attach-\(UUID().uuidString).pdf")
    var box = CGRect(x: 0, y: 0, width: 100, height: 100)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))

    for _ in 0..<pages {
      context.beginPDFPage(nil)
      context.endPDFPage()
    }

    context.closePDF()
    return url
  }

  @Test func attachesASmallPDFAsContent() async throws {
    let url = try makePDF(pages: 2)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }

    guard case .pdf = await PromptAttachment.loading([url]).first?.content else { Issue.record("Not attached as a PDF"); return }
  }

  @Test func attachesALongPDFByItsPath() async throws {
    let url = try makePDF(pages: 101)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }

    #expect(await PromptAttachment.loading([url]).first?.content == .path)
  }
}
