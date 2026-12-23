import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A launch.json server or tasks.json task of one project as the Run pane lists it, read when the row is made, or a file that can't
/// be read.
@MainActor
struct ProjectsServer {
  let project: URL
  let projectName: String
  /// Why the project's launch.json or tasks.json can't be read, for the row that stands in for what they hold.
  let problem: String?
  /// The server or task and its latest run as the Run list shows them.
  let entry: WindowServers.Entry
  let command: String

  init(project: URL, projectName: String, job: PreviewServers.JobID, configuration: LaunchFiles.Configuration? = nil, task: VSCodeTask? = nil, run: PreviewServers.Run? = nil, problem: String? = nil) {
    self.project = project
    self.projectName = projectName
    self.problem = problem
    entry = WindowServers.Entry(id: job, run: run, configured: configuration != nil || task != nil, configuredAddress: configuration?.address)
    command = (configuration?.command ?? task?.command)?.joined(separator: " ") ?? run?.commandLine.map { String($0.trimmingPrefix("$ ")) } ?? ""
  }

  var job: PreviewServers.JobID { entry.id }

  var name: String { job.name }

  /// Unique across projects, and between a server and a task of one name.
  var id: String { "\(project.path)\n\(job.isTask ? "task" : "server")\n\(name)" }

  var port: String { entry.address.flatMap { URL(string: $0)?.port }.map(String.init) ?? "" }

  var mark: Mark {
    if problem != nil { return Mark(symbol: "exclamationmark.triangle.fill", tint: .systemRed, size: 10, label: String(localized: .serverFailed)) }

    let look = entry.mark
    return Mark(symbol: look.symbol, tint: look.color, size: 10, label: look.label)
  }

  /// Whether the row is a server or a task; nothing for a file that can't be read.
  var kindMark: Mark? {
    guard problem == nil else { return nil }

    return job.isTask ? Mark(symbol: "hammer", label: String(localized: .projectsRunKindTask)) : Mark(symbol: "server.rack", label: String(localized: .projectsRunKindServer))
  }
}

/// Every project's servers and tasks: each launch.json's servers in its order, then the servers still running after their
/// configuration went, then the tasks.json tasks, with the projects by name. `scanned` holds the files of projects no window watches.
/// Projects match by path, since a window's URL for one can end in a slash where the workspace's doesn't; a row takes the URL of the
/// project's window or run, so a start there finds the runs they started.
@MainActor
func projectsServers(_ projects: [Project], runner: PreviewServers, scanned: [String: PreviewServers.Offer]) -> [ProjectsServer] {
  var folders: [String: (url: URL, name: String)] = [:]

  for project in projects { folders[project.path.path] = (project.path.standardizedFileURL, project.name) }

  for url in Array(runner.offers.keys) + runner.runs.map(\.project) { folders[url.path] = (url, folders[url.path]?.name ?? url.lastPathComponent) }

  let offers = scanned.merging(runner.offers.map { ($0.key.path, $0.value) }) { _, watched in watched }
  let ordered = folders.sorted { first, second in
    let order = first.value.name.localizedStandardCompare(second.value.name)
    return order == .orderedSame ? first.key < second.key : order == .orderedAscending
  }

  return ordered.flatMap { path, folder in
    let latest = Dictionary(runner.runs.filter { $0.project.path == path }.map { ($0.job, $0) }) { _, recent in recent }
    let offer = offers[path]
    var seen: Set<PreviewServers.JobID> = []
    var servers = offer?.problem.map { [ProjectsServer(project: folder.url, projectName: folder.name, job: .server(String(localized: .serverProblemTitle)), problem: $0)] } ?? []

    for configuration in offer?.configurations ?? [] where seen.insert(.server(configuration.name)).inserted {
      servers.append(ProjectsServer(project: folder.url, projectName: folder.name, job: .server(configuration.name), configuration: configuration, run: latest[.server(configuration.name)]))
    }

    for run in latest.values.sorted(by: { $0.started < $1.started }) where !run.job.isTask && run.isRunning && seen.insert(run.job).inserted {
      servers.append(ProjectsServer(project: folder.url, projectName: folder.name, job: run.job, run: run))
    }

    for task in offer?.tasks ?? [] where seen.insert(.task(task.name)).inserted {
      servers.append(ProjectsServer(project: folder.url, projectName: folder.name, job: .task(task.name), task: task, run: latest[.task(task.name)]))
    }

    return servers
  }
}
