# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). There are no numbered versions yet: the installer always takes the latest state of `main`.

## [Unreleased]

Added:

- Tests on Linux, macOS and Windows for every change, a code scan, and guides for contributing and reporting security problems.
- Pictures of the settings page, and own pages for [settings](docs/settings.md) and for [installing and upgrading](docs/installing.md).

Changed:

- Upgrading keeps the knowledge files you edited or added, and lists them. Before, they were overwritten.
- The README describes the default setup as it is: one worker, with no separate researcher, validator or judge.

Fixed:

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

- The installers run their Python programs only from the bundle, never from the folder they install into. Before, a prepared project folder could run its own code during an upgrade or when opening the settings page.
