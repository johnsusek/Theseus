import ClaudeWorkspace
import SwiftUI

/// What a row with no file says about itself, each value selectable: an MCP server's definition and status, or a built-in's name and
/// description. Environment and header values are never read, so only their names show.
struct OrganizerForm: View {
  let content: Content

  struct Content: Equatable {
    var fields: [Field]
    var tools: [UserScope.Server.Tool] = []

    struct Field: Equatable {
      let title: String
      let value: String

      init(_ title: LocalizedStringResource, _ value: String) {
        self.title = String(localized: title)
        self.value = value
      }
    }

    init(fields: [Field], tools: [UserScope.Server.Tool] = []) {
      self.fields = fields
      self.tools = tools
    }

    init(_ server: UserScope.Server) {
      let fields: [Field] = [
        .init(.organizerColumnName, server.name),
        .init(.organizerColumnStatus, server.status.map { serverStatusStyle($0).title ?? String(localized: .organizerConnected) } ?? ""),
        .init(.organizerFormError, server.error ?? ""),
        .init(.organizerColumnKind, OrganizerSection.title(of: server.kind)),
        .init(.organizerColumnCommand, server.command),
        .init(.organizerFormArguments, server.arguments.joined(separator: " ")),
        .init(.organizerFormAddress, server.address),
        .init(.organizerFormEnvironment, server.environmentKeys.joined(separator: ", ")),
        .init(.organizerFormHeaders, server.headerKeys.joined(separator: ", ")),
        .init(.organizerFormDeferredTools, server.deferredTokens.map { String(localized: .organizerTokens(count: $0)) } ?? ""),
        .init(.organizerFormDefinedIn, server.definedIn.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
      ]

      self.init(fields: fields.filter { !$0.value.isEmpty }, tools: server.tools ?? [])
    }
  }

  var body: some View {
    Form {
      Section {
        ForEach(content.fields, id: \.title) { field in
          LabeledContent(field.title) { Text(field.value).textSelection(.enabled) }
        }
      }

      if !content.tools.isEmpty {
        Section(String(localized: .organizerColumnTools)) {
          ForEach(content.tools, id: \.name) { tool in
            LabeledContent(tool.name) { Text(tool.summary).textSelection(.enabled) }
          }
        }
      }
    }
    .formStyle(.grouped)
  }
}
