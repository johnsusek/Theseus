"""Groups scan inventory by what each tool does or what each tag describes."""

TAGS = {
  "Agents and delegated tasks": """
    agent-message agent_count agents_done agents_empty_result agents_error agents_skipped
    coordinator-relay coordinator-task subagent_hand_back subagent_tokens task-notification task_id task-id teammate-message
  """,
  "Artifacts and widgets": """
    antArtifact artifact-content-authored-by-others artifact-file-content artifact-start-context
    artifact-type-instructions artifact-view-context comment-anchor-context cowritten-artifact-html
    owner_message_attachments page_question sc-helmet widget_context_hint x-embed
  """,
  "Browser, previews, and simulators": """
    browser_surfaces element_description element_selector element_text fetched-web-content launch-selected-element
    mobile-simulator-selected-element no-element preview-annotation-context responsive-mode simulator_tools
  """,
  "Commands and shell output": """
    bash-exit-code bash-input bash-stderr bash-stdout command-args command-message command-name duration_ms
    exit_code local-command-caveat local-command-std local-command-stderr local-command-stdout
    output piped_input post-tool-use-hook repl-output stderr stdout terminal-selection truncated-output
  """,
  "Computer control": "application_details cu_window_hints installed-apps remote-control-device-report watch-record-demonstration",
  "Connectors and skills": """
    available_skills connected_office_files credential_autofill dc-import forked-skill-launch invoke_with
    mcp-polling-update mcp-resource mcp-resource-update mcp-server-note skill-format x-connector x-dc x-import
  """,
  "Conversation and session history": """
    channel channel_activity cloud-session-mentions cross-session-message ctx_window earlier_message fork-boilerplate
    fork-source forwarded_turn forwarded_user_turns interrupted-output partial-response previous-body
    previous-conversation reply-to session-context session-mentions side_chat_history side-sessions-event slack-messages
    slack_context standing_owner_message summary surrounding_context thread_activity tools-used-before-summary turn_so_far
    user-attachment user_in_case_of_summary user_message user_query user_role voice-call-talk
  """,
  "Environment, permissions, and diagnostics": """
    cc_automode cc_automode_permissions cc_automode_session_rules code-stats diagnostics event failures new-diagnostics
    recovery sandbox_violations scratch_directory_path status sync_sources system-note system-reminder tool-use-id
    tool_uses tool_use_error total_tokens usage user-prompt-submit-hook user_allow_rules_to_replace when_to_verify
  """,
  "Files and editor context": """
    cell_type column file_content file_path file_uuid ide_opened_file ide_selection message-files-missing
    message-files-moved new_lines output-file pasted_content persisted-output recent-project-folders selected-inside
    selected_text untrusted_repo_pr_template untrusted_submission uploaded_files user-selected-folders worktree
    worktreeBranch worktreePath
  """,
  "Git, CI, and code review": """
    ci-monitor-event claudeai_review_comments commit_analysis function_analysis github-webhook-activity github_issue
    pr-created pr_analysis remote-review remote-review-progress review-bug review_comment review_group webhook-payload
  """,
  "Project instructions and memory": """
    aside_instructions cc-memory claude_behavior claude_md claude_restart_nudge custom_instructions knowledge_source
    memory_listing memory_listing_additions memory_updates project-activity project_folders project_instructions
    project_links ultraplan user-instruction user-instructions user-memory-input user_preferences
  """,
  "Schedules and run reports": "routine_summary run-summary scheduled-task task-type tick wake",
  "Structured content": """
    amd-dependency amd-module inPlace note reason result search_tree survey_results survey_results_edit
    x-icon x-shape
  """,
}

TOOL_SERVERS = {
  "Artifacts and widgets": "claude-artifacts visualize",
  "Browser automation": "Claude_Browser claude-in-chrome",
  "Computer control": "claude-device computer-use",
  "Connectors and plugins": "ccd_connectors mcp-registry plugins",
  "Conversation and messaging": "conversation elicit hearthbot slackbot teamsbot webagent",
  "Cowork": "cowork cowork-onboarding",
  "Documents": "plugin_documents_Documents",
  "Git and pull requests": "ccd_pr",
  "Integrated terminal": "terminal",
  "Local previews": "Claude_Preview",
  "Memory": "memory",
  "Mobile simulators": "Claude_Code_Android_Emulator Claude_Code_iOS_Simulator",
  "Planning and tasks": "ccd_turn",
  "Project files and worktrees": "ccd_directory ccd_host",
  "Remote and cloud sessions": "claude-code-remote remote-devices",
  "Scheduled tasks": "scheduled-tasks",
  "Scientific computing": "plugin_claude-science_code",
  "Secrets": "secrets",
  "Session history and search": "ccd_session_mgmt session_info",
  "Sessions and agents": "ccd_session",
  "Settings and window management": "ccd_settings ccd_sidebar ccd_view ccd_window",
  "Skills": "skills",
  "Web research": "claude_ai",
}

TOOLS = {
  "Artifacts and widgets": """
    Artifact ArtifactComments ArtifactData mcp__ccd_session__read_widget_context
    mcp__remote-devices__create_artifact mcp__remote-devices__list_artifacts
    mcp__remote-devices__list_legacy_live_artifacts mcp__remote-devices__update_artifact
  """,
  "Computer control": """
    mcp__remote-devices__computer mcp__remote-devices__computer_app_batch mcp__remote-devices__computer_batch
    mcp__remote-devices__computer_request_access mcp__remote-devices__computer_request_full_control
  """,
  "Connectors and plugins": "ListMcpResourcesTool ToolSearch",
  "Conversation and messaging": "AskUserQuestion SendMessage SendUserFile mcp__ccd_session_mgmt__send_message",
  "File editing and search": "Edit Glob Grep MultiEdit NotebookEdit Read Write",
  "Git and pull requests": "ReportFindings mcp__ccd_directory__propose_branch mcp__ccd_host__sync_with_base_branch",
  "Local previews": """
    mcp__Claude_Browser__preview_click mcp__Claude_Browser__preview_console_logs mcp__Claude_Browser__preview_eval
    mcp__Claude_Browser__preview_fill mcp__Claude_Browser__preview_inspect mcp__Claude_Browser__preview_list
    mcp__Claude_Browser__preview_logs mcp__Claude_Browser__preview_network mcp__Claude_Browser__preview_resize
    mcp__Claude_Browser__preview_screenshot mcp__Claude_Browser__preview_snapshot mcp__Claude_Browser__preview_start
    mcp__Claude_Browser__preview_stop
  """,
  "Memory": "mcp__remote-devices__project_memory_read mcp__remote-devices__project_memory_write",
  "Planning and tasks": "EnterPlanMode ExitPlanMode Monitor TaskCreate TaskOutput TaskStop TaskUpdate Workflow",
  "Project files and worktrees": "EnterWorktree ExitWorktree",
  "Remote and cloud sessions": """
    mcp__ccd_session__move_to_cloud mcp__ccd_session_mgmt__read_cloud_session mcp__ccd_session_mgmt__set_remote_control
  """,
  "Scheduled tasks": "ScheduleWakeup mcp__ccd_host__request_keep_awake",
  "Session history and search": "mcp__ccd_session__mark_chapter",
  "Sessions and agents": """
    Agent ListAgents SubagentHandback mcp__ccd_session_mgmt__archive_session mcp__ccd_session_mgmt__clear_session
    mcp__ccd_session_mgmt__delete_session mcp__ccd_session_mgmt__detach_session mcp__ccd_session_mgmt__set_session_title
    mcp__ccd_session_mgmt__stop_session mcp__ccd_session_mgmt__unarchive_session
  """,
  "Settings and window management": """
    mcp__ccd_session_mgmt__set_session_effort mcp__ccd_session_mgmt__set_session_fast_mode
    mcp__ccd_session_mgmt__set_session_model mcp__ccd_session_mgmt__set_session_output_style
    mcp__ccd_session_mgmt__set_session_permission_mode
  """,
  "Shell commands": "Bash bash mcp__workspace__bash",
  "Skills": "Skill",
  "Structured output": "StructuredOutput",
  "Web research": "WebFetch WebSearch mcp__workspace__web_fetch",
}


def by_name(groups):
  return {name: group for group, names in groups.items() for name in names.split()}


TAG_GROUPS = by_name(TAGS)
TOOL_GROUPS = by_name(TOOLS)
SERVER_GROUPS = by_name(TOOL_SERVERS)


def capability(item):
  prefix, _, name = item.partition(":")

  if prefix == "tag":
    return TAG_GROUPS.get(name, "Uncategorized")

  if prefix == "tool":
    server = name.split("__", 2)[1] if name.startswith("mcp__") else ""
    return TOOL_GROUPS.get(name) or SERVER_GROUPS.get(server, "Uncategorized")

  return None
