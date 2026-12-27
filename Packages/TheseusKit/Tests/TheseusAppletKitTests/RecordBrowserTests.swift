import Foundation
import Testing
import TheseusCore
@_spi(Host) import TheseusAppletKit

private struct Item: AppletRecord, Equatable {
  var id = ""
  var name = ""
  var room = ""
  var value = 0.0
}

/// Records what the kit asks Theseus for.
@MainActor
private final class Host: AppletHost {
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
    Item(id: "b", name: "Lamp", room: "Office", value: 40),
    Item(id: "a", name: "Desk", room: "Office", value: 300),
    Item(id: "c", name: "Kettle", room: "Kitchen", value: 40),
    Item(id: "sample-1", name: "Chair", room: "", value: 80)
  ]

  private var columns: [Column<Item>] { [Column("Name", \.name), Column("Value", \.value)] }

  private func rows(scope: RecordScope = .all, search: String = "", order: [RecordOrder<Item>] = []) -> [String] {
    RecordBrowsing.rows(items, scope: scope, group: \.room, search: search, title: \.name, columns: columns, order: order).map(\.id)
  }

  @Test func groupsCountEachValueInNameOrderWithTheEmptyValueLast() {
    let groups = RecordBrowsing.groups(items, by: \.room)

    #expect(groups == [RecordGroup(name: "Kitchen", count: 1), RecordGroup(name: "Office", count: 2), RecordGroup(name: "", count: 1)])
  }

  @Test func aScopeKeepsItsGroup() {
    #expect(rows() == ["a", "b", "c", "sample-1"])
    #expect(rows(scope: .group("Office")) == ["a", "b"])
    #expect(rows(scope: .group("")) == ["sample-1"])
  }

  @Test func searchMatchesTheTitleAndTextColumnsWithEveryTerm() {
    #expect(rows(search: "lamp") == ["b"])
    #expect(rows(search: "ke tt") == ["c"])
    #expect(rows(search: "kettle office").isEmpty)
    #expect(rows(scope: .group("Kitchen"), search: "lamp").isEmpty)
  }

  @Test func aColumnOrdersRowsWithTheIdBreakingTies() {
    let value = Column<Item>("Value", \.value)

    #expect(rows(order: [RecordOrder(value)]) == ["b", "c", "sample-1", "a"])
    #expect(rows(order: [RecordOrder(value, order: .reverse)]) == ["a", "sample-1", "b", "c"])
    #expect(rows(order: [RecordOrder(Column<Item>("Name", \.name))]) == ["sample-1", "a", "c", "b"])
  }

  @Test func samplesAreTheRecordsWhoseIdsStartSample() {
    #expect(RecordBrowsing.samples(items) == ["sample-1"])
    #expect(RecordBrowsing.samples(Array(items.prefix(3))).isEmpty)
  }
}
