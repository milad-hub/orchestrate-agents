# Permission Policy

Policy: **balanced** — no agent asks for or suggests running without
permission prompts (`allowBypassPermissions: false`). The bundle sets no
permission mode itself: delegates run in the mode of the session that started
them, so a session started without prompts runs its delegates without prompts.

## Per-role envelope

| Capability | Manager | Researcher | Worker | Validator | Judge |
|---|---|---|---|---|---|
| Read repository | yes | yes | yes | yes | yes |
| Write source | yes | no | assigned scope | **no** | no |
| Write tests/fixtures/snapshots | yes | no | packet-gated (default off) | packet-gated (default off) | no |
| Run project commands | yes | safe inspection only | yes (build/serve default off) | yes (build/serve default off) | safe diagnostics only |
| Spawn agents | **yes (only one)** | no | no | no | no |
| Mutating MCP / external systems | approval-gated | no | approval-gated | approval-gated | no |
| Repository-memory reads | yes | yes | yes | yes | yes |
| Repository-memory writes | no | no | no | no | no |

## Enforcement mechanism

- Tool-level: `tools:` allowlists (the generated agents do not rely on
  `disallowedTools`). Researcher and judge get no Edit/Write/NotebookEdit
  and no Agent. The worker gets Edit/Write but not Agent. The validator
  gets Edit/Write only when test writes are enabled. This holds the edit
  tools back and nothing more: every delegate has Bash.
- **Codex**: none of the above applies. Delegates inherit the session's
  sandbox, approvals and MCP servers, and a role file cannot narrow them. The
  envelope is held by prompts and by the manager comparing the checkout
  before and after.
- **Limitation**: Claude Code cannot natively restrict (a) Bash to
  read-only commands, (b) the validator's writes to test files only when
  test writes are enabled, or (c) worker writes to an assigned scope. These are enforced by strong
  prompt rules, manager review of the diff, and judge audit. Documented in
  README-orchestration.md.
- Destructive Git (reset --hard, push --force, checkout over dirty files,
  clean -f, branch -D, history rewrite) is forbidden for all agents unless
  the user explicitly approves the specific command.
- External mutations (Azure DevOps writes, pushes, publishes, network
  side effects) require explicit user approval routed through the manager
  (policies/external-systems.md).
- Persistent agent memory: disabled — no `memory` frontmatter, no writes
  to `{{AGENT_HOME_DIR}}/projects/*/memory` by orchestration agents.
