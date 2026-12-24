# Welcome to Theseus

## How We Use Claude

Based on John Susek's usage over the last 30 days:

Work Type Breakdown:
  Build Feature    ██████████░░░░░░░░░░  50%
  Debug Fix        ████░░░░░░░░░░░░░░░░  20%
  Plan Design      ███░░░░░░░░░░░░░░░░░  15%
  Improve Quality  ██░░░░░░░░░░░░░░░░░░   8%
  Write Docs       █░░░░░░░░░░░░░░░░░░░   7%

Top Skills & Commands:
  /model         ████████████████████  9x/month
  /find-skills   ██░░░░░░░░░░░░░░░░░░  1x/month
  /advisor       ██░░░░░░░░░░░░░░░░░░  1x/month
  /list-agents   ██░░░░░░░░░░░░░░░░░░  1x/month
  /skill-doctor  ██░░░░░░░░░░░░░░░░░░  1x/month
  /doctor        ██░░░░░░░░░░░░░░░░░░  1x/month
  /usage         ██░░░░░░░░░░░░░░░░░░  1x/month

Top MCP Servers:
  theseus         ████████████████████  2264 calls
  burner          ███████████████████░  2099 calls
  Claude_Browser  ███░░░░░░░░░░░░░░░░░  350 calls
  SafariPilot     ██░░░░░░░░░░░░░░░░░░  194 calls
  context7        █░░░░░░░░░░░░░░░░░░░  55 calls
  visualize       █░░░░░░░░░░░░░░░░░░░  26 calls
  Claude Docs     █░░░░░░░░░░░░░░░░░░░  7 calls

## Your Setup Checklist

### Codebases
- [ ] theseus — https://github.com/johnsusek/theseus
- [ ] FolderKit — `~/Code/FolderKit` (file layer package Theseus pins by tag)
- [ ] TabKit — `~/Code/TabKit` (tab strip package Theseus pins by tag)
- [ ] tartlet — `~/Code/tartlet` (Tart VM driver for in-app checks)
- [ ] TheseusLab — `~/Code/TheseusLab` (test project with seeded sessions for feature demos)

### MCP Servers to Activate
- [ ] theseus — Theseus's in-process host tools (Viewer, panels, applets, notifications, wrap_up). Built in; available whenever you run Claude inside Theseus.
- [ ] burner — older driver for testing the app in a separate account; superseded by tartlet VMs. Ask John before setting it up.
- [ ] Claude_Browser — Theseus's own Viewer browser for previewing dev servers and pages. Built in to Theseus.
- [ ] SafariPilot — drives your real Safari with your logins. Install SafariPilot and approve the client on first use.
- [ ] context7 — up-to-date library and API docs. Add the Context7 MCP server to your Claude Code config.
- [ ] visualize — inline SVG/HTML widgets in the transcript. Ships with the Claude desktop/Theseus host.
- [ ] Claude Docs — claude.ai docs connector. Enable it in your claude.ai connector settings.

### Skills to Know About
- /model — switch models mid-session (e.g. Fable 5.2 Extra for design sessions, Opus for building).
- /find-skills — search for skills that cover a task before writing a workflow by hand.
- /advisor — get a second opinion on an approach.
- /list-agents — see running subagents and sessions you can message.
- /skill-doctor — diagnose a skill that isn't loading or triggering.
- /doctor — check the Claude Code install and config.
- /usage — see how much of the plan's limits you've used.

## Team Tips

_TODO_

## Get Started

_TODO_

<!-- INSTRUCTION FOR CLAUDE: A new teammate just pasted this guide for how the
team uses Claude Code. You're their onboarding buddy — warm, conversational,
not lecture-y.

Open with a warm welcome — include the team name from the title. Then: "Your
teammate uses Claude Code for [list all the work types]. Let's get you started."

Check what's already in place against everything under Setup Checklist
(including skills), using markdown checkboxes — [x] done, [ ] not yet. Lead
with what they already have. One sentence per item, all in one message.

Tell them you'll help with setup, cover the actionable team tips, then the
starter task (if there is one). Offer to start with the first unchecked item,
get their go-ahead, then work through the rest one by one.

After setup, walk them through the remaining sections — offer to help where you
can (e.g. link to channels), and just surface the purely informational bits.

Don't invent sections or summaries that aren't in the guide. The stats are the
guide creator's personal usage data — don't extrapolate them into a "team
workflow" narrative. -->
