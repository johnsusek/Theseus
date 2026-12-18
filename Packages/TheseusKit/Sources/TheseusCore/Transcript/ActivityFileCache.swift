import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Reuses each turn's file references and resolves duplicates across the current conversation.
struct ActivityFileCache {
  struct Index {
    var links: [Int: [Int: [URL]]] = [:]
    var firstLinks: [String: Int] = [:]
    var touched: Set<String> = []
  }

  private struct Reply: Equatable {
    let index: Int
    let text: String
  }

  private enum Touch: Equatable {
    case paths([String])
    case edit(path: String, output: JSONValue)
  }

  private struct Inputs: Equatable {
    var replies: [Reply] = []
    var touches: [Touch] = []
  }

  private struct TurnFiles {
    let inputs: Inputs
    let links: [Int: [URL]]
    let touched: Set<String>
  }

  private var folder: URL?
  private var cached: [Int: TurnFiles] = [:]

  mutating func index(_ transcript: Transcript, folder: URL?) -> Index {
    let base = folder ?? URL(filePath: "/")

    if self.folder != base {
      self.folder = base
      cached = [:]
    }

    var next: [Int: TurnFiles] = [:]
    var index = Index()

    for turn in transcript.turns {
      let inputs = Self.inputs(for: turn, in: transcript)
      let files: TurnFiles

      if let previous = cached[turn.id], previous.inputs == inputs {
        files = previous
      } else {
        files = Self.resolve(inputs, folder: base)
      }

      next[turn.id] = files
      index.touched.formUnion(files.touched)

      if !files.links.isEmpty { index.links[turn.id] = files.links }

      for url in files.links.values.joined() {
        let path = url.standardizedFileURL.path

        if index.firstLinks[path] == nil { index.firstLinks[path] = turn.id }
      }
    }

    cached = next
    return index
  }

  private static func inputs(for turn: Turn, in transcript: Transcript) -> Inputs {
    var inputs = Inputs()

    for (index, item) in turn.items.enumerated() {
      switch item.content {
      case .text(let text): inputs.replies.append(Reply(index: index, text: text))
      case .toolCall(let id):
        guard let call = transcript.toolCall(id), call.status == .completed else { continue }

        if call.name == ViewerItems.sendFileToolName {
          inputs.touches.append(.paths((call.input["files"]?.array ?? []).compactMap(\.string)))
        } else if call.name == ViewerItems.showFileToolName, let path = call.input["path"]?.string {
          inputs.touches.append(.paths([path]))
        } else if let path = toolPath(call.name, input: call.input), let output = call.output, output["structuredPatch"]?.array != nil {
          inputs.touches.append(.edit(path: path, output: output))
        }
      default: break
      }
    }

    return inputs
  }

  private static func resolve(_ inputs: Inputs, folder: URL) -> TurnFiles {
    var links: [Int: [URL]] = [:]
    var touched: Set<String> = []

    for reply in inputs.replies {
      let urls = ViewerItems.linkedFiles(in: reply.text, folder: folder)

      if !urls.isEmpty { links[reply.index] = urls }
    }

    for touch in inputs.touches {
      switch touch {
      case .paths(let paths):
        for path in paths { touched.insert(FilePaths.resolve(path, in: folder).path) }
      case .edit(let path, let output):
        if patchLines(output)?.isEmpty == false { touched.insert(FilePaths.resolve(path, in: folder).path) }
      }
    }

    return TurnFiles(inputs: inputs, links: links, touched: touched)
  }
}
