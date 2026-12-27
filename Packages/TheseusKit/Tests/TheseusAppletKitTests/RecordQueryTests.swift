import Foundation
import Testing
import TheseusCore
@_spi(Host) @testable import TheseusAppletKit

private struct Item: AppletRecord {
  var id = ""
  var name = ""
}

/// Records every line logged and refuses nothing.
@MainActor
private final class Host: AppletHost {
  var lines: [String] = []

  func log(_ line: String) { lines.append(line) }
  func keepDrafts(_ drafts: Data) {}
  func request(_ request: ContextRequest) async throws -> Data { Data() }
  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws {}
  func remove(_ name: String, replacing expected: Data?) async throws {}
}

@MainActor
@Suite struct RecordQueryTests {
  private let host = Host()

  private func make(_ records: [String: String]) -> AppletData {
    let data = AppletData(host: host)
    let files = Dictionary(uniqueKeysWithValues: records.map { ("items/\($0.key).json", Data($0.value.utf8)) })

    data.setFiles(files, failures: [:], listingFailure: nil, revision: 0)
    return data
  }

  private func ids(_ query: RecordQuery, _ data: AppletData) -> [String] { data.page(query, in: "items", as: Item.self).records.map(\.id) }

  @Test func eachOperatorComparesValuesOfOneType() {
    let data = make([
      "a": #"{"price":5,"done":false,"name":"Lamp","tags":["home","light"]}"#,
      "b": #"{"price":10,"done":true,"name":"Desk","tags":["home"]}"#,
      "c": #"{"price":15.5,"done":1,"name":"Sofa","tags":"home"}"#,
      "d": #"{"price":"10","done":null,"name":"Rug"}"#,
      "e": "{}"
    ])

    #expect(ids(.where("price", .eq, 10), data) == ["b"])
    #expect(ids(.where("price", .ne, 10), data) == ["a", "c"])
    #expect(ids(.where("price", .lt, 10), data) == ["a"])
    #expect(ids(.where("price", .lte, 10), data) == ["a", "b"])
    #expect(ids(.where("price", .gt, 10), data) == ["c"])
    #expect(ids(.where("price", .gte, 10.0), data) == ["b", "c"])
    #expect(ids(.where("price", .eq, "10"), data) == ["d"])
    #expect(ids(.where("name", .gt, "Lamp"), data) == ["c", "d"])
    #expect(ids(.where("name", .in, ["Desk", "Rug", "Bed"]), data) == ["b", "d"])
    #expect(ids(.where("name", .notIn, ["Desk", "Rug"]), data) == ["a", "c"])
    #expect(ids(.where("name", .notIn, [String]()), data) == ["a", "b", "c", "d"])
    #expect(ids(.where("name", .in, [String]()), data).isEmpty)
    #expect(ids(.where("tags", .arrayContains, "home"), data) == ["a", "b"])
  }

  @Test func booleansAreNotNumbersAndNullEqualsOnlyNull() {
    let data = make(["a": #"{"done":false}"#, "b": #"{"done":0}"#, "c": #"{"done":true}"#, "d": #"{"done":1}"#, "e": #"{"done":null}"#, "f": "{}"])

    #expect(ids(.where("done", .eq, false), data) == ["a"])
    #expect(ids(.where("done", .ne, false), data) == ["c"])
    #expect(ids(.where("done", .eq, 1), data) == ["d"])
    #expect(ids(.where("done", .eq, String?.none), data) == ["e"])
    #expect(ids(.where("done", .ne, String?.none), data) == ["a", "b", "c", "d"])
  }

  @Test func aMissingFieldMatchesNothingEvenWhenTheTypeHasADefault() {
    let data = make(["a": "{}", "b": #"{"name":""}"#, "c": #"{"name":"Lamp"}"#])

    #expect(ids(.where("name", .eq, ""), data) == ["b"])
    #expect(ids(.where("name", .ne, "Lamp"), data) == ["b"])
    #expect(ids(.where("name", .notIn, ["Lamp"]), data) == ["b"])
    #expect(ids(.order(by: "name"), data) == ["b", "c"])
  }

  @Test func clausesJoinWithAndAndSeeKeysTheTypeLacks() {
    let data = make(["a": #"{"price":5,"color":"red"}"#, "b": #"{"price":9,"color":"red"}"#, "c": #"{"price":9,"color":"blue"}"#])

    #expect(ids(.where("color", .eq, "red").where("price", .gt, 5), data) == ["b"])
  }

  @Test func theIdIsTheFileNameWhateverTheFileSays() {
    let data = make(["a": #"{"id":"z"}"#, "b": "{}"])

    #expect(ids(.where("id", .in, ["b", "z"]), data) == ["b"])
    #expect(ids(.order(by: "id", descending: true), data) == ["b", "a"])
  }

  @Test func anOrderSortsBothWaysWithTiesById() {
    let data = make(["a": #"{"price":10}"#, "b": #"{"price":9}"#, "c": #"{"price":10}"#, "d": #"{"price":"x"}"#])

    #expect(ids(.order(by: "price"), data) == ["b", "a", "c", "d"])
    #expect(ids(.order(by: "price", descending: true), data) == ["d", "a", "c", "b"])
    #expect(ids(.order(by: "price").limit(2), data) == ["b", "a"])
  }

  @Test func anUnorderedQueryPagesByIdUntilNoneAreLeft() {
    let data = make(Dictionary(uniqueKeysWithValues: (0..<5).map { ("r\($0)", #"{"done":\#($0 != 1)}"#) }))
    let query = RecordQuery.where("done", .eq, true).limit(2)
    let first = data.page(query, in: "items", as: Item.self)
    let second = data.page(query, after: first.nextCursor, in: "items", as: Item.self)

    #expect(first.records.map(\.id) == ["r0", "r2"])
    #expect(first.nextCursor == "r2")
    #expect(second.records.map(\.id) == ["r3", "r4"])
    #expect(second.nextCursor == nil)
  }

  @Test func aSortedQueryIsOnePage() {
    let data = make(["a": #"{"price":1}"#, "b": #"{"price":2}"#])
    let page = data.page(.order(by: "price").limit(1), in: "items", as: Item.self)

    #expect(page.records.map(\.id) == ["a"])
    #expect(page.nextCursor == nil)
    #expect(data.page(.order(by: "price"), after: "a", in: "items", as: Item.self).records.isEmpty)
    #expect(host.lines == ["items shows nothing because a sorted query has no next page."])
  }

  @Test func theLimitIsAHundredUnlessSetAndAThousandAtMost() {
    let data = make(Dictionary(uniqueKeysWithValues: (0..<1005).map { (String(format: "r%04d", $0), "{}") }))

    #expect(ids(RecordQuery(), data).count == 100)
    #expect(ids(.limit(1000), data).count == 1000)
    #expect(host.lines.isEmpty)
    #expect(ids(.limit(1001), data).isEmpty)
    #expect(ids(.limit(0), data).isEmpty)
    #expect(host.lines.count == 1)
  }

  @Test func aQueryThatCannotRunReadsEmptyAndLogsOnce() {
    let data = make(["a": #"{"price":5}"#])
    let ten = (0..<10).reduce(RecordQuery()) { query, _ in query.where("price", .eq, 5) }

    #expect(ids(ten, data) == ["a"])
    #expect(ids(ten.where("price", .eq, 5), data).isEmpty)
    #expect(ids(ten.where("price", .eq, 5), data).isEmpty)
    #expect(host.lines == ["items shows nothing because a query takes at most 10 where clauses."])
    #expect(ids(.where("price", .in, 5), data).isEmpty)
    #expect(ids(.where("price", .eq, Double.infinity), data).isEmpty)
    #expect(host.lines.count == 3)
  }

  @Test func aQueryFollowsFilesAndUnsavedEdits() {
    let data = make(["a": #"{"name":"Lamp"}"#])
    let query = RecordQuery.where("name", .eq, "Desk")

    #expect(ids(query, data).isEmpty)

    data.setFileChanges(["items/b.json": Data(#"{"name":"Desk"}"#.utf8)], failures: [:], listingFailure: nil, revision: 1)
    #expect(ids(query, data) == ["b"])

    data.setRecord(Item(id: "a", name: "Desk"), in: "items")
    #expect(!data.unsaved.isEmpty)
    #expect(ids(query, data) == ["a", "b"])

    data.removeRecord("b", from: "items", as: Item.self)
    #expect(ids(query, data) == ["a"])
  }
}
