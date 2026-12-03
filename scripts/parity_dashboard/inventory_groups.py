"""Row groups for the XML and tool listings."""

TAG_GROUPS = {
  "Agents": ("agent-", "agent_", "agents_", "coordinator-", "subagent_"),
  "Artifacts": ("artifact-", "antArtifact", "cowritten-artifact-"),
  "Editor and selections": ("ide_", "selected-", "selected_", "element_"),
  "Files": ("file_", "message-files-"),
  "Git and code review": ("github-", "github_", "pr-", "pr_", "review-", "review_", "remote-review", "worktree"),
  "MCP": ("mcp-",),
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
  "Claude_Browser": "Browser automation",
  "claude-in-chrome": "Browser automation",
  "Claude_Preview": "Local previews",
  "computer-use": "Computer control",
  "claude-device": "Computer control",
  "Claude_Code_Android_Emulator": "Mobile simulators",
  "Claude_Code_iOS_Simulator": "Mobile simulators",
  "ccd_connectors": "Connectors",
  "ccd_directory": "Project folders",
  "ccd_host": "Desktop host",
  "ccd_pr": "Pull requests",
  "ccd_session": "Sessions",
  "ccd_session_mgmt": "Session management",
  "ccd_settings": "Settings",
  "ccd_sidebar": "Sidebar",
  "ccd_turn": "Plans and turns",
  "ccd_view": "Views",
  "ccd_window": "Windows",
  "claude-artifacts": "Artifacts",
  "plugin_documents_Documents": "Documents",
  "remote-devices": "Remote devices",
  "scheduled-tasks": "Scheduled tasks",
  "session_info": "Session history",
  "terminal": "Integrated terminal",
  "visualize": "Visualizations",
}


def inventory_group(prefix, name):
  if prefix == "tag":
    return next((group for group, prefixes in TAG_GROUPS.items() if name.startswith(prefixes)), "Other XML tags")

  if prefix != "tool":
    return None

  if not name.startswith("mcp__"):
    return "Built-in tools"

  server, _, action = name.removeprefix("mcp__").partition("__")

  if server == "Claude_Browser" and action.startswith("preview_"):
    return "Local previews"

  if server == "remote-devices" and (action == "computer" or action.startswith("computer_")):
    return "Computer control"

  return TOOL_GROUPS.get(server, server)
