import Testing
import TheseusCore

@Suite struct PanelRowsTests {
  private func server(_ name: String, isRunning: Bool = true) -> PanelRows.Server { PanelRows.Server(name: name, isRunning: isRunning) }

  @Test func serversComeBeforeTerminalsInTheOrderTheyFirstAppeared() {
    var rows = PanelRows()
    let shell = rows.addTerminal(named: "Terminal")

    rows.showServers([server("api")])
    rows.showServers([server("web"), server("api")])

    let tests = rows.addTerminal(named: "npm test")

    #expect(rows.list.map(\.id) == [.server("api"), .server("web"), shell, tests])
    #expect(rows.list.map(\.name) == ["api", "web", "Terminal", "npm test"])
    #expect(rows.list.map(\.isServer) == [true, true, false, false])
  }

  @Test func theFirstRowIsSelectedAndANewTerminalTakesTheSelection() {
    var rows = PanelRows()

    #expect(rows.selected == nil)

    rows.showServers([server("web"), server("api")])
    #expect(rows.selectedId == .server("web"))

    let shell = rows.addTerminal(named: "Terminal")
    #expect(rows.selectedId == shell)

    rows.showServers([server("web"), server("api"), server("docs")])
    #expect(rows.selectedId == shell)
  }

  @Test func aServerThatQuitsKeepsItsRowAndItsPlace() {
    var rows = PanelRows()

    rows.showServers([server("web"), server("api")])
    rows.select(.server("api"))
    rows.showServers([server("api", isRunning: false), server("web")])

    #expect(rows.list.map(\.id) == [.server("web"), .server("api")])
    #expect(rows.list.map(\.isRunning) == [true, false])
    #expect(rows.selectedId == .server("api"))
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

    rows.showServers([server("web")])

    let first = rows.addTerminal(named: "one")
    let second = rows.addTerminal(named: "two")
    let third = rows.addTerminal(named: "three")

    rows.select(second)
    rows.close(second)
    #expect(rows.selectedId == third)

    rows.close(third)
    #expect(rows.selectedId == first)

    rows.close(first)
    #expect(rows.selectedId == .server("web"))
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

    rows.showServers([server("web"), server("api")])

    let shell = rows.addTerminal(named: "Terminal")

    rows.select(.server("api"))
    rows.showServers([server("docs")])
    #expect(rows.list.map(\.id) == [.server("docs"), shell])
    #expect(rows.selectedId == shell)

    rows.select(.server("docs"))
    rows.showServers([])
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

    rows.select(.server("web"))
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
}
