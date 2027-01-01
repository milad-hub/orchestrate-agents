# Contributing

By taking part you agree to the [code of conduct](CODE_OF_CONDUCT.md).

## Set up

You need Git, Python 3.7 or later, and bash or Windows PowerShell 5.1. There is nothing to build and nothing to install.

```bash
git clone https://github.com/milad-hub/orchestrate-agents.git
cd orchestrate-agents
```

The tests install into a temporary folder. They never touch your own `~/.claude` or `~/.codex`. To try a change by hand, install it into an empty project folder.

## Where things are

| Path | What it is |
|---|---|
| `templates/orchestrator-spec/` | The shared description of all roles and rules, the knowledge files, the check of an install (`verify-install.py`) and the settings page (`config-ui.py`) |
| `templates/agents/`, `templates/skills/` | What gets installed for Claude Code |
| `templates/codex/` | What gets installed for Codex |
| `install.*`, `bootstrap.*` | The installers, each once for bash and once for PowerShell |
| `tests/` | The tests, see [docs/testing.md](docs/testing.md) |
| `tools/pictures.py` | Makes the pictures in the README from a demo install. Needs Chrome, Chromium or Edge |

## Rules

- A change in behaviour goes into `templates/orchestrator-spec/` first, then into the Claude Code and the Codex files. `tests/check-drift.py` compares them.
- A new rule about settings is also a check in `verify-install.py`, with a case that shows it fails.
- Both installers do the same. Change both.
- Nothing widens a permission as a side effect.
- After adding or removing a knowledge file, update the index:

  ```bash
  python3 templates/orchestrator-spec/verify-install.py --index-knowledge templates/orchestrator-spec
  ```

[docs/extending.md](docs/extending.md) has step-by-step instructions for each kind of change.

## Check

```bash
./tests/smoke-test.sh
```

```powershell
.\tests\smoke-test.ps1
```

GitHub runs them on Linux, macOS and Windows for every pull request, so one of them is enough on your computer. They take a few minutes.

## Pull requests

Branch from `main`, keep the change small, and update the Unreleased part of [CHANGELOG.md](CHANGELOG.md). Every change to `main` comes through a pull request with passing checks. The checks of someone new start after the maintainer allows them.
