import Testing
import TestSupport
import TheseusCore

struct TranscriptMarkdownTests {
  @Test func markdownExportsHumanPromptsRepliesAndToolRows() throws {
    let frames = [
      prompt("<system-reminder>Hidden\nnotes</system-reminder> List files"),
      thought("Hidden thought."),
      said("Listing."),
      call("list", "Bash", ["command": "ls"]),
      returned("list", "a.txt"),
      said("One file: a.txt"),
      finished(),
      prompt("Scheduled task", at: "10:01:00", origin: "scheduled"),
      said("Done."),
      finished(),
      prompt("<pasted_content id=\"paste\">More</pasted_content><local-command-caveat>Hidden</local-command-caveat>", at: "10:02:00")
    ]

    #expect(try transcriptMarkdown(transcript(frames)) == """
    ## User

    List files

    ## Claude

    Listing.

    > Ran ls

    ## Claude

    One file: a.txt

    ## Claude

    Done.

    ## User

    <pasted_content id="paste">More</pasted_content>

    """)
  }
}
