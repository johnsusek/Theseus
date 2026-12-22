import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TheseusCore

@Suite struct AppletAttachmentsTests {
  private func entry() throws -> (root: URL, folder: URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: "app-attachments-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = root.appending(path: "applet", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (root, folder)
  }

  private func remove(_ root: URL) {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }

  /// A gradient image file, HEIC when this machine encodes it and PNG otherwise.
  private func image(in root: URL, width: Int, height: Int) throws -> URL {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let picture = try #require(context.makeImage())

    for (type, ext) in [(UTType.heic, "heic"), (UTType.png, "png")] {
      let file = root.appending(path: "picture-\(UUID().uuidString).\(ext)")
      guard let destination = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil) else { continue }

      CGImageDestinationAddImage(destination, picture, nil)
      if CGImageDestinationFinalize(destination) { return file }
    }

    throw ToolFailure("no image could be encoded")
  }

  private func size(of data: Data) throws -> (width: Int, height: Int) {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (try #require(properties[kCGImagePropertyPixelWidth] as? Int), try #require(properties[kCGImagePropertyPixelHeight] as? Int))
  }

  private func importFile(_ name: String, contents: Data, into attachments: AppletAttachments, in root: URL) throws -> AppletAttachments.Attachment {
    let source = root.appending(path: "source-\(UUID().uuidString)")
    try contents.write(to: source)
    let handle = try FileHandle(forReadingFrom: source)
    defer { do { try handle.close() } catch { Issue.record(error) } }

    return try attachments.importFile(name: name, from: handle)
  }

  @Test func importsACopyAndPreviewsAnImage() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let picture = try image(in: root, width: 3000, height: 2000)
    let attachments = AppletAttachments(folder: folder)

    let imported = try importFile("IMG_2031.heic", contents: Data(contentsOf: picture), into: attachments, in: root)

    #expect(imported.path == "attachments/IMG_2031.heic")
    #expect(imported.isImage)
    #expect(imported.bytes == (try Data(contentsOf: picture)).count)
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "attachments/IMG_2031.heic").path))

    let preview = try Data(contentsOf: folder.appending(path: ".previews/IMG_2031.heic.jpg"))
    let dimensions = try size(of: preview)
    #expect(max(dimensions.width, dimensions.height) == 1568)
    #expect(dimensions.width > dimensions.height)
  }

  @Test func aSmallImageKeepsItsSize() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let picture = try image(in: root, width: 300, height: 200)

    _ = try importFile("small.png", contents: Data(contentsOf: picture), into: AppletAttachments(folder: folder), in: root)

    let dimensions = try size(of: Data(contentsOf: folder.appending(path: ".previews/small.png.jpg")))
    #expect(dimensions.width == 300 && dimensions.height == 200)
  }

  @Test func aFileThatIsNotAnImageHasNoPreview() throws {
    let (root, folder) = try entry()
    defer { remove(root) }

    let imported = try importFile("notes.txt", contents: Data("hello".utf8), into: AppletAttachments(folder: folder), in: root)

    #expect(!imported.isImage)
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".previews").path))
  }

  @Test func numbersAClashAndKeepsTheFirstFile() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let attachments = AppletAttachments(folder: folder)

    let first = try importFile("receipt.pdf", contents: Data("one".utf8), into: attachments, in: root)
    let second = try importFile("receipt.pdf", contents: Data("two".utf8), into: attachments, in: root)
    let third = try importFile("receipt.pdf", contents: Data("three".utf8), into: attachments, in: root)

    #expect([first.name, second.name, third.name] == ["receipt.pdf", "receipt 2.pdf", "receipt 3.pdf"])
    #expect(try String(contentsOf: folder.appending(path: first.path), encoding: .utf8) == "one")
  }

  @Test func keepsOnlyASafeBaseName() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let attachments = AppletAttachments(folder: folder)

    let traversal = try importFile("../../etc/passwd", contents: Data("x".utf8), into: attachments, in: root)
    let hidden = try importFile(".hidden:name?.txt", contents: Data("x".utf8), into: attachments, in: root)
    let windows = try importFile("C:\\Users\\me\\scan.png", contents: Data("x".utf8), into: attachments, in: root)

    #expect(traversal.name == "passwd")
    #expect(hidden.name == "hidden_name_.txt")
    #expect(windows.name == "scan.png")
    #expect(AppletAttachments.cleaned("..") == "attachment")
    #expect(AppletAttachments.cleaned("a/b/") == "b")
    #expect(AppletAttachments.cleaned(String(repeating: "x", count: 300) + ".jpg").count <= 100)
    #expect(AppletAttachments.cleaned(String(repeating: "x", count: 300) + ".jpg").hasSuffix(".jpg"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["attachments"])
  }

  @Test func aFileOverTheCapIsRemoved() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let attachments = AppletAttachments(folder: folder, cap: 1000)

    #expect(throws: ToolFailure.self) { try importFile("big.bin", contents: Data(count: 1001), into: attachments, in: root) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "attachments").path).isEmpty)

    let fits = try importFile("fits.bin", contents: Data(count: 1000), into: attachments, in: root)
    #expect(fits.bytes == 1000)
  }

  @Test func neverWritesThroughALink() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "attachments"), withDestinationURL: elsewhere)
    let attachments = AppletAttachments(folder: folder)

    #expect(throws: ToolFailure.self) { try importFile("a.txt", contents: Data("x".utf8), into: attachments, in: root) }
    #expect(throws: ToolFailure.self) { try attachments.list(data: [:]) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
  }

  @Test func neverWritesThroughALinkedFile() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let target = root.appending(path: "target.txt")
    try Data("keep".utf8).write(to: target)
    let directory = folder.appending(path: "attachments", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: directory.appending(path: "a.txt"), withDestinationURL: target)

    let imported = try importFile("a.txt", contents: Data("new".utf8), into: AppletAttachments(folder: folder), in: root)

    #expect(imported.name == "a 2.txt")
    #expect(try String(contentsOf: target, encoding: .utf8) == "keep")
  }

  @Test func anAttachmentIsUnusedUntilARecordNamesItsPath() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let attachments = AppletAttachments(folder: folder)
    let picture = try image(in: root, width: 100, height: 100)
    _ = try importFile("one.png", contents: Data(contentsOf: picture), into: attachments, in: root)
    _ = try importFile("two.txt", contents: Data("x".utf8), into: attachments, in: root)

    let before = try attachments.list(data: ["items/a.json": Data(#"{"photo": "attachments/other.png"}"#.utf8)])
    #expect(before.map(\.name).sorted() == ["one.png", "two.txt"])
    #expect(before.map(\.isUnused) == [true, true])
    #expect(before.first { $0.name == "one.png" }?.isImage == true)
    #expect(before.first { $0.name == "two.txt" }?.isImage == false)

    let after = try attachments.list(data: ["items/a.json": Data(#"{"photos": [{"file": "attachments/one.png"}], "note": "attachments/two.txt in a sentence"}"#.utf8), "notes.md": Data("attachments/two.txt".utf8)])
    #expect(after.first { $0.name == "one.png" }?.isUnused == false)
    #expect(after.first { $0.name == "two.txt" }?.isUnused == true)
  }

  @Test func thumbnailsStayWithinTheRequestedSize() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let attachments = AppletAttachments(folder: folder)
    let picture = try image(in: root, width: 3000, height: 1500)
    _ = try importFile("wide.png", contents: Data(contentsOf: picture), into: attachments, in: root)

    let small = try size(of: attachments.thumbnail(of: "attachments/wide.png", size: 200))
    #expect(small.width == 200 && small.height == 100)

    let capped = try size(of: attachments.thumbnail(of: "attachments/wide.png", size: 5000))
    #expect(capped.width == 1024)

    #expect(throws: ToolFailure.self) { try attachments.thumbnail(of: "attachments/../secret", size: 100) }
    #expect(throws: ToolFailure.self) { try attachments.thumbnail(of: "attachments/missing.png", size: 100) }
  }

  @Test func trashingMovesTheFileAndItsPreview() throws {
    let (root, folder) = try entry()
    defer { remove(root) }
    let attachments = AppletAttachments(folder: folder)
    let picture = try image(in: root, width: 100, height: 100)
    _ = try importFile("gone.png", contents: Data(contentsOf: picture), into: attachments, in: root)
    _ = try importFile("stays.txt", contents: Data("x".utf8), into: attachments, in: root)

    try attachments.trash("attachments/gone.png")

    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "attachments/gone.png").path))
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".previews/gone.png.jpg").path))
    #expect(try attachments.list(data: [:]).map(\.name) == ["stays.txt"])
    #expect(throws: ToolFailure.self) { try attachments.trash("attachments/gone.png") }
  }
}
