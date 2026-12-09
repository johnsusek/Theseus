"""Row groups for the parity inventory listings."""

from official_scan.report import CATEGORIES

TAG_GROUPS = {
  "Agents": ("agent-", "agent_", "agents_", "coordinator-", "subagent_"),
  "Artifacts": ("artifact-", "antArtifact", "cowritten-artifact-"),
  "Editor and selections": ("ide_", "selected-", "selected_", "element_"),
  "Files": ("file_", "message-files-"),
  "Git and code review": ("github-", "github_", "pr-", "pr_", "review-", "review_", "remote-review", "worktree"),
  "MCP resources": ("mcp-",),
  "Memory": ("memory_", "cc-memory", "user-memory-"),
  "Projects": ("project-", "project_"),
  "Sessions": ("session-", "side-sessions-", "cross-session-", "cloud-session-"),
  "Shell and commands": ("bash-", "command-", "local-command-"),
  "System messages": ("system-",),
  "Tasks": ("task-", "task_"),
  "Tool calls": ("tool-", "tool_"),
  "User input": ("user-", "user_"),
}

TOOL_GROUPS = {
  "Claude_Code_iOS_Simulator": "Claude Code iOS Simulator",
  "ccd_connectors": "Connectors",
  "ccd_directory": "Project Folders",
  "ccd_host": "Desktop Host",
  "ccd_pr": "Pull Requests",
  "ccd_session": "Sessions",
  "ccd_session_mgmt": "Session Management",
  "ccd_settings": "Settings",
  "ccd_sidebar": "Sidebar",
  "ccd_turn": "Plans and Turns",
  "ccd_view": "Views",
  "ccd_window": "Windows",
  "claude-in-chrome": "Claude in Chrome",
  "claude_ai": "Claude AI",
  "hearthbot": "Hearth Bot",
  "mcp-registry": "MCP Registry",
  "plugin_claude-science_code": "Claude Science",
  "plugin_documents_Documents": "Documents",
  "session_info": "Session History",
  "slackbot": "Slack Bot",
  "teamsbot": "Teams Bot",
  "terminal": "Integrated Terminal",
  "visualize": "Visualizations",
  "webagent": "Web Agent",
}

INTEGRATIONS = {
  "Claude AI", "Claude Code Android Emulator", "Claude Code Remote", "Claude Device", "Claude in Chrome",
  "Cowork", "Cowork Onboarding", "Hearth Bot", "Remote Devices", "Slack Bot", "Teams Bot", "Web Agent",
}


DIRECTIONS = {"toCLI": "Control requests: host to CLI", "toHost": "Control requests: CLI to host", None: "Control requests: direction unknown"}


def inventory_group(prefix, name, direction=None):
  if prefix == "control":
    return DIRECTIONS[direction]

  if prefix == "tag":
    return next((group for group, prefixes in TAG_GROUPS.items() if name.startswith(prefixes)), "Other XML tags")

  if prefix != "tool":
    return CATEGORIES.get(prefix)

  if not name.startswith("mcp__"):
    return "Built-in tools"

  server = name.removeprefix("mcp__").partition("__")[0]
  return TOOL_GROUPS.get(server) or server.replace("-", " ").replace("_", " ").title()
