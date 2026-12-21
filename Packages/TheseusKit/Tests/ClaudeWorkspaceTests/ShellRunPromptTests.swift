import ClaudeWorkspace
import Testing

struct ShellRunPromptTests {
  @Test func shellPromptReadsBackAsTheRun() {
    let prompt = ShellRun.prompt(command: "ls <dir> & echo", output: "a > b", status: 2)

    #expect(prompt == "<bash-input>ls &lt;dir&gt; &amp; echo</bash-input><bash-stdout>a &gt; b</bash-stdout><bash-stderr></bash-stderr><bash-exit-code>2</bash-exit-code>")
    #expect(ShellRun(prompt: prompt)?.command == "ls <dir> & echo")
    #expect(ShellRun(prompt: prompt)?.output == "a > b\nExit code 2")
    #expect(ShellRun.prompt(command: "true", output: "", status: 0) == "<bash-input>true</bash-input><bash-stdout></bash-stdout><bash-stderr></bash-stderr>")
    #expect(ShellRun.prompt(command: "true", output: "", status: nil).hasSuffix("<bash-stderr></bash-stderr>"))
  }
}
