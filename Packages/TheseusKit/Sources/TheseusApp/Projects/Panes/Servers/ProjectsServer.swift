import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A launch.json server of one project as the Servers pane lists it, read when the row is made, or a launch.json that can't be read.
@MainActor
struct ProjectsServer {
  let project: URL
  let projectName: String
  let name: String
  let run: PreviewServers.Run?
  /// Why the project's launch.json can't be read, for the row that stands in for its servers.
  let problem: String?
  /// The run's state as the Run list shows it.
  let state: ServerListRow
  /// The running server's address, else the configured one.
  let address: String?
  let command: String

  init(project: URL, projectName: String, name: String, configuration: LaunchFiles.Configuration? = nil, run: PreviewServers.Run? = nil, problem: String? = nil) {
    let entry = WindowServers.Entry(id: .server(name), run: run, configured: configuration != nil, configuredAddress: configuration?.address)
    self.project = project
    self.projectName = projectName
    self.name = name
    self.run = run
    self.problem = problem
    state = ServerListRow(entry)
    address = entry.address
    command = configuration?.command?.joined(separator: " ") ?? run?.commandLine.map { String($0.trimmingPrefix("$ ")) } ?? ""
  }

  /// Unique across projects.
  var id: String { "\(project.path)\n\(name)" }

  var port: String { address.flatMap { URL(string: $0)?.port }.map(String.init) ?? "" }

  var mark: Mark {
    if problem != nil { return Mark(symbol: "exclamationmark.triangle.fill", tint: .systemRed, size: 10, label: String(localized: .serverFailed)) }

    let look = state.mark
    return Mark(symbol: look.symbol, tint: look.color, size: 10, label: look.label)
  }
}

/// Every project's servers: each launch.json's in its order, then the ones still running after their configuration went, with the
/// projects by name. `scanned` holds the launch.json of projects no window watches. Projects match by path, since a window's URL for
/// one can end in a slash where the workspace's doesn't; a row takes the URL of the project's window or run, so a start there finds
/// the runs they started.
@MainActor
func projectsServers(_ projects: [Project], runner: PreviewServers, scanned: [String: PreviewServers.Offer]) -> [ProjectsServer] {
  let runs = runner.runs.filter { !$0.job.isTask }
  var folders: [String: (url: URL, name: String)] = [:]

  for project in projects { folders[project.path.path] = (project.path.standardizedFileURL, project.name) }

  for url in Array(runner.offers.keys) + runs.map(\.project) { folders[url.path] = (url, folders[url.path]?.name ?? url.lastPathComponent) }

  let offers = scanned.merging(runner.offers.map { ($0.key.path, $0.value) }) { _, watched in watched }
  let ordered = folders.sorted { first, second in
    let order = first.value.name.localizedStandardCompare(second.value.name)
    return order == .orderedSame ? first.key < second.key : order == .orderedAscending
  }

  return ordered.flatMap { path, folder in
    let latest = Dictionary(runs.filter { $0.project.path == path }.map { ($0.name, $0) }) { _, recent in recent }
    let offer = offers[path]
    var seen: Set<String> = []
    var servers = offer?.problem.map { [ProjectsServer(project: folder.url, projectName: folder.name, name: String(localized: .serverProblemTitle), problem: $0)] } ?? []

    for configuration in offer?.configurations ?? [] where seen.insert(configuration.name).inserted {
      servers.append(ProjectsServer(project: folder.url, projectName: folder.name, name: configuration.name, configuration: configuration, run: latest[configuration.name]))
    }

    for run in latest.values.sorted(by: { $0.started < $1.started }) where run.isRunning && seen.insert(run.name).inserted {
      servers.append(ProjectsServer(project: folder.url, projectName: folder.name, name: run.name, run: run))
    }

    return servers
  }
}
