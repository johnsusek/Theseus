import Foundation
import Testing
@testable import TheseusCore

struct CoachTests {
  /// The report's markup as /insights writes it, cut down to one card of each kind.
  private let page = """
    <html><head><link href="https://fonts.example/css2?family=Inter&display=swap"></head><body>
    <div class="glance-sections">
      <div class="glance-section"><strong>What's working:</strong> You measure your tools &amp; act on it. <a href="#section-wins" class="see-more">Impressive Things You Did</a></div>
    </div>
    <div class="big-wins"><div class="big-win">
      <div class="big-win-title">Benchmark-driven work</div>
      <div class="big-win-desc">You don&apos;t just build; you measure.</div>
    </div></div>
    <div class="friction-categories">
      <div class="friction-category">
        <div class="friction-title">Wrong Target</div>
        <div class="friction-desc">Claude starts on the wrong file.</div>
        <ul class="friction-examples"><li>Asked for &lt;plan.md&gt;, got a doc.</li><li>A long run started.</li></ul>
      </div>
    </div>
    <div class="claude-md-item">
      <input type="checkbox" class="cmd-checkbox" checked data-text="Add under a ## Testing section.\\n\\n## Done for UI
    - Verify on screen.">
      <label><code class="cmd-code">## Done for UI
    - Verify on screen.</code><button class="copy-btn">Copy</button></label>
      <div class="cmd-why">Features shipped unseen.</div>
    </div>
    <div class="features-section"><div class="feature-card">
      <div class="feature-title">Hooks</div>
      <div class="feature-oneliner">Commands that run around tool calls.</div>
      <div class="feature-why"><strong>Why for you:</strong> A pkill quit your apps.</div>
      <div class="feature-examples"><div class="feature-example"><div class="example-code-row">
        <code class="example-code">{
      &quot;hooks&quot;: { &quot;PreToolUse&quot;: [] }
    }</code><button class="copy-btn">Copy</button>
      </div></div></div>
    </div></div>
    <div class="pattern-card">
      <div class="pattern-title">Check on screen</div>
      <div class="pattern-summary">Builds passed unseen.</div>
      <div class="pattern-detail">Sessions that verified caught bugs.</div>
      <div class="copyable-prompt-section"><div class="copyable-prompt-row"><code class="copyable-prompt">Before committing, launch it.</code></div></div>
    </div>
    <div class="horizon-card">
      <div class="horizon-title">Agents own the loop</div>
      <div class="horizon-possible">An agent could build and measure.</div>
      <div class="horizon-tip"><strong>Getting started:</strong> Use worktrees.</div>
      <div class="pattern-prompt"><div class="prompt-label">Paste into Claude Code:</div><code>Run the loop &#x2192; report &#38; stop.</code></div>
    </div>
    </body></html>
    """

  @Test func readsEachKindOfAdvice() {
    let advice = CoachAdvice.all(in: page)
    #expect(advice.map(\.kind) == [.glance, .friction, .instruction, .feature, .pattern, .horizon, .win])
    #expect(advice[0] == CoachAdvice(.glance, title: "What's working", body: "You measure your tools & act on it."))
    #expect(advice[1] == CoachAdvice(.friction, title: "Wrong Target", body: "Claude starts on the wrong file.", examples: ["Asked for <plan.md>, got a doc.", "A long run started."]))
    #expect(advice[2] == CoachAdvice(.instruction, title: "Done for UI", summary: "Add under a ## Testing section.", body: "Features shipped unseen.", snippet: "## Done for UI\n- Verify on screen."))
    #expect(advice[3] == CoachAdvice(.feature, title: "Hooks", summary: "Commands that run around tool calls.", body: "Why for you: A pkill quit your apps.", snippet: "{\n  \"hooks\": { \"PreToolUse\": [] }\n}"))
    #expect(advice[4] == CoachAdvice(.pattern, title: "Check on screen", summary: "Builds passed unseen.", body: "Sessions that verified caught bugs.", snippet: "Before committing, launch it."))
    #expect(advice[5] == CoachAdvice(.horizon, title: "Agents own the loop", body: "An agent could build and measure.\n\nGetting started: Use worktrees.", snippet: "Run the loop \u{2192} report & stop."))
    #expect(advice[6] == CoachAdvice(.win, title: "Benchmark-driven work", body: "You don't just build; you measure."))
    #expect(Set(advice.map(\.id)).count == advice.count)
  }

  @Test func matchesNestedElementsAndLeavesOpenOnes() {
    let markup = "<div class=\"card\"><div>inner</div> tail</div><div class=\"card\">second</div><div class=\"card\">never closed"
    let list = "<ul><li>one</li><li class=\"x\">two</li></ul>"
    #expect(ReportMarkup.elements("div", class: "card", in: markup[...]).map(String.init) == ["<div>inner</div> tail", "second"])
    #expect(ReportMarkup.elements("li", in: list[...]).map(String.init) == ["one", "two"])

    let classes = "<div id=\"a\" class=\"wide card new\">listed</div><div class=\"cards\">plural</div><div class=\"card-wide\">longer</div>"
    #expect(ReportMarkup.elements("div", class: "card", in: classes[...]).map(String.init) == ["listed"])
    #expect(ReportMarkup.decode("&lt;a&gt; &amp;amp; &#65;&#x42; &unknown; &quot;") == "<a> &amp; AB &unknown; \"")
  }

  @Test func readsSessionsWithTheirJudgments() throws {
    let folder = try scratchFolder()
    #expect(CoachReport.read(from: folder) == CoachReport())

    try write(page, to: folder.appending(path: "report.html"))
    try write("{\"session_id\": \"a\", \"project_path\": \"/work/app\", \"start_time\": \"2026-12-20T03:32:12.922Z\", \"first_prompt\": \"fix it\", \"duration_minutes\": 9, \"user_message_count\": 3, \"tool_errors\": 1, \"user_interruptions\": 2, \"git_commits\": 1, \"lines_added\": 108, \"lines_removed\": 4, \"tool_counts\": {\"Bash\": 12}}", to: folder.appending(path: "session-meta/a.json"))
    try write("{\"session_id\": \"b\", \"project_path\": \"/work/lib\", \"start_time\": \"2026-12-21T10:00:00.000Z\"}", to: folder.appending(path: "session-meta/b.json"))
    try write("not json", to: folder.appending(path: "session-meta/c.json"))
    try write("{\"session_id\": \"a\", \"underlying_goal\": \"Fix the bug\", \"outcome\": \"mostly_achieved\", \"brief_summary\": \"Fixed after a retry.\", \"friction_counts\": {\"wrong_approach\": 2, \"buggy_code\": 1}, \"friction_detail\": \"Started in the wrong file.\"}", to: folder.appending(path: "facets/a.json"))

    let report = CoachReport.read(from: folder)
    #expect(report.adviceReading == .read)
    #expect(report.advice.count == 7)
    #expect(report.date != nil)
    #expect(report.sessionsReading == .read)
    #expect(report.sessions.map(\.id) == ["b", "a"])

    let judged = try #require(report.sessions.last)
    #expect(judged.project == "/work/app")
    #expect(abs((judged.start?.timeIntervalSince1970 ?? 0) - 1_797_737_532.922) < 0.001)
    let counts: [Int] = [judged.minutes, judged.prompts, judged.toolErrors, judged.interruptions, judged.commits, judged.linesAdded, judged.linesRemoved]
    #expect(counts == [9, 3, 1, 2, 1, 108, 4])
    #expect(judged.judgment == CoachSession.Judgment(goal: "Fix the bug", outcome: "mostly_achieved", summary: "Fixed after a retry.", friction: ["wrong_approach": 2, "buggy_code": 1], frictionDetail: "Started in the wrong file."))
    #expect(judged.frictionCount == 3)
    #expect(report.sessions.first?.judgment == nil)
  }

  @Test func filesWorktreeSessionsUnderTheirProject() throws {
    let folder = try scratchFolder()
    try write("{\"session_id\": \"a\", \"project_path\": \"/work/app/.claude/worktrees/fix-1\"}", to: folder.appending(path: "session-meta/a.json"))
    try write("{\"session_id\": \"b\", \"project_path\": \"/work/app\"}", to: folder.appending(path: "session-meta/b.json"))

    #expect(CoachReport.read(from: folder).sessions.map(\.project) == ["/work/app", "/work/app"])
  }

  @Test func saysWhenTheReportDoesNotRead() throws {
    let folder = try scratchFolder()
    try write("<html><body><p>A newer report with other markup.</p></body></html>", to: folder.appending(path: "report.html"))
    try write("[]", to: folder.appending(path: "session-meta/a.json"))

    let report = CoachReport.read(from: folder)
    #expect(report.adviceReading == .unreadable)
    #expect(report.sessionsReading == .unreadable)
    #expect(report.advice.isEmpty && report.sessions.isEmpty)
  }

  private func scratchFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "CoachTests-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func write(_ text: String, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
  }
}
