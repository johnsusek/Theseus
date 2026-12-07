import Foundation
import Testing

struct ArtifactListTests {
  /// Two pages cut from a real response, with the titles replaced.
  let pages: [ArtifactListPage] = {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/artifacts-list.json")
    let data = (try? Data(contentsOf: url)) ?? Data()
    let raw = (try? JSONSerialization.jsonObject(with: data) as? [Any]) ?? []

    return raw.compactMap { page in (try? JSONSerialization.data(withJSONObject: page)).flatMap { try? ArtifactListPage.decode($0) } }
  }()

  var rows: [ArtifactRow] { pages.flatMap(\.artifacts) }

  func row(_ title: String) -> ArtifactRow? { rows.first { $0.title == title } }

  @Test func decodesTheFixtureWithOptionalFieldsAndBothDateForms() throws {
    #expect(pages.count == 2)
    #expect(pages.map(\.nextPageToken) == ["page-2", nil])
    #expect(rows.count == 7)

    let planner = try #require(row("Sunrise Planner"))
    let menu = try #require(row("Café Menu"))
    let draft = try #require(row("Résumé Draft"))

    #expect(planner.isPinned && planner.typeTitle == nil)
    #expect(planner.openURL.absoluteString.hasPrefix("https://claude.ai/artifact/"))
    #expect(planner.updatedAt == Date(timeIntervalSince1970: 1_796_656_146))
    #expect(menu.typeTitle == "Docs")
    #expect(draft.lastViewedAt == nil && !draft.isPinned)
    #expect(row("Unused")?.isEmpty == true)
  }

  @Test func decodesFractionalSeconds() throws {
    let json = #"{"artifacts": [{"id": "a", "open_url": "https://claude.ai/artifact/a", "title": "A", "rel": "mine", "updated_at": "2026-11-29T18:10:42.747272Z"}]}"#
    let page = try ArtifactListPage.decode(Data(json.utf8))

    #expect(page.nextPageToken == nil)
    #expect(abs((page.artifacts.first?.updatedAt.timeIntervalSince1970 ?? 0) - 1_795_975_842.747) < 0.01)
  }

  @Test func groupsPinnedFirstInServerOrderAndLeavesOutEmptyGroupsAndBlankArtifacts() {
    let sections = artifactSections(rows)

    #expect(sections.map(\.group) == [.pinned, .mine])
    #expect(sections[0].rows.map(\.title) == ["Sunrise Planner", "Café Menu"])
    #expect(sections[1].rows.map(\.title) == ["Release Checklist", "Brand Board", "Résumé Draft", "Trip Map"])
  }

  @Test func filtersTitlesIgnoringCaseAndDiacriticsAndKeepsGroups() {
    let sections = artifactSections(rows, matching: " cafe ")

    #expect(sections.map(\.group) == [.pinned])
    #expect(sections.first?.rows.map(\.title) == ["Café Menu"])
    #expect(artifactSections(rows, matching: "RESUME").flatMap(\.rows).map(\.title) == ["Résumé Draft"])
    #expect(artifactSections(rows, matching: "nothing like it").isEmpty)
  }

  @Test func pagingJoinsPagesForMineThenShared() async throws {
    var calls: [String] = []
    let fetched = try await fetchAllArtifacts { rel, token in
      calls.append("\(rel):\(token ?? "-")")
      return rel == "mine" ? pages[token == nil ? 0 : 1] : ArtifactListPage.empty
    }

    #expect(calls == ["mine:-", "mine:page-2", "shared:-"])
    #expect(fetched.map(\.id) == rows.map(\.id))
  }

  @Test func mapsFailures() throws {
    #expect(ArtifactsFailure(status: 200, body: Data()) == nil)
    #expect(ArtifactsFailure(status: 401, body: Data("unauthorized\n".utf8)) == .signInExpired)
    #expect(ArtifactsFailure(status: 403, body: Data("session-credential callers only\n".utf8)) == .status(403, "session-credential callers only"))
    #expect(ArtifactsFailure(status: 404, body: Data(#"{"type":"error","error":{"type":"not_found_error","message":"Not found"}}"#.utf8)) == .status(404, "Not found"))
    #expect(throws: DecodingError.self) { try ArtifactListPage.decode(Data("<html>".utf8)) }
  }
}

extension ArtifactListPage {
  static let empty = try! ArtifactListPage.decode(Data(#"{"artifacts": []}"#.utf8))
}
