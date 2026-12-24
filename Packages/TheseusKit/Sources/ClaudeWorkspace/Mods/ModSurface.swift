import ClaudeEngine
import Foundation

/// A session's mod surface: the panes its mods opened and the trees they draw in them. Theseus attaches as `desktop`, so mods written
/// for Claude Desktop draw their full UI. It speaks the CLI's `ui_*` control requests and takes its `ui_*` pushes.
@MainActor @Observable
public final class ModSurface {
  /// Sends a control request with a subtype and fields and returns its reply.
  public typealias Request = @MainActor (String, [String: JSONValue]) async throws -> JSONValue

  /// The surface name sent with every `ui_*` request.
  public static let surface = "desktop"
  /// The client id sent with every `ui_*` request.
  public static let clientId = "theseus"
  static let attachViewport = ModViewport(columns: 80, rows: 30)

  /// The panes in the order the CLI lists them. Empty until the first roster arrives.
  public private(set) var panes: [ModPane] = []
  /// Whether a roster has arrived, so an empty `panes` means the mods closed theirs.
  public private(set) var hasRoster = false
  /// The pane the mods want shown, which changes when one opens or asks to be shown.
  public private(set) var shownId: String?
  /// The pane the mods asked to give keyboard focus, from the latest roster.
  public private(set) var focusRequestedId: String?
  /// What each mounted pane shows, by pane id.
  public private(set) var drawings: [String: ModDrawing] = [:]
  /// Whether `attach()` succeeded. Until it does, the surface sends nothing.
  public private(set) var isAttached = false
  /// Why the CLI refused to attach: it is too old, or its mod surface is turned off.
  public private(set) var attachFailure: String?

  @ObservationIgnored private let request: Request
  @ObservationIgnored private let report: @MainActor (String) -> Void
  @ObservationIgnored private var mounted: [String: ModViewport] = [:]
  @ObservationIgnored private var rendering: Set<String> = []
  @ObservationIgnored private var rerender: Set<String> = []
  /// Text typed since the last `change` went out, by pane and key, and the task that sends it.
  /// An input with no `key` is told apart from others by its press handle.
  private struct Field: Hashable {
    let paneId: String
    let key: String?
    let handle: JSONValue?
  }

  @ObservationIgnored private var changes: [Field: (node: ModNode, value: String)] = [:]
  @ObservationIgnored private var inputSender: Task<Void, Never>?
  @ObservationIgnored private var changeSender: Task<Void, Never>?
  @ObservationIgnored private var lastChangeSent = ContinuousClock.now - .seconds(1)

  /// `request` sends a control request and returns its reply; `report` takes a failure worth logging.
  public init(request: @escaping Request, report: @escaping @MainActor (String) -> Void) {
    self.request = request
    self.report = report
  }

  /// The pane in the roster with this id.
  public func pane(_ id: String) -> ModPane? { panes.first { $0.id == id } }

  /// Attaches as `desktop`. A CLI that has no mod surface, or has it turned off, refuses, and the surface stays inert.
  public func attach() async {
    do {
      _ = try await request("ui_attach", ["surface": .string(Self.surface), "client_id": .string(Self.clientId), "viewport": Self.attachViewport.json])
      isAttached = true
    } catch {
      attachFailure = error.localizedDescription
      return report("Mods can't draw in this conversation: \(error.localizedDescription)")
    }

    for id in mounted.keys { render(id) }
  }

  /// Takes a `ui_*` push. Toasts, status lines, logs and the rest are later steps.
  public func handle(_ subtype: String, _ raw: JSONValue) {
    switch subtype {
    case "ui_panes":
      panes = (raw["panes"]?.array ?? []).compactMap(ModPane.init)
      hasRoster = true
      shownId = raw["shown_id"]?.string
      focusRequestedId = raw["focus_requested_id"]?.string

      for id in drawings.keys where pane(id) == nil { drawings[id] = nil }
    case "ui_invalidate":
      guard raw["event"]?.string == nil || raw["event"]?.string == "ui.render" else { return }

      let listed = raw["instances"]?.array?.compactMap { instance in instance["component"]?.string == "Pane" ? instance["instance_id"]?.string : nil }

      for id in mounted.keys where listed?.contains(id) ?? true { render(id) }
    default:
      break
    }
  }

  /// A pane came on screen, or its size changed. It renders with the new viewport.
  public func mount(_ paneId: String, viewport: ModViewport) {
    guard mounted[paneId] != viewport else { return }

    mounted[paneId] = viewport
    render(paneId)
  }

  /// A pane left the screen. It stops rendering and its drawing is dropped.
  public func unmount(_ paneId: String) {
    mounted[paneId] = nil
    drawings[paneId] = nil
  }

  /// Renders a mounted pane. One render runs per pane at a time; asking during it renders once more after it.
  public func render(_ paneId: String) {
    guard isAttached, let viewport = mounted[paneId] else { return }
    guard rendering.insert(paneId).inserted else {
      rerender.insert(paneId)
      return
    }

    Task {
      defer {
        rendering.remove(paneId)
        if rerender.remove(paneId) != nil { render(paneId) }
      }

      do {
        let reply = try await request("ui_render", ["surface": .string(Self.surface), "client_id": .string(Self.clientId), "component": "Pane", "instance_id": .string(paneId), "props": [:], "viewport": viewport.json])
        guard mounted[paneId] != nil else { return }

        drawings[paneId] = Self.drawing(from: reply)
      } catch {
        guard mounted[paneId] != nil else { return }

        drawings[paneId] = .failed(error.localizedDescription)
      }
    }
  }

  /// What a `ui_render` reply draws. A reply no hook drew, or one that asks for the host's own default, which a pane has none of,
  /// draws nothing.
  static func drawing(from reply: JSONValue) -> ModDrawing {
    guard reply["hooked"]?.bool != false, let tree = reply["tree"].flatMap(ModNode.init), tree.type != "engine" else { return .empty }

    return .tree(tree)
  }

  /// Sends `ui_press` for a node, with the link it opened when there is one. A node without a `press` handle does nothing.
  public func press(_ node: ModNode, href: String? = nil) {
    guard let press = node.press else { return }

    var fields = fields(press, key: node.key)
    if let href { fields["href"] = .string(href) }

    send("ui_press", fields)
  }

  /// Typing sends `change` at most every 150 ms, with the newest text; `submit` sends what is pending first.
  public func input(_ node: ModNode, submit: Bool, value: String, paneId: String) {
    let field = Field(paneId: paneId, key: node.key, handle: node.key == nil ? node.press?.handle : nil)

    if submit {
      if let pending = changes.removeValue(forKey: field) {
        lastChangeSent = .now
        sendInput(node, kind: "change", value: pending.value, paneId: paneId)
      }

      return sendInput(node, kind: "submit", value: value, paneId: paneId)
    }

    changes[field] = (node, value)
    guard changeSender == nil else { return }

    changeSender = Task {
      do {
        try await Task.sleep(until: lastChangeSent + .milliseconds(150))
      } catch {
        changeSender = nil
        return
      }

      changeSender = nil
      lastChangeSent = .now
      let pending = changes
      changes = [:]

      // The handle of the tree on screen, since a render after the typing started gave the field a new one. A keyless field can't be
      // found again, so it goes through the node that was typed in.
      for (field, change) in pending {
        guard case .tree(let tree) = drawings[field.paneId] else { continue }
        guard let key = field.key else {
          sendInput(change.node, kind: "change", value: change.value, paneId: field.paneId)
          continue
        }
        guard let node = tree.first(key: key) else { continue }

        sendInput(node, kind: "change", value: change.value, paneId: field.paneId)
      }
    }
  }

  /// Sends `ui_select` with the value picked in a node of the pane.
  public func select(_ node: ModNode, value: String, paneId: String) {
    guard let press = node.press else { return }

    var fields = fields(press, key: node.key)
    fields["value"] = .string(value)
    fields["component"] = "Pane"
    fields["instance_id"] = .string(paneId)
    send("ui_select", fields)
  }

  /// Closing a pane's tab closes the pane; the roster that follows drops it.
  public func close(_ paneId: String) { send("ui_close", ["id": .string(paneId)]) }

  /// Asks the mods to show this pane.
  public func show(_ paneId: String) { send("ui_pane_show", ["id": .string(paneId)]) }

  private func sendInput(_ node: ModNode, kind: String, value: String, paneId: String) {
    guard isAttached, let press = node.press else { return }

    var fields = fields(press, key: node.key)
    fields["kind"] = .string(kind)
    fields["value"] = .string(value)
    fields["component"] = "Pane"
    fields["instance_id"] = .string(paneId)
    let previous = inputSender
    inputSender = Task {
      await previous?.value

      do {
        _ = try await request("ui_input", fields)
      } catch {
        report("Mod request ui_input failed: \(error.localizedDescription)")
      }
    }
  }

  private func fields(_ press: ModNode.Press, key: String?) -> [String: JSONValue] {
    var fields: [String: JSONValue] = ["plugin": .string(press.plugin), "handle": press.handle, "surface": .string(Self.surface), "client_id": .string(Self.clientId)]
    if let key { fields["key"] = .string(key) }

    return fields
  }

  private func send(_ subtype: String, _ fields: [String: JSONValue]) {
    guard isAttached else { return }

    Task {
      do {
        _ = try await request(subtype, fields)
      } catch {
        report("Mod request \(subtype) failed: \(error.localizedDescription)")
      }
    }
  }
}
