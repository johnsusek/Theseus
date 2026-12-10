"""Feature sections for the Tracker page; the first matching pattern wins."""

from fnmatch import fnmatchcase

FEATURES = {
  "Sessions": (
    "tool:mcp__ccd_session_mgmt__*", "tool:mcp__session_info__*", "tool:mcp__ccd_window__*", "tool:mcp__ccd_session__mark_chapter",
    "control:rename_session", "control:generate_session_title", "control:claim_session", "control:rewind_files",
    "system:session_*", "record:ai-title", "record:custom-title", "record:last-prompt", "record:derived-from",
    "field:customTitle", "field:lastPrompt", "message:conversation_reset", "tag:fork-*",
  ),
  "Sidebar": ("tool:mcp__ccd_sidebar__*",),
  "Composer": (
    "attachment:queued_command", "attachment:file", "attachment:pdf_reference", "attachment:directory", "attachment:unknown_command_fallback",
    "control:file_suggestions", "control:prompt_draft_activity", "control:update_queued_message", "control:cancel_async_message",
    "control:set_prompt_suggestions_paused", "control:interrupt", "message:prompt_suggestion", "init:promptSuggestions",
    "init:rapidFollowupPreempt", "system:turn_preempted", "tag:pasted_content", "origin:composer", "origin:suggestion",
  ),
  "Models and usage": (
    "control:set_model", "control:list_models", "control:set_max_thinking_tokens", "control:get_usage", "control:get_context_usage",
    "control:get_session_cost", "message:rate_limit_event", "message:auth_status", "system:model_*", "system:per_turn_effort_changed",
    "system:thinking_tokens", "system:api_*", "system:compact_boundary", "field:compactMetadata", "field:isCompactSummary",
  ),
  "Approvals, plans and questions": (
    "control:can_use_tool", "control:set_permission_mode", "control:list_permission_rules", "control:elicitation", "control:request_user_dialog",
    "denial:*", "tool:EnterPlanMode", "tool:ExitPlanMode", "tool:AskUserQuestion", "tool:mcp__ccd_turn__update_plan", "tool:mcp__secrets__*",
    "record:mode", "record:permission-mode", "system:permission_*", "system:late_allow_not_run", "system:elicitation_complete",
    "init:workspaceTrust", "init:supportedDialogKinds", "tag:sandbox_violations", "field:toolDenialKind",
  ),
  "Tool calls": (
    "tool:Bash", "tool:Read", "tool:Edit", "tool:MultiEdit", "tool:Write", "tool:NotebookEdit", "tool:Glob", "tool:Grep", "tool:WebFetch",
    "tool:WebSearch", "tool:ToolSearch", "tool:StructuredOutput", "tool:TodoWrite", "tool:ReportFindings", "tool:SendUserFile",
    "tool:mcp__ccd_turn__wrap_up", "tag:bash-*", "tag:output", "tag:persisted-output", "tag:truncated-output", "tag:interrupted-output",
    "tag:tool_use_error", "field:toolUseResult",
  ),
  "Slash commands": ("tag:command-*", "tag:local-command-*", "system:local_command*", "system:commands_changed"),
  "Subagents and tasks": (
    "tool:Agent", "tool:Task*", "tool:SubagentHandback", "tool:Monitor", "tool:Workflow", "tool:mcp__ccd_session__dismiss_task",
    "control:background_tasks", "control:stop_task", "control:get_task_output", "control:start_shell_task", "task-status:*",
    "system:task_*", "system:background_tasks_changed", "system:agents_killed", "tag:task-*", "tag:task_id", "tag:result", "tag:summary",
    "tag:status", "tag:usage", "tag:duration_ms", "tag:tools-used-before-summary", "origin-key:handback*", "init:perTaskStopAffordance",
    "init:agentProgressSummaries", "field:isSidechain", "origin:task-notification", "turn-origin:task_notification",
  ),
  "Coordinating sessions": (
    "tool:SendMessage", "tool:ListAgents", "tool:mcp__ccd_session__*", "tag:agent-message", "tag:cross-session-message",
    "tag:session-*", "tag:side-sessions-event", "origin:peer", "turn-origin:peer", "origin-key:senderTaskId",
  ),
  "Scheduling and notifications": (
    "tool:Cron*", "tool:ScheduleWakeup", "tool:PushNotification", "tool:ReadNotifications", "tag:scheduled-task", "tag:tick", "tag:wake",
    "tag:event", "system:scheduled_task_fire", "system:notification", "system:away_summary", "system:post_turn_summary",
    "turn-origin:scheduled", "origin:auto-continuation", "turn-origin:auto_continuation",
  ),
  "Browser": ("tool:mcp__Claude_Browser__*", "tool:mcp__Claude_Preview__*"),
  "Computer use": ("tool:mcp__computer-use__*",),
  "Terminal and panes": ("tool:mcp__terminal__*", "tool:mcp__ccd_view__*", "tool:mcp__ccd_host__*"),
  "Git and worktrees": (
    "tool:EnterWorktree", "tool:ExitWorktree", "tag:worktree*", "record:worktree-state", "record:pr-link", "field:gitBranch",
    "system:vcs_state_changed", "init:additionalDirectories",
  ),
  "MCP and connectors": (
    "control:mcp_*", "control:reload_connectors", "control:channel_enable", "tool:ListMcpResourcesTool", "tool:ReadMcpResource*",
    "tool:RefreshMcpTools", "tool:mcp__ccd_connectors__*", "tag:mcp-resource", "init:sdkMcpServer*", "field:mcpMeta",
  ),
  "Skills, hooks and plugins": (
    "tool:Skill", "tag:forked-skill-launch", "control:reload_skills", "control:reload_plugins", "control:reload_output_styles",
    "control:hook_callback", "control:get_hooks_listing", "init:hooks", "hook:*", "system:hook_*", "system:stop_hook_summary",
    "system:plugin_install", "attachment:hook_*", "origin:plugin",
  ),
  "Memory and settings": (
    "attachment:nested_memory", "system:memory_*", "control:get_memory_dialog", "system:instruction_size_warning", "init:appendSystemPrompt",
    "control:apply_flag_settings", "control:get_settings", "control:update_settings", "tag:system-reminder",
  ),
  "Artifacts and widgets": ("tool:Artifact", "tool:ArtifactData", "tool:mcp__visualize__*"),
  "Mods": ("control:ui_*", "system:ui_*"),
  "Protocol": (
    "field:*", "record:*", "message:*", "origin-key:*", "origin:*", "turn-origin:*", "init:*", "control:initialize", "system:init",
    "system:informational", "system:status", "system:turn_duration",
  ),
}


def tracker_feature(item):
  return next((feature for feature, patterns in FEATURES.items() if any(fnmatchcase(item, pattern) for pattern in patterns)), "Unsorted")
