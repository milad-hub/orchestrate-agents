# orchestrate skill spec

Location: `{{AGENT_HOME_DIR}}/skills/orchestrate/SKILL.md` (global user skill).
Invocation: `/orchestrate <task>` in Claude Code, `$orchestrate <task>` in
Codex.

## Behavior

The skill is a thin entry point into the orchestration workflow. It does
NOT duplicate the manager prompt. It instructs the CURRENT SESSION to
adopt the manager role by reading and following
`{{AGENT_HOME_DIR}}/agents/task-orchestrator.md` directly. Rationale: whether
a subagent may spawn agents depends on the platform, its version and its
settings, so a spawned manager can lose its researcher/worker/validator/judge
pipeline (observed in the first live run); the main session can always spawn
agents, so the manager must run there. The session then executes the manager procedure:

- load `{{AGENT_HOME_DIR}}/orchestration.json`;
- dynamic capability discovery; instruction-hierarchy discovery; project command
  discovery; repository profile; knowledge assembly, ranked and budgeted;
- define acceptance criteria; delegate only when useful;
- at most `workflow.maximumParallelWorkers` parallel lower-level agents
  (default 1); no overlapping edits;
- bounded per-role deadlines, bounded wait slices, close-on-timeout with
  at most `workflow.maximumAgentRetries` retries (default 0), and cleanup
  of unfinished tracked agents after an interrupted run;
- manager review and validation required; independent judge as
  `workflow.judgePolicy` says (default `never`); at most
  `workflow.maximumCorrectionCycles` correction cycles (default 0);
- one consolidated final report relayed to the user.

## Frontmatter

`name: orchestrate`, `description` scoped to explicit orchestration
requests (multi-agent workflow for substantial tasks) so it does not
auto-trigger on trivial prompts.

## Alternative launch

`claude --agent task-orchestrator` runs the manager as the session's main
agent — identical behavior to the skill path. The orchestrator is never
the default agent.
