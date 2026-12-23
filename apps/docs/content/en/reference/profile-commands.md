---
sidebar_position: 7
---

# Agent Commands Reference [#profile-commands-reference]

This page covers all commands related to [Kunomax agents](../user-guide/profiles.md). For general CLI commands, see [CLI Commands Reference](./cli-commands.md).

## `kunomax profile`

```bash
kunomax profile <subcommand>
```

Top-level command for managing agents. Running `kunomax profile` without a subcommand shows help.

| Subcommand | Description |
|------------|-------------|
| `list` | List all agents. |
| `use` | Set the active (default) agent. |
| `create` | Create a new agent. |
| `describe` | Read or set an agent's description (used by the kanban orchestrator for routing). |
| `delete` | Delete an agent. |
| `show` | Show details about an agent. |
| `alias` | Regenerate the shell alias for an agent. |
| `rename` | Rename an agent. |
| `export` | Export an agent to a tar.gz archive. |
| `import` | Import an agent from a tar.gz archive. |
| `install` | Install an agent distribution from a git URL or local directory. See [Agent Distributions](../user-guide/profile-distributions.md). |
| `update` | Re-pull a distribution-managed agent and re-apply its bundle. |
| `info` | Show distribution metadata for an agent (origin URL, commit, last update). |

## `kunomax profile list`

```bash
kunomax profile list
```

Lists all agents. The currently active agent is marked with `*`.

**Example:**

```bash
$ kunomax profile list
  default
* work
  dev
  personal
```

No options.

## `kunomax profile use`

```bash
kunomax profile use <name>
```

Sets `<name>` as the active agent. All subsequent `kunomax` commands (without `-p`) will use this agent.

| Argument | Description |
|----------|-------------|
| `<name>` | Agent name to activate. Use `default` to return to the base agent. |

**Example:**

```bash
kunomax profile use work
kunomax profile use default
```

## `kunomax profile create`

```bash
kunomax profile create <name> [options]
```

Creates a new agent.

| Argument / Option | Description |
|-------------------|-------------|
| `<name>` | Name for the new agent. Must be a valid directory name (alphanumeric, hyphens, underscores). |
| `--clone` | Copy `config.yaml`, `.env`, `SOUL.md`, skills, the curated `memories/MEMORY.md` / `memories/USER.md`, and the active `memory.provider`'s own config (`<provider>/` or `<provider>.json`, e.g. `hindsight/config.json`) from the current agent. Sessions, `state.db` and cron jobs are not copied. Messaging bot tokens and allowlists are left behind unless you add `--clone-channels`. |
| `--clone-all` | Copy everything (config, memories, skills, plugins) from the current agent. Excludes per-agent history: sessions, `state.db`, backups, state-snapshots, checkpoints — and cron jobs, which stay bound to the source agent (a clone that inherited them would fire every job twice). When the source is the default agent, the machine-scoped local-model trees (`models/`, `runtimes/`, `node/`) are also skipped — the same trees `kunomax backup` excludes — and so are the host's own `portal-recovery/` and `lost+found/` at the root of `~/.kunomax` (Kunomax Cloud's recovery snapshots and the volume's `lost+found/`, often unreadable by the agent). |
| `--clone-from <profile>` | Clone config/skills/SOUL from a specific agent instead of the current one. Implies `--clone` unless paired with `--clone-all`. |
| `--clone-channels` | Also copy the source agent's messaging channels (bot tokens, allowlists, platform sections). Two agents holding one bot token collide, so this is refused while a running multiplexed gateway serves the source. See [Messaging channels are never cloned](../user-guide/profiles.md#messaging-channels-are-never-cloned---clone-channels-to-opt-in). |
| `--sync-imports` | With `--clone` / `--clone-from`: also carry over the [`kunomax import-agent`](../user-guide/import-from-other-agents.md) sync manifest, so the new agent stays registered against the same Claude Code / Codex trees (`kunomax -p <name> import-agent --sync`). Config is never synced from the source agent. |
| `--isolated-auth` | Copy the logins (`auth.json`) once instead of sharing the default agent's. Single-use OAuth logins are left out of the copy and read from the default agent, unless the copy kept another credential for that provider (an API key, or for Nous an agent key). Cloning from a named agent always copies its logins this way. |
| `--no-credentials` | Copy no API keys, logins or model from the launch agent; run `<name> setup` afterwards. Not combinable with `--clone*`, which copies the source's keys. The default agent's logins stay readable for any provider the new agent has not signed in to. |
| `--no-alias` | Skip wrapper script creation. |
| `--description "<text>"` | One- or two-sentence description of what this agent is good at. Used by the kanban orchestrator to route tasks based on role instead of agent name alone. Skip and add later via `kunomax profile describe`. Persisted in `<profile_dir>/profile.yaml`. |
| `--no-skills` | Create an **empty** agent with zero bundled skills enabled. Writes a `.no-bundled-skills` marker into the agent so future `kunomax update` runs won't re-seed the bundled set, and refuses to combine with `--clone`, `--clone-from`, or `--clone-all` (which would copy skills in anyway). Useful for narrow orchestrator agents or sandbox agents that should not inherit the full skill catalog. To toggle this on an already-created agent (including the default `~/.kunomax`), use `kunomax skills opt-out` / `kunomax skills opt-in`. |

Creating an agent does **not** make that agent directory the default project/workspace directory for terminal commands. If you want an agent to start in a specific project, set `terminal.cwd` in that agent's `config.yaml`.

**Examples:**

```bash
# Blank profile — needs full setup
kunomax profile create mybot

# Clone config only from current profile
kunomax profile create work --clone

# Clone everything from current profile
kunomax profile create backup --clone-all

# Clone config from a specific profile
kunomax profile create work2 --clone-from work

# Clone everything from a specific profile
kunomax profile create work2-backup --clone-from work --clone-all
```

## `kunomax profile describe`

```bash
kunomax profile describe [<name>] [options]
```

Read or set an agent's description. The description is consumed by the kanban orchestrator to route tasks based on what each agent is good at, rather than guessing from the agent name alone. Persisted in `<profile_dir>/profile.yaml` so it survives reboots and is shared with the gateway.

With no flags, prints the current description (or `(no description set for '<name>')` if empty).

| Argument / Option | Description |
|-------------------|-------------|
| `<name>` | Agent to describe. Required unless `--all --auto` is used. |
| `--text "<text>"` | Set the description to this exact text (user-authored). Overwrites any existing description. |
| `--auto` | Auto-generate a 1-2 sentence description via the auxiliary LLM, based on the agent's installed skills, configured model, and name. Configure the model under `auxiliary.profile_describer` in `config.yaml`. Auto-generated descriptions are marked `description_auto: true` so the dashboard can flag them for review. |
| `--overwrite` | With `--auto`, replace user-authored descriptions too (default: skip agents whose description was set explicitly). |
| `--all` | With `--auto`, sweep every agent missing a description. |

**Examples:**

```bash
# Read the current description
kunomax profile describe researcher

# Set it explicitly
kunomax profile describe researcher --text "Reads source code and writes findings."

# Let the LLM generate one
kunomax profile describe researcher --auto

# Fill in descriptions for every profile that doesn't have one
kunomax profile describe --all --auto
```

## `kunomax profile delete`

```bash
kunomax profile delete <name> [options]
```

Deletes an agent and removes its shell alias.

| Argument / Option | Description |
|-------------------|-------------|
| `<name>` | Agent to delete. |
| `--yes`, `-y` | Skip confirmation prompt. |

**Example:**

```bash
kunomax profile delete mybot
kunomax profile delete mybot --yes
```

:::warning
This permanently deletes the agent's entire directory including all config, memories, sessions, and skills. The `default` agent (`~/.kunomax`) cannot be deleted — use `kunomax uninstall` to remove everything.
:::

## `kunomax profile show`

```bash
kunomax profile show <name>
```

Displays details about an agent including its home directory, configured model, gateway status, skills count, and configuration file status.

The skills count here (and in `kunomax profile list`) is counted on the spot. The Desktop and dashboard agent lists are polled every few seconds, so they show the last known count instead and refresh it in the background — a freshly started backend may briefly show `0` skills for an agent until the first background count lands, and a skill you just installed appears in those lists within about a minute.

This shows the agent's Kunomax home directory, not the terminal working directory. Terminal commands start from `terminal.cwd` (or the launch directory on the local backend when `cwd: "."`).

| Argument | Description |
|----------|-------------|
| `<name>` | Agent to inspect. |

**Example:**

```bash
$ kunomax profile show work
Profile: work
Path:    ~/.kunomax/profiles/work
Model:   anthropic/claude-sonnet-4 (anthropic)
Gateway: stopped
Skills:  12
.env:    exists
SOUL.md: exists
Alias:   ~/.local/bin/work
```

## `kunomax profile alias`

```bash
kunomax profile alias <name> [options]
```

Regenerates the shell alias script at `~/.local/bin/<name>` (`<name>.bat` on Windows). Useful if the alias was accidentally deleted or if you need to update it after moving your Kunomax installation.

| Argument / Option | Description |
|-------------------|-------------|
| `<name>` | Agent to create/update the alias for. |
| `--remove` | Remove the wrapper script instead of creating it. Also removes an orphan alias whose agent was deleted: pass the alias name (`kunomax doctor` lists them). |
| `--name <alias>` | Custom alias name (default: agent name). |

**Example:**

```bash
kunomax profile alias work
# Creates/updates ~/.local/bin/work

kunomax profile alias work --name mywork
# Creates ~/.local/bin/mywork

kunomax profile alias work --remove
# Removes the wrapper script
```

## `kunomax profile rename`

```bash
kunomax profile rename <old-name> <new-name>
```

Renames an agent. Updates the directory and shell alias. A gateway service installed under the
old name (`kunomax -p <old-name> gateway install`) is removed, whether or not the gateway is
running, because it would start the old name at the next login; reinstall it with
`kunomax -p <new-name> gateway install`. Inside the Docker image the s6 gateway slot moves to the
new name.

| Argument | Description |
|----------|-------------|
| `<old-name>` | Current agent name. |
| `<new-name>` | New agent name. |

**Example:**

```bash
kunomax profile rename mybot assistant
# ~/.kunomax/profiles/mybot → ~/.kunomax/profiles/assistant
# ~/.local/bin/mybot → ~/.local/bin/assistant
```

The rename also migrates the agent's persisted session/routing identity — session keys
(`agent:<old>:*`), `sessions.profile_name`, heartbeats, and routing/delivery rows — to the new
name. A live multiplexed gateway owns that migration (it holds the routing index in memory), so
when it is running the CLI delegates to it. Checkpoint (`/rollback`) history of workspaces that
live inside the agent directory is rekeyed to their new path as well, so it stays reachable
after the rename; `kunomax profile migrate-identity` retries that step too if it was reported as
failed.

## `kunomax profile migrate-identity`

```bash
kunomax profile migrate-identity <old-name> <new-name>
```

Retries the identity migration of a rename that already completed. Run it if `kunomax profile
rename` warned that the live gateway could not migrate session identity: restart the gateway
(it reloads the routing index from the database, so the migration lands), or stop it — with no
gateway holding the store the command performs the durable rewrite itself.

The migration is driven by the rows that still name `<old>`, so `profiles/<old>` does not have
to exist; only `<new>` is checked. Idempotent — re-running a completed migration succeeds with
nothing left to rekey. Exits non-zero when a live gateway refuses the migration, when a
database rejects the rewrite (a routing collision, a lock, or one of the two databases failing
while the other succeeds), naming the database and error.

**Example:**

```bash
kunomax profile rename mybot assistant
# ⚠ Profile was renamed, but the live gateway could not migrate session identity (…).
#   Restart the gateway, then run:
#     kunomax profile migrate-identity mybot assistant

kunomax profile migrate-identity mybot assistant
# ✓ Session/routing identity migrated: mybot → assistant
```

## `kunomax profile purge-identity`

```bash
kunomax profile purge-identity <name>
```

Retries the identity purge of a delete that already completed. Run it if `kunomax profile delete`
reported that its session/routing identity settlement is still pending: restart the gateway (it
reloads the routing index from the database, so the purge lands), or stop it — with no gateway
holding the store the command performs the durable delete itself.

The purge keys off `<name>` alone, so the agent directory does not have to exist — but an agent
that is live again under that name is refused: identity is settled by name, so purging it would take
the new agent's routing with it. Routing keys (`agent:<name>:*`), heartbeat rows and the agent's
Telegram topic bindings/mode rows are deleted; `delivery_obligations` rows are marked `abandoned`
rather than dropped, so pending delivery state is not lost silently. Session rows are not deleted by
the purge itself — it settles identity, not history; whether a conversation record outlives a delete
is decided by `kunomax profile delete`, which removes the agent's own `profiles/<name>/`, its
`state.db` included. Idempotent — re-running a completed purge succeeds with nothing left to purge.
Exits non-zero when the name is a live agent again, when a live gateway refuses the purge, or when
a database rejects the delete (a lock, or a partial failure).

**Example:**

```bash
kunomax profile delete mybot
# ⚠ Profile was deleted, but the live gateway could not purge its session identity (…).
#   Restart the gateway, then run:
#     kunomax profile purge-identity mybot

kunomax profile purge-identity mybot
# ✓ Session/routing identity purged: mybot
```

## `kunomax profile export`

```bash
kunomax profile export <name> [options]
```

Exports an agent as a compressed tar.gz archive — a portable snapshot you can back up, move to another machine, or hand to someone else. `auth.json`, `.env` and the other credential stores are always excluded; see [what an export file contains](../user-guide/profile-distributions.md#what-an-export-file-contains).

Also available in chat as [`/backup export`](./slash-commands.md), and in the desktop app via **⌘K → Export agent…** or an agent square's right-click menu. A desktop export additionally stages `desktop.json` (skin, light/dark mode, custom themes, rail color, window layout) into the archive.

| Argument / Option | Description |
|-------------------|-------------|
| `<name>` | Agent to export. |
| `-o`, `--output <path>` | Output file path. Default: `~/.kunomax/profile-exports/<name>-<timestamp>.tar.gz` (under the default Kunomax home, never the current directory). If that directory sits inside a Git checkout, Kunomax uses `~/.kunomax-profile-exports/` or a per-user temp directory instead, and refuses with an error if every candidate is inside a checkout; pass `-o` in that case. |

**Example:**

```bash
kunomax profile export work
# Creates ~/.kunomax/profile-exports/work-<timestamp>.tar.gz and prints the path

kunomax profile export work -o ./work-2026-03-29.tar.gz
```

See [Export and import an agent file](../user-guide/profile-distributions.md#export-and-import-a-profile-file) for exactly what lands in the archive and what to check before sending one to someone else.

## `kunomax profile import`

```bash
kunomax profile import <archive> [options]
```

Imports an agent from a tar.gz archive, as a new agent. Refuses to overwrite an existing agent, and cannot import as `default` (the built-in root agent) — pass `--name` in either case. A shell wrapper is created when the name doesn't collide with an existing command.

Also available in chat as [`/backup import`](./slash-commands.md), and in the desktop app via **⌘K → Import agent…** or the import button beside the agent rail's **+**. A desktop import also applies any bundled `desktop.json` overlay (theme, layout) and switches you into the new agent.

| Argument / Option | Description |
|-------------------|-------------|
| `<archive>` | Path to the tar.gz archive to import. |
| `--name <name>` | Name for the imported agent (default: inferred from archive). |

**Example:**

```bash
kunomax profile import ./work-2026-03-29.tar.gz
# Infers profile name from the archive

kunomax profile import ./work-2026-03-29.tar.gz --name work-restored
```

## Distribution commands

:::tip
**New to distributions?** Start with the [Agent Distributions user guide](../user-guide/profile-distributions.md) — it covers the why, when, and how with full examples. The sections below are a dry CLI reference for when you know what you want.
:::

Distributions turn an agent into a shareable, versioned artifact published
as a **git repository**. A recipient installs the distribution with a single
command and can update it in place later without touching their local
memories, sessions, or credentials.

`auth.json` and `.env` are never part of a distribution — they stay on the
installing user's machine.

The recipient's user data (memories, sessions, auth, their own edits to
`.env`) is always preserved across the initial install and subsequent
updates.

:::info
Two ways to share an agent, and they complement each other. `kunomax profile export` / `import` (also `/backup export` and `/backup import` in chat) produce a **single file** — no repo, no manifest, and a desktop export carries your theme and layout too. Distribution (`install` / `update` / `info`) publishes an agent as a **git repo** so recipients can pull versioned updates later. Backup and restore is the export file's other job. See [Two ways to share an agent](../user-guide/profile-distributions.md#two-ways-to-share-a-profile).
:::

### `kunomax profile install`

```bash
kunomax profile install <source> [--name <name>] [--alias] [--force] [--yes]
```

Installs an agent distribution from a git URL or a local directory.

| Option | Description |
|--------|-------------|
| `<source>` | Git URL (`github.com/user/repo`, `https://...`, `git@...`, `ssh://`, `git://`) or a local directory containing `distribution.yaml` at its root. |
| `--name NAME` | Override the agent name from the manifest. |
| `--alias` | Also create a shell wrapper (e.g. `telemetry` → `kunomax -p telemetry`). |
| `--force` | Overwrite an existing agent of the same name. User data is still preserved. |
| `-y`, `--yes` | Skip the manifest-preview confirmation prompt. |

The installer shows the manifest, lists required env vars, and warns about
cron jobs before asking for confirmation. Required env vars go into a
`.env.EXAMPLE` file you copy to `.env` and fill in.

**Examples:**

```bash
# Install from a GitHub repo (shorthand)
kunomax profile install github.com/kyle/telemetry-distribution --alias

# Install from a full HTTPS git URL
kunomax profile install https://github.com/kyle/telemetry-distribution.git

# Install from SSH
kunomax profile install git@github.com:kyle/telemetry-distribution.git

# Install from a local directory during development
kunomax profile install ./telemetry/
```

### `kunomax profile update`

```bash
kunomax profile update <name> [--force-config] [--yes]
```

Re-clones the distribution from its recorded source and applies updates.
Distribution-owned files (SOUL.md, mcp.json) are overwritten and the
skills and cron jobs the distribution ships are replaced; skills or cron
jobs you added under `skills/` or `cron/` yourself stay in place. User data
(memories, sessions, auth, .env) is never touched. A symlinked `skills/`,
`cron/` or skill category directory is refused before anything is written — replace the link with a real
directory and re-run.

`config.yaml` is preserved by default to keep your local overrides.
Pass `--force-config` to reset it to the distribution's shipped config.

### `kunomax profile info`

```bash
kunomax profile info <name>
```

Prints the agent's distribution manifest — name, version, required
Kunomax version, author, env var requirements, the source URL/path, and
the `Installed:` timestamp recorded when the distribution was last
`install`-ed or `update`-d. Useful for checking what a shared agent
needs before installing it, and for spotting "this agent was installed
6 months ago and hasn't been updated."

`kunomax profile list` also shows the distribution name and version in a
`Distribution` column, and `kunomax profile show <name>` / `delete <name>`
surface the source URL so you can tell at a glance which agents came
from a git repo vs. were created locally.

### Private distributions

A private git repository works as a distribution source with no extra
configuration — the install shells out to your normal `git` binary, so
whatever authentication your shell is already set up for (SSH key,
`git credential` helper, GitHub CLI's stored HTTPS credentials) applies
transparently.

```bash
# Uses your SSH key, the same as any other `git clone`
kunomax profile install git@github.com:your-org/internal-assistant.git

# Uses your git credential helper
kunomax profile install https://github.com/your-org/internal-assistant.git
```

If a clone prompts for credentials interactively in your terminal during
install, that prompt flows through. Set up your auth the way you'd
normally use `git clone` against the same repo first, then install.

### Distribution manifest (`distribution.yaml`)

Every distribution has a `distribution.yaml` at the root of its repository:

```yaml
name: telemetry
version: 0.1.0
description: "Compliance monitoring harness"
kunomax_requires: ">=0.12.0"
author: "Your Name"
license: "MIT"
env_requires:
  - name: OPENAI_API_KEY
    description: "OpenAI API key"
    required: true
  - name: GRAPHITI_MCP_URL
    description: "Memory graph URL"
    required: false
    default: "http://127.0.0.1:8000/sse"
distribution_owned:   # optional; defaults to SOUL.md, config.yaml,
                      #   mcp.json, skills/, cron/, distribution.yaml
  - SOUL.md
  - skills/compliance/
  - cron/
```

`kunomax_requires` supports `>=`, `<=`, `==`, `!=`, `>`, `<`, or a bare
version (treated as `>=`). Install fails with a clear error if the current
Kunomax version doesn't satisfy the spec.

`distribution_owned` is optional. If set, only those paths are updated;
anything else in the agent stays user-owned. A directory of skills, such as
`skills/` or a category like `skills/research/`, is merged per skill: the skills
the distribution ships are replaced, and skills you added there stay. A skill
the author later drops from the distribution is left in place on update, as
with top-level `skills/`. If omitted, the defaults above apply.

### Publishing a distribution

Authoring a distribution is just a git push:

1. In your agent directory, create `distribution.yaml` with at least `name`
   and `version`.
2. Initialize a git repo (or use an existing one) and push to GitHub /
   GitLab / any host Kunomax can clone from.
3. Tell recipients to run `kunomax profile install <your-repo-url>`.

Use git tags for versioned releases — recipients who clone `HEAD` get your
latest state, and you can always bump `version:` in the manifest.

## `kunomax -p` / `kunomax --profile`

```bash
kunomax -p <name> <command> [options]
kunomax --profile <name> <command> [options]
```

Global flag to run any Kunomax command under a specific agent without changing the sticky default. This overrides the active agent for the duration of the command.

| Option | Description |
|--------|-------------|
| `-p <name>`, `--profile <name>` | Agent to use for this command. |

**Examples:**

```bash
kunomax -p work chat -q "Check the server status"
kunomax --profile dev gateway start
kunomax -p personal skills list
kunomax -p work config edit
```

## `kunomax completion`

```bash
kunomax completion <shell>
```

Generates shell completion scripts. Includes completions for agent names and agent subcommands.

| Argument | Description |
|----------|-------------|
| `<shell>` | Shell to generate completions for: `bash`, `zsh`, or `fish`. |

**Examples:**

```bash
# Install completions
kunomax completion bash >> ~/.bashrc
kunomax completion zsh >> ~/.zshrc
kunomax completion fish > ~/.config/fish/completions/kunomax.fish

# Reload shell
source ~/.bashrc
```

After installation, tab completion works for:
- `kunomax profile <TAB>` — subcommands (list, use, create, etc.)
- `kunomax profile use <TAB>` — agent names
- `kunomax -p <TAB>` — agent names

## See also

- [Agents User Guide](../user-guide/profiles.md)
- [CLI Commands Reference](./cli-commands.md)
- [FAQ — Agents section](./faq.md#profiles)
