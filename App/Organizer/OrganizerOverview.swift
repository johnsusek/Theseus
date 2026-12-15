import Charts
import ClaudeWorkspace
import SwiftUI

/// What a new conversation costs before its first prompt: the total against the context window, one stacked bar of what is always
/// loaded, and the same categories as rows, largest first. Instructions, Skills and the MCP rows open their section.
struct OrganizerOverview: View {
  let baseline: UserScope.Baseline
  let open: (OrganizerSection) -> Void

  private let colors: [Color] = [.blue, .purple, .pink, .orange, .yellow, .green, .teal, .gray]
  private var categories: [UserScope.Baseline.Category] { baseline.categories.filter { $0.kind == "used" }.sorted { $0.tokens > $1.tokens } }

  var body: some View {
    let categories = categories
    let names = categories.map(title)

    Form {
      Section {
        VStack(alignment: .leading, spacing: 10) {
          HStack(alignment: .firstTextBaseline) {
            Text(.organizerTotal(used: baseline.totalTokens.formatted(), limit: baseline.maxTokens.formatted())).font(.title3)
            Spacer()
            Text(baseline.model).foregroundStyle(.secondary).textSelection(.enabled)
          }

          Chart(categories, id: \.id) { category in
            BarMark(x: .value(String(localized: .organizerColumnTokens), category.tokens), y: .value("", ""))
              .foregroundStyle(by: .value(String(localized: .organizerSectionOverview), title(category)))
          }
          .chartForegroundStyleScale(domain: names, range: names.indices.map { colors[$0 % colors.count] })
          .chartXScale(domain: 0...max(categories.map(\.tokens).reduce(0, +), 1))
          .chartXAxis(.hidden)
          .chartYAxis(.hidden)
          .chartLegend(.hidden)
          .frame(height: 24)
        }
        .padding(.vertical, 4)
      }

      Section {
        ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
          row(category, color: colors[index % colors.count])
        }
      }
    }
    .formStyle(.grouped)
  }

  @ViewBuilder private func row(_ category: UserScope.Baseline.Category, color: Color) -> some View {
    let label = LabeledContent {
      HStack(spacing: 6) {
        Text(category.tokens.formatted()).monospacedDigit()
        if section(of: category) != nil { Image(systemName: "chevron.forward").foregroundStyle(.tertiary) }
      }
    } label: {
      Label { Text(title(category)) } icon: { Image(systemName: "square.fill").foregroundStyle(color) }
    }

    if let section = section(of: category) {
      Button { open(section) } label: { label.contentShape(Rectangle()) }.buttonStyle(.plain)
    } else {
      label
    }
  }

  private func title(_ category: UserScope.Baseline.Category) -> String {
    switch category.id {
    case "system_prompt": String(localized: .organizerCategorySystemPrompt)
    case "system_tools": String(localized: .organizerCategorySystemTools)
    case "mcp_tools": String(localized: .organizerCategoryMcpTools)
    case "mcp_instructions": String(localized: .organizerCategoryMcpInstructions)
    case "memory_files": String(localized: .organizerCategoryInstructions)
    case "skills": String(localized: .organizerCategorySkills)
    case "custom_agents": String(localized: .organizerSectionSubagents)
    default: category.name
    }
  }

  private func section(of category: UserScope.Baseline.Category) -> OrganizerSection? {
    switch category.id {
    case "memory_files": .instructions
    case "skills": .skills
    case "custom_agents": .subagents
    case "mcp_tools", "mcp_instructions": .servers
    default: nil
    }
  }
}
