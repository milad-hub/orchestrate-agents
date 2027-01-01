#Requires -Version 5.1
<#
.SYNOPSIS
  Installer for the orchestrate-agents bundle (manager/researcher/worker/
  validator/judge multi-agent system) -- Claude Code and/or Codex CLI.

.DESCRIPTION
  Run with no arguments for the interactive installer. Run with -Uninstall to
  remove what this bundle installed (and nothing else).

  Non-interactive testing (never used for a real install -- for smoke tests
  only): set $env:ORCH_NONINTERACTIVE = "1" and optionally override any of:
    ORCH_PLATFORM=claude|codex|both      (default claude)
    ORCH_SCOPE=global|project
    ORCH_PROJECT_DIR=<path>              (required if ORCH_SCOPE=project)
    ORCH_OVERWRITE=y|n
    ORCH_UNINSTALL_CONFIRM=y|n           (-Uninstall only)

  The config UI is only ever offered interactively -- a non-interactive run
  never starts a server, because nothing would be there to stop it.
    ORCH_CODEX_CONFIG_PATH_OVERRIDE=<path>  (test-only; overrides
                                              ~/.codex/config.toml target)

  Permission defaults. Both ship OFF and are NOT asked interactively --
  widening them is a deliberate decision, not a question to answer while
  skimming an installer. Honoured in interactive installs too:
    ORCH_ALLOW_TEST_WRITES=y|n           (default n)
    ORCH_ALLOW_BUILD_SERVE=y|n           (default n)
#>

param([switch]$Uninstall)

$ErrorActionPreference = "Stop"

$RepoRoot = $PSScriptRoot
$Templates = Join-Path $RepoRoot "templates"
$NonInteractive = ($env:ORCH_NONINTERACTIVE -eq "1")
$Verb = if ($Uninstall) { "Uninstall" } else { "Install" }

# Skill directories this bundle shipped under a previous name. Copy-Tree only
# writes files, so without this a rename leaves the old skill installed
# alongside the new one -- both register, and the stale copy describes a
# procedure that no longer matches the verifier it calls. Uninstall removes
# them too, or a rename would strand a directory nothing can clean up.
$RetiredSkills = @("orchestrate-update")

function Test-RetiredSkill {
    param([string]$Path)
    $skill = Join-Path $Path "SKILL.md"
    return (Test-Path -LiteralPath $skill) -and
        ([System.IO.File]::ReadAllText($skill)).Contains("orchestrator-spec")
}

function Get-Prompt {
    param([string]$EnvVar, [string]$Text, [string]$Default)
    if ($NonInteractive) {
        $val = [Environment]::GetEnvironmentVariable($EnvVar)
        if ([string]::IsNullOrEmpty($val)) { return $Default } else { return $val }
    }
    $reply = Read-Host "$Text [$Default]"
    if ([string]::IsNullOrEmpty($reply)) { return $Default } else { return $reply }
}

# Redraws rewind a fixed number of rows, so a line that wraps would desync the
# cursor and leave a trail of half-drawn menus. Clip instead.
function Get-ClipWidth {
    try { $w = [Console]::WindowWidth } catch { $w = 80 }
    if ($w -lt 20) { $w = 80 }
    return $w - 1
}

function Format-Clipped {
    param([string]$Text, [int]$Width)
    if ($Text.Length -le $Width) { return $Text }
    return $Text.Substring(0, $Width)
}

# Rewind for the next redraw. Hosts disagree about what the console reports --
# a scrolled buffer leaves fewer rows above the cursor than were written, and
# some hosts have no addressable cursor at all -- so clamp the target row and
# report failure instead of throwing. $false means "draw below instead".
function Move-CursorUp {
    param([int]$Rows)
    try {
        $top = [Console]::CursorTop - $Rows
        if ($top -lt 0) { $top = 0 }
        [Console]::SetCursorPosition(0, $top)
        return $true
    } catch {
        return $false
    }
}

function Get-Radio {
    param([string[]]$Options, [int]$DefaultIndex, [string]$Prompt)
    $cursor = $DefaultIndex
    $menuLines = $Options.Length + 2
    $width = Get-ClipWidth
    $first = $true
    while ($true) {
        if ($first) {
            $first = $false
        } elseif (-not (Move-CursorUp $menuLines)) {
            Write-Host ""
        }
        Write-Host (Format-Clipped $Prompt $width)
        for ($i = 0; $i -lt $Options.Length; $i++) {
            $mark = if ($i -eq $cursor) { "x" } else { " " }
            $pointer = if ($i -eq $cursor) { ">" } else { " " }
            Write-Host (Format-Clipped "  $pointer ($mark) $($Options[$i])                    " $width)
        }
        Write-Host ""
        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        if ($key.VirtualKeyCode -eq 13) { break }
        elseif ($key.VirtualKeyCode -eq 38) { $cursor = ($cursor - 1 + $Options.Length) % $Options.Length }
        elseif ($key.VirtualKeyCode -eq 40) { $cursor = ($cursor + 1) % $Options.Length }
    }
    return $cursor
}

# Env-var only: for settings that are never asked interactively.
function Get-EnvBool {
    param([string]$EnvVar, [string]$Default)
    $val = [Environment]::GetEnvironmentVariable($EnvVar)
    if ([string]::IsNullOrEmpty($val)) { $val = $Default }
    if ($val -match '^(y|yes|true)$') { return "true" } else { return "false" }
}

function Get-PromptBool {
    param([string]$EnvVar, [string]$Text, [string]$Default)
    if ($NonInteractive) { return (Get-EnvBool -EnvVar $EnvVar -Default $Default) }
    $defaultIdx = if ($Default -match '^(y|yes|true)$') { 0 } else { 1 }
    $idx = Get-Radio -Options @("Yes", "No") -DefaultIndex $defaultIdx -Prompt "$Text (Up/Down move, Enter confirm):"
    if ($idx -eq 0) { return "true" } else { return "false" }
}

# python is optional for the bundle itself, so everything needing it degrades
# to a message rather than failing. The version gate is not decoration:
# `python` on PATH is still Python 2 on plenty of machines, it passes a bare
# `import sys`, and config-ui.py then dies on `http.server`.
function Find-Python {
    foreach ($candidate in @("python3", "python", "py")) {
        $cmd = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($cmd) {
            try {
                & $cmd.Source -c "import sys; sys.exit(0 if sys.version_info >= (3, 7) else 1)" 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) { return $cmd.Source }
            } catch {}
        }
    }
    return $null
}

# ---- 0. preflight -----------------------------------------------------------

# Everything the installed system needs from this machine, checked before a
# single file is written. Each of these fails later otherwise -- git at the
# first worktree spawn, python at the first verify run -- with a
# half-configured install already on disk explaining nothing.
$MissingDeps = @()

function Test-Dep {
    param([string]$Label, [string]$Command, [string]$Breaks)
    $cmd = Get-Command $Command -ErrorAction SilentlyContinue
    if ($cmd) {
        $v = (& $cmd.Source --version 2>&1 | Select-Object -First 1)
        Write-Host ("  {0,-8} {1}" -f $Label, $v)
        return
    }
    Write-Host ("  {0,-8} MISSING -- {1}" -f $Label, $Breaks)
    $script:MissingDeps += $Label
}

# Missing but continuing is a choice, not a silent default. Non-interactive
# runs continue: the smoke tests install on machines without either CLI.
function Confirm-Missing {
    if ($script:MissingDeps.Count -eq 0) { return }
    $list = ($script:MissingDeps -join " ")
    Write-Host ""
    if ($NonInteractive) {
        Write-Host "Missing: $list -- continuing (non-interactive)."
        $script:MissingDeps = @()
        return
    }
    $idx = Get-Radio -Options @("Yes, install anyway", "No, stop here") -DefaultIndex 1 `
        -Prompt "Missing: $list. Continue anyway? (Up/Down move, Enter confirm):"
    if ($idx -ne 0) {
        Write-Host "Nothing was written."
        exit 1
    }
    $script:MissingDeps = @()
}

if (-not $Uninstall) {
    Write-Host "Checking this machine:"
    Test-Dep -Label "git" -Command "git" `
        -Breaks "workers run in git worktrees; parallel work cannot be isolated"
    $pyFound = Find-Python
    if ($pyFound) {
        $pv = (& $pyFound --version 2>&1 | Select-Object -First 1)
        Write-Host ("  {0,-8} {1} ({2})" -f "python", $pv, $pyFound)
    } else {
        Write-Host ("  {0,-8} MISSING -- {1}" -f "python",
            "no python 3.7+ on PATH; verify-install.py and the settings UI need it, and the sync skill would fall back to checking by hand")
        $MissingDeps += "python"
    }
    Confirm-Missing
    Write-Host ""
}

# ---- 0. already installed? --------------------------------------------------

# Both the global targets and this directory's, because a project-scoped
# install is invisible from the home directory and running the installer
# inside it again is the normal way to reach it.
$homeDir = $env:USERPROFILE
if ([string]::IsNullOrEmpty($homeDir)) {
    $homeDir = [Environment]::GetFolderPath('UserProfile')
}
$ExistingDirs = @()
foreach ($candidateDir in @((Join-Path $homeDir ".claude"),
                            (Join-Path $homeDir ".codex"),
                            (Join-Path (Get-Location) ".claude"),
                            (Join-Path (Get-Location) ".codex"))) {
    if ((Test-Path (Join-Path $candidateDir "agents\task-orchestrator.md")) -and
        ($ExistingDirs -notcontains $candidateDir)) {
        $ExistingDirs += $candidateDir
    }
}

if (-not $NonInteractive -and -not $Uninstall -and $ExistingDirs.Count -gt 0) {
    Write-Host "Orchestrate is already installed:"
    foreach ($seen in $ExistingDirs) { Write-Host "  $seen" }
    Write-Host ""
    $menuIdx = Get-Radio -Options @(
        "Reinstall or upgrade (keeps your orchestration.json)",
        "Open the settings UI",
        "Uninstall") -DefaultIndex 0 -Prompt "What next? (Up/Down move, Enter confirm):"
    if ($menuIdx -eq 1) {
        $pyBin = Find-Python
        if (-not $pyBin) {
            Write-Error "The settings UI needs python3, which is not on PATH."
            exit 1
        }
        # config-ui.py finds the sibling target itself, so either copy shows
        # both tabs.
        & $pyBin -I (Join-Path $Templates "orchestrator-spec\config-ui.py") --dir $ExistingDirs[0]
        exit $LASTEXITCODE
    } elseif ($menuIdx -eq 2) {
        $Uninstall = $true
        $Verb = "Uninstall"
    }
}

# ---- 1. platform choice ---------------------------------------------------

if ($NonInteractive) {
    $platformAns = if ($env:ORCH_PLATFORM) { $env:ORCH_PLATFORM } else { "claude" }
} else {
    $options = @("Claude Code", "Codex CLI")
    $checked = @($true, $false)
    $cursor = 0
    $menuLines = $options.Length + 2
    $first = $true
    while ($true) {
        if ($first) {
            $first = $false
        } elseif (-not (Move-CursorUp $menuLines)) {
            Write-Host ""
        }
        Write-Host "$Verb for: (Up/Down move, Space toggle, Enter confirm)"
        for ($i = 0; $i -lt $options.Length; $i++) {
            $box = if ($checked[$i]) { "x" } else { " " }
            $pointer = if ($i -eq $cursor) { ">" } else { " " }
            Write-Host (Format-Clipped "  $pointer [$box] $($options[$i])                    " (Get-ClipWidth))
        }
        Write-Host ""
        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        if ($key.VirtualKeyCode -eq 13) { break }
        elseif ($key.VirtualKeyCode -eq 38) { $cursor = ($cursor - 1 + $options.Length) % $options.Length }
        elseif ($key.VirtualKeyCode -eq 40) { $cursor = ($cursor + 1) % $options.Length }
        elseif ($key.VirtualKeyCode -eq 32) { $checked[$cursor] = -not $checked[$cursor] }
    }
    if (-not $checked[0] -and -not $checked[1]) { $checked[0] = $true }
    if ($checked[0] -and $checked[1]) { $platformAns = "both" }
    elseif ($checked[1]) { $platformAns = "codex" }
    else { $platformAns = "claude" }
}
if ($platformAns -notin @("claude", "codex", "both")) {
    Write-Error "Unrecognized platform '$platformAns' (expected claude, codex, or both)."
    exit 1
}
$WantClaude = ($platformAns -eq "claude" -or $platformAns -eq "both")
$WantCodex = ($platformAns -eq "codex" -or $platformAns -eq "both")
Write-Host "Platform(s): $platformAns"

# The CLI for the platform being installed into -- checked here rather than
# above, because which one matters is only known once the platform is chosen.
if (-not $Uninstall) {
    if ($WantClaude) {
        Test-Dep -Label "claude" -Command "claude" `
            -Breaks "nothing would run the installed agents; install Claude Code first"
    }
    if ($WantCodex) {
        Test-Dep -Label "codex" -Command "codex" `
            -Breaks "nothing would run the installed agents; install the Codex CLI first"
    }
    Confirm-Missing
}

# ---- 2. scope --------------------------------------------------------------

if ($NonInteractive) {
    $scopeAns = if ($env:ORCH_SCOPE) { $env:ORCH_SCOPE } else { "global" }
} else {
    $globalDirs = @()
    if ($WantClaude) { $globalDirs += "~/.claude" }
    if ($WantCodex) { $globalDirs += "~/.codex" }
    $projectDirs = @()
    if ($WantClaude) { $projectDirs += ".claude/" }
    if ($WantCodex) { $projectDirs += ".codex/" }
    if ($Uninstall) {
        $scopeG = "Uninstall from global ($($globalDirs -join ', '))"
        $scopeP = "Uninstall from a project ($($projectDirs -join ', '))"
    } else {
        $scopeG = "Install globally ($($globalDirs -join ', '))"
        $scopeP = "Install into a project ($($projectDirs -join ', '))"
    }
    $idx = Get-Radio -Options @($scopeG, $scopeP) -DefaultIndex 0 -Prompt "$Verb scope (Up/Down move, Enter confirm):"
    if ($idx -eq 1) { $scopeAns = "project" } else { $scopeAns = "global" }
}

if ($scopeAns -eq "project") {
    if ($NonInteractive) {
        $projectDir = $env:ORCH_PROJECT_DIR
        if ([string]::IsNullOrEmpty($projectDir)) {
            throw "ORCH_PROJECT_DIR is required when ORCH_SCOPE=project"
        }
    } else {
        $projectDir = Read-Host "Project directory path"
    }
    if ($projectDir -like '~*') {
        $projectDir = [Environment]::GetFolderPath('UserProfile') + $projectDir.Substring(1)
    }
    if (-not (Test-Path -Path $projectDir -PathType Container)) {
        Write-Error "'$projectDir' is not a directory."
        exit 1
    }
    $projectDir = (Resolve-Path $projectDir).Path
    $TargetClaudeDir = Join-Path $projectDir ".claude"
    $TargetCodexDir = Join-Path $projectDir ".codex"
} else {
    # $env:USERPROFILE first so a redirected profile (and the smoke suite's
    # fake home) is honoured; GetFolderPath cannot be redirected.
    $userProfile = $env:USERPROFILE
    if ([string]::IsNullOrEmpty($userProfile)) {
        $userProfile = [Environment]::GetFolderPath('UserProfile')
    }
    $TargetClaudeDir = Join-Path $userProfile ".claude"
    $TargetCodexDir = Join-Path $userProfile ".codex"
}

if ($WantClaude) { Write-Host "Claude Code target: $TargetClaudeDir" }
if ($WantCodex) { Write-Host "Codex CLI target: $TargetCodexDir" }

# ---- 2b. uninstall ----------------------------------------------------------

# Only what this bundle installed, named one entry at a time. A global install
# lives in ~/.claude, which also holds the user's own agents and skills, their
# session transcripts and their credentials -- removing the directory would
# take all of that with it. The names come from the template tree, so a file
# added to the bundle is removable without touching this list.
function Get-BundleEntries {
    # $SkillSrc is this platform's skill tree, not the Claude one: the two
    # trees are free to diverge, and enumerating the wrong one leaves a skill
    # installed that uninstall claims to have removed.
    param([string]$Dir, [string]$AgentSrc, [string]$SkillSrc)
    $entries = @()
    foreach ($f in Get-ChildItem -File -Path $AgentSrc) {
        $entries += (Join-Path $Dir "agents\$($f.Name)")
    }
    foreach ($d in Get-ChildItem -Directory -Path $SkillSrc) {
        $entries += (Join-Path $Dir "skills\$($d.Name)")
    }
    foreach ($name in $RetiredSkills) {
        $path = Join-Path $Dir "skills\$name"
        if (Test-RetiredSkill $path) { $entries += $path }
    }
    $entries += (Join-Path $Dir "orchestrator-spec")
    $entries += (Join-Path $Dir "README-orchestration.md")
    $entries += (Join-Path $Dir "orchestration.json")
    return $entries
}

$claudeEntries = @()
$codexEntries = @()
if ($WantClaude) {
    $claudeEntries = Get-BundleEntries -Dir $TargetClaudeDir -AgentSrc (Join-Path $Templates "agents") -SkillSrc (Join-Path $Templates "skills")
}
if ($WantCodex) {
    $codexEntries = Get-BundleEntries -Dir $TargetCodexDir -AgentSrc (Join-Path $Templates "codex\agents") -SkillSrc (Join-Path $Templates "codex\skills")
}

if ($Uninstall) {
    $present = @(($claudeEntries + $codexEntries) | Where-Object { Test-Path -LiteralPath $_ })
    if ($present.Count -eq 0) {
        Write-Host ""
        Write-Host "Nothing to uninstall - no bundle files found there."
        exit 0
    }
    Write-Host ""
    Write-Host "These will be removed:"
    foreach ($p in $present) { Write-Host "  $p" }
    Write-Host ""
    Write-Host "Left alone: your own agents and skills, and the [agents] table in"
    Write-Host "~/.codex/config.toml - other agents may rely on it."
    if ((Get-PromptBool -EnvVar "ORCH_UNINSTALL_CONFIRM" -Text "Remove them" -Default "n") -ne "true") {
        Write-Host "Aborted - nothing was changed."
        exit 0
    }
    foreach ($p in $present) { Remove-Item -LiteralPath $p -Recurse -Force -Confirm:$false }
    # An agents\ or skills\ we just emptied is litter. One holding anything
    # else is the user's, and the emptiness test is what keeps it.
    foreach ($d in @($TargetClaudeDir, $TargetCodexDir)) {
        foreach ($sub in @("agents", "skills", "")) {
            $path = if ($sub) { Join-Path $d $sub } else { $d }
            if ((Test-Path -LiteralPath $path) -and
                -not (Get-ChildItem -Force -LiteralPath $path)) {
                Remove-Item -LiteralPath $path -Force
            }
        }
    }
    Write-Host ""
    Write-Host "Uninstalled $($present.Count) item(s)."
    exit 0
}

# ---- 3. overwrite check -----------------------------------------------------

$existing = @()
$foreign = @()
foreach ($target in @(@{ Dir = $TargetClaudeDir; Entries = $claudeEntries },
                     @{ Dir = $TargetCodexDir; Entries = $codexEntries })) {
    if (-not $target.Entries) { continue }
    if (Test-Path (Join-Path $target.Dir "agents\task-orchestrator.md")) {
        $existing += $target.Dir
    } else {
        $foreign += @($target.Entries | Where-Object { Test-Path -LiteralPath $_ })
    }
}
if ($foreign.Count -gt 0) {
    Write-Host ""
    Write-Host "These already exist, but this bundle is not installed there, so they may"
    Write-Host "be your own. Installing overwrites them and keeps no copy:"
    foreach ($p in $foreign) { Write-Host "  $p" }
    if ((Get-PromptBool -EnvVar "ORCH_OVERWRITE" -Text "Overwrite them" -Default "n") -ne "true") {
        Write-Host "Nothing was written. Move or rename them, then install again."
        exit 1
    }
}
if ($existing.Count -gt 0) {
    if (-not $NonInteractive) {
        Write-Host "Existing orchestration install found at: $($existing -join ', ')"
    }
    $overwrite = Get-PromptBool -EnvVar "ORCH_OVERWRITE" -Text "Overwrite it" -Default "n"
    if ($overwrite -ne "true") {
        Write-Host "Aborted -- nothing was changed."
        exit 0
    }
}
foreach ($p in $foreign) {
    if ((Split-Path $p -Leaf) -eq "orchestration.json") { Remove-Item -LiteralPath $p -Force }
}

# ---- 4. workflow toggles -----------------------------------------------------

# Not asked. Both default OFF -- the safe setting -- and stay a permission
# decision the user makes deliberately. /orchestrate-sync flips them (and
# the validator's tool allowlist with them) on request.
$AllowTestWrites = Get-EnvBool -EnvVar "ORCH_ALLOW_TEST_WRITES" -Default "n"
$AllowBuildServe = Get-EnvBool -EnvVar "ORCH_ALLOW_BUILD_SERVE" -Default "n"

# The validator only gets Edit/Write in its Claude tools allowlist when test
# writes are on. That holds back the edit tools, not what Bash can write: that
# part is a prompt rule.
if ($AllowTestWrites -eq "true") { $ValidatorWriteTools = ", Edit, Write" } else { $ValidatorWriteTools = "" }

# ---- 5. misc tokens -----------------------------------------------------------

$InstallDate = Get-Date -Format "yyyy-MM-dd"
$ClaudeVersion = "unknown - run /orchestrate-sync"
$CodexVersion = 'unknown - run $orchestrate-sync'
if ($WantClaude) {
    try {
        $v = (& claude --version 2>$null | Select-Object -First 1)
        if ($v) { $ClaudeVersion = $v }
    } catch {}
}
if ($WantCodex) {
    try {
        $v = (& codex --version 2>$null | Select-Object -First 1)
        if ($v) { $CodexVersion = $v }
    } catch {}
}

# ---- substitution -----------------------------------------------------------

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-TokenMap {
    param([string]$AgentHomeDir, [string]$Platform)
    return @{
        '{{AGENT_HOME_DIR}}'                   = ($AgentHomeDir -replace '\\', '/')
        '{{CLAUDE_DIR}}'                       = ($TargetClaudeDir -replace '\\', '/')
        '{{CODEX_DIR}}'                        = ($TargetCodexDir -replace '\\', '/')
        '{{ALLOW_WORKER_TEST_WRITES}}'         = $AllowTestWrites
        '{{ALLOW_VALIDATOR_TEST_WRITES}}'      = $AllowTestWrites
        '{{ALLOW_TEST_FILE_CREATION}}'         = $AllowTestWrites
        '{{ALLOW_BUILD_COMMANDS}}'             = $AllowBuildServe
        '{{ALLOW_SERVE_COMMANDS}}'             = $AllowBuildServe
        '{{ALLOW_VALIDATOR_BUILD_COMMANDS}}'   = $AllowBuildServe
        '{{ALLOW_VALIDATOR_SERVE_COMMANDS}}'   = $AllowBuildServe
        '{{VALIDATOR_WRITE_TOOLS}}'            = $ValidatorWriteTools
        '{{INSTALL_DATE}}'                     = $InstallDate
        '{{CLAUDE_VERSION}}'                   = $ClaudeVersion
        '{{CODEX_VERSION}}'                    = $CodexVersion
    }
}

function Get-Substituted {
    param([string]$SrcFile, [hashtable]$TokenMap)
    $content = [System.IO.File]::ReadAllText($SrcFile, $Utf8NoBom)
    foreach ($key in $TokenMap.Keys) {
        $content = $content.Replace($key, $TokenMap[$key])
    }
    return $content
}

function Copy-Substituted {
    param([string]$SrcFile, [string]$DstFile, [hashtable]$TokenMap)
    $content = Get-Substituted -SrcFile $SrcFile -TokenMap $TokenMap
    $dstDir = Split-Path -Parent $DstFile
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
    # Windows PowerShell 5.1's Set-Content -Encoding utf8 writes a BOM, which
    # breaks strict JSON parsers (orchestration.json) -- write via .NET instead.
    [System.IO.File]::WriteAllText($DstFile, $content, $Utf8NoBom)
}

function Copy-Tree {
    param([string]$SrcRoot, [string]$DstRoot, [hashtable]$TokenMap, [string[]]$Skip = @())
    # A stray __pycache__ in the source tree is not part of the bundle.
    Get-ChildItem -Path $SrcRoot -Recurse -File |
        Where-Object { $_.FullName -notmatch '[\\/]__pycache__[\\/]' } |
        ForEach-Object {
        $rel = $_.FullName.Substring($SrcRoot.Length).TrimStart('\', '/')
        if ($Skip -notcontains $rel.Replace('\', '/')) {
            $dst = Join-Path $DstRoot $rel
            Copy-Substituted -SrcFile $_.FullName -DstFile $dst -TokenMap $TokenMap
        }
    }
}

$KnowledgeHashes = "knowledge-hashes.txt"
$script:KeptKnowledge = @()

function Get-KnowledgeHashes {
    param([string]$Spec)
    $root = Join-Path $Spec "knowledge"
    if (-not (Test-Path -LiteralPath $root)) { return }
    $root = (Get-Item -LiteralPath $root).FullName
    Get-ChildItem -LiteralPath $root -Recurse -File -Filter "*.md" | ForEach-Object {
        $rel = "knowledge/" + $_.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
        $hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        [pscustomobject]@{ Rel = $rel; Line = "$hash  $rel" }
    }
}

function Get-EditedKnowledge {
    param([string]$Src, [string]$Spec, [hashtable]$TokenMap)
    $known = @()
    $hashFile = Join-Path $Spec $KnowledgeHashes
    if (Test-Path -LiteralPath $hashFile) { $known = [System.IO.File]::ReadAllLines($hashFile) }
    foreach ($entry in @(Get-KnowledgeHashes -Spec $Spec)) {
        $srcFile = Join-Path $Src $entry.Rel
        if (-not (Test-Path -LiteralPath $srcFile)) { continue }
        if ($known -contains $entry.Line) { continue }
        $current = [System.IO.File]::ReadAllText((Join-Path $Spec $entry.Rel), $Utf8NoBom).Replace("`r", "").TrimEnd("`n")
        $shipped = (Get-Substituted -SrcFile $srcFile -TokenMap $TokenMap).Replace("`r", "").TrimEnd("`n")
        $garbled = [System.Text.Encoding]::GetEncoding(1252).GetString($Utf8NoBom.GetBytes($shipped))
        if (($current -cne $shipped) -and ($current -cne $garbled)) { $entry.Rel }
    }
}

function Remove-RetiredKnowledge {
    param([string]$Src, [string]$Spec)
    $known = @([System.IO.File]::ReadAllLines((Join-Path $Templates "retired-knowledge.txt")))
    $hashFile = Join-Path $Spec $KnowledgeHashes
    if (Test-Path -LiteralPath $hashFile) { $known += [System.IO.File]::ReadAllLines($hashFile) }
    foreach ($entry in @(Get-KnowledgeHashes -Spec $Spec)) {
        if (Test-Path -LiteralPath (Join-Path $Src $entry.Rel)) { continue }
        if ($known -contains $entry.Line) {
            Remove-Item -LiteralPath (Join-Path $Spec $entry.Rel) -Force
        } elseif ($known | Where-Object { $_.EndsWith("  $($entry.Rel)") }) {
            $entry.Rel
        }
    }
}

function Install-Spec {
    param([string]$Dir, [hashtable]$TokenMap)
    $src = Join-Path $Templates "orchestrator-spec"
    $spec = Join-Path $Dir "orchestrator-spec"
    $upgrading = Test-Path -LiteralPath (Join-Path $spec "knowledge")
    $kept = @(Get-EditedKnowledge -Src $src -Spec $spec -TokenMap $TokenMap)
    $kept += @(Remove-RetiredKnowledge -Src $src -Spec $spec)
    Copy-Tree -SrcRoot $src -DstRoot $spec -TokenMap $TokenMap -Skip $kept
    $lines = @(Get-KnowledgeHashes -Spec $spec |
        Where-Object { ($kept -notcontains $_.Rel) -and (Test-Path -LiteralPath (Join-Path $src $_.Rel)) } |
        ForEach-Object { $_.Line })
    [System.IO.File]::WriteAllText((Join-Path $spec $KnowledgeHashes), (($lines -join "`n") + "`n"), $Utf8NoBom)
    foreach ($rel in $kept) { $script:KeptKnowledge += (Join-Path $spec $rel.Replace('/', '\')) }
    if ($upgrading) {
        $py = Find-Python
        $indexed = $false
        if ($py) {
            & $py -I (Join-Path $src "verify-install.py") --index-knowledge $Dir | Out-Null
            $indexed = ($LASTEXITCODE -eq 0)
        }
        if (-not $indexed) {
            Write-Host "WARNING: the knowledge index in $spec may not list your own"
            Write-Host "documents. Run verify-install.py --index-knowledge `"$Dir`" to see why."
        }
    }
}

# ---- 6. config.toml [agents] merge (Codex only, always global) -------------

# Must be >= workflow.maximumParallelWorkers in orchestration.template.json.
# 8, not 4: this is a ceiling, not a plan -- Codex only ever runs what the
# manager asks for. workflow.maximumParallelWorkers accepts up to 8 (the
# Exhaustive profile already sets 6), and a cap below it makes Codex silently
# run fewer subagents than the manager scheduled. Sized to the largest
# fan-out anything here can select.
$RequiredThreads = 8

function Get-CodexAgentsSettings {
    param([string]$Raw)
    $name = '["'']?agents["'']?[ \t]*'
    $inside = $false
    foreach ($line in ($Raw -split '\r?\n')) {
        $line = $line -replace '#.*', ''
        if ($line -match '^[ \t]*\[') { $inside = $line -cmatch ('^[ \t]*\[[ \t]*' + $name + '\]') }
        if ($inside -or ($line -cmatch ('^[ \t]*' + $name + '[.=]'))) { $line }
    }
}

function Get-CodexThreadLimit {
    param([string[]]$Settings)
    $pattern = '(?<![A-Za-z0-9_])(max_concurrent_threads_per_session|max_threads)["'']?[ \t]*=[ \t]*(\d+)'
    foreach ($line in $Settings) {
        $key = [regex]::Match($line, $pattern)
        if ($key.Success) {
            return [pscustomobject]@{ Name = $key.Groups[1].Value; Value = [int]$key.Groups[2].Value }
        }
    }
}

function Merge-CodexConfig {
    $codexConfig = if ($env:ORCH_CODEX_CONFIG_PATH_OVERRIDE) {
        $env:ORCH_CODEX_CONFIG_PATH_OVERRIDE
    } else {
        $profileDir = $env:USERPROFILE
        if ([string]::IsNullOrEmpty($profileDir)) {
            $profileDir = [Environment]::GetFolderPath('UserProfile')
        }
        Join-Path $profileDir ".codex\config.toml"
    }
    if (-not (Test-Path $codexConfig)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $codexConfig) | Out-Null
        [System.IO.File]::WriteAllText($codexConfig, "[agents]`nmax_concurrent_threads_per_session = $RequiredThreads`n", $Utf8NoBom)
        Write-Host "Created $codexConfig with a default [agents] table."
        return
    }
    $settings = @(Get-CodexAgentsSettings -Raw ([System.IO.File]::ReadAllText($codexConfig, $Utf8NoBom)))
    if ($settings.Count -gt 0) {
        # Never modified - an existing [agents] table is the user's. But there
        # is no reason to make them go read a number the installer can read.
        $limit = Get-CodexThreadLimit -Settings $settings
        if ($null -eq $limit) {
            Write-Host "WARNING: $codexConfig has an [agents] table with no"
            Write-Host "max_concurrent_threads_per_session. Add"
            Write-Host "'max_concurrent_threads_per_session = $RequiredThreads' to it, or the"
            Write-Host "manager may not get the $RequiredThreads parallel delegates it plans for."
        } elseif ($limit.Value -lt $RequiredThreads) {
            Write-Host "WARNING: $codexConfig sets"
            Write-Host "$($limit.Name) = $($limit.Value), below the $RequiredThreads parallel"
            Write-Host "delegates the manager plans for. Raise it to $RequiredThreads or delegates will"
            Write-Host "queue. Your config was not modified."
        }
    } else {
        Copy-Item -LiteralPath $codexConfig -Destination "$codexConfig.before-orchestrate" -Force
        [System.IO.File]::AppendAllText($codexConfig, "`n[agents]`nmax_concurrent_threads_per_session = $RequiredThreads`n", $Utf8NoBom)
        Write-Host "Appended [agents] table to $codexConfig."
        Write-Host "The file as it was before: $codexConfig.before-orchestrate"
    }
}

# ---- 7. generate -------------------------------------------------------------

$BundleVersion = 7
$script:KeptConfig = @()
$script:RemovedSkills = @()

function Remove-RetiredSkills {
    param([string]$Dir)
    foreach ($name in $RetiredSkills) {
        $path = Join-Path $Dir "skills\$name"
        if (Test-RetiredSkill $path) {
            Remove-Item -Recurse -Force $path
            $script:RemovedSkills += $path
        }
    }
}

# Reinstalling replaces the generated tree -- that is what upgrading means --
# but orchestration.json is not generated content. It carries the models,
# effort, permission flags and reconciled deny list that /orchestrate-sync
# wrote for THIS machine, so keep it and let the user reconcile.
# A stale prompt-hashes.json would mismatch the new prompts on every upgrade,
# so drop it; the next /orchestrate-sync re-blesses.
function Install-Config {
    param([string]$Dir, [string]$Previous = "")
    $hashes = Join-Path $Dir "orchestrator-spec\prompt-hashes.json"
    if (Test-Path $hashes) { Remove-Item $hashes -Force }
    $config = Join-Path $Dir "orchestration.json"
    if (-not (Test-Path $config)) {
        Copy-Item -Path (Join-Path $Dir "orchestrator-spec\orchestration.template.json") -Destination $config -Force
        return
    }
    $script:KeptConfig += $Dir
    $reapply = @("--reapply", "--dir", $Dir)
    if ($Previous) { $reapply += @("--previous", $Previous) }
    $py = Find-Python
    if ($py) {
        & $py -I (Join-Path $Templates "orchestrator-spec\config-ui.py") @reapply | Out-Host
        if ($LASTEXITCODE -eq 0) {
            if ($Previous) { Remove-Item -LiteralPath $Previous -Recurse -Force }
            return
        }
    }
    $quoted = ($reapply | ForEach-Object { if ($_ -like "--*") { $_ } else { "`"$_`"" } }) -join " "
    Write-Host "WARNING: the new agent files in $Dir have the bundle's"
    Write-Host "models and effort, not the ones in your orchestration.json. With Python 3.7"
    Write-Host "or later installed, this writes yours into them:"
    Write-Host "  python -I `"$(Join-Path $Dir "orchestrator-spec\config-ui.py")`" $quoted"
}

# Machine-readable install facts. /orchestrate-sync compares
# cliVersion against `claude --version` / `codex --version` and writes back
# what it saw -- parsing prose out of a README was the previous design and it
# referred to a line that did not exist.
function Write-InstallState {
    param([string]$Dir, [string]$Platform)
    $json = @"
{
  "platform": "$Platform",
  "bundleVersion": $BundleVersion,
  "installedAt": "$(Get-Date -Format 'yyyy-MM-dd')",
  "cliVersion": null,
  "lastCheckedAt": null
}
"@
    [System.IO.File]::WriteAllText(
        (Join-Path $Dir "orchestrator-spec\install-state.json"), $json)
}

if ($WantClaude) {
    New-Item -ItemType Directory -Force -Path $TargetClaudeDir | Out-Null
    $tokenMap = Get-TokenMap -AgentHomeDir $TargetClaudeDir -Platform "claude"
    Install-Spec -Dir $TargetClaudeDir -TokenMap $tokenMap
    Copy-Tree -SrcRoot (Join-Path $Templates "agents") -DstRoot (Join-Path $TargetClaudeDir "agents") -TokenMap $tokenMap
    Copy-Tree -SrcRoot (Join-Path $Templates "skills") -DstRoot (Join-Path $TargetClaudeDir "skills") -TokenMap $tokenMap
    Copy-Substituted -SrcFile (Join-Path $Templates "README-orchestration.template.md") -DstFile (Join-Path $TargetClaudeDir "README-orchestration.md") -TokenMap $tokenMap
    Remove-RetiredSkills -Dir $TargetClaudeDir
    Install-Config -Dir $TargetClaudeDir
    Write-InstallState -Dir $TargetClaudeDir -Platform "claude"
}

if ($WantCodex) {
    New-Item -ItemType Directory -Force -Path $TargetCodexDir | Out-Null
    $previousRoles = ""
    if (Test-Path -LiteralPath (Join-Path $TargetCodexDir "orchestration.json")) {
        $previousRoles = Join-Path ([System.IO.Path]::GetTempPath()) ("orch-roles-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $previousRoles | Out-Null
        foreach ($role in Get-ChildItem -Path (Join-Path $Templates "codex\agents") -Filter "*.toml") {
            $old = Join-Path $TargetCodexDir "agents\$($role.Name)"
            if (Test-Path -LiteralPath $old) { Copy-Item -LiteralPath $old -Destination $previousRoles }
        }
    }
    $tokenMap = Get-TokenMap -AgentHomeDir $TargetCodexDir -Platform "codex"
    Install-Spec -Dir $TargetCodexDir -TokenMap $tokenMap
    Copy-Tree -SrcRoot (Join-Path $Templates "codex\agents") -DstRoot (Join-Path $TargetCodexDir "agents") -TokenMap $tokenMap
    Copy-Tree -SrcRoot (Join-Path $Templates "codex\skills") -DstRoot (Join-Path $TargetCodexDir "skills") -TokenMap $tokenMap
    Copy-Substituted -SrcFile (Join-Path $Templates "codex\README-orchestration.template.md") -DstFile (Join-Path $TargetCodexDir "README-orchestration.md") -TokenMap $tokenMap
    Remove-RetiredSkills -Dir $TargetCodexDir
    Install-Config -Dir $TargetCodexDir -Previous $previousRoles
    Write-InstallState -Dir $TargetCodexDir -Platform "codex"
    Merge-CodexConfig
}

# One closing message: saying the same step twice in different words only
# makes it easier to skip.
$targets = @()
if ($WantClaude) { $targets += $TargetClaudeDir }
if ($WantCodex) { $targets += $TargetCodexDir }

Write-Host ""
Write-Host "Installed to $($targets -join ', ')."
if ($script:RemovedSkills.Count -gt 0) {
    Write-Host "Removed skills renamed in this bundle: $($script:RemovedSkills -join ', ')"
}
if ($script:KeptConfig.Count -gt 0) {
    Write-Host "Kept your existing orchestration.json (models, effort, permission"
    Write-Host "flags, capability deny list). Tool allowlists and MCP routing were"
    Write-Host "reset to the bundle defaults."
}
if ($script:KeptKnowledge.Count -gt 0) {
    Write-Host "Kept these knowledge files because they differ from this release. To"
    Write-Host "take the release's version of one, delete it and reinstall:"
    foreach ($path in $script:KeptKnowledge) { Write-Host "  $path" }
}
# ---- 8. config UI -----------------------------------------------------------

$UiDir = if ($WantClaude) { $TargetClaudeDir } else { $TargetCodexDir }
$UiScript = Join-Path $UiDir "orchestrator-spec\config-ui.py"
$PyBin = Find-Python

$sync = '/orchestrate-sync'
if (-not $WantClaude) { $sync = '$orchestrate-sync' }
elseif ($WantCodex) { $sync = '/orchestrate-sync in Claude Code and $orchestrate-sync in Codex' }

Write-Host ""
Write-Host "Next: open a new session and run $sync."
Write-Host "It reconciles tool allowlists, MCP routing and the capability deny list"
Write-Host "against THIS machine, and records the prompt hashes it checks against"
Write-Host "later. Recommended before your first real run; the bundle works without"
Write-Host "it, just conservatively."

if ($PyBin) {
    Write-Host ""
    Write-Host "To review or change these settings in a browser, any time:"
    Write-Host "  $PyBin -I `"$UiScript`""
    # Only interactively: the server runs until Ctrl-C, so a scripted install
    # that answered yes would simply never finish.
    if (-not $NonInteractive -and
        (Get-PromptBool -EnvVar "ORCH_OPEN_UI" -Text "Open it now" -Default "y") -eq "true") {
        Write-Host ""
        & $PyBin -I $UiScript
    }
}
