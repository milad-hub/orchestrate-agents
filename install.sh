#!/usr/bin/env bash
# Installer for the orchestrate-agents bundle (manager/researcher/worker/
# validator/judge multi-agent system) -- Claude Code and/or Codex CLI.
#
# Usage: ./install.sh            install
#        ./install.sh --uninstall  remove what this bundle installed
#
# Non-interactive testing (never used for a real install -- for smoke tests
# only): set ORCH_NONINTERACTIVE=1 and optionally override any of:
#   ORCH_PLATFORM=claude|codex|both      (default claude)
#   ORCH_SCOPE=global|project
#   ORCH_PROJECT_DIR=<path>              (required if ORCH_SCOPE=project)
#   ORCH_OVERWRITE=y|n
#   ORCH_UNINSTALL_CONFIRM=y|n           (--uninstall only)
#
# The config UI is only ever offered interactively -- a non-interactive run
# never starts a server, because nothing would be there to stop it.
#   ORCH_CODEX_CONFIG_PATH_OVERRIDE=<path>  (test-only; overrides
#                                             ~/.codex/config.toml target)
#
# Permission defaults. Both ship OFF and are NOT asked interactively --
# widening them is a deliberate decision, not a question to answer while
# skimming an installer. Honoured in interactive installs too:
#   ORCH_ALLOW_TEST_WRITES=y|n           (default n)
#   ORCH_ALLOW_BUILD_SERVE=y|n           (default n)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATES="$REPO_ROOT/templates"

# Skill directories this bundle shipped under a previous name. copy_tree only
# writes files, so without this a rename leaves the old skill installed
# alongside the new one -- both register, and the stale copy describes a
# procedure that no longer matches the verifier it calls. Uninstall removes
# them too, or a rename would strand a directory nothing can clean up.
RETIRED_SKILLS="orchestrate-update"

is_retired_skill() {
  grep -q 'orchestrator-spec' "$1/SKILL.md" 2>/dev/null
}

UNINSTALL=false
VERB="Install"
for arg in "$@"; do
  case "$arg" in
    --uninstall) UNINSTALL=true; VERB="Uninstall" ;;
    # Stop at the first non-comment line, so the help never has to be kept
    # in sync with a line number.
    -h|--help) sed -n '2,$p' "${BASH_SOURCE[0]}" | sed -n '/^[^#]/q;p' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Error: unknown argument '$arg' (expected --uninstall)." >&2; exit 1 ;;
  esac
done

# ---- prompting helpers -----------------------------------------------

prompt() {
  # $1 = env var name to check in non-interactive mode
  # $2 = prompt text
  # $3 = default value
  local var="$1" text="$2" default="$3" reply
  if [ "${ORCH_NONINTERACTIVE:-0}" = "1" ]; then
    reply="${!var:-$default}"
  else
    read -r -p "$text [$default]: " reply || true
    reply="${reply:-$default}"
  fi
  printf '%s' "$reply"
}

# Arrow-key single-select menu. $1=prompt text, $2=default index, rest=options.
# Prints the chosen index on stdout; draws the menu on stderr.
# Redraws rewind a fixed number of rows, so a line that wraps would desync the
# cursor and leave a trail of half-drawn menus. Clip instead.
term_cols() {
  local cols
  cols="$(tput cols 2>/dev/null || echo 80)"
  case "$cols" in ''|*[!0-9]*) cols=80 ;; esac
  if [ "$cols" -lt 20 ]; then cols=20; fi
  printf '%d' "$((cols - 1))"
}

clip() {
  local text="$1" width="$2"
  printf '%s' "${text:0:width}"
}

radio_select() {
  local prompt_text="$1" cursor="$2"; shift 2
  local -a opts=("$@")
  local n=${#opts[@]} cols
  cols="$(term_cols)"
  local old_stty first=1
  old_stty="$(stty -g 2>/dev/null || true)"
  stty -icanon -echo min 1 time 0 2>/dev/null || true
  trap 'stty "$old_stty" 2>/dev/null; exit 130' INT TERM
  while :; do
    if [ "$first" -eq 1 ]; then first=0; else printf '\033[%dA' "$((n + 2))" >&2; fi
    printf '%s\n' "$(clip "$prompt_text" "$cols")" >&2
    local i=0
    for opt in "${opts[@]}"; do
      if [ "$i" -eq "$cursor" ]; then
        printf '%s\n' "$(clip "  > (x) $opt                    " "$cols")" >&2
      else
        printf '%s\n' "$(clip "    ( ) $opt                    " "$cols")" >&2
      fi
      i=$((i + 1))
    done
    printf '\n' >&2
    local key rest
    IFS= read -rsn1 key || true
    if [ "$key" = "$(printf '\033')" ]; then
      IFS= read -rsn2 -t 1 rest || true
      key="$key$rest"
    fi
    case "$key" in
      "$(printf '\033[A')") cursor=$(( (cursor - 1 + n) % n )) ;;
      "$(printf '\033[B')") cursor=$(( (cursor + 1) % n )) ;;
      ""|"$(printf '\n')"|"$(printf '\r')") break ;;
    esac
  done
  trap - INT TERM
  if [ -n "$old_stty" ]; then stty "$old_stty" 2>/dev/null || true; fi
  printf '%d' "$cursor"
}

# Arrow-key multi-select checkbox menu. $1=prompt text, $2=space-separated
# 0/1 defaults, rest=options. Prints space-separated 0/1 result on stdout.
checkbox_select() {
  local prompt_text="$1" defaults_str="$2"; shift 2
  local -a opts=("$@")
  local n=${#opts[@]} cols
  cols="$(term_cols)"
  local -a checked
  read -r -a checked <<< "$defaults_str"
  local cursor=0 old_stty first=1
  old_stty="$(stty -g 2>/dev/null || true)"
  stty -icanon -echo min 1 time 0 2>/dev/null || true
  trap 'stty "$old_stty" 2>/dev/null; exit 130' INT TERM
  while :; do
    if [ "$first" -eq 1 ]; then first=0; else printf '\033[%dA' "$((n + 2))" >&2; fi
    printf '%s\n' "$(clip "$prompt_text" "$cols")" >&2
    local i=0
    for opt in "${opts[@]}"; do
      local mark=" "
      if [ "${checked[$i]}" = "1" ]; then mark="x"; fi
      local pointer=" "
      if [ "$i" -eq "$cursor" ]; then pointer=">"; fi
      printf '%s\n' "$(clip "  $pointer [$mark] $opt                    " "$cols")" >&2
      i=$((i + 1))
    done
    printf '\n' >&2
    local key rest
    IFS= read -rsn1 key || true
    if [ "$key" = "$(printf '\033')" ]; then
      IFS= read -rsn2 -t 1 rest || true
      key="$key$rest"
    fi
    case "$key" in
      "$(printf '\033[A')") cursor=$(( (cursor - 1 + n) % n )) ;;
      "$(printf '\033[B')") cursor=$(( (cursor + 1) % n )) ;;
      " ") if [ "${checked[$cursor]}" = "1" ]; then checked[$cursor]=0; else checked[$cursor]=1; fi ;;
      ""|"$(printf '\n')"|"$(printf '\r')") break ;;
    esac
  done
  trap - INT TERM
  if [ -n "$old_stty" ]; then stty "$old_stty" 2>/dev/null || true; fi
  printf '%s' "${checked[*]}"
}

# Env-var only: for settings that are never asked interactively.
env_bool() {
  local var="$1" default="$2" reply
  reply="${!var:-$default}"
  case "$reply" in
    y|Y|yes|Yes|true|True) printf 'true' ;;
    *) printf 'false' ;;
  esac
}

prompt_bool() {
  local var="$1" text="$2" default="$3"
  if [ "${ORCH_NONINTERACTIVE:-0}" = "1" ]; then
    env_bool "$var" "$default"
    return
  fi
  local default_idx=1
  case "$default" in y|Y|yes|Yes|true|True) default_idx=0 ;; esac
  local idx
  idx="$(radio_select "$text (Up/Down move, Enter confirm):" "$default_idx" "Yes" "No")"
  if [ "$idx" = "0" ]; then printf 'true'; else printf 'false'; fi
}

# python is optional for the bundle itself, so everything needing it
# degrades to a message rather than failing. The version gate is not
# decoration: `python` on PATH is still Python 2 on plenty of machines, it
# passes a bare `import sys`, and config-ui.py then dies on `http.server`.
find_python() {
  local candidate
  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 7) else 1)' >/dev/null 2>&1; then
      command -v "$candidate"
      return 0
    fi
  done
  return 1
}

# ---- 0. preflight --------------------------------------------------------

# Everything the installed system needs from this machine, checked before a
# single file is written. Each of these fails later otherwise -- git at the
# first worktree spawn, python at the first verify run -- with a
# half-configured install already on disk explaining nothing.
missing_deps=""

check_dep() {
  # $1 = label, $2 = command, $3 = what breaks without it
  if command -v "$2" >/dev/null 2>&1; then
    printf '  %-8s %s\n' "$1" "$("$2" --version 2>&1 | head -n1)"
    return 0
  fi
  printf '  %-8s MISSING -- %s\n' "$1" "$3"
  missing_deps="$missing_deps $1"
  return 1
}

# Missing but continuing is a choice, not a silent default. Non-interactive
# runs continue: the smoke tests install on machines without either CLI.
confirm_missing() {
  [ -n "$missing_deps" ] || return 0
  echo ""
  if [ "${ORCH_NONINTERACTIVE:-0}" = "1" ]; then
    echo "Missing:$missing_deps -- continuing (non-interactive)."
    missing_deps=""
    return 0
  fi
  if [ "$(radio_select "Missing:$missing_deps. Continue anyway? (Up/Down move, Enter confirm):" 1 \
      "Yes, install anyway" "No, stop here")" != "0" ]; then
    echo "Nothing was written."
    exit 1
  fi
  missing_deps=""
}

if ! $UNINSTALL; then
  echo "Checking this machine:"
  check_dep git git "workers run in git worktrees; parallel work cannot be isolated" || true
  py_found="$(find_python || true)"
  if [ -n "$py_found" ]; then
    printf '  %-8s %s (%s)\n' python "$("$py_found" --version 2>&1 | head -n1)" "$py_found"
  else
    printf '  %-8s MISSING -- %s\n' python \
      "no python 3.7+ on PATH; verify-install.py and the settings UI need it, and the sync skill would fall back to checking by hand"
    missing_deps="$missing_deps python"
  fi
  confirm_missing
  echo ""
fi

# ---- 0. already installed? ----------------------------------------------

# Both the global targets and this directory's, because a project-scoped
# install is invisible from $HOME and running the installer inside it again
# is the normal way to reach it.
EXISTING_DIRS=()
for candidate_dir in "$HOME/.claude" "$HOME/.codex" "$PWD/.claude" "$PWD/.codex"; do
  if [ -f "$candidate_dir/agents/task-orchestrator.md" ]; then
    already_listed=false
    if [ ${#EXISTING_DIRS[@]} -gt 0 ]; then
      for seen in "${EXISTING_DIRS[@]}"; do
        if [ "$seen" = "$candidate_dir" ]; then already_listed=true; fi
      done
    fi
    if ! $already_listed; then EXISTING_DIRS+=("$candidate_dir"); fi
  fi
done

if [ "${ORCH_NONINTERACTIVE:-0}" != "1" ] && ! $UNINSTALL &&
   [ ${#EXISTING_DIRS[@]} -gt 0 ]; then
  echo "Orchestrate is already installed:"
  for seen in "${EXISTING_DIRS[@]}"; do echo "  $seen"; done
  echo ""
  menu_idx="$(radio_select "What next? (Up/Down move, Enter confirm):" 0 \
    "Reinstall or upgrade (keeps your orchestration.json)" \
    "Open the settings UI" \
    "Uninstall")"
  case "$menu_idx" in
    1)
      PY_BIN="$(find_python || true)"
      if [ -z "$PY_BIN" ]; then
        echo "The settings UI needs python3, which is not on PATH." >&2
        exit 1
      fi
      # config-ui.py finds the sibling target itself, so either copy shows
      # both tabs.
      exec "$PY_BIN" -I "$TEMPLATES/orchestrator-spec/config-ui.py" --dir "${EXISTING_DIRS[0]}"
      ;;
    2) UNINSTALL=true; VERB="Uninstall" ;;
  esac
fi

# ---- 1. platform choice -------------------------------------------------

if [ "${ORCH_NONINTERACTIVE:-0}" = "1" ]; then
  platform_ans="${ORCH_PLATFORM:-claude}"
else
  result="$(checkbox_select "$VERB for: (Up/Down move, Space toggle, Enter confirm)" "1 0" "Claude Code" "Codex CLI")"
  read -r sel_claude_n sel_codex_n <<< "$result"
  sel_claude=false
  sel_codex=false
  if [ "$sel_claude_n" = "1" ]; then sel_claude=true; fi
  if [ "$sel_codex_n" = "1" ]; then sel_codex=true; fi
  if ! $sel_claude && ! $sel_codex; then sel_claude=true; fi
  if $sel_claude && $sel_codex; then
    platform_ans="both"
  elif $sel_codex; then
    platform_ans="codex"
  else
    platform_ans="claude"
  fi
fi
case "$platform_ans" in
  claude|codex|both) : ;;
  *) echo "Error: unrecognized platform '$platform_ans' (expected claude, codex, or both)." >&2; exit 1 ;;
esac
WANT_CLAUDE=false
WANT_CODEX=false
if [ "$platform_ans" = "claude" ] || [ "$platform_ans" = "both" ]; then WANT_CLAUDE=true; fi
if [ "$platform_ans" = "codex" ] || [ "$platform_ans" = "both" ]; then WANT_CODEX=true; fi
echo "Platform(s): $platform_ans"

# The CLI for the platform being installed into -- checked here rather than
# above, because which one matters is only known once the platform is chosen.
if ! $UNINSTALL; then
  if $WANT_CLAUDE; then
    check_dep claude claude "nothing would run the installed agents; install Claude Code first" || true
  fi
  if $WANT_CODEX; then
    check_dep codex codex "nothing would run the installed agents; install the Codex CLI first" || true
  fi
  confirm_missing
fi

# ---- 2. scope ----------------------------------------------------------

if [ "${ORCH_NONINTERACTIVE:-0}" = "1" ]; then
  scope_ans="${ORCH_SCOPE:-global}"
else
  global_dirs=""
  if $WANT_CLAUDE; then global_dirs="~/.claude"; fi
  if $WANT_CODEX; then
    if [ -n "$global_dirs" ]; then global_dirs="$global_dirs, ~/.codex"; else global_dirs="~/.codex"; fi
  fi
  project_dirs=""
  if $WANT_CLAUDE; then project_dirs=".claude/"; fi
  if $WANT_CODEX; then
    if [ -n "$project_dirs" ]; then project_dirs="$project_dirs, .codex/"; else project_dirs=".codex/"; fi
  fi
  if $UNINSTALL; then
    scope_g="Uninstall from global ($global_dirs)"
    scope_p="Uninstall from a project ($project_dirs)"
  else
    scope_g="Install globally ($global_dirs)"
    scope_p="Install into a project ($project_dirs)"
  fi
  scope_idx="$(radio_select "$VERB scope (Up/Down move, Enter confirm):" 0 "$scope_g" "$scope_p")"
  if [ "$scope_idx" = "1" ]; then scope_ans="project"; else scope_ans="global"; fi
fi

if [ "$scope_ans" = "project" ]; then
  if [ "${ORCH_NONINTERACTIVE:-0}" = "1" ]; then
    project_dir="${ORCH_PROJECT_DIR:?ORCH_PROJECT_DIR is required when ORCH_SCOPE=project}"
  else
    read -r -p "Project directory path: " project_dir
  fi
  project_dir="${project_dir/#\~/$HOME}"
  [ -d "$project_dir" ] || { echo "Error: '$project_dir' is not a directory." >&2; exit 1; }
  project_dir="$(cd "$project_dir" && pwd)"
  TARGET_CLAUDE_DIR="$project_dir/.claude"
  TARGET_CODEX_DIR="$project_dir/.codex"
else
  TARGET_CLAUDE_DIR="$HOME/.claude"
  TARGET_CODEX_DIR="$HOME/.codex"
fi

if $WANT_CLAUDE; then echo "Claude Code target: $TARGET_CLAUDE_DIR"; fi
if $WANT_CODEX; then echo "Codex CLI target: $TARGET_CODEX_DIR"; fi

# ---- 2b. uninstall ------------------------------------------------------

# Only what this bundle installed, named one entry at a time. A global install
# lives in ~/.claude, which also holds the user's own agents and skills, their
# session transcripts and their credentials -- removing the directory would
# take all of that with it. The names come from the template tree, so a file
# added to the bundle is removable without touching this list.
BUNDLE_ENTRIES=()
add_bundle_entries() {
  # $3 is this platform's skill tree, not the Claude one: the two trees are
  # free to diverge, and enumerating the wrong one leaves a skill installed
  # that uninstall claims to have removed.
  local dir="$1" src="$2" skill_src="$3" f name
  for f in "$src"/*; do
    [ -e "$f" ] || continue
    BUNDLE_ENTRIES+=("$dir/agents/$(basename "$f")")
  done
  for f in "$skill_src"/*/; do
    [ -d "$f" ] || continue
    BUNDLE_ENTRIES+=("$dir/skills/$(basename "${f%/}")")
  done
  for name in $RETIRED_SKILLS; do
    if is_retired_skill "$dir/skills/$name"; then BUNDLE_ENTRIES+=("$dir/skills/$name"); fi
  done
  BUNDLE_ENTRIES+=("$dir/orchestrator-spec" "$dir/README-orchestration.md" \
                   "$dir/orchestration.json")
}

if $UNINSTALL; then
  if $WANT_CLAUDE; then
    add_bundle_entries "$TARGET_CLAUDE_DIR" "$TEMPLATES/agents" "$TEMPLATES/skills"
  fi
  if $WANT_CODEX; then
    add_bundle_entries "$TARGET_CODEX_DIR" "$TEMPLATES/codex/agents" \
                       "$TEMPLATES/codex/skills"
  fi
  present=()
  for p in "${BUNDLE_ENTRIES[@]}"; do
    [ -e "$p" ] && present+=("$p")
  done
  if [ ${#present[@]} -eq 0 ]; then
    echo ""
    echo "Nothing to uninstall -- no bundle files found there."
    exit 0
  fi
  echo ""
  echo "These will be removed:"
  for p in "${present[@]}"; do echo "  $p"; done
  echo ""
  echo "Left alone: your own agents and skills, and the [agents] table in"
  echo "~/.codex/config.toml -- other agents may rely on it."
  if [ "$(prompt_bool ORCH_UNINSTALL_CONFIRM "Remove them" n)" != "true" ]; then
    echo "Aborted -- nothing was changed."
    exit 0
  fi
  for p in "${present[@]}"; do rm -rf "$p"; done
  # An agents/ or skills/ we just emptied is litter. One holding anything else
  # is the user's, and rmdir refuses it -- which is the check.
  for d in "$TARGET_CLAUDE_DIR" "$TARGET_CODEX_DIR"; do
    rmdir "$d/agents" "$d/skills" 2>/dev/null || true
    rmdir "$d" 2>/dev/null || true
  done
  echo ""
  echo "Uninstalled ${#present[@]} item(s)."
  exit 0
fi

# ---- 3. overwrite check -------------------------------------------------

existing=""
foreign=()
check_target() {
  local dir="$1" p
  if [ -f "$dir/agents/task-orchestrator.md" ]; then
    existing="$existing $dir"
    return
  fi
  BUNDLE_ENTRIES=()
  add_bundle_entries "$@"
  for p in "${BUNDLE_ENTRIES[@]}"; do
    if [ -e "$p" ]; then foreign+=("$p"); fi
  done
}
if $WANT_CLAUDE; then
  check_target "$TARGET_CLAUDE_DIR" "$TEMPLATES/agents" "$TEMPLATES/skills"
fi
if $WANT_CODEX; then
  check_target "$TARGET_CODEX_DIR" "$TEMPLATES/codex/agents" "$TEMPLATES/codex/skills"
fi
if [ ${#foreign[@]} -gt 0 ]; then
  echo ""
  echo "These already exist, but this bundle is not installed there, so they may"
  echo "be your own. Installing overwrites them and keeps no copy:"
  for p in "${foreign[@]}"; do echo "  $p"; done
  if [ "$(prompt_bool ORCH_OVERWRITE "Overwrite them" n)" != "true" ]; then
    echo "Nothing was written. Move or rename them, then install again."
    exit 1
  fi
fi
if [ -n "$existing" ]; then
  if [ "${ORCH_NONINTERACTIVE:-0}" != "1" ]; then
    echo "Existing orchestration install found at:$existing"
  fi
  overwrite="$(prompt_bool ORCH_OVERWRITE "Overwrite it" n)"
  if [ "$overwrite" != "true" ]; then
    echo "Aborted -- nothing was changed."
    exit 0
  fi
fi
if [ ${#foreign[@]} -gt 0 ]; then
  for p in "${foreign[@]}"; do
    case "$p" in */orchestration.json) rm -f "$p" ;; esac
  done
fi

# ---- 4. workflow toggles -------------------------------------------------

# Not asked. Both default OFF -- the safe setting -- and stay a permission
# decision the user makes deliberately. /orchestrate-sync flips them (and
# the validator's tool allowlist with them) on request.
ALLOW_TEST_WRITES="$(env_bool ORCH_ALLOW_TEST_WRITES n)"
ALLOW_BUILD_SERVE="$(env_bool ORCH_ALLOW_BUILD_SERVE n)"

# The validator only gets Edit/Write in its Claude tools allowlist when test
# writes are on. That holds back the edit tools, not what Bash can write: that
# part is a prompt rule.
if [ "$ALLOW_TEST_WRITES" = "true" ]; then
  VALIDATOR_WRITE_TOOLS=", Edit, Write"
else
  VALIDATOR_WRITE_TOOLS=""
fi

# ---- 5. misc tokens ------------------------------------------------------

INSTALL_DATE="$(date +%Y-%m-%d)"
CLAUDE_VERSION="unknown -- run /orchestrate-sync"
CODEX_VERSION="unknown -- run \$orchestrate-sync"
if $WANT_CLAUDE && command -v claude >/dev/null 2>&1; then
  v="$(claude --version 2>/dev/null | head -n1 || true)"
  if [ -n "$v" ]; then CLAUDE_VERSION="$v"; fi
fi
if $WANT_CODEX && command -v codex >/dev/null 2>&1; then
  v="$(codex --version 2>/dev/null | head -n1 || true)"
  if [ -n "$v" ]; then CODEX_VERSION="$v"; fi
fi

# ---- substitution --------------------------------------------------------

esc() { printf '%s' "$1" | sed -e 's/[&#\]/\\&/g'; }

# agent_home_dir_current is set right before each orchestrator-spec copy
# pass below (it resolves to whichever platform's target dir that pass is
# writing into); CLAUDE_DIR/CODEX_DIR tokens are fixed for the whole run.
agent_home_dir_current=""

# The sed program is identical for every file in a platform pass, so build
# it once (into the SED_OPTS array) instead of re-running ~12 esc subshells
# and re-assembling the args per file -- a big win on Windows where each
# subshell/process spawn is costly and copy_tree touches ~58 files.
SED_OPTS=()
build_sed_opts() {
  SED_OPTS=(
    -e "s#{{AGENT_HOME_DIR}}#$(esc "$agent_home_dir_current")#g"
    -e "s#{{CLAUDE_DIR}}#$(esc "$TARGET_CLAUDE_DIR")#g"
    -e "s#{{CODEX_DIR}}#$(esc "$TARGET_CODEX_DIR")#g"
    -e "s/{{ALLOW_WORKER_TEST_WRITES}}/${ALLOW_TEST_WRITES}/g"
    -e "s/{{ALLOW_VALIDATOR_TEST_WRITES}}/${ALLOW_TEST_WRITES}/g"
    -e "s/{{ALLOW_TEST_FILE_CREATION}}/${ALLOW_TEST_WRITES}/g"
    -e "s/{{ALLOW_BUILD_COMMANDS}}/${ALLOW_BUILD_SERVE}/g"
    -e "s/{{ALLOW_SERVE_COMMANDS}}/${ALLOW_BUILD_SERVE}/g"
    -e "s/{{ALLOW_VALIDATOR_BUILD_COMMANDS}}/${ALLOW_BUILD_SERVE}/g"
    -e "s/{{ALLOW_VALIDATOR_SERVE_COMMANDS}}/${ALLOW_BUILD_SERVE}/g"
    -e "s#{{VALIDATOR_WRITE_TOOLS}}#${VALIDATOR_WRITE_TOOLS}#g"
    -e "s/{{INSTALL_DATE}}/${INSTALL_DATE}/g"
    -e "s#{{CLAUDE_VERSION}}#$(esc "$CLAUDE_VERSION")#g"
    -e "s#{{CODEX_VERSION}}#$(esc "$CODEX_VERSION")#g"
  )
}

substitute() {
  sed "${SED_OPTS[@]}" "$1" > "$2"
}

copy_tree() {
  local src_root="$1" dst_root="$2" skip="${3:-}" f rel dst
  # -prune on __pycache__: a stray bytecode dir in the source tree is not
  # part of the bundle and must not reach the install.
  find "$src_root" -name __pycache__ -type d -prune -o -type f -print \
    | while IFS= read -r f; do
    rel="${f#"$src_root"/}"
    case $'\n'"$skip"$'\n' in *$'\n'"$rel"$'\n'*) continue ;; esac
    dst="$dst_root/$rel"
    mkdir -p "$(dirname "$dst")"
    substitute "$f" "$dst"
  done
}

KNOWLEDGE_HASHES="knowledge-hashes.txt"
KEPT_KNOWLEDGE=""

knowledge_hashes() {
  local tool=(sha256sum)
  command -v sha256sum >/dev/null 2>&1 || tool=(shasum -a 256)
  (cd "$1" && find knowledge -type f -name '*.md' -exec "${tool[@]}" {} +) \
    | sed 's/^\([0-9a-f]*\) [ *]/\1  /'
}

same_text() {
  [ "$(tr -d '\r' < "$1")" = "$(tr -d '\r' < "$2")" ]
}

edited_knowledge() {
  local src="$1" spec="$2" line rel tmp
  [ -d "$spec/knowledge" ] || return 0
  tmp="$(mktemp)"
  knowledge_hashes "$spec" | while IFS= read -r line; do
    rel="${line#*  }"
    [ -f "$src/$rel" ] || continue
    if [ -f "$spec/$KNOWLEDGE_HASHES" ] &&
       grep -qxF -- "$line" "$spec/$KNOWLEDGE_HASHES"; then continue; fi
    substitute "$src/$rel" "$tmp"
    if same_text "$tmp" "$spec/$rel"; then continue; fi
    if iconv -f CP1252 -t UTF-8 "$tmp" > "$tmp.ansi" 2>/dev/null &&
       same_text "$tmp.ansi" "$spec/$rel"; then continue; fi
    printf '%s\n' "$rel"
  done
  rm -f "$tmp" "$tmp.ansi"
}

retire_knowledge() {
  local src="$1" spec="$2" known line rel
  [ -d "$spec/knowledge" ] || return 0
  known="$(cat "$TEMPLATES/retired-knowledge.txt" "$spec/$KNOWLEDGE_HASHES" 2>/dev/null | tr -d '\r' || true)"
  knowledge_hashes "$spec" | while IFS= read -r line; do
    rel="${line#*  }"
    if [ -f "$src/$rel" ]; then continue; fi
    case "$known"$'\n' in
      *"$line"$'\n'*) rm -f "$spec/$rel" ;;
      *"  $rel"$'\n'*) printf '%s\n' "$rel" ;;
    esac
  done
}

install_spec() {
  local src="$TEMPLATES/orchestrator-spec" spec="$1/orchestrator-spec"
  local kept line rel py upgrading=false
  if [ -d "$spec/knowledge" ]; then upgrading=true; fi
  kept="$(edited_knowledge "$src" "$spec"; retire_knowledge "$src" "$spec")"
  copy_tree "$src" "$spec" "$kept"
  knowledge_hashes "$spec" | while IFS= read -r line; do
    rel="${line#*  }"
    [ -f "$src/$rel" ] || continue
    case $'\n'"$kept"$'\n' in *$'\n'"$rel"$'\n'*) continue ;; esac
    printf '%s\n' "$line"
  done > "$spec/$KNOWLEDGE_HASHES"
  if [ -n "$kept" ]; then
    KEPT_KNOWLEDGE="$KEPT_KNOWLEDGE$(printf '%s\n' "$kept" | sed "s#^#  $(esc "$spec")/#")"$'\n'
  fi
  if $upgrading; then
    py="$(find_python || true)"
    if [ -z "$py" ] ||
       ! "$py" -I "$src/verify-install.py" --index-knowledge "$1" >/dev/null; then
      echo "WARNING: the knowledge index in $spec may not list your own"
      echo "documents. Run verify-install.py --index-knowledge \"$1\" to see why."
    fi
  fi
}

# ---- 6. config.toml [agents] merge (Codex only, always global) --------

# Must be >= workflow.maximumParallelWorkers in orchestration.template.json.
# 8, not 4: this is a ceiling, not a plan -- Codex only ever runs what the
# manager asks for. workflow.maximumParallelWorkers accepts up to 8 (the
# Exhaustive profile already sets 6), and a cap below it makes Codex silently
# run fewer subagents than the manager scheduled. Sized to the largest
# fan-out anything here can select.
REQUIRED_THREADS=8

codex_agents_settings() {
  LC_ALL=C tr -d '\r' < "$1" |
    LC_ALL=C awk -v bom="$(printf '\357\273\277')" \
                 -v name="[\"']?agents[\"']?[ \t]*" '
      NR == 1 { sub("^" bom, "") }
      { sub(/#.*/, "") }
      /^[ \t]*\[/ { inside = ($0 ~ "^[ \t]*\\[[ \t]*" name "\\]") }
      inside || $0 ~ "^[ \t]*" name "[.=]"'
}

codex_thread_limit() {
  codex_agents_settings "$1" | sed -n -E \
    "s/^(.*[^[:alnum:]_])?(max_concurrent_threads_per_session|max_threads)[\"']?[[:space:]]*=[[:space:]]*([0-9]+).*/\2 = \3/p" \
    | head -n 1
}

merge_codex_config() {
  local codex_config="${ORCH_CODEX_CONFIG_PATH_OVERRIDE:-$HOME/.codex/config.toml}"
  local limit
  if [ ! -f "$codex_config" ]; then
    mkdir -p "$(dirname "$codex_config")"
    printf '[agents]\nmax_concurrent_threads_per_session = %s\n' "$REQUIRED_THREADS" > "$codex_config"
    echo "Created $codex_config with a default [agents] table."
  elif [ -n "$(codex_agents_settings "$codex_config")" ]; then
    # Never modified -- an existing [agents] table is the user's. But there is
    # no reason to make them go read a number the installer can read.
    limit="$(codex_thread_limit "$codex_config")"
    if [ -z "$limit" ]; then
      echo "WARNING: $codex_config has an [agents] table with no"
      echo "max_concurrent_threads_per_session. Add"
      echo "'max_concurrent_threads_per_session = $REQUIRED_THREADS' to it, or the"
      echo "manager may not get the $REQUIRED_THREADS parallel delegates it plans for."
    elif [ "${limit##* }" -lt "$REQUIRED_THREADS" ]; then
      echo "WARNING: $codex_config sets"
      echo "$limit, below the $REQUIRED_THREADS parallel"
      echo "delegates the manager plans for. Raise it to $REQUIRED_THREADS or delegates will"
      echo "queue. Your config was not modified."
    fi
  else
    cp -p "$codex_config" "$codex_config.before-orchestrate"
    printf '\n[agents]\nmax_concurrent_threads_per_session = %s\n' "$REQUIRED_THREADS" >> "$codex_config"
    echo "Appended [agents] table to $codex_config."
    echo "The file as it was before: $codex_config.before-orchestrate"
  fi
}

# ---- 7. generate ----------------------------------------------------------

BUNDLE_VERSION=7
KEPT_CONFIG=""

remove_retired_skills() {
  local dir="$1" name
  for name in $RETIRED_SKILLS; do
    if is_retired_skill "$dir/skills/$name"; then
      rm -rf "$dir/skills/$name"
      REMOVED_SKILLS="$REMOVED_SKILLS $dir/skills/$name"
    fi
  done
}
REMOVED_SKILLS=""

# Reinstalling replaces the generated tree -- that is what upgrading means --
# but orchestration.json is not generated content. It carries the models,
# effort, permission flags and reconciled deny list that /orchestrate-sync
# wrote for THIS machine, so keep it and let the user reconcile.
# A stale prompt-hashes.json would mismatch the new prompts on every upgrade,
# so drop it; the next /orchestrate-sync re-blesses.
install_config() {
  local dir="$1" previous="${2:-}" py reapply
  rm -f "$dir/orchestrator-spec/prompt-hashes.json"
  if [ ! -f "$dir/orchestration.json" ]; then
    cp "$dir/orchestrator-spec/orchestration.template.json" "$dir/orchestration.json"
    return
  fi
  KEPT_CONFIG="$KEPT_CONFIG $dir"
  reapply=(--reapply --dir "$dir")
  if [ -n "$previous" ]; then reapply+=(--previous "$previous"); fi
  py="$(find_python || true)"
  if [ -n "$py" ] &&
     "$py" -I "$TEMPLATES/orchestrator-spec/config-ui.py" "${reapply[@]}"; then
    if [ -n "$previous" ]; then rm -rf "$previous"; fi
    return
  fi
  echo "WARNING: the new agent files in $dir have the bundle's"
  echo "models and effort, not the ones in your orchestration.json. With Python 3.7"
  echo "or later installed, this writes yours into them:"
  printf '  python3 -I %q' "$dir/orchestrator-spec/config-ui.py"
  printf ' %q' "${reapply[@]}"
  echo ""
}

# Machine-readable install facts. /orchestrate-sync compares
# cliVersion against `claude --version` / `codex --version` and writes back
# what it saw -- parsing prose out of a README was the previous design and it
# referred to a line that did not exist.
write_install_state() {
  printf '{\n  "platform": "%s",\n  "bundleVersion": %s,\n  "installedAt": "%s",\n  "cliVersion": null,\n  "lastCheckedAt": null\n}\n' \
    "$2" "$BUNDLE_VERSION" "$(date +%Y-%m-%d)" \
    > "$1/orchestrator-spec/install-state.json"
}

if $WANT_CLAUDE; then
  mkdir -p "$TARGET_CLAUDE_DIR"
  agent_home_dir_current="$TARGET_CLAUDE_DIR"
  build_sed_opts
  install_spec "$TARGET_CLAUDE_DIR"
  copy_tree "$TEMPLATES/agents" "$TARGET_CLAUDE_DIR/agents"
  copy_tree "$TEMPLATES/skills" "$TARGET_CLAUDE_DIR/skills"
  substitute "$TEMPLATES/README-orchestration.template.md" "$TARGET_CLAUDE_DIR/README-orchestration.md"
  remove_retired_skills "$TARGET_CLAUDE_DIR"
  install_config "$TARGET_CLAUDE_DIR"
  write_install_state "$TARGET_CLAUDE_DIR" claude
fi

if $WANT_CODEX; then
  mkdir -p "$TARGET_CODEX_DIR"
  previous_roles=""
  if [ -f "$TARGET_CODEX_DIR/orchestration.json" ]; then
    previous_roles="$(mktemp -d)"
    for f in "$TEMPLATES"/codex/agents/*.toml; do
      cp "$TARGET_CODEX_DIR/agents/$(basename "$f")" "$previous_roles/" 2>/dev/null || true
    done
  fi
  agent_home_dir_current="$TARGET_CODEX_DIR"
  build_sed_opts
  install_spec "$TARGET_CODEX_DIR"
  copy_tree "$TEMPLATES/codex/agents" "$TARGET_CODEX_DIR/agents"
  copy_tree "$TEMPLATES/codex/skills" "$TARGET_CODEX_DIR/skills"
  substitute "$TEMPLATES/codex/README-orchestration.template.md" "$TARGET_CODEX_DIR/README-orchestration.md"
  remove_retired_skills "$TARGET_CODEX_DIR"
  install_config "$TARGET_CODEX_DIR" "$previous_roles"
  write_install_state "$TARGET_CODEX_DIR" codex
  merge_codex_config
fi

# One closing message: saying the same step twice in different words only
# makes it easier to skip.
TARGETS=""
if $WANT_CLAUDE; then TARGETS="$TARGET_CLAUDE_DIR"; fi
if $WANT_CODEX; then
  if [ -n "$TARGETS" ]; then TARGETS="$TARGETS, $TARGET_CODEX_DIR"
  else TARGETS="$TARGET_CODEX_DIR"; fi
fi

echo ""
echo "Installed to $TARGETS."
if [ -n "$REMOVED_SKILLS" ]; then
  echo "Removed skills renamed in this bundle:$REMOVED_SKILLS"
fi
if [ -n "$KEPT_CONFIG" ]; then
  echo "Kept your existing orchestration.json (models, effort, permission"
  echo "flags, capability deny list). Tool allowlists and MCP routing were"
  echo "reset to the bundle defaults."
fi
if [ -n "$KEPT_KNOWLEDGE" ]; then
  echo "Kept these knowledge files because they differ from this release. To"
  echo "take the release's version of one, delete it and reinstall:"
  printf '%s' "$KEPT_KNOWLEDGE"
fi
# ---- 8. config UI -------------------------------------------------------

if $WANT_CLAUDE; then UI_DIR="$TARGET_CLAUDE_DIR"; else UI_DIR="$TARGET_CODEX_DIR"; fi
UI_SCRIPT="$UI_DIR/orchestrator-spec/config-ui.py"
PY_BIN="$(find_python || true)"

SYNC="/orchestrate-sync"
if ! $WANT_CLAUDE; then SYNC="\$orchestrate-sync"
elif $WANT_CODEX; then SYNC="/orchestrate-sync in Claude Code and \$orchestrate-sync in Codex"; fi

echo ""
echo "Next: open a new session and run $SYNC."
echo "It reconciles tool allowlists, MCP routing and the capability deny list"
echo "against THIS machine, and records the prompt hashes it checks against"
echo "later. Recommended before your first real run; the bundle works without"
echo "it, just conservatively."

if [ -n "$PY_BIN" ]; then
  echo ""
  echo "To review or change these settings in a browser, any time:"
  echo "  $PY_BIN -I \"$UI_SCRIPT\""
  # Only interactively: the server runs until Ctrl-C, so a scripted install
  # that answered yes would simply never finish.
  if [ "${ORCH_NONINTERACTIVE:-0}" != "1" ] &&
     [ "$(prompt_bool ORCH_OPEN_UI "Open it now" y)" = "true" ]; then
    echo ""
    exec "$PY_BIN" -I "$UI_SCRIPT"
  fi
fi
