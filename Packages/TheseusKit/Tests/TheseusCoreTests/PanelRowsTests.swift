import Testing
import TheseusCore

@Suite struct PanelRowsTests {
  private func server(_ name: String, isRunning: Bool = true) -> PanelRows.Job { PanelRows.Job(id: .server(name), isRunning: isRunning) }

  @Test func serversComeBeforeTerminalsInTheOrderTheyFirstAppeared() {
    var rows = PanelRows()
    let shell = rows.addTerminal(named: "Terminal")

    rows.showJobs([server("api")])
    rows.showJobs([server("web"), server("api")])

    let tests = rows.addTerminal(named: "npm test")

    #expect(rows.list.map(\.id) == [.job(.server("api")), .job(.server("web")), shell, tests])
    #expect(rows.list.map(\.name) == ["api", "web", "Terminal", "npm test"])
    #expect(rows.list.map(\.isJob) == [true, true, false, false])
  }

  @Test func shellsSitBetweenServersAndTerminalsAndGoWhenTheyStop() {
    var rows = PanelRows()
    let terminal = rows.addTerminal(named: "Terminal")

    rows.showShells([("b1", "Poll the run")])
    rows.showJobs([server("web")])
    rows.showShells([("b2", "Build"), ("b1", "Poll the run")])

    #expect(rows.list.map(\.id) == [.job(.server("web")), .shell("b1"), .shell("b2"), terminal])

    rows.select(.shell("b1"))
    rows.showShells([("b2", "Build")])

    #expect(rows.list.map(\.id) == [.job(.server("web")), .shell("b2"), terminal])
    #expect(rows.selectedId == .shell("b2"))
  }

  @Test func theFirstRowIsSelectedAndANewTerminalTakesTheSelection() {
    var rows = PanelRows()

    #expect(rows.selected == nil)

    rows.showJobs([server("web"), server("api")])
    #expect(rows.selectedId == .job(.server("web")))

    let shell = rows.addTerminal(named: "Terminal")
    #expect(rows.selectedId == shell)

    rows.showJobs([server("web"), server("api"), server("docs")])
    #expect(rows.selectedId == shell)
  }

  @Test func aServerThatQuitsKeepsItsRowAndItsPlace() {
    var rows = PanelRows()

    rows.showJobs([server("web"), server("api")])
    rows.select(.job(.server("api")))
    rows.showJobs([server("api", isRunning: false), server("web")])

    #expect(rows.list.map(\.id) == [.job(.server("web")), .job(.server("api"))])
    #expect(rows.list.map(\.isRunning) == [true, false])
    #expect(rows.selectedId == .job(.server("api")))
  }

  @Test func aTerminalWhoseShellExitsStaysUntilItIsClosed() {
    var rows = PanelRows()
    let shell = rows.addTerminal(named: "Terminal")

    rows.end(shell)
    #expect(rows.list.map(\.isRunning) == [false])
    #expect(rows.selectedId == shell)

    rows.close(shell)
    #expect(rows.list.isEmpty)
    #expect(rows.selectedId == nil)
  }

  @Test func closingTheSelectedRowSelectsTheOneThatTookItsPlaceElseTheLast() {
    var rows = PanelRows()

    rows.showJobs([server("web")])

    let first = rows.addTerminal(named: "one")
    let second = rows.addTerminal(named: "two")
    let third = rows.addTerminal(named: "three")

    rows.select(second)
    rows.close(second)
    #expect(rows.selectedId == third)

    rows.close(third)
    #expect(rows.selectedId == first)

    rows.close(first)
    #expect(rows.selectedId == .job(.server("web")))
  }

  @Test func closingAnotherRowLeavesTheSelection() {
    var rows = PanelRows()
    let first = rows.addTerminal(named: "one")
    let second = rows.addTerminal(named: "two")

    rows.close(first)

    #expect(rows.selectedId == second)
    #expect(rows.list.map(\.id) == [second])
  }

  @Test func anotherProjectsServersReplaceTheRowsAndTerminalsStay() {
    var rows = PanelRows()

    rows.showJobs([server("web"), server("api")])

    let shell = rows.addTerminal(named: "Terminal")

    rows.select(.job(.server("api")))
    rows.showJobs([server("docs")])
    #expect(rows.list.map(\.id) == [.job(.server("docs")), shell])
    #expect(rows.selectedId == shell)

    rows.select(.job(.server("docs")))
    rows.showJobs([])
    #expect(rows.list.map(\.id) == [shell])
    #expect(rows.selectedId == shell)
  }

  @Test func terminalNumbersAreNotReused() {
    var rows = PanelRows()
    let first = rows.addTerminal(named: "one")

    rows.close(first)

    #expect(rows.addTerminal(named: "two") != first)
  }

  @Test func selectingAMissingRowChangesNothing() {
    var rows = PanelRows()
    let shell = rows.addTerminal(named: "Terminal")

    rows.select(.job(.server("web")))
    rows.end(.terminal(99))

    #expect(rows.selectedId == shell)
    #expect(rows.list.map(\.isRunning) == [true])
  }

  @Test func aCommandsFirstLineNamesItsTerminal() {
    #expect(PanelRows.commandTitle("  npm run build  \nnpm test") == "npm run build")
    #expect(PanelRows.commandTitle(String(repeating: "x", count: 80))?.count == 60)
    #expect(PanelRows.commandTitle(nil) == nil)
    #expect(PanelRows.commandTitle("   \n") == nil)
  }

  @Test func sameNamedServerAndTaskKeepSeparateRows() {
    var rows = PanelRows()
    rows.showJobs([server("build"), PanelRows.Job(id: .task("build"), isRunning: true)])
    rows.select(.job(.task("build")))
    rows.showJobs([server("build"), PanelRows.Job(id: .task("build"), isRunning: false)])

    #expect(rows.list.map(\.id) == [.job(.server("build")), .job(.task("build"))])
    #expect(rows.selectedId == .job(.task("build")))
    #expect(rows.selected?.isRunning == false)
  }
}
