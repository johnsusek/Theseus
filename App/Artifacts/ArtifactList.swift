import Foundation

/// One hosted artifact from `GET /api/frame/artifacts`.
struct ArtifactRow: Decodable, Equatable, Identifiable {
  let id: String
  let openURL: URL
  let title: String
  let rel: String
  let isPinned: Bool
  let isEmpty: Bool
  let typeTitle: String?
  let updatedAt: Date
  let lastViewedAt: Date?

  private enum CodingKeys: String, CodingKey {
    case id, title, rel, starred, empty
    case openURL = "open_url", typeTitle = "type_title", updatedAt = "updated_at", lastViewedAt = "last_viewed_at"
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    id = try container.decode(String.self, forKey: .id)
    openURL = try container.decode(URL.self, forKey: .openURL)
    title = try container.decode(String.self, forKey: .title)
    rel = try container.decode(String.self, forKey: .rel)
    isPinned = try container.decodeIfPresent(Bool.self, forKey: .starred) ?? false
    isEmpty = try container.decodeIfPresent(Bool.self, forKey: .empty) ?? false
    typeTitle = try container.decodeIfPresent(String.self, forKey: .typeTitle)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    lastViewedAt = try container.decodeIfPresent(Date.self, forKey: .lastViewedAt)
  }
}

/// One response page of the list.
struct ArtifactListPage: Decodable {
  let artifacts: [ArtifactRow]
  let nextPageToken: String?

  private enum CodingKeys: String, CodingKey {
    case artifacts, nextPageToken = "next_page_token"
  }

  /// The service writes whole seconds on most dates and fractional seconds on some.
  static func decode(_ data: Data) throws -> ArtifactListPage {
    let decoder = JSONDecoder()

    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)

      if let date = try? Date(text, strategy: .iso8601) ?? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }

      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
    }
    return try decoder.decode(ArtifactListPage.self, from: data)
  }
}

enum ArtifactGroup: CaseIterable {
  case pinned, mine, shared

  var title: String {
    switch self {
    case .pinned: String(localized: .artifactsGroupPinned)
    case .mine: String(localized: .artifactsGroupMine)
    case .shared: String(localized: .artifactsGroupShared)
    }
  }
}

struct ArtifactSection: Equatable {
  let group: ArtifactGroup
  let rows: [ArtifactRow]
}

/// The sidebar's groups in the server's order, pinned rows first, keeping only titles that contain `query` and leaving out empty groups.
/// Blank artifacts are left out, as the claude.ai gallery leaves them out.
func artifactSections(_ rows: [ArtifactRow], matching query: String = "") -> [ArtifactSection] {
  let query = query.trimmingCharacters(in: .whitespaces)
  let shown = rows.filter { !$0.isEmpty && (query.isEmpty || $0.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil) }

  return ArtifactGroup.allCases.compactMap { group in
    let members = shown.filter { row in
      switch group {
      case .pinned: row.isPinned
      case .mine: !row.isPinned && row.rel != "shared"
      case .shared: !row.isPinned && row.rel == "shared"
      }
    }

    return members.isEmpty ? nil : ArtifactSection(group: group, rows: members)
  }
}

/// Every row the account sees: each page of `rel=mine`, then of `rel=shared`. `fetch` takes the rel and the page token.
func fetchAllArtifacts(_ fetch: (String, String?) async throws -> ArtifactListPage) async throws -> [ArtifactRow] {
  var rows: [ArtifactRow] = []

  for rel in ["mine", "shared"] {
    var token: String?

    repeat {
      let page = try await fetch(rel, token)

      rows += page.artifacts
      token = page.nextPageToken
    } while token != nil
  }

  return rows
}

enum ArtifactsFailure: Error, Equatable {
  /// The Keychain read failed or held no access token; the tool's message.
  case notSignedIn(String)
  case signInExpired
  case status(Int, String)
  case other(String)

  /// The failure for a response's status and body, nil for a success.
  init?(status: Int, body: Data) {
    if (200..<300).contains(status) { return nil }

    if status == 401 {
      self = .signInExpired
      return
    }

    // Some errors come as `{"error": {"message": ...}}` and some as plain text.
    struct Envelope: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
    let message = (try? JSONDecoder().decode(Envelope.self, from: body))?.error.message ?? String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

    self = .status(status, message)
  }

  var headline: String {
    if case .notSignedIn = self { return String(localized: .artifactsNotSignedIn) }

    return String(localized: .artifactsFetchFailed)
  }

  var detail: String {
    switch self {
    case .notSignedIn(let message): message
    case .signInExpired: String(localized: .artifactsSignInExpired)
    case .status(let status, let message): String(localized: .artifactsStatus(status: status, message: message))
    case .other(let message): message
    }
  }
}
