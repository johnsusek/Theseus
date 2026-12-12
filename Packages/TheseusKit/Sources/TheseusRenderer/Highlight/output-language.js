// The parts of a command's output worth spotting: errors, warnings, passes, links and file paths.
hljs.registerLanguage("output", () => ({
  name: "Output",
  contains: [
    { scope: "deletion", match: /\b(?:[Ee]rror|ERROR|[Ff]atal|FATAL|[Ff]ailed|FAILED|[Ff]ailure|FAIL|[Pp]anic|[Ee]xception)\b/ },
    { scope: "built_in", match: /\b(?:[Ww]arning|WARNING|WARN)\b/ },
    { scope: "addition", match: /\b(?:[Pp]assed|PASSED|PASS|[Ss]ucceeded|[Ss]uccess)\b/ },
    { scope: "link", match: /\bhttps?:\/\/[^\s"'<>()]+/ },
    { scope: "link", match: /(?<![\w.:/-])(?:~|\.{1,2})?\/[\w.@+-]+(?:\/[\w.@+-]+)*(?::\d+){0,2}/ },
    { scope: "link", match: /(?<![\w.\/-])[\w.-]+(?:\/[\w.@+-]+)*\.[A-Za-z]\w*:\d+(?::\d+)?/ },
  ],
}));
