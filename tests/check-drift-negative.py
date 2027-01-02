"""Negative cases for check-drift.py.

A green drift run only proves the checker did not complain -- not that it
would. Each case here breaks one invariant, asserts check-drift.py fails
with the expected message, restores the file, and asserts it passes again.

Run: python tests/check-drift-negative.py
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MANAGER = ROOT / "templates/agents/task-orchestrator.md"
CODEX_MANAGER = ROOT / "templates/codex/agents/task-orchestrator.md"
WORKER = ROOT / "templates/agents/implementation-worker.md"
VALIDATOR = ROOT / "templates/agents/test-validator.md"
REPORTING = ROOT / "templates/orchestrator-spec/policies/reporting.md"
CODEX_UPDATE_SKILL = ROOT / ("templates/codex/skills/orchestrate-sync/"
                             "references/orchestrate-sync-body.md")
CODEX_RUN_SKILL = ROOT / "templates/codex/skills/orchestrate/SKILL.md"
DOC_RULES = ROOT / "docs/rules.md"


def drift():
    result = subprocess.run([sys.executable, "tests/check-drift.py"], cwd=ROOT,
                            capture_output=True, text=True)
    return result.returncode, result.stdout.strip()


def case(label, path, mutate, expected):
    original = path.read_bytes()
    try:
        path.write_bytes(mutate(original.decode("utf-8")).encode("utf-8"))
        code, out = drift()
        ok = code != 0 and expected in out
        print(("PASS: " if ok else "FAIL: ") + label)
        if not ok:
            print("      expected %r in: %s" % (expected, out or "<no output>"))
        return ok
    finally:
        path.write_bytes(original)


def move_triage_after_discovery(text):
    """Swap the triage step's body with the instruction-discovery step's."""
    bodies = {int(n): b for n, b in re.findall(
        r"(?ms)^(\d+)\.\s+(.*?)(?=^\d+\.\s+|^## |\Z)", text)}
    triage = min(n for n, b in bodies.items() if "provisional class" in b)
    discovery = min(n for n, b in bodies.items()
                    if "Discover applicable instructions" in b)
    out = text.replace("%d. %s" % (triage, bodies[triage]), "%d. @@HOLD@@" % triage)
    out = out.replace("%d. %s" % (discovery, bodies[discovery]),
                      "%d. %s" % (discovery, bodies[triage]))
    return out.replace("@@HOLD@@", bodies[discovery])


results = [
    case("codex manager no longer forbidding history forks is rejected",
         CODEX_MANAGER, lambda t: t.replace('fork_turns: "none"', "fork_turns", 1),
         "must be present"),
    case("claude worker losing its base commit check is rejected",
         WORKER, lambda t: t.replace("git rev-parse HEAD", "git status", 1),
         "must be present"),
    case("triage moved below discovery is rejected",
         MANAGER, move_triage_after_discovery, "must precede step"),
    case("prompt dropping a status token is rejected",
         VALIDATOR,
         # target the Readiness line, not the description -- status_vocab
         # only reads Status:/Readiness:/Final verdict: lines
         lambda t: t.replace("Readiness: PASS / PASS_WITH_GAPS / FAIL / BLOCKED / TIMEOUT",
                             "Readiness: PASS / PASS_WITH_GAPS / FAIL / BLOCKED", 1),
         "status vocabulary"),
    case("canonical source dropping a role is rejected",
         REPORTING,
         lambda t: re.sub(r"(?m)^- test-validator:.*$\n", "", t),
         "no canonical status line"),
    # The two orchestrate-sync bodies drifted for a whole round while only
    # the agents were compared. Prove the pair is actually in the comparison.
    case("the two orchestrate-sync bodies diverging is rejected",
         CODEX_UPDATE_SKILL,
         lambda t: t.replace("### 5. Report", "### 5. Summary", 1),
         "orchestrate-sync heading"),
    case("the two orchestrate bodies diverging is rejected",
         CODEX_RUN_SKILL,
         lambda t: t.replace("## Notes", "## Caveats", 1),
         "orchestrate heading"),
    case("the sync skill naming another default model is rejected",
         WORKER, lambda t: t.replace("model: haiku", "model: opus", 1),
         "does not list the shipped defaults"),
    case("the Codex sync skill naming another default effort is rejected",
         CODEX_UPDATE_SKILL,
         lambda t: t.replace("| test-validator | low |",
                             "| test-validator | high |", 1),
         "does not list the shipped defaults"),
    case("a slash command in the Codex tree is rejected",
         CODEX_RUN_SKILL,
         lambda t: t.replace("via $orchestrate.", "via /orchestrate.", 1),
         "Codex calls skills with $"),
    # docs/ explains the spec instead of restating it, so a page pointing at a
    # file that moved has silently stopped describing anything -- and nothing
    # else fails when documentation goes stale.
    case("a docs page citing a spec file that no longer exists is rejected",
         DOC_RULES,
         lambda t: t.replace("orchestrator-spec/knowledge/rules/",
                             "orchestrator-spec/knowledge/renamed/", 1),
         "links to missing"),
    case("a docs page that cites nothing outside docs/ is rejected",
         DOC_RULES,
         lambda t: "# Rules\n\nSee [skills](skills.md).\n",
         "cites no file outside docs/"),
]

code, out = drift()
print(("PASS: " if code == 0 else "FAIL: ") + "clean after restore")
if code != 0:
    print("      " + out)
results.append(code == 0)

sys.exit(0 if all(results) else 1)
