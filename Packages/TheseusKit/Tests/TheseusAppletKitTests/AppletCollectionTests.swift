import Foundation
import Testing
import TheseusCore
@_spi(Host) import TheseusAppletKit

private struct Size: Codable, Equatable {
  var width = 1.0
  var depth = 2.0
}

private struct Item: AppletRecord, Equatable {
  var id = ""
  var name = ""
  var value = 0.0
  var size = Size()
  var note: String?
}

/// Theseus as the kit sees it: the folder's files, with each save written and sent back as a change.
@MainActor
private final class Host: AppletHost {
  var disk: [String: Data] = [:]
  var lines: [String] = []
  weak var data: AppletData?
  /// Whether a save is sent back as a change at once; Theseus sends it later.
  var echoes = true
  private var revision = 0

  func log(_ line: String) { lines.append(line) }

  func keepDrafts(_ drafts: Data) {}

  func request(_ request: ContextRequest) async throws -> Data { Data() }

  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws { try save(name, data, expected) }

  func remove(_ name: String, replacing expected: Data?) async throws { try save(name, nil, expected) }

  /// A file changed on disk by someone else, as Theseus would send it.
  func edit(_ name: String, _ text: String?) {
    disk[name] = text.map { Data($0.utf8) }
    send(name)
  }

  private func save(_ name: String, _ body: Data?, _ expected: Data?) throws {
    guard disk[name] == expected else { throw CocoaError(.fileWriteUnknown) }

    disk[name] = body

    if echoes { send(name) }
  }

  private func send(_ name: String) {
    revision += 1
    data?.setFileChanges([name: disk[name]], failures: [:], listingFailure: nil, revision: revision)
  }

  func json(_ name: String) throws -> [String: Any]? {
    guard let data = disk[name] else { return nil }

    return try JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
}

@MainActor
@Suite struct AppletCollectionTests {
  private func make(_ files: [String: String]) -> (AppletData, Host) {
    let host = Host()
    let data = AppletData(host: host)

    host.data = data
    host.disk = files.mapValues { Data($0.utf8) }
    data.setFiles(host.disk, failures: [:], listingFailure: nil, revision: 0)
    return (data, host)
  }

  private func settle(_ data: AppletData) async {
    for _ in 0..<200 where !data.unsaved.isEmpty { await Task.yield() }
  }

  @Test func aFileLaysOverTheDefaultsAndTakesItsIdFromItsName() {
    let (data, _) = make(["items/b.json": #"{"id":"a","name":"Lamp","size":{"depth":5}}"#, "items/a.json": "{}", "notes.json": "[]"])
    let items = data.records("items", as: Item.self)

    #expect(items.map(\.id) == ["a", "b"])
    #expect(items[1] == Item(id: "b", name: "Lamp", value: 0, size: Size(width: 1, depth: 5), note: nil))
  }

  @Test func aRecordThatDoesNotDecodeIsNotShownNorWrittenOver() async throws {
    let bad = #"{"name":"Lamp","value":"high"}"#
    let (data, host) = make(["items/a.json": bad, "items/b.json": "{}"])

    #expect(data.records("items", as: Item.self).map(\.id) == ["b"])

    data.setRecord(Item(id: "a", name: "Fixed"), in: "items")
    data.removeRecord("a", from: "items", as: Item.self)
    await settle(data)

    #expect(host.disk["items/a.json"] == Data(bad.utf8))
    #expect(host.lines.contains { $0.contains("items/a.json does not decode") })

    let report = data.loadReport().collections[0]
    #expect(report.records == 1)
    #expect(report.undecodable.map(\.path) == ["items/a.json"])
    #expect(report.undecodable.map(\.reason) == ["expected Double at value"])
  }

  @Test func aWriteKeepsKeysTheTypeDoesNotHaveAndDropsANilOptional() async throws {
    let (data, host) = make(["items/a.json": #"{"name":"Lamp","color":"red","note":"old","size":{"width":3,"depth":4}}"#])
    var item = try #require(data.records("items", as: Item.self).first)

    item.name = "Desk"
    item.note = nil
    data.setRecord(item, in: "items")
    await settle(data)

    let written = try #require(try host.json("items/a.json"))
    #expect(written["name"] as? String == "Desk")
    #expect(written["color"] as? String == "red")
    #expect(written["note"] == nil)
    #expect(written.keys.sorted() == ["color", "id", "name", "size", "value"])
    #expect(data.records("items", as: Item.self).first?.name == "Desk")
  }

  @Test func insertGivesNewIdsInOrderAndRemoveDeletesTheFile() async throws {
    let (data, host) = make([:])
    let first = data.insertRecord(Item(name: "One"), in: "items")
    let second = data.insertRecord(Item(name: "Two"), in: "items")

    #expect(first.count == 10 && second.count == 10)
    #expect(first < second)
    #expect(data.records("items", as: Item.self).map(\.name) == ["One", "Two"])

    await settle(data)
    #expect(host.disk.keys.sorted() == ["items/\(first).json", "items/\(second).json"])

    data.removeRecord(first, from: "items", as: Item.self)
    #expect(data.records("items", as: Item.self).map(\.name) == ["Two"])

    await settle(data)
    #expect(host.disk.keys.sorted() == ["items/\(second).json"])
  }

  @Test func aFileWrittenOutsideShowsAndTheReportCountsUnknownKeys() {
    let (data, host) = make(["items/a.json": #"{"color":"red"}"#])

    #expect(data.records("items", as: Item.self).count == 1)

    host.edit("items/b.json", #"{"name":"New","color":"blue","shelf":2}"#)
    #expect(data.records("items", as: Item.self).map(\.name) == ["", "New"])

    host.edit("items/a.json", nil)
    #expect(data.records("items", as: Item.self).map(\.id) == ["b"])

    host.edit("items/c.json", #"{"tag":1}"#)
    let report = data.loadReport()
    #expect(report.collections.map(\.name) == ["items"])
    #expect(report.collections[0].records == 2)
    #expect(report.collections[0].unknownKeys == ["color": 1, "shelf": 1, "tag": 1])
  }

  @Test func aBindingWritesTheRecordWithItsId() async throws {
    let (data, host) = make(["items/a.json": #"{"name":"Lamp"}"#])
    let binding = AppletCollection<Item>.Records(data: data, collection: "items").binding(for: "a")

    binding.wrappedValue.name = "Desk"
    await settle(data)

    #expect(try host.json("items/a.json")?["name"] as? String == "Desk")
    #expect(binding.wrappedValue.id == "a")
  }

  @Test func aSavedRecordReadsAsWrittenBeforeItsChangeComesBack() async throws {
    let (data, host) = make(["items/a.json": #"{"name":"Lamp"}"#])
    let binding = AppletCollection<Item>.Records(data: data, collection: "items").binding(for: "a")

    host.echoes = false
    binding.wrappedValue.name = "Desk"
    await settle(data)

    #expect(binding.wrappedValue.name == "Desk")
  }

  @Test func namesThatCannotBeACollectionReadEmptyAndLogOnce() {
    let (data, host) = make(["attachments/a.json": "{}"])

    #expect(data.records("attachments", as: Item.self).isEmpty)
    #expect(data.records("Items", as: Item.self).isEmpty)
    #expect(data.records("Items", as: Item.self).isEmpty)
    #expect(host.lines.count == 2)
  }

  @Test func idsSortByTime() {
    #expect(RecordCoding.id(milliseconds: 1_766_000_000_000, random: 35) < RecordCoding.id(milliseconds: 1_766_000_000_001, random: 0))
    #expect(RecordCoding.id(milliseconds: 35, random: 1) == "00000000z1")
  }
}
