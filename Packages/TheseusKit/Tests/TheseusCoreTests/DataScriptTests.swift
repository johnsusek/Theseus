import ClaudeEngine
import Foundation
import Testing
@testable import TheseusCore

@Suite struct DataScriptTests {
  private func records(_ count: Int, room: (Int) -> String = { _ in "a" }) -> [JSONValue] {
    (0..<count).map { index in ["id": .string("r\(index)"), "room": .string(room(index)), "old": .number(Double(index))] }
  }

  @Test func countsByField() async throws {
    let items = records(6) { $0 % 3 == 0 ? "kitchen" : "attic" }
    let result = try await DataScript.query("var counts = {}; records.forEach(function (item) { counts[item.room] = (counts[item.room] || 0) + 1 }); return counts", over: items)

    #expect(try JSONDecoder().decode([String: Int].self, from: Data(result.utf8)) == ["kitchen": 2, "attic": 4])
  }

  @Test func renamesAFieldAcrossManyRecords() async throws {
    let update = try await DataScript.update("record.age = record.old; delete record.old; return record", over: records(500))

    #expect(update.changed.count == 500)
    #expect(update.deleted.isEmpty)
    #expect(update.unchanged == 0)

    #expect(update.changed[0]["old"] == nil)
    #expect(update.changed[0]["age"] == .number(0))
  }

  @Test func deletesAndKeeps() async throws {
    let update = try await DataScript.update("if (record.id === 'r1') return null; if (record.id === 'r2') { record.room = 'b'; return record }", over: records(4))

    #expect(update.deleted == ["r1"])
    #expect(update.changed.count == 1)
    #expect(update.unchanged == 2)
  }

  @Test func returningTheRecordUnchangedCountsAsUnchanged() async throws {
    let update = try await DataScript.update("return record", over: records(3))

    #expect(update.changed.isEmpty)
    #expect(update.unchanged == 3)
  }

  @Test func changingAnIdIsRefused() async throws {
    await #expect(throws: ToolFailure.self) { try await DataScript.update("record.id = 'x'; return record", over: records(2)) }
  }

  @Test(arguments: ["return 5", "return [record]", "return 'text'"])
  func aResultThatIsNotAnObjectIsRefused(_ body: String) async throws {
    await #expect(throws: ToolFailure.self) { try await DataScript.update(body, over: records(2)) }
  }

  @Test func anEndlessLoopEndsAtTheLimit() async throws {
    let start = ContinuousClock.now

    await #expect(throws: ToolFailure.self) { try await DataScript.query("while (true) {}", over: records(1)) }
    #expect(ContinuousClock.now - start < .seconds(15))
  }

  @Test func aScriptCannotReadFiles() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "data-script-\(UUID().uuidString).txt")
    try Data("secret".utf8).write(to: file)
    defer { do { try FileManager.default.removeItem(at: file) } catch { Issue.record(error) } }

    for path in [file.path, "/etc/hosts", NSHomeDirectory() + "/.zshrc"] {
      do {
        _ = try await DataScript.query("return read(\(path.debugDescription))", over: records(1))
        Issue.record("read \(path)")
      } catch {
        #expect(error.localizedDescription.contains("Could not open file"))
      }
    }
  }

  @Test func outputOverTheCapIsRefused() async throws {
    await #expect(throws: ToolFailure.self) { try await DataScript.query("return 'x'.repeat(200000)", over: records(1)) }
  }

  @Test func aScriptErrorSaysWhy() async throws {
    do {
      _ = try await DataScript.query("return nothing.here", over: records(1))
      Issue.record("did not throw")
    } catch {
      #expect(error.localizedDescription.contains("nothing"))
    }
  }
}
