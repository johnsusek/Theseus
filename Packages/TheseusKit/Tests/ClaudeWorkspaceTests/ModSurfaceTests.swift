import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

/// Frames recorded from Claude Code 2.1.327 with a probe mod over stream-json.
@MainActor
struct ModSurfaceTests {
  let tree = #"{"tree":{"type":"Box","props":{"flexDirection":"column","gap":1,"padding":1},"children":[{"type":"Text","props":{"bold":true,"weight":"semibold"},"children":["Drawn for surface \"","desktop","\""]},{"type":"Box","props":{"flexDirection":"row","gap":1,"alignItems":"center"},"children":[{"type":"Button","props":{"key":"inc","label":"Count","variant":"primary"},"press":{"plugin":"demo","handle":820006890}},{"type":"Text","props":{"color":"green"},"children":["count ",0]}]},{"type":"Input","props":{"key":"name","placeholder":"Your name, then Return"},"press":{"plugin":"demo","handle":820006892}},{"type":"Select","props":{"key":"flavor","options":[{"value":"vanilla","label":"Vanilla"},{"value":"mint"}],"value":"vanilla"},"press":{"plugin":"demo","handle":820006893}},{"type":"Markdown","props":{"text":"Hello **stranger**"}}],"part":{"plugin":"demo"}},"props":{},"rewritten":false,"hooked":true,"drawn_by":["demo"]}"#
  let roster = #"{"type":"system","subtype":"ui_panes","panes":[{"id":"demo","title":"Demo Pane","plugin":"demo","close_on_escape":true}],"shown_id":"demo","focused_id":null,"focus_requested_id":null}"#
  let unhooked = #"{"tree":{"type":"engine","ref":0},"props":{"tool_use_id":"toolu_x"},"rewritten":false,"hooked":false,"drawn_by":[]}"#

  /// A surface whose requests are recorded and answered by `reply`.
  final class Fake {
    var sent: [(String, [String: JSONValue])] = []
    var reply: (String) throws -> JSONValue = { _ in [:] }
  }

  func json(_ text: String) throws -> JSONValue { try JSONValue(parsing: Data(text.utf8)) }

  func surface(_ fake: Fake) -> ModSurface {
    ModSurface(request: { subtype, fields in
      fake.sent.append((subtype, fields))
      return try fake.reply(subtype)
    }, report: { _ in })
  }

  func settle() async {
    for _ in 0..<20 { await Task.yield() }
  }

  func root() throws -> ModNode {
    guard case .tree(let root) = ModSurface.drawing(from: try json(tree)) else { throw CancellationError() }

    return root
  }

  @Test func decodesTree() throws {
    let root = try root()

    #expect(root.type == "Box")
    #expect(root["flexDirection"]?.string == "column")
    #expect(root.children.count == 5)
    #expect(root.first(key: "inc")?.press == ModNode.Press(plugin: "demo", handle: 820006890))
    #expect(root.first(key: "flavor")?["options"]?.array?.count == 2)

    #expect(root.children[1] == .node(ModNode(type: "Box", props: ["flexDirection": "row", "gap": 1, "alignItems": "center"], children: [.node(try #require(root.first(key: "inc"))), .node(ModNode(type: "Text", props: ["color": "green"], children: [.text("count "), .text("0")]))])))
  }

  @Test func unhookedDrawsNothing() throws {
    #expect(ModSurface.drawing(from: try json(unhooked)) == .empty)
  }

  @Test func rosterBeforeAttach() throws {
    let surface = surface(Fake())

    surface.handle("ui_panes", try json(roster))
    #expect(surface.hasRoster)
    #expect(surface.panes == [ModPane(id: "demo", title: "Demo Pane", plugin: "demo", closesOnEscape: true)])
    #expect(surface.shownId == "demo")
  }

  @Test func rendersMountedPanesOnInvalidate() async throws {
    let fake = Fake()
    let tree = try json(tree)
    fake.reply = { subtype in subtype == "ui_render" ? tree : [:] }
    let surface = surface(fake)

    await surface.attach()
    surface.mount("demo", viewport: ModViewport(columns: 60, rows: 20))
    await settle()
    #expect(fake.sent.map(\.0) == ["ui_attach", "ui_render"])
    #expect(fake.sent[1].1["viewport"]?["columns"]?.int == 60)
    #expect(surface.drawings["demo"] != nil)

    surface.handle("ui_invalidate", ["event": "ui.render", "instances": [["surface": "desktop", "component": "Pane", "instance_id": "other"]]])
    await settle()
    #expect(fake.sent.count == 2)

    surface.handle("ui_invalidate", ["event": "ui.render"])
    await settle()
    #expect(fake.sent.map(\.0).last == "ui_render")
    #expect(fake.sent.count == 3)
  }

  @Test func pressSendsHandleAndKey() async throws {
    let fake = Fake()
    let surface = surface(fake)
    let button = try #require(try root().first(key: "inc"))

    await surface.attach()
    surface.press(button)
    await settle()
    #expect(fake.sent.last?.0 == "ui_press")
    #expect(fake.sent.last?.1["handle"]?.int == 820006890)
    #expect(fake.sent.last?.1["key"]?.string == "inc")
  }

  @Test func submitFlushesOnlyThePendingChange() async throws {
    let fake = Fake()
    let drawing = try json(tree)
    fake.reply = { subtype in subtype == "ui_render" ? drawing : [:] }
    let surface = surface(fake)
    let input = try #require(try root().first(key: "name"))

    await surface.attach()
    surface.mount("demo", viewport: ModViewport(columns: 60, rows: 20))
    await settle()
    surface.input(input, submit: false, value: "Sam", paneId: "demo")

    let deadline = ContinuousClock.now + .seconds(2)
    while !fake.sent.contains(where: { $0.0 == "ui_input" }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(1))
    }

    surface.input(input, submit: false, value: "Samuel", paneId: "demo")
    surface.input(input, submit: true, value: "Samuel", paneId: "demo")
    try await Task.sleep(for: .milliseconds(200))
    surface.input(input, submit: true, value: "Samuel", paneId: "demo")
    await settle()

    let inputs = fake.sent.filter { $0.0 == "ui_input" }.map(\.1)
    #expect(inputs.compactMap { $0["kind"]?.string } == ["change", "change", "submit", "submit"])
    #expect(inputs.compactMap { $0["value"]?.string } == ["Sam", "Samuel", "Samuel", "Samuel"])
  }

  @Test func keylessInputsEachSendTheirChange() async throws {
    let fake = Fake()
    let drawing = try json(tree)
    fake.reply = { subtype in subtype == "ui_render" ? drawing : [:] }
    let surface = surface(fake)
    let first = ModNode(type: "Input", press: ModNode.Press(plugin: "demo", handle: 1))
    let second = ModNode(type: "Input", press: ModNode.Press(plugin: "demo", handle: 2))

    await surface.attach()
    surface.mount("demo", viewport: ModViewport(columns: 60, rows: 20))
    await settle()
    surface.input(first, submit: false, value: "one", paneId: "demo")
    surface.input(second, submit: false, value: "two", paneId: "demo")

    let deadline = ContinuousClock.now + .seconds(2)
    while fake.sent.filter({ $0.0 == "ui_input" }).count < 2, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(1))
    }

    let inputs = fake.sent.filter { $0.0 == "ui_input" }.map(\.1)
    #expect(Set(inputs.compactMap { $0["handle"]?.int }) == [1, 2])
    #expect(Set(inputs.compactMap { $0["value"]?.string }) == ["one", "two"])
  }

  @Test func failedAttachStaysInert() async {
    let fake = Fake()
    fake.reply = { _ in throw CancellationError() }
    let surface = surface(fake)

    await surface.attach()
    surface.mount("demo", viewport: ModViewport(columns: 60, rows: 20))
    await settle()
    #expect(!surface.isAttached)
    #expect(fake.sent.map(\.0) == ["ui_attach"])
  }
}
