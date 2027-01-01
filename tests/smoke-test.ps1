#Requires -Version 5.1
<#
.SYNOPSIS
  Smoke-test matrix for install.ps1. Never touches the real ~/.claude or
  ~/.codex -- everything runs against a scratch directory.
#>

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Install = Join-Path $RepoRoot "install.ps1"
$Scratch = Join-Path $env:TEMP ("orch-smoke-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $Scratch | Out-Null
$script:Failures = 0

function Test-Pass { param([string]$Msg) Write-Host "PASS: $Msg" }
function Test-Fail { param([string]$Msg) Write-Host "FAIL: $Msg"; $script:Failures++ }

function Test-NoTokens {
    param([string]$Dir, [string]$Label)
    $hit = Get-ChildItem -Path $Dir -Recurse -File | Where-Object { (Get-Content -Raw $_.FullName) -match [regex]::Escape("{{") }
    if ($hit) { Test-Fail "$Label`: leftover {{ tokens found" } else { Test-Pass "$Label`: no leftover tokens" }
}

function Test-NoMcpLeak {
    param([string]$Dir, [string]$Label)
    $agentsDir = Join-Path $Dir "agents"
    if (Test-Path $agentsDir) {
        $hit = Get-ChildItem -Path $agentsDir -Recurse -File | Where-Object { (Get-Content -Raw $_.FullName) -match "mcp__" }
        if ($hit) { Test-Fail "$Label`: mcp__ (Claude-specific) names leaked into Codex agents"; return }
    }
    Test-Pass "$Label`: no mcp__ leakage"
}

function Get-Python {
    $py = (Get-Command python -ErrorAction SilentlyContinue).Source
    if (-not $py) { $py = (Get-Command python3 -ErrorAction SilentlyContinue).Source }
    return $py
}

# The install's standing invariants live in orchestrator-spec/verify-install.py
# -- one executable list, shared with /orchestrate-sync. What stays here is
# what only a FRESH install can assert: the shipped default values, which the
# user (or /orchestrate-sync) is free to change afterwards.
function Test-Json {
    param([string]$File, [string]$Label)
    try {
        $d = Get-Content -Raw $File | ConvertFrom-Json
        if ($d.capabilities.explicitDeny.Count -ne 0) { throw "deny list should ship empty" }
        if ($d.workflow.waitSliceSeconds -ne 60) { throw "waitSliceSeconds != 60" }
        if ($d.workflow.agentTimeoutSeconds.codebaseResearcher -ne 108) { throw "researcher timeout != 108" }
        if ($d.workflow.agentTimeoutSeconds.implementationWorker -ne 540) { throw "worker timeout != 540" }
        if ($d.workflow.agentTimeoutSeconds.testValidator -ne 180) { throw "validator timeout != 180" }
        if ($d.workflow.agentTimeoutSeconds.resultJudge -ne 108) { throw "judge timeout != 108" }
        if ($d.workflow.agentTimeoutSeconds.correctionWorker -ne 180) { throw "correction timeout != 180" }
        if ($d.workflow.judgePolicy -ne "never") { throw "judgePolicy should ship as never" }
        if ($d.schemaVersion -ne 4) { throw "should ship at schemaVersion 4" }
        if ($d.knowledge.enabled -ne $true) { throw "knowledge layer should ship on" }
        if ($d.knowledge.allowProposals -ne $false) { throw "proposals should ship off" }
        if ($d.knowledge.rankingPolicy -ne "applicability-precedence") { throw "unexpected ranking policy" }
        if ($d.knowledge.maximumDocuments -ne 4) { throw "document budget != 4" }
        if ($d.knowledge.maximumCharacters -ne 8000) { throw "character budget != 8000" }
        if ($d.workflow.validationPolicy -ne "never") { throw "validationPolicy should ship as never" }
        if ($d.workflow.researchPolicy -ne "never") { throw "researchPolicy should ship as never" }
        foreach ($gone in @("requireIndependentJudge", "requireValidation")) {
            if ($d.workflow.PSObject.Properties.Name -contains $gone) {
                throw "$gone still shipped alongside the policy that replaced it"
            }
        }
        # Pruned in schema 2: they were all-true restatements of the prompt prose.
        if ($d.PSObject.Properties.Name -contains "instructionGovernance") { throw "instructionGovernance should be pruned" }
        if ($d.PSObject.Properties.Name -contains "capabilityRouting") { throw "capabilityRouting should be pruned" }
        Test-Pass "$Label`: orchestration.json ships the documented defaults"
    } catch {
        Test-Fail "$Label`: orchestration.json check failed: $_"
    }
}

function Test-Verify {
    param([string]$Dir, [string]$Label)
    $py = Get-Python
    if (-not $py) { Test-Fail "$Label`: no python on PATH -- verify-install.py cannot run"; return }
    $out = & $py (Join-Path $RepoRoot "templates\orchestrator-spec\verify-install.py") $Dir
    if ($LASTEXITCODE -eq 0) {
        Test-Pass "$Label`: verify-install.py clean"
    } else {
        Test-Fail "$Label`: verify-install.py: $out"
    }
}

# Proves verify-install.py would fail if the install were broken. Without this
# a green verify only means it did not complain.
function Test-VerifyNegative {
    param([string]$Dir, [string]$Label)
    $py = Get-Python
    if (-not $py) { Test-Fail "$Label`: no python on PATH -- negative cases cannot run"; return }
    $out = & $py (Join-Path $RepoRoot "tests\verify-install-negative.py") $Dir
    if ($LASTEXITCODE -eq 0) {
        Test-Pass "$Label`: verify-install.py rejects every corrupted variant"
    } else {
        Test-Fail "$Label`: verify-install negative cases: $out"
    }
}

function Test-WorkerModel {
    # The worker authors production code; a weak default is paid back in
    # correction cycles, so pin the rendered default.
    param([string]$File, [string]$Label)
    $line = (Get-Content $File | Where-Object { $_ -like "model:*" } | Select-Object -First 1)
    if ($line -match "haiku") {
        Test-Pass "$Label`: worker renders model: haiku (default)"
    } else {
        Test-Fail "$Label`: worker model is not haiku: $line"
    }
}

# The knowledge tree ships with the spec and is read through its manifest, so
# an install where the two disagree has knowledge on disk that no agent can
# select. verify-install.py already fails that; what only a fresh install can
# assert is that the tree arrived and that the excluded examples stayed out.
function Test-Knowledge {
    param([string]$Dir, [string]$Label)
    $kn = Join-Path $Dir "orchestrator-spec\knowledge"
    $manifest = Join-Path $kn "index.json"
    if (-not (Test-Path $manifest)) { Test-Fail "$Label`: knowledge manifest missing"; return }
    $docs = (Get-Content $manifest -Raw | ConvertFrom-Json).documents
    $problems = @()
    foreach ($pair in @(@("memory", 3), @("rule", 5), @("template", 6), @("provider", 4), @("skill", 9))) {
        $count = @($docs | Where-Object { $_.category -eq $pair[0] }).Count
        if ($count -ne $pair[1]) { $problems += "expected $($pair[1]) $($pair[0]) documents, found $count" }
    }
    if (-not @($docs | Where-Object { $_.category -eq "provider" }).Count) {
        $problems += "no provider descriptors"
    }
    # rules/examples/ is illustration, not installed knowledge.
    if (@($docs | Where-Object { $_.id -eq "typescript" }).Count) {
        $problems += "examples leaked into the manifest"
    }
    foreach ($d in $docs) {
        if (-not (Test-Path (Join-Path $kn $d.path))) { $problems += "manifest names a missing file: $($d.path)" }
        if (-not $d.applies) { $problems += "$($d.path) has empty applicability" }
        if ($d.precedence -lt 0 -or $d.precedence -gt 100) { $problems += "$($d.path) precedence out of band" }
    }
    if ($problems.Count -eq 0) {
        Test-Pass "$Label`: knowledge tree installed and manifest agrees"
    } else {
        Test-Fail "$Label`: knowledge: $($problems -join '; ')"
    }
}

# The learning loop is the one place an agent may author knowledge, so it is
# the one place a bad rule could install itself. Asserted from the shipped
# files, not from the prose describing them.
function Test-ProposalGate {
    param([string]$Dir, [string]$Label)
    $py = Get-Python
    if (-not $py) { Test-Fail "$Label`: no python on PATH -- proposal gate cannot run"; return }
    $out = & $py (Join-Path $RepoRoot "tests\proposal-gate-test.py") $Dir
    if ($LASTEXITCODE -eq 0) {
        Test-Pass "$Label`: proposals stay proposals"
    } else {
        Test-Fail "$Label`: proposal gate: $out"
    }
}

function Test-Drift {
    $py = Get-Python
    if (-not $py) { Test-Fail "drift check cannot run: no python on PATH"; return }
    $out = & $py (Join-Path $RepoRoot "tests\check-drift.py")
    if ($LASTEXITCODE -eq 0) {
        Test-Pass "templates: structure and step references valid"
    } else {
        Test-Fail "templates: Claude/Codex drift: $out"
    }
}

# A green drift run only proves the checker did not complain. This proves it
# would -- it breaks one invariant at a time and asserts the rejection.
function Test-DriftNegative {
    $py = Get-Python
    if (-not $py) { Test-Fail "drift negative cases cannot run: no python on PATH"; return }
    $out = & $py (Join-Path $RepoRoot "tests\check-drift-negative.py")
    if ($LASTEXITCODE -eq 0) {
        Test-Pass "templates: drift checker rejects every broken invariant"
    } else {
        Test-Fail "templates: drift negative cases: $out"
    }
}

function Invoke-Install {
    param([string]$Platform, [string]$ProjDir, [string]$CodexConfigOverride = "", [string]$AllowTestWrites = "n")
    New-Item -ItemType Directory -Force -Path $ProjDir | Out-Null
    $env:ORCH_NONINTERACTIVE = "1"
    $env:ORCH_ALLOW_TEST_WRITES = $AllowTestWrites
    $env:ORCH_PLATFORM = $Platform
    $env:ORCH_SCOPE = "project"
    $env:ORCH_PROJECT_DIR = $ProjDir
    if ($CodexConfigOverride) { $env:ORCH_CODEX_CONFIG_PATH_OVERRIDE = $CodexConfigOverride }
    else { Remove-Item Env:\ORCH_CODEX_CONFIG_PATH_OVERRIDE -ErrorAction SilentlyContinue }
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $Install 2>&1
    $out | Out-File -FilePath (Join-Path $env:TEMP "orch_smoke_install_out.txt") -Encoding utf8
    return $LASTEXITCODE
}

Write-Host "=== 0/15: template drift (Claude vs Codex) ==="
Test-Drift
Test-DriftNegative

Write-Host "=== 1/15: claude-only ==="
$proj = Join-Path $Scratch "claude-only"
if ((Invoke-Install "claude" $proj) -eq 0) {
    Test-Pass "claude-only: install.ps1 exited 0"
    Test-NoTokens (Join-Path $proj ".claude") "claude-only"
    Test-Json (Join-Path $proj ".claude\orchestration.json") "claude-only"
    Test-Verify (Join-Path $proj ".claude") "claude-only"
    Test-VerifyNegative (Join-Path $proj ".claude") "claude-only"
    Test-WorkerModel (Join-Path $proj ".claude\agents\implementation-worker.md") "claude-only"
    Test-Knowledge (Join-Path $proj ".claude") "claude-only"
    Test-ProposalGate (Join-Path $proj ".claude") "claude-only"
} else {
    Test-Fail "claude-only: install.ps1 failed"
}

Write-Host "=== 2/15: codex-only ==="
$proj = Join-Path $Scratch "codex-only"
$cfg = Join-Path $proj ".codex\config.toml"
if ((Invoke-Install "codex" $proj $cfg) -eq 0) {
    Test-Pass "codex-only: install.ps1 exited 0"
    Test-NoTokens (Join-Path $proj ".codex") "codex-only"
    Test-NoMcpLeak (Join-Path $proj ".codex") "codex-only"
    Test-Json (Join-Path $proj ".codex\orchestration.json") "codex-only"
    Test-Verify (Join-Path $proj ".codex") "codex-only"
    Test-VerifyNegative (Join-Path $proj ".codex") "codex-only"
    Test-Knowledge (Join-Path $proj ".codex") "codex-only"
    Test-ProposalGate (Join-Path $proj ".codex") "codex-only"
} else {
    Test-Fail "codex-only: install.ps1 failed"
}

Write-Host "=== 3/15: both ==="
$proj = Join-Path $Scratch "both"
$cfg = Join-Path $proj ".codex\config.toml"
if ((Invoke-Install "both" $proj $cfg) -eq 0) {
    Test-Pass "both: install.ps1 exited 0"
    Test-NoTokens (Join-Path $proj ".claude") "both/claude"
    Test-NoTokens (Join-Path $proj ".codex") "both/codex"
    Test-NoMcpLeak (Join-Path $proj ".codex") "both/codex"
} else {
    Test-Fail "both: install.ps1 failed"
}

Write-Host "=== 4/15: config.toml -- absent (created) ==="
$cfg = Join-Path $Scratch "cfg-absent\config.toml"
$proj = Join-Path $Scratch "cfg-absent-proj"
if ((Invoke-Install "codex" $proj $cfg) -eq 0) {
    if ((Test-Path $cfg) -and ((Get-Content -Raw $cfg) -match '(?m)^\[agents\]')) {
        Test-Pass "config.toml absent-case: created with [agents]"
    } else {
        Test-Fail "config.toml absent-case: not created correctly"
    }
} else {
    Test-Fail "config.toml absent-case: install failed"
}

Write-Host "=== 5/15: config.toml -- present, no [agents] (appended) ==="
$cfg = Join-Path $Scratch "cfg-noagents\config.toml"
New-Item -ItemType Directory -Force -Path (Split-Path $cfg) | Out-Null
[System.IO.File]::WriteAllText($cfg, "[other]`nfoo = `"bar`"`n")
$proj = Join-Path $Scratch "cfg-noagents-proj"
if ((Invoke-Install "codex" $proj $cfg) -eq 0) {
    $content = Get-Content -Raw $cfg
    if ($content -match 'foo = "bar"' -and $content -match '(?m)^\[agents\]') {
        Test-Pass "config.toml no-agents-case: appended, original content preserved"
    } else {
        Test-Fail "config.toml no-agents-case: original content lost or [agents] missing"
    }
    if ((Test-Path "$cfg.before-orchestrate") -and
        [System.IO.File]::ReadAllText("$cfg.before-orchestrate") -ceq "[other]`nfoo = `"bar`"`n") {
        Test-Pass "config.toml no-agents-case: the old file is kept beside it"
    } else {
        Test-Fail "config.toml no-agents-case: no copy of the old file"
    }
} else {
    Test-Fail "config.toml no-agents-case: install failed"
}

Write-Host "=== 6/15: config.toml -- has [agents], value is fine (untouched, quiet) ==="
$cfg = Join-Path $Scratch "cfg-hasagents\config.toml"
New-Item -ItemType Directory -Force -Path (Split-Path $cfg) | Out-Null
[System.IO.File]::WriteAllText($cfg, "[agents]`nmax_concurrent_threads_per_session = 8`n")
$beforeHash = (Get-FileHash $cfg -Algorithm SHA256).Hash
$proj = Join-Path $Scratch "cfg-hasagents-proj"
if ((Invoke-Install "codex" $proj $cfg) -eq 0) {
    $afterHash = (Get-FileHash $cfg -Algorithm SHA256).Hash
    $installOut = Get-Content (Join-Path $env:TEMP "orch_smoke_install_out.txt") -Raw
    if ($beforeHash -ne $afterHash) {
        Test-Fail "config.toml has-agents-case: an existing [agents] table was modified"
    } elseif ($installOut -match "WARNING") {
        Test-Fail "config.toml has-agents-case: warned about a value that is already >= 4"
    } else {
        Test-Pass "config.toml has-agents-case: untouched, no needless warning"
    }
} else {
    Test-Fail "config.toml has-agents-case: install failed"
}

Write-Host "=== 7/15: config.toml -- [agents] value too low (specific warning) ==="
$cfg = Join-Path $Scratch "cfg-lowagents\config.toml"
New-Item -ItemType Directory -Force -Path (Split-Path $cfg) | Out-Null
[System.IO.File]::WriteAllText($cfg, "[agents]`nmax_concurrent_threads_per_session = 2`n")
$beforeHash = (Get-FileHash $cfg -Algorithm SHA256).Hash
$proj = Join-Path $Scratch "cfg-lowagents-proj"
if ((Invoke-Install "codex" $proj $cfg) -eq 0) {
    $afterHash = (Get-FileHash $cfg -Algorithm SHA256).Hash
    $installOut = Get-Content (Join-Path $env:TEMP "orch_smoke_install_out.txt") -Raw
    if ($beforeHash -ne $afterHash) {
        Test-Fail "config.toml low-agents-case: the file was modified"
    } elseif ($installOut -match "max_concurrent_threads_per_session = 2, below the 8") {
        Test-Pass "config.toml low-agents-case: warned with the actual value"
    } else {
        Test-Fail "config.toml low-agents-case: no specific warning"
    }
} else {
    Test-Fail "config.toml low-agents-case: install failed"
}

function Test-AgentsForm {
    param([string]$Label, [string]$Content)
    $cfg = Join-Path $Scratch "cfg-form-$Label\config.toml"
    New-Item -ItemType Directory -Force -Path (Split-Path $cfg) | Out-Null
    [System.IO.File]::WriteAllText($cfg, $Content)
    $rc = Invoke-Install "codex" (Join-Path $Scratch "cfg-form-$Label-proj") $cfg
    $installOut = Get-Content (Join-Path $env:TEMP "orch_smoke_install_out.txt") -Raw
    if ($rc -ne 0) {
        Test-Fail "config.toml $Label`: install failed"
    } elseif ([System.IO.File]::ReadAllText($cfg) -cne $Content) {
        Test-Fail "config.toml $Label`: a second agents definition was added"
    } elseif ($installOut -match "WARNING") {
        Test-Fail "config.toml $Label`: the limit in it was not read"
    } else {
        Test-Pass "config.toml $Label`: recognised and left alone"
    }
}
Test-AgentsForm "windows-line-endings" "[other]`r`nx = 1`r`n`r`n[agents]`r`nmax_threads = 8`r`n"
Test-AgentsForm "comment" "[agents] # mine`nmax_threads = 8`n"
Test-AgentsForm "spaces" "[ agents ]`nmax_threads = 8`n"
Test-AgentsForm "dotted-key" "agents.max_threads = 8`n"
Test-AgentsForm "inline-table" "agents = { max_threads = 8 }`n"

Write-Host "=== 8/15: test writes enabled -- validator gains Edit/Write ==="
$proj = Join-Path $Scratch "testwrites-on"
if ((Invoke-Install "claude" $proj "" "y") -eq 0) {
    Test-Pass "test-writes-on: install.ps1 exited 0"
    Test-NoTokens (Join-Path $proj ".claude") "test-writes-on"
    # verify-install.py ties the validator's Edit/Write allowlist to
    # validator.allowTestWrites, so this covers the "with" case too.
    Test-Verify (Join-Path $proj ".claude") "test-writes-on"
    if ((Get-Content -Raw (Join-Path $proj ".claude\orchestration.json")) -match '"allowTestWrites": true') {
        Test-Pass "test-writes-on: orchestration.json records allowTestWrites=true"
    } else {
        Test-Fail "test-writes-on: orchestration.json still has allowTestWrites=false"
    }
} else {
    Test-Fail "test-writes-on: install.ps1 failed"
}

# A global install lands in ~/.claude, which on a real machine also holds
# session transcripts, credentials and plugin trees. The verifier must read
# only this bundle's files -- every other case installs project-scoped, which
# is exactly why an earlier whole-root scan went unnoticed.
Write-Host "=== 9/15: global scope -- verifier must not read the rest of HOME ==="
$fakeHome = Join-Path $Scratch "fakehome"
$decoy = "sk-decoy-DEADBEEF0123456789"
$savedHome = $env:USERPROFILE
$env:USERPROFILE = $fakeHome
$env:HOME = $fakeHome
$env:ORCH_NONINTERACTIVE = "1"
$env:ORCH_PLATFORM = "claude"
$env:ORCH_SCOPE = "global"
Remove-Item Env:\ORCH_PROJECT_DIR -ErrorAction SilentlyContinue
$null = & powershell -NoProfile -ExecutionPolicy Bypass -File $Install 2>&1
$installRc = $LASTEXITCODE
$env:USERPROFILE = $savedHome
Remove-Item Env:\HOME -ErrorAction SilentlyContinue
if ($installRc -eq 0) {
    Test-Pass "global: install.ps1 exited 0"
    # Seeded INSIDE the install root, because that is where the real ones are:
    # ~/.claude/projects/*.jsonl and ~/.claude/.credentials.json. Seeding them
    # beside it would leave this case passing against the whole-root walk it
    # exists to catch.
    $decoyDir = Join-Path $fakeHome ".claude\projects\junk"
    New-Item -ItemType Directory -Force -Path $decoyDir | Out-Null
    [System.IO.File]::WriteAllText(
        (Join-Path $fakeHome ".claude\.credentials.json"),
        "{""apiKey"": ""$decoy""}")
    foreach ($i in 0..299) {
        [System.IO.File]::WriteAllText((Join-Path $decoyDir "f$i.txt"),
            "token = ""$decoy""`nfiller $i`n")
    }
    $py = Get-Python
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $verifyOut = & $py (Join-Path $RepoRoot "templates\orchestrator-spec\verify-install.py") (Join-Path $fakeHome ".claude")
    $verifyRc = $LASTEXITCODE
    $sw.Stop()
    $joined = ($verifyOut -join "`n")
    if ($verifyRc -eq 0) {
        Test-Pass "global: verify-install.py clean"
    } else {
        Test-Fail "global: verify-install.py: $joined"
    }
    if ($joined.Contains($decoy)) {
        Test-Fail "global: verifier echoed a credential value"
    } else {
        Test-Pass "global: verifier never echoed a credential value"
    }
    if ($joined -match 'credentials\.json|projects[\\/]junk') {
        Test-Fail "global: verifier read files outside the bundle"
    } else {
        Test-Pass "global: verifier stayed inside the bundle's files"
    }
    if ($sw.Elapsed.TotalSeconds -le 15) {
        Test-Pass ("global: verify finished in {0:N1}s" -f $sw.Elapsed.TotalSeconds)
    } else {
        Test-Fail ("global: verify took {0:N1}s -- it is walking the whole home dir" -f $sw.Elapsed.TotalSeconds)
    }
} else {
    Test-Fail "global: install.ps1 failed"
}

Write-Host "=== 10/15: uninstall -- bundle gone, user's own files kept ==="
$proj = Join-Path $Scratch "uninstall"
if ((Invoke-Install "both" $proj (Join-Path $proj ".codex\config.toml")) -eq 0) {
    # Decoys: the failure this case exists for is an uninstall that takes the
    # user's own agents and skills with it.
    Set-Content -Encoding utf8 (Join-Path $proj ".claude\agents\my-own-agent.md") "mine"
    New-Item -ItemType Directory -Force -Path (Join-Path $proj ".claude\skills\my-skill") | Out-Null
    Set-Content -Encoding utf8 (Join-Path $proj ".claude\skills\my-skill\SKILL.md") "x"
    $env:ORCH_UNINSTALL_CONFIRM = "y"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $Install -Uninstall | Out-Null
    $rc = $LASTEXITCODE
    Remove-Item Env:\ORCH_UNINSTALL_CONFIRM -ErrorAction SilentlyContinue
    $survived = @(".claude\agents\task-orchestrator.md", ".claude\orchestrator-spec",
                  ".claude\orchestration.json", ".claude\skills\orchestrate",
                  ".codex\agents") |
        Where-Object { Test-Path (Join-Path $proj $_) }
    if ($rc -ne 0) {
        Test-Fail "uninstall: install.ps1 -Uninstall failed"
    } elseif ($survived.Count -gt 0) {
        Test-Fail "uninstall: bundle files survived: $($survived -join ', ')"
    } elseif (-not (Test-Path (Join-Path $proj ".claude\agents\my-own-agent.md")) -or
              -not (Test-Path (Join-Path $proj ".claude\skills\my-skill\SKILL.md"))) {
        Test-Fail "uninstall: removed files this bundle did not install"
    } else {
        Test-Pass "uninstall: bundle removed, user's own agents and skills kept"
    }
} else {
    Test-Fail "uninstall: setup install failed"
}

Write-Host "=== 11/15: config UI -- fanned-out writes keep the install verifiable ==="
$proj = Join-Path $Scratch "config-ui"
if ((Invoke-Install "both" $proj (Join-Path $proj ".codex\config.toml")) -eq 0) {
    $py = Get-Python
    if (-not $py) {
        Test-Fail "config UI: no python on PATH -- the UI test cannot run"
    } else {
        $out = & $py (Join-Path $RepoRoot "tests\config-ui-test.py") `
            (Join-Path $proj ".claude") (Join-Path $proj ".codex")
        if ($LASTEXITCODE -eq 0) {
            Test-Pass "config UI: every setting reached all the files that must agree"
        } else {
            Test-Fail "config UI: $(($out | Select-String '^FAIL' | Select-Object -First 3) -join '; ')"
        }
    }
} else {
    Test-Fail "config UI: setup install failed"
}

Write-Host "=== 12/15: bootstrap.ps1 -- install without cloning ==="
$proj = Join-Path $Scratch "bootstrap"
New-Item -ItemType Directory -Force -Path $proj | Out-Null
# The bundle as it is right now, not as it was committed: a working-tree zip
# is what the remote archive will be after the next push.
$stage = Join-Path $Scratch "stage\orchestrate-agents"
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Get-ChildItem -Path $RepoRoot -Force |
    Where-Object { $_.Name -notin @(".git", ".smoke-test") } |
    ForEach-Object { Copy-Item $_.FullName -Destination $stage -Recurse -Force }
$zip = Join-Path $Scratch "bundle.zip"
Compress-Archive -Path $stage -DestinationPath $zip -Force
# Own TEMP, so "did the bootstrap clean up after itself" is answerable.
$bootTmp = Join-Path $Scratch "boot-tmp"
New-Item -ItemType Directory -Force -Path $bootTmp | Out-Null
$oldTemp = $env:TEMP
$env:ORCH_ARCHIVE_URL = $zip
$env:ORCH_NONINTERACTIVE = "1"
$env:ORCH_PLATFORM = "claude"
$env:ORCH_SCOPE = "project"
$env:ORCH_PROJECT_DIR = $proj
$env:TEMP = $bootTmp
$bootOut = & powershell -NoProfile -ExecutionPolicy Bypass `
    -File (Join-Path $RepoRoot "bootstrap.ps1") 2>&1
$bootCode = $LASTEXITCODE
$pipedProj = Join-Path $Scratch "bootstrap-piped"
New-Item -ItemType Directory -Force -Path $pipedProj | Out-Null
$env:ORCH_PROJECT_DIR = $pipedProj
$bootScript = Join-Path $RepoRoot "bootstrap.ps1"
$pipedOut = & powershell -NoProfile -ExecutionPolicy Restricted `
    -Command "Get-Content -Raw '$bootScript' | iex; 'session open, ' + `$ErrorActionPreference + ', ' + (Get-ExecutionPolicy)" 2>&1
$env:TEMP = $oldTemp
Remove-Item Env:\ORCH_ARCHIVE_URL -ErrorAction SilentlyContinue
if ($bootCode -eq 0) {
    Test-Pass "bootstrap: bootstrap.ps1 exited 0"
    if (Test-Path (Join-Path (Join-Path (Join-Path $proj ".claude") "agents") "task-orchestrator.md")) {
        Test-Pass "bootstrap: installed from the archive, no clone"
    } else {
        Test-Fail "bootstrap: nothing installed: $($bootOut | Select-Object -Last 3)"
    }
    Test-Verify (Join-Path $proj ".claude") "bootstrap"
    $left = Get-ChildItem -Path $bootTmp -Force -ErrorAction SilentlyContinue
    if (-not $left) {
        Test-Pass "bootstrap: temp directory removed"
    } else {
        Test-Fail "bootstrap: left $($left[0].Name) behind in TEMP"
    }
} else {
    Test-Fail "bootstrap: bootstrap.ps1 failed: $($bootOut | Select-Object -Last 3)"
}
if (-not (Test-Path (Join-Path $pipedProj ".claude\agents\task-orchestrator.md"))) {
    Test-Fail "bootstrap piped to iex: nothing installed: $($pipedOut | Select-Object -Last 3)"
} elseif (($pipedOut | Select-Object -Last 1) -ne "session open, Continue, Restricted") {
    Test-Fail "bootstrap piped to iex: the session ended or its preferences changed"
} else {
    Test-Pass "bootstrap piped to iex: installed, session left open and unchanged"
}

Write-Host "=== 13/15: upgrade -- edited knowledge survives a reinstall ==="
$proj = Join-Path $Scratch "upgrade"
$spec = Join-Path $proj ".claude\orchestrator-spec"
$domain = Join-Path $spec "knowledge\memory\domain.md"
$security = Join-Path $spec "knowledge\rules\security.md"
$myRule = Join-Path $spec "knowledge\rules\my-rule.md"
$oldNote = Join-Path $spec "knowledge\memory\old-note.md"
$glossary = Join-Path $spec "knowledge\memory\glossary.md"
$hashFile = Join-Path $spec "knowledge-hashes.txt"
$installOut = Join-Path $env:TEMP "orch_smoke_install_out.txt"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$shippedSecurity = [System.IO.File]::ReadAllText(
    (Join-Path $RepoRoot "templates\orchestrator-spec\knowledge\rules\security.md"), $utf8)
function Test-Upgrade {
    param([string]$Label)
    $env:ORCH_OVERWRITE = "y"
    $rc = Invoke-Install "claude" $proj
    Remove-Item Env:\ORCH_OVERWRITE -ErrorAction SilentlyContinue
    if ($rc -ne 0) { Test-Fail "$Label`: reinstall failed"; return }
    $report = Get-Content -Raw $installOut
    if (([System.IO.File]::ReadAllText($domain, $utf8) -match "MY-DOMAIN-FACT") -and ($report -match "domain\.md")) {
        Test-Pass "$Label`: edited document kept and reported"
    } else {
        Test-Fail "$Label`: edited document lost or not reported"
    }
    if (([System.IO.File]::ReadAllText($security, $utf8) -ceq $shippedSecurity) -and ($report -notmatch "security\.md")) {
        Test-Pass "$Label`: unedited document upgraded"
    } else {
        Test-Fail "$Label`: unedited document not upgraded"
    }
    if ((Get-Content -Raw (Join-Path $spec "knowledge\index.json")) -match '"id": "my-rule"') {
        Test-Pass "$Label`: added document still indexed"
    } else {
        Test-Fail "$Label`: added document dropped from the index"
    }
    if (Test-Path $oldNote) {
        Test-Fail "$Label`: a document the release dropped is still installed"
    } else {
        Test-Pass "$Label`: a document the release dropped is gone"
    }
    if ((Test-Path $glossary) -and
        ([System.IO.File]::ReadAllText($glossary, $utf8) -match "MY-GLOSSARY") -and ($report -match "glossary\.md")) {
        Test-Pass "$Label`: an edited document the release dropped is kept and reported"
    } else {
        Test-Fail "$Label`: an edited document the release dropped is lost or not reported"
    }
    Test-Verify (Join-Path $proj ".claude") $Label
}
if ((Invoke-Install "claude" $proj) -eq 0) {
    $memory = [System.IO.File]::ReadAllText($domain, $utf8)
    [System.IO.File]::WriteAllText($oldNote, ($memory -replace '(?m)^id: domain', 'id: old-note'), $utf8)
    $glossaryText = ($memory -replace '(?m)^id: domain', 'id: glossary') -replace '(?m)^title: [^\r\n]*', 'title: Glossary'
    [System.IO.File]::WriteAllText($glossary, $glossaryText + "MY-GLOSSARY`n", $utf8)
    [System.IO.File]::AppendAllText($domain, "MY-DOMAIN-FACT`n", $utf8)
    $rule = [System.IO.File]::ReadAllText((Join-Path $spec "knowledge\rules\git.md"), $utf8)
    $rule = ($rule -replace '(?m)^id: git', 'id: my-rule') -replace '(?m)^title: [^\r\n]*', 'title: My own rule'
    [System.IO.File]::WriteAllText($myRule, $rule, $utf8)
    [System.IO.File]::AppendAllText($security, "text from an older release`n", $utf8)
    $oldHash = (Get-FileHash -LiteralPath $security -Algorithm SHA256).Hash.ToLowerInvariant()
    $hashes = [System.IO.File]::ReadAllText($hashFile) -replace '(?m)^[0-9a-f]+(  knowledge/rules/security\.md)$', "$oldHash`$1"
    $noteHash = (Get-FileHash -LiteralPath $oldNote -Algorithm SHA256).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText($hashFile, $hashes + "$noteHash  knowledge/memory/old-note.md`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $spec "json.py"), "raise SystemExit(1)`n", $utf8)
    Test-Upgrade "upgrade"
    Remove-Item -LiteralPath $hashFile
    $garbled = [System.Text.Encoding]::GetEncoding(1252).GetString($utf8.GetBytes($shippedSecurity))
    [System.IO.File]::WriteAllText($security, $garbled, $utf8)
    Test-Upgrade "upgrade without recorded hashes"
} else {
    Test-Fail "upgrade: setup install failed"
}

Write-Host "=== 14/15: upgrade -- changed settings reach the new agent files ==="
$proj = Join-Path $Scratch "upgrade-settings"
$cfg = Join-Path $proj ".codex\config.toml"
$roots = @((Join-Path $proj ".claude"), (Join-Path $proj ".codex"))
$settingsTest = Join-Path $RepoRoot "tests\upgrade-settings-test.py"
$py = Get-Python
$rc = Invoke-Install "both" $proj $cfg
if ($rc -eq 0) {
    & $py $settingsTest change $roots[0] $roots[1] | Out-Host
    $rc = $LASTEXITCODE
}
if ($rc -eq 0) {
    $env:ORCH_OVERWRITE = "y"
    $rc = Invoke-Install "both" $proj $cfg
    Remove-Item Env:\ORCH_OVERWRITE -ErrorAction SilentlyContinue
}
if ($rc -eq 0) {
    $out = & $py $settingsTest check $roots[0] $roots[1]
    if ($LASTEXITCODE -eq 0) {
        Test-Pass "upgrade settings: models, effort, test writes and a pinned Codex model kept"
    } else {
        Test-Fail "upgrade settings: $out"
    }
    Test-Verify $roots[0] "upgrade settings/claude"
    Test-Verify $roots[1] "upgrade settings/codex"
} else {
    Test-Fail "upgrade settings: install, change or reinstall failed"
}

Write-Host "=== 15/15: first install -- your own files of the same names ==="
$proj = Join-Path $Scratch "own-files"
$ownAgent = Join-Path $proj ".claude\agents\test-validator.md"
$ownSkill = Join-Path $proj ".claude\skills\orchestrate\SKILL.md"
foreach ($file in @($ownAgent, $ownSkill)) {
    New-Item -ItemType Directory -Force -Path (Split-Path $file) | Out-Null
    [System.IO.File]::WriteAllText($file, "mine")
}
$ownConfig = Join-Path $proj ".claude\orchestration.json"
$prepared = (Get-Content -Raw (Join-Path $RepoRoot "templates\orchestrator-spec\orchestration.template.json")) -replace '\{\{[A-Z_]*\}\}', 'true'
[System.IO.File]::WriteAllText($ownConfig, $prepared)
$rc = Invoke-Install "claude" $proj
$report = Get-Content -Raw (Join-Path $env:TEMP "orch_smoke_install_out.txt")
if (($rc -eq 1) -and
    ([System.IO.File]::ReadAllText($ownAgent) -ceq "mine") -and
    ([System.IO.File]::ReadAllText($ownSkill) -ceq "mine") -and
    ([System.IO.File]::ReadAllText($ownConfig) -ceq $prepared) -and
    -not (Test-Path (Join-Path $proj ".claude\orchestrator-spec")) -and
    ($report -match "test-validator\.md") -and ($report -match "skills\\orchestrate") -and
    ($report -match "orchestration\.json")) {
    Test-Pass "own files: listed, unchanged, nothing installed"
} else {
    Test-Fail "own files: exit $rc, or overwritten without a yes"
}
$env:ORCH_OVERWRITE = "y"
$rc = Invoke-Install "claude" $proj
Remove-Item Env:\ORCH_OVERWRITE -ErrorAction SilentlyContinue
if ($rc -eq 0) {
    Test-Verify (Join-Path $proj ".claude") "own files replaced after a yes"
    if (([System.IO.File]::ReadAllText($ownConfig) -match '"allowTestWrites": true') -or
        ([System.IO.File]::ReadAllText($ownAgent) -match '(?m)^tools:.*Edit')) {
        Test-Fail "own files: settings this bundle did not write were used"
    } else {
        Test-Pass "own files: settings this bundle did not write are replaced, not used"
    }
} else {
    Test-Fail "own files: install after a yes failed"
}

Remove-Item -Recurse -Force $Scratch -ErrorAction SilentlyContinue
Remove-Item Env:\ORCH_NONINTERACTIVE, Env:\ORCH_PLATFORM, Env:\ORCH_SCOPE, Env:\ORCH_PROJECT_DIR, Env:\ORCH_CODEX_CONFIG_PATH_OVERRIDE, Env:\ORCH_ALLOW_TEST_WRITES -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "================================================"
if ($script:Failures -eq 0) {
    Write-Host "ALL CHECKS PASSED"
    exit 0
} else {
    Write-Host "$($script:Failures) CHECK(S) FAILED"
    exit 1
}
