# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). There are no numbered versions yet: the installer always takes the latest state of `main`.

## [Unreleased]

Added:

- Tests on Linux, macOS and Windows for every change, a code scan, and guides for contributing and reporting security problems.
- Pictures of the settings page, and own pages for [settings](docs/settings.md) and for [installing and upgrading](docs/installing.md).

Changed:

- Upgrading keeps the knowledge files you edited or added, and lists them. Before, they were overwritten.
- The README describes the default setup as it is: one worker, with no separate researcher, validator or judge.
- The installed knowledge no longer contains five pages about this project itself. Before, agents got them in every repository from **Balanced** upwards. An upgrade removes them unless you edited them. Two are now in the documentation: [decisions](docs/decisions.md) and [glossary](docs/glossary.md).

Fixed:

- An upgrade keeps your models, effort and test-write setting, and a model you pinned for a Codex agent. Before, the agents went back to the shipped ones, and the next sync stopped with errors.
- The installer no longer adds a second `[agents]` part to `~/.codex/config.toml`, which stopped Codex from starting. This happened when the file had Windows line endings, a comment or spaces in that line, or `agents.max_threads`. When the installer does add the part, it first saves a copy of the file beside it.
- A first install asks before it replaces agents and skills of your own that have the same names. Before, they were overwritten without a question.
- A Codex install passes its own check with Python 3.7 to 3.10. Before, a correct install was reported as broken.
- The instructions for Codex say `$orchestrate` and `$orchestrate-sync`. Before, they said `/orchestrate`, which Codex does not know.
- The sync compares plugins, skills and MCP servers on every run. Before, it stopped early when the version of Claude Code or Codex was the same as last time.
- The documentation no longer says that Claude Code enforces read-only agents. They have no edit tools, but they can run shell commands. That these write nothing is an instruction, which the manager checks.
- `./install.sh` from a clone starts on macOS and Linux. Before, it was not marked as executable.
- The one-line install on Windows leaves the PowerShell window open. Before, the window closed at the end, and the next steps could not be read.
- The one-line install works on Windows when running scripts is disabled, which is the default. Only the installer's own process may run scripts; your setting does not change.
- On Windows PowerShell 5.1, special characters in the installed files are no longer garbled.
- The installers can take another branch or a tag with `ORCH_REF`.
- The documentation no longer says that Codex agents are isolated or limited by their role. They share your checkout and have the permissions of your session.
- The documentation no longer says that subagents can never start other subagents. Both platforms can allow it; the manager still runs as your session, because a started one can lose its agents.
- The installed guides and `/orchestrate-sync` name the real defaults: one agent at a time, no judge, no correction rounds, and the models and effort that ship.
- The settings page explains what **never** means for the researcher, judge and validator: the manager does that work itself. Before, it said that research and checks are skipped.
- The settings page says correctly that the shipped knowledge files together are larger than the default limit.

Security:

- A first install no longer uses an `orchestration.json` that is already in the folder. Before, a cloned project could bring one that allows more than the shipped settings.
- The installers run their Python programs only from the bundle, never from the folder they install into. Before, a prepared project folder could run its own code during an upgrade or when opening the settings page.
