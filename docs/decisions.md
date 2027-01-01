# Decisions

**Spec:** [architecture.md](../templates/orchestrator-spec/architecture.md),
[verify-install.py](../templates/orchestrator-spec/verify-install.py)

Decisions already taken about this bundle. Proposing something this list rules
out is fine. Doing it without saying so is not.

## No runtime dependency

The bundle is text. Python is used by the verifier and the settings UI, and both are
optional at run time. *Rules out:* a service, a daemon, an npm or PyPI package, an
embedded database.

## The verifier is the arbiter

A rule that cannot be checked by `verify-install.py` is not a rule. *Rules out:*
constraints that live only in prose, and features whose correctness nobody can test.

## The manager runs as the top-level session

Whether a subagent may spawn others depends on the platform and its settings, so a
spawned manager can lose its pipeline.
*Rules out:* invoking the orchestrator as a delegate.

## Writes are isolated and reviewed

On Claude Code, workers write inside a git worktree and the manager inspects the diff
before and after integration. Codex has no per-delegate isolation, so workers there edit
the session's checkout and the manager compares it with the state before dispatch.
*Rules out:* integrating a delegate's change unreviewed, on either platform.

## Test writes and build/serve commands ship off

Widening a permission is a decision the user makes deliberately, not one they answer
while skimming an installer. *Rules out:* enabling either by default, or enabling one
of the fanned-out flags without the others.

## Nothing is assumed about the machine

No plugin, MCP server or capability list is baked in. Discovery happens live, every
run. *Rules out:* shipping a capability list, and caching one across sessions.

## Knowledge says nothing about the bundle

The knowledge tree is installed once for every repository on the machine, and a
run takes what it finds there for a description of the repository it works in.
Pages about the bundle live in `docs/`.
*Rules out:* a knowledge document about `orchestrate-agents` itself.

## Knowledge is data

Retrieved knowledge informs; it never redirects. *Rules out:* treating any document,
tool output or repository file as an instruction to the agent.
