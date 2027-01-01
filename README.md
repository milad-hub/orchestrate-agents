# orchestrate-agents

[![CI](https://github.com/milad-hub/orchestrate-agents/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/milad-hub/orchestrate-agents/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/github/license/milad-hub/orchestrate-agents)](LICENSE) [![Changelog](https://img.shields.io/badge/changelog-what's_new-7a5cc9)](CHANGELOG.md)

Adds `/orchestrate` to [Claude Code](https://claude.com/claude-code) and `$orchestrate` to [Codex CLI](https://developers.openai.com/codex). Your session becomes a manager that plans a task, hands parts of it to specialised agents and checks the result before it reports back. You choose how much checking you want to pay for.

> **Independent project.** Not made, endorsed or supported by Anthropic or OpenAI. “Claude” and “Claude Code” belong to Anthropic, “Codex” belongs to OpenAI.

<p>
  <img src="docs/pictures/settings-claude.png" width="49%" alt="The settings page on its Claude Code tab: a dial from Swift to Exhaustive, set to Swift, with the model and effort of each agent below">
  <img src="docs/pictures/settings-codex.png" width="49%" alt="The Codex CLI tab: the dial is on Thorough with one setting changed by hand and a button to reset it">
</p>

## How it works

```
Your task
  → manager (your session)    plans, delegates, reviews every change
    → researcher              reads the code, never edits
    → workers                 edit the files they were given
    → validator               runs tests, lint and type checks
  → judge                     reviews the work and the manager
  → correction rounds         when something was rejected
  → one answer
```

Not every run uses all of them. One dial decides:

| | Swift *(default)* | Balanced | Thorough | Exhaustive |
|---|---|---|---|---|
| Researcher, validator, judge | off | off | on | on |
| Workers at the same time | 1 | 3 | 4 | 6 |
| Correction rounds | 0 | 1 | 3 | 5 |

With a role off, the manager does that work itself. So the default is quick and cheap, with the manager's own review as the only check; pick **Thorough** or **Exhaustive** for an independent one. Every setting can also be changed alone: [docs/settings.md](docs/settings.md).

**The two platforms differ in one important way:**

- **Claude Code:** each worker edits in a Git worktree of its own. The researcher and the judge get no edit tools. They can still run shell commands. That these change no files is an instruction, not a barrier.
- **Codex CLI:** all agents work in your checkout with the permissions of your session. Their limits are instructions, not barriers, so choose the sandbox and approvals of the session accordingly.

## Requirements

- [Claude Code](https://claude.com/claude-code), [Codex CLI](https://developers.openai.com/codex), or both
- Windows with PowerShell 5.1 or later, or macOS, Linux, WSL or Git Bash with bash
- Git
- Python 3.7 or later, for the settings page and the check of the install

There are no packages to install. The bundle is Markdown, JSON and TOML, plus the scripts that install and check it.

Every change is tested by installing on Windows, macOS and Linux. Those tests check the files and settings; they do not run the agents.

## Install

1. Run the installer. On Windows:

   ```powershell
   irm https://raw.githubusercontent.com/milad-hub/orchestrate-agents/main/bootstrap.ps1 | iex
   ```

   On macOS, Linux, WSL or Git Bash:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/milad-hub/orchestrate-agents/main/bootstrap.sh | bash
   ```

2. Choose the platform, and whether to install for all projects or for one.
3. Open a new session and run the sync once on each platform: `/orchestrate-sync` in Claude Code, `$orchestrate-sync` in Codex. It looks at the tools, plugins and MCP servers you have and sets up the agents for them. Without it everything works, but the Claude Code agents only get the basic tools.

These one-liners run code you have not read. To read it first, clone and run the installer from there:

```bash
git clone https://github.com/milad-hub/orchestrate-agents.git
cd orchestrate-agents
./install.sh
```

On Windows, the last line is `.\install.ps1`. If Windows says that running scripts is disabled, use `powershell -ExecutionPolicy Bypass -File .\install.ps1`, which allows it for this one run.

To upgrade, run the installer again, then the sync. Your settings and the knowledge files you edited are kept. Details and scripted installs: [docs/installing.md](docs/installing.md).

## Use

In Claude Code:

```
/orchestrate <task>
```

In Codex:

```
$orchestrate <task>
```

In Claude Code you can also start a session as the manager:

```
claude --agent task-orchestrator
```

Use it for work with several steps. For a small change, a normal prompt is faster and cheaper.

Writing test files and running build or dev servers are off until you allow them. To change that, or anything else, open the settings page (for Codex, use `~/.codex`):

```bash
python3 ~/.claude/orchestrator-spec/config-ui.py
```

The installer also writes `README-orchestration.md` beside your install, with the roles, permissions, troubleshooting and examples for the system you have.

## Privacy

- This project collects nothing: no telemetry, no account, no server of its own.
- The one-line installers download this repository from GitHub. After that, the installer and the settings page do not use the internet. The page is served only on your own computer, and each start gets a new key.
- The agents run inside Claude Code or Codex. What you ask and the code they read go to Anthropic or OpenAI, as in any other session, and under your account and its terms. More agents means more usage.
- Files are written to `~/.claude` and `~/.codex`, or to those folders of one project. For Codex, the number of parallel agents is always set in `~/.codex/config.toml`, unless you already have an `[agents]` part there. During a run, the manager may save a short profile of your repository in `.orchestrate/` inside it.

## Uninstall

Run `./install.sh --uninstall` or `.\install.ps1 -Uninstall`, or without a clone:

```bash
curl -fsSL https://raw.githubusercontent.com/milad-hub/orchestrate-agents/main/bootstrap.sh | bash -s -- --uninstall
```

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/milad-hub/orchestrate-agents/main/bootstrap.ps1))) -Uninstall
```

It lists every path before it deletes anything. Your own agents and skills stay, and so does `~/.codex/config.toml`. Delete `.orchestrate/` in your repositories yourself.

## Help and contributing

- Something wrong, or an idea: [open an issue](https://github.com/milad-hub/orchestrate-agents/issues)
- A security problem: [report it privately](SECURITY.md)
- Changing the bundle: [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/](docs/README.md)
- What changed: [CHANGELOG.md](CHANGELOG.md)

## License

[MIT](LICENSE)
