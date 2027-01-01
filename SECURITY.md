# Security

## Supported versions

Fixes go into the latest version on `main` only. Run the installer again to get them.

## Report a problem

Report privately, not in an issue: open the [Security tab](https://github.com/milad-hub/orchestrate-agents/security) and choose **Report a vulnerability**. Include your system, the version of Claude Code or Codex, and the smallest steps that show the problem. Expect a first answer within a week. Fix and advisory are published together.

## In scope

- The installers running code from the folder they install into, or writing or deleting anything they do not list
- The settings page accepting a request from another website, another computer, or without the key of the current start
- A profile, an import, an upgrade or a migration that widens a permission you did not widen
- A Claude Code agent that gets a tool its role must not have
- Credentials shown or copied by `verify-install.py`, the settings page or its export

## Out of scope

- Problems in Claude Code or Codex itself; report those to Anthropic or OpenAI
- Codex agents that can do what your session can do. Codex gives every agent the permissions of the session, and the role files cannot narrow them. The README says so
- An agent that ignores its instructions without getting around a permission. Open a normal issue for that
