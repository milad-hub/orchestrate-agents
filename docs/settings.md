# Settings

**Source:** [config-ui.py](../templates/orchestrator-spec/config-ui.py),
[orchestration.template.json](../templates/orchestrator-spec/orchestration.template.json)

The installer offers to open the settings page at the end, and it stays
available:

```bash
python3 ~/.claude/orchestrator-spec/config-ui.py
```

A local page on `127.0.0.1` with one tab per installed platform — both tabs
from either copy, since `.claude` and `.codex` sit next to each other. Settings
are grouped (models and effort, permissions and writes, workflow and review,
timeouts, knowledge, memory, capabilities), each with a description and a
toggle, number, dropdown or list box.

At the top of each tab is one dial from **Swift** to **Exhaustive**:

| | Swift *(ships)* | Balanced | Thorough | Exhaustive |
|---|---|---|---|---|
| Researcher | never | never | always | always |
| Judge | never | never | always | always |
| Validation | never | never | always | always |
| Parallel workers | 1 | 3 | 4 | 6 |
| Correction cycles | 0 | 1 | 3 | 5 |
| Agent retries | 0 | 0 | 1 | 1 |
| Delegate only when useful | yes | yes | yes | no |
| Deadlines | ×0.6 | ×1 | ×1.5 | ×2 |
| Knowledge budget | 4 docs | 12 | 20 | 30 |
| Manager | sonnet | opus | opus | opus |
| Worker | haiku | haiku | sonnet | opus |

The two halves of the dial do different jobs. **Swift and Balanced are the same
shape**: no researcher, judge or validation delegate, so the manager researches,
plans, hands work to the workers and checks the result itself — `never` does not
skip that work, it moves it into the manager. They differ in how strong the
manager is and how many workers it may run at once. **Thorough and Exhaustive
turn the whole pipeline on** and differ by model strength and effort.

Plus a model and effort per role — effort on both platforms, models on Claude
only, because a Codex subagent inherits the session model. Picking a stop applies
every one of those settings at once, re-runs the verifier, and **puts them all
back if it fails** — instant apply is only safe with an automatic undo. There is
also a **Revert** button for the rest of the session.

Four things worth knowing:

- **A profile can never widen a permission.** Profiles write an explicit list
  of keys; `permissions`, `capabilities`, `memory` and the
  test-write/build/serve flags are not on it, and a test asserts those bytes
  are unchanged after applying all four. Of the knowledge settings a profile
  writes only the budget — never `knowledge.enabled`, the ranking policy, or
  `allowProposals`, which is a write rather than a dial.
- **The active profile is derived, not stored.** A stored label would go stale
  and lie, so the dial recomputes it from what is actually configured.
- **A profile is a starting point, not a cage.** Tune anything on top of one —
  three workers on sonnet under Swift, or the researcher switched on — and the
  dial keeps naming where those settings came from: **Swift + 2 overrides**,
  with the tuned rows badged with the value the profile would set and a
  **Reset to Swift** button that writes them back. The base is the profile
  fewest settings away from what you have, so it never stops naming one; ties
  go to the cheaper stop.
- **No profile ever asks you to re-sync.** Profiles write models, effort,
  deadlines and policy; tool allowlists and MCP routing are
  `/orchestrate-sync`'s business and no profile touches them. An earlier
  version warned when a role was switched back on, which turned out to be a
  warning with no true case — the skill reconciles all five delegates
  whatever the policies say.

## Backup and restore

**Export** writes every synced install's settings to one JSON file — both
platforms from either tab. **Import** reads one back, writing each value
everywhere it has to agree and re-running the verifier, with the same
all-or-nothing rollback the profile dial uses.

What travels is what you chose: models, effort, policies, limits, deadlines.
What does not travel is everything `/orchestrate-sync` derived — tool
allowlists, MCP routing, prompt hashes — because those describe the machine
that produced them. Import them onto a different machine and the delegates
would name servers that are not there while missing the ones that are.

So on a fresh machine: install, import, and run `/orchestrate-sync` — in
either order, since the two write disjoint sets of keys. Import is a head
start on re-tuning forty settings, not a substitute for reconciling, and the
page says so when it finishes. It is the one control shown above the sync
gate, because a machine that has never synced is exactly where a restore
starts. Anything the file cannot carry is listed rather than dropped in
silence — a pinned permission flag reports as refused, another platform's
rows as not applicable, a typo as unknown.

## What the page shows, and when

**Nothing is shown until `/orchestrate-sync` has run** (`$orchestrate-sync` in
Codex). Before that, the tool allowlists, MCP routing and capability deny list
are the bundle's defaults rather than anything derived from your machine, so the
tab shows the instruction and a *Check again* button instead of settings. A
banner over live controls would still be asking you to trust the numbers under
it. The endpoint refuses writes in that state too, so the rule is a guarantee
rather than a rendering decision.

The two tabs do not offer the same things, because the platforms do not have
the same settings. Codex runs every subagent on the model of the session that
spawned it, so the Codex tab has **no per-agent model picker** — only
reasoning effort, which really is per-agent — and no effort row for the
manager, which is the top-level session and has no subagent config at all.

It exists because several settings live in more than one file. Model and
effort must match in `orchestration.json`, the agent's frontmatter (or
`.toml`) **and** the README config table; the test-write flag fans out to
three JSON keys plus the validator's `tools:` allowlist. The UI writes every
copy, then re-runs `verify-install.py` and shows the result, so a change that
breaks the install says so on the spot rather than at your next
`/orchestrate`.

Some values are shown but not editable. Most describe how the bundle always
works, such as the manager's own review of every diff, or the worktree for each
Claude Code worker. Three are also pinned by `verify-install.py`, which keeps
failing the install if one is changed by hand. `schemaVersion` is not a
setting: it says which layout the file is parsed against.
`allowBypassPermissions` and `allowDestructiveGit` stay `false` and state a rule
for the agents. The installer changes no permission setting of Claude Code or
Codex, so what your session may do is still decided there.

Everything else is bounded rather than pinned. Parallel workers (1–8),
correction cycles (0–5), agent retries (0–3) and both memory flags are ordinary
settings; the verifier checks they are sane, not that they still match what
shipped, and the page offers exactly the range the verifier accepts.

Needs Python 3.7 or later; no install step and no dependencies. It binds
loopback only and every request carries a one-run token, so another page in
your browser cannot reach it.
