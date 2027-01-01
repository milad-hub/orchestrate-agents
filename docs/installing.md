# Installing, upgrading and removing

**Source:** [install.sh](../install.sh), [install.ps1](../install.ps1),
[bootstrap.sh](../bootstrap.sh), [bootstrap.ps1](../bootstrap.ps1)

The commands are in the [README](../README.md#install). This page explains what
they do and what they leave behind.

## What the installer asks

Before it writes anything, the installer checks this machine for `git`,
Python 3.7 or later and the CLI for the platform you picked, and tells you what
would break if one is missing. Then it asks two questions:

1. **Platform** — Claude Code, Codex CLI, or both.
2. **Scope** — globally (`~/.claude` and/or `~/.codex`, available in every
   project) or into one project's `.claude/` or `.codex/` directory.

For Codex, the `[agents]` concurrency setting always goes into the global
`~/.codex/config.toml`, also for an install into one project. Your existing
`config.toml` is never overwritten, and existing `agents` settings are left
untouched, however they are written. Only a file without any gets an `[agents]`
table added at its end, and the file as it was is saved beside it as
`config.toml.before-orchestrate`. The installer says something when
`max_concurrent_threads_per_session` (or `max_threads`, its older name) is
missing or below 8, the highest number of workers the settings page can select.
Codex only runs what the manager asks for, so a higher cap costs nothing and a
lower one silently shrinks the fan-out.

If orchestrate is **already installed**, the installer says so and offers a
menu before asking anything else:

```
Orchestrate is already installed:
  C:\Users\you\.claude
  C:\Users\you\.codex

What next? (Up/Down move, Enter confirm):
  > (x) Reinstall or upgrade (keeps your orchestration.json)
    ( ) Open the settings UI
    ( ) Uninstall
```

It looks in the global targets and in the current directory, so a
project-scoped install is found by re-running the installer inside that
project.

If the bundle is not installed but **files of the same names are there**, such
as your own `agents/test-validator.md`, the installer lists them and asks
before it overwrites anything. The answer is no unless you say yes. An
`orchestration.json` found there is replaced as well, not used: a project you
cloned could bring one that allows more than the shipped settings.

The bootstrap scripts download this repository's archive into a temporary
directory, run the installer from it and delete the directory afterwards.
`ORCH_REF` picks another branch or tag than `main`. Downloading the ZIP by hand
works too: the installer only reads `templates/` and never calls `git` on
itself.

On Windows, `bootstrap.ps1` runs the installer in a PowerShell process of its
own that may run scripts, because Windows does not allow them by default. Your
own setting does not change. A rule set by your organisation still applies.

## Scripted installs

Set `ORCH_NONINTERACTIVE=1` and choose with `ORCH_PLATFORM` (`claude`, `codex`
or `both`), `ORCH_SCOPE` (`global` or `project`), `ORCH_PROJECT_DIR` and
`ORCH_OVERWRITE` (`y` or `n`). The header of each installer lists them all.
Without `ORCH_OVERWRITE=y` an existing install stays as it is, and files of your
own with the same names stop the installer with exit code 1.

## Permissions and models after an install

This page writes `/orchestrate-sync`, as in Claude Code. Codex calls skills with
`$`, so there it is `$orchestrate-sync`.

**Test-file writes and build/serve commands are OFF**, because widening a
permission is a deliberate decision, not a question to answer while skimming
an installer. Turn them on the same way you change anything else after
install: run `/orchestrate-sync`, which flips the flag in `orchestration.json`
and the validator's tool allowlist together, so the two can't disagree. For
scripted installs, `ORCH_ALLOW_TEST_WRITES=y`
and `ORCH_ALLOW_BUILD_SERVE=y` still set them up front.

The installer does **not** ask about models or effort either. Those ship as the
Swift profile — a sonnet manager at medium effort, and every delegate on haiku
(researcher low, worker medium, validator low, judge medium) — and
`/orchestrate-sync` owns them from there. It *verifies* them on every
run (the shipped `orchestrator-spec/verify-install.py` checks that the
agent frontmatter, `orchestration.json` and the README table all agree)
and raises the question with you only when something actually moved: a
disagreement, a model that no longer exists on your account, or a better
tier appearing. Run `/orchestrate-sync models` to change them
deliberately. (The manager's model only binds under `claude --agent task-orchestrator`;
`/orchestrate` adopts the manager role in your current session, so it
runs on that session's model. Codex delegates ship with no model pinned
and inherit the Codex session model.)

## Upgrading

Re-run the installer over an existing install. The generated tree — agents,
skills, spec, README — is replaced; that is what upgrading means. Your
`orchestration.json` is **kept**, because it holds the models, effort,
permission flags and capability deny list `/orchestrate-sync` reconciled
for your machine, and the installer says so when it keeps it. It then writes
your models, effort and test-write permission into the new agent files, and
keeps a model you pinned in a Codex role file. When test-file writes are on, it
says that the validator gets `Edit` and `Write`. Kept settings win over
`ORCH_ALLOW_TEST_WRITES` and `ORCH_ALLOW_BUILD_SERVE`, which only matter for a
first install. This step needs Python. Without it the installer warns that the
agents have the shipped models, and prints the command to run later.

Documents you edited or added under `orchestrator-spec/knowledge/` are kept
too, and the index is rebuilt to include them. The installer compares each
file with the hash it recorded in `knowledge-hashes.txt`, and lists the ones
it kept. An install from before that file existed has nothing to compare
with, so any document that differs from the new release is kept; delete a
listed file and reinstall to take the release's version. Uninstalling still
removes the whole directory.

A document that a new release no longer ships is deleted when nobody edited it.
An edited one is kept and listed.

Agent `tools:` allowlists *are* regenerated, on purpose: re-deriving them against your current plugins and servers is
`/orchestrate-sync`'s job, and carrying a stale allowlist forward would
resurrect entries for things that have since disappeared. So run
`/orchestrate-sync` after an upgrade. It also re-blesses the prompt-body
hashes, which the installer clears so a new bundle's prompts don't look like
tampering.

## Upgrading a config from an older bundle

`orchestration.json` is kept across upgrades on purpose, so a bundle that
changes the schema leaves your file behind. Neither installer can parse JSON,
so the migration lives with the verifier:

```bash
python3 ~/.claude/orchestrator-spec/verify-install.py --migrate ~/.claude
```

`/orchestrate-sync` runs it, and the config UI offers it when it sees an old
file. It is a no-op when the schema already matches. Every older schema
migrates to the current one: **3 → 4** backfills the `knowledge` block with
the shipped defaults, and with `allowProposals` off — a migration never hands
an existing install a new write; **2 → 4** additionally adds
`workflow.researchPolicy`, `judgePolicy` and `validationPolicy` (`never` /
`auto` / `always`), derived from the booleans they replace; **1 → 4** on top of
that drops two descriptive blocks nothing reads any more and backfills the
bounded-execution keys (`agentTimeoutSeconds`, `waitSliceSeconds`,
`maximumAgentRetries`). Any of them leaves an install behaving exactly as
before until you pick a profile. A key you had already tuned is never
overwritten.

## Uninstalling

The commands are in the [README](../README.md#uninstall). The installer asks the
same two questions, platform and scope, then lists every path it is about to
delete and asks once before deleting anything.

It removes only what the bundle installed: the five agent files, the
`orchestrate` and `orchestrate-sync` skills, `orchestrator-spec/`,
`README-orchestration.md` and `orchestration.json`. Your own agents and
skills in the same directories are left alone, and `agents/` or `skills/`
is only removed if uninstalling emptied it. `~/.codex/config.toml` is not
touched — other agents may depend on its `[agents]` table.
