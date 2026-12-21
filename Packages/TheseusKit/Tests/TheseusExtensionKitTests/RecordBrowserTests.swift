import Foundation
import Testing
import TheseusCore
@_spi(Host) import TheseusExtensionKit

private struct Item: ArtifactRecord, Equatable {
  var id = ""
  var name = ""
  var room = ""
  var value = 0.0
  var photos: [String] = []
}

/// Records what the kit asks Theseus for.
@MainActor
private final class Host: ExtensionHost {
  var requests: [ContextRequest] = []

  func log(_ line: String) {}

  func keepDrafts(_ drafts: Data) {}

  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws {}

  func remove(_ name: String, replacing expected: Data?) async throws {}

  func request(_ request: ContextRequest) async throws -> Data {
    requests.append(request)
    return Data("null".utf8)
  }
}

@MainActor
@Suite struct RecordBrowserTests {
  private let items = [
    Item(id: "b", name: "Lamp", room: "Office", value: 40, photos: ["attachments/IMG_2031.heic"]),
    Item(id: "a", name: "Desk", room: "Office", value: 300),
    Item(id: "c", name: "Kettle", room: "Kitchen", value: 40),
    Item(id: "sample-1", name: "Chair", room: "", value: 80)
  ]

  private var columns: [Column<Item>] { [Column("Name", \.name), Column("Value", \.value), Column("Photos", attachments: \.photos)] }

  private func rows(scope: RecordScope = .all, search: String = "", order: [RecordOrder<Item>] = []) -> [String] {
    RecordBrowsing.rows(items, scope: scope, group: \.room, search: search, title: \.name, columns: columns, order: order).map(\.id)
  }

  @Test func groupsCountEachValueInNameOrderWithTheEmptyValueLast() {
    let groups = RecordBrowsing.groups(items, by: \.room)

    #expect(groups == [RecordGroup(name: "Kitchen", count: 1), RecordGroup(name: "Office", count: 2), RecordGroup(name: "", count: 1)])
  }

  @Test func aScopeKeepsItsGroupAndNewFilesShowsNoRecords() {
    #expect(rows() == ["a", "b", "c", "sample-1"])
    #expect(rows(scope: .group("Office")) == ["a", "b"])
    #expect(rows(scope: .group("")) == ["sample-1"])
    #expect(rows(scope: .newFiles).isEmpty)
  }

  @Test func searchMatchesTheTitleTextColumnsAndAttachmentNamesWithEveryTerm() {
    #expect(rows(search: "lamp") == ["b"])
    #expect(rows(search: "img_2031") == ["b"])
    #expect(rows(search: "ke tt") == ["c"])
    #expect(rows(search: "kettle office").isEmpty)
    #expect(rows(scope: .group("Kitchen"), search: "lamp").isEmpty)
  }

  @Test func aColumnOrdersRowsWithTheIdBreakingTies() {
    let value = Column<Item>("Value", \.value)
    let photos = Column<Item>("Photos", attachments: \.photos)

    #expect(rows(order: [RecordOrder(value)]) == ["b", "c", "sample-1", "a"])
    #expect(rows(order: [RecordOrder(value, order: .reverse)]) == ["a", "sample-1", "b", "c"])
    #expect(rows(order: [RecordOrder(photos, order: .reverse)]) == ["b", "a", "c", "sample-1"])
    #expect(rows(order: [RecordOrder(Column<Item>("Name", \.name))]) == ["sample-1", "a", "c", "b"])
  }

  @Test func samplesAreTheRecordsWhoseIdsStartSample() {
    #expect(RecordBrowsing.samples(items) == ["sample-1"])
    #expect(RecordBrowsing.samples(Array(items.prefix(3))).isEmpty)
  }

  @Test func attachmentsTheseusSendsReachTheContextAndUnusedOnesAreNewFiles() throws {
    let host = Host()
    let data = ExtensionData(host: host)
    let context = TheseusContext(host: host, data: data, window: ExtensionWindow())
    let sent = [
      TheseusAttachment(path: "attachments/IMG_2032.heic", name: "IMG_2032.heic", added: Date(timeIntervalSince1970: 2), bytes: 10, isImage: true, isUnused: true),
      TheseusAttachment(path: "attachments/IMG_2031.heic", name: "IMG_2031.heic", added: Date(timeIntervalSince1970: 1), bytes: 12, isImage: true, isUnused: false)
    ]

    #expect(context.attachments.isEmpty)

    data.setAttachments(try JSONDecoder().decode([TheseusAttachment].self, from: JSONEncoder().encode(sent)))

    #expect(context.attachments == sent)
    #expect(RecordBrowsing.unused(context.attachments).map(\.path) == ["attachments/IMG_2032.heic"])
  }

  @Test func trashAsksTheseusForThePath() async {
    let host = Host()
    let context = TheseusContext(host: host, data: ExtensionData(host: host), window: ExtensionWindow())

    context.trash(attachment: "attachments/IMG_2031.heic")

    for _ in 0..<100 where host.requests.isEmpty { await Task.yield() }

    guard case .trashAttachment(let path) = host.requests.first else {
      Issue.record("No trash request was sent.")
      return
    }

    #expect(path == "attachments/IMG_2031.heic")
  }
}
