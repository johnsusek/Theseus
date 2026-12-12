import Foundation
import Network

/// Serves one local artifact on its port, on both loopback addresses so `localhost` answers whichever one a browser tries first.
/// Traffic is one person's page, so everything runs on the main queue.
@MainActor
public final class ArtifactServer {
  public let artifact: LocalArtifact
  private var listeners: [NWListener] = []
  private var streams: [ObjectIdentifier: NWConnection] = [:]

  public init(_ artifact: LocalArtifact) { self.artifact = artifact }

  public func start() throws {
    guard let port = NWEndpoint.Port(rawValue: UInt16(artifact.manifest.port)) else { throw ToolFailure("Port \(artifact.manifest.port) is out of range.") }

    for host in ["127.0.0.1", "::1"] {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
      parameters.allowLocalEndpointReuse = true
      let listener = try NWListener(using: parameters)
      listener.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
      listener.stateUpdateHandler = { [name = artifact.manifest.name] state in
        if case .failed(let error) = state { log.error("Artifact \(name, privacy: .public) stopped listening on \(host, privacy: .public): \(error, privacy: .public)") }
      }
      listener.start(queue: .main)
      listeners.append(listener)
    }

    Task { [weak self, folder = artifact.folder] in
      for await _ in treeChanges(in: folder) { self?.broadcast() }
    }
  }

  private func accept(_ connection: NWConnection) {
    connection.start(queue: .main)
    receive(on: connection, buffer: Data())
  }

  private func receive(on connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, isComplete, error in
      MainActor.assumeIsolated {
        let data = buffer + (chunk ?? Data())

        guard let self, error == nil, data.count <= 16 << 20 else { return connection.cancel() }

        if let request = ArtifactRequest.parse(data) { return self.answer(request, on: connection) }

        if isComplete { return connection.cancel() }

        self.receive(on: connection, buffer: data)
      }
    }
  }

  private func answer(_ request: ArtifactRequest, on connection: NWConnection) {
    let reply = ArtifactRoutes.reply(to: request, folder: artifact.folder, port: artifact.manifest.port)

    guard case .response(_, _, let body) = reply else {
      let id = ObjectIdentifier(connection)
      streams[id] = connection
      connection.stateUpdateHandler = { [weak self] state in
        if case .cancelled = state { MainActor.assumeIsolated { _ = self?.streams.removeValue(forKey: id) } }
        if case .failed = state { connection.cancel() }
      }
      connection.send(content: reply.head, completion: .contentProcessed { _ in })
      return
    }

    connection.send(content: reply.head + body, completion: .contentProcessed { _ in connection.cancel() })
  }

  private func broadcast() {
    for connection in streams.values {
      connection.send(content: Data("event: change\ndata: {}\n\n".utf8), completion: .contentProcessed { error in
        if error != nil { connection.cancel() }
      })
    }
  }
}
