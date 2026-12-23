# Kunomax CLI Reference

Live sources when anything looks stale: `kunomax --help`, `kunomax <command> --help`,
https://kunomaxagent.com/docs/reference/cli-commands

### Global Flags

```
kunomax [flags] [command]        (no subcommand = interactive chat)

  --version, -V             Show version
  -z, --oneshot PROMPT      One-shot: print ONLY the final response (for scripts/pipes)
  -m MODEL  --provider P    Model/provider override for this invocation
  -t, --toolsets LIST       Comma-separated toolsets for this invocation
  --resume, -r SESSION      Resume session by ID or title
  --continue, -c [NAME]     Resume by name, or most recent session
  --worktree, -w            Isolated git worktree mode (parallel agents)
  --skills, -s SKILL        Preload skills (comma-separate or repeat)
  --profile, -p NAME        Use a named profile
  --yolo                    Skip dangerous command approval
  --tui / --cli             Force the Ink TUI / classic REPL
  --ignore-rules            Skip AGENTS.md/SOUL.md/memory/skill injection
  --safe-mode               Disable ALL customizations (troubleshooting)
  --pass-session-id         Include session ID in system prompt
```

### Chat

```
kunomax chat [flags]
  -q, --query TEXT          Single query, non-interactive
  --image PATH              Attach a local image to a single query
  -Q, --quiet               Suppress banner, spinner, tool previews
  --checkpoints             Enable filesystem checkpoints (/rollback)
  --max-turns N             Cap tool-calling iterations
  --source TAG              Session source tag (default: cli)
```
(plus the global flags above)

### Configuration

```
kunomax setup [section]      Wizard (model|tts|terminal|gateway|tools|agent)
kunomax model                Interactive model/provider picker
kunomax fallback [add|remove|list]  Fallback provider chain
kunomax config [show|edit|get|set|unset|path|env-path|check|migrate]
kunomax login / logout       OAuth sign-in / clear stored auth
kunomax doctor [--fix]       Check dependencies and config
kunomax status [--full]      Component summary (--full: every section)
```

### Tools & Skills

```
kunomax tools [list|enable NAME|disable NAME]   Per-platform toolsets (curses UI with no args)

kunomax skills list|browse|search QUERY|inspect ID
kunomax skills install ID    Hub identifier OR a direct https://…/SKILL.md URL
kunomax skills config        Enable/disable skills per platform
kunomax skills check|update|uninstall|publish PATH
kunomax skills tap add REPO  Add a GitHub repo as a skill source
kunomax bundles              Skill bundles (one /<name> alias loads several skills)
```

### MCP Servers

```
kunomax mcp add NAME (--url or --command) | remove | list | test NAME
kunomax mcp add NAME --url URL --auth oauth   Remote server with OAuth sign-in
kunomax mcp configure NAME             Toggle tool selection
kunomax mcp-serve                      Run Kunomax as an MCP server (mcp-serve plugin)
```
Details (transport, tool discovery): `references/native-mcp.md`.

### Gateway (Messaging Platforms)

```
kunomax gateway run|install|start|stop|restart|status|setup
```

20+ platforms: Telegram, Discord, Slack, WhatsApp (Baileys + Business Cloud API), iMessage (Photon — `kunomax photon setup`), Signal, Email, SMS, Matrix, Mattermost, Teams, LINE, SimpleX, ntfy, Google Chat, Home Assistant, DingTalk, Feishu, WeCom, Weixin, API Server, Webhooks. Open WebUI connects via the API Server adapter. Most adapters ship under `plugins/platforms/`.
Docs: https://kunomaxagent.com/docs/user-guide/messaging/

### Sessions

```
kunomax sessions list|browse|rename ID TITLE|delete ID|export OUT|prune|stats
```

### Cron / Webhooks

```
kunomax cron list|create SCHED|edit ID|pause|resume|run ID|remove|status
    Schedules: '30m', 'every 2h', '0 9 * * *', ISO timestamp
kunomax webhook subscribe NAME|list|remove NAME|test NAME
```
Webhook payloads/routes: `references/webhooks.md`.

### Profiles

```
kunomax profile list|create NAME (--clone|--clone-all|--clone-from)|use|show|delete
kunomax profile rename A B | alias NAME | export NAME | import FILE
kunomax profile migrate-identity A B   Retry a completed rename's session/routing identity migration
```

### Credentials & Pools

```
kunomax auth                 Interactive credential manager
kunomax auth add [PROVIDER]  Add OAuth or API-key credential (nous, openai-codex, qwen-oauth, …)
kunomax auth list|remove P IDX|reset PROVIDER|status
```
Multiple credentials per provider form a pool that rotates automatically and skips exhausted keys.

### Other

```
kunomax desktop / gui        Native desktop app
kunomax dashboard            Web admin panel + embedded chat (--stop / --status)
kunomax proxy                OpenAI-compatible local proxy backed by an OAuth provider
kunomax portal               Quick setup / sign in via Nous Portal
kunomax kanban <verb>        Multi-agent work-queue board
kunomax project              Named multi-folder workspaces (see references/projects-and-folders.md)
kunomax skin list|use|set    Switch/tweak skins (see references/themes.md)
kunomax pets <verb>          Pet mascots (see references/petdex.md)
kunomax memory setup|status|off|reset   Memory provider
kunomax secrets bitwarden|onepassword   External secret stores
kunomax moa                  Mixture-of-Agents slots
kunomax hooks / security / backup / import / checkpoints / console
kunomax logs [-f] [errors]   View agent/error logs
kunomax send                 One-off message through a gateway platform
kunomax pairing / plugins / insights / journey / computer-use
kunomax acp                  ACP server (IDE integration)
kunomax completion bash|zsh|fish
kunomax update / uninstall
```

Plugin- and provider-supplied subcommands (e.g. `kunomax photon setup`) only appear once their plugin is installed/active. Importing from OpenClaw, Claude Code, Codex CLI or Cursor (`kunomax import-agent <agent>`, plus the older `kunomax claw migrate|cleanup`) comes from the `agent-importers` plugin; a fresh `kunomax setup` that finds one of those agents offers to install it.

### Where to Find Things

| Looking for... | Location |
|---|---|
| Config options | `kunomax config edit` · [Configuration docs](https://kunomaxagent.com/docs/user-guide/configuration) |
| Tools / toolsets | `kunomax tools list` · [Tools reference](https://kunomaxagent.com/docs/reference/tools-reference) |
| Skills catalog | `kunomax skills browse` · [Skills catalog](https://kunomaxagent.com/docs/reference/skills-catalog) |
| Provider setup | `kunomax model` · [Providers guide](https://kunomaxagent.com/docs/integrations/providers) |
| Env variables | `kunomax config env-path` · [Env vars reference](https://kunomaxagent.com/docs/reference/environment-variables) |
| Gateway logs | `~/.kunomax/logs/gateway.log` (or `kunomax logs`) |
| Sessions | `kunomax sessions browse` (reads state.db) |
