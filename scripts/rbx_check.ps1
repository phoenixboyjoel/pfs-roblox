<#
.SYNOPSIS
  rbx_check.ps1 - the pre-commit / pre-publish gate for pfs-roblox (PowerShell 5.1+ / 7).
  Twin of scripts/rbx_check.sh. Same steps, same flags, same PASS/FAIL lines.

.DESCRIPTION
  Order: tools -> stylua -> selene -> sourcemap + luau-lsp -> lune tests -> rojo build ->
  safety gates -> mesh gate -> agent copies -> summary. Any FAIL makes the exit code non-zero.

.EXAMPLE
  .\scripts\rbx_check.ps1
  .\scripts\rbx_check.ps1 -Fast
  .\scripts\rbx_check.ps1 -Game steal-eggs
  .\scripts\rbx_check.ps1 -IncludeTemplates
  .\scripts\rbx_check.ps1 -Fix

  Tools come from rokit (shims on PATH inside the repo). Python 3.11+ must be on PATH.
#>
[CmdletBinding()]
param(
    [switch]$Fast,
    [string]$Game = "",
    [switch]$IncludeTemplates,
    [switch]$Fix
)

$ErrorActionPreference = "Continue"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $Root

$script:Steps = New-Object System.Collections.ArrayList
$script:Fails = 0
$StartAll = Get-Date

function Record([string]$Name, [string]$Status, [string]$Note) {
    [void]$script:Steps.Add([pscustomobject]@{ Status = $Status; Step = $Name; Note = $Note })
    if ($Status -eq "FAIL") { $script:Fails++ }
    Write-Host ("{0,-5} {1,-28} {2}" -f $Status, $Name, $Note)
}

function Have([string]$Cmd) { return [bool](Get-Command $Cmd -ErrorAction SilentlyContinue) }

function Invoke-Tool {
    # Runs an external tool, returns @{ Code = exit code; Out = combined output (string) }.
    param([string]$Exe, [string[]]$ToolArgs, [string]$WorkDir = $Root)
    $prev = Get-Location
    try {
        Set-Location $WorkDir
        $out = & $Exe @ToolArgs 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally {
        Set-Location $prev
    }
    return @{ Code = $code; Out = ($out -join "`n") }
}

# Python launcher: prefer "python", then "py -3"
$Py = $null; $PyArgs = @()
if (Have "python") { $Py = "python" }
elseif (Have "python3") { $Py = "python3" }
elseif (Have "py") { $Py = "py"; $PyArgs = @("-3") }

# Games to analyze/build
$Games = @()
if (Test-Path "games") {
    Get-ChildItem "games" -Directory | Sort-Object Name | ForEach-Object {
        $slug = $_.Name
        if (-not (Test-Path (Join-Path $_.FullName "default.project.json"))) { return }
        if ($slug.StartsWith("_") -and -not $IncludeTemplates) { return }
        if ($Game -and $slug -ne $Game -and -not ($IncludeTemplates -and $slug.StartsWith("_"))) { return }
        $Games += $slug
    }
}

Write-Host "== pfs-roblox rbx_check  (root: $Root)"
Write-Host ("   games: {0}   fast={1} fix={2} templates={3}" -f ($(if ($Games) { $Games -join " " } else { "<none>" })), [int]$Fast.IsPresent, [int]$Fix.IsPresent, [int]$IncludeTemplates.IsPresent)
Write-Host ""

# ---------------------------------------------------------------------------- a. tools
$ToolsOk = $true
foreach ($t in @("rojo", "luau-lsp", "selene", "stylua", "lune")) {
    if (Have $t) {
        $v = (& $t --version 2>&1 | Select-Object -First 1)
        Write-Host ("      {0,-9} {1}" -f $t, $v)
    } else {
        Write-Host ("      {0,-9} MISSING (run: rokit install)" -f $t)
        $ToolsOk = $false
    }
}
if ($Py) {
    $v = (& $Py @PyArgs --version 2>&1 | Select-Object -First 1)
    Write-Host ("      {0,-9} {1}" -f "python", $v)
} else {
    Write-Host "      python    MISSING (safety + mesh gates need Python 3.11+)"
    $ToolsOk = $false
}
if ($ToolsOk) { Record "tools" "PASS" "all present" } else { Record "tools" "FAIL" "missing tools" }

# ---------------------------------------------------------------------------- b. stylua
$StyluaTargets = @("packages", "games", "scripts") | Where-Object { Test-Path $_ }
$StyluaGlobs = @("--glob", "**/*.luau", "--glob", "!**/vendor/**")
if (Test-Path ".styluaignore") {
    Get-Content ".styluaignore" | ForEach-Object {
        $line = ($_ -split "#")[0].Trim()
        if ($line) { $StyluaGlobs += @("--glob", "!$line") }
    }
}
if ((Have "stylua") -and $StyluaTargets.Count -gt 0) {
    if ($Fix) {
        $r = Invoke-Tool "stylua" ($StyluaGlobs + $StyluaTargets)
        if ($r.Code -eq 0) { Record "stylua (write)" "PASS" "formatted" } else { Write-Host $r.Out; Record "stylua (write)" "FAIL" "stylua error" }
    } else {
        $r = Invoke-Tool "stylua" (@("--check", "--output-format", "Summary") + $StyluaGlobs + $StyluaTargets)
        if ($r.Code -eq 0) { Record "stylua --check" "PASS" "clean" }
        else { ($r.Out -split "`n" | Select-Object -First 40) | ForEach-Object { Write-Host $_ }; Record "stylua --check" "FAIL" "unformatted files (run -Fix)" }
    }
} else { Record "stylua --check" "SKIP" "stylua or targets missing" }

# ---------------------------------------------------------------------------- c. selene
function Invoke-Selene([string]$Label, [string]$Dir, [string[]]$Targets) {
    $existing = @($Targets | Where-Object { Test-Path (Join-Path $Dir $_) })
    if ($existing.Count -eq 0) { Record $Label "SKIP" "nothing to lint yet"; return }
    $r = Invoke-Tool "selene" (@("--display-style=Quiet", "--no-summary") + $existing) $Dir
    $lines = @($r.Out -split "`n" | Where-Object { $_ -match ":\d+:\d+: (error|warning)" -and $_ -notmatch "/vendor/|\\vendor\\" })
    if ($lines.Count -eq 0) { Record $Label "PASS" "0 lints (vendor warnings ignored)" }
    else { $lines | Select-Object -First 60 | ForEach-Object { Write-Host $_ }; Record $Label "FAIL" ("{0} lints" -f $lines.Count) }
}
if (Have "selene") {
    $robloxTargets = @("packages/core/src", "packages/ui/src") + ($Games | ForEach-Object { "games/$_/src" })
    Invoke-Selene "selene (roblox std)" $Root $robloxTargets
    Invoke-Selene "selene scripts (lune)" (Join-Path $Root "scripts") @(".")
    Invoke-Selene "selene core tests (lune)" (Join-Path $Root "packages/core/tests") @(".")
} else { Record "selene" "SKIP" "selene missing" }

# ---------------------------------------------------------------------------- d. luau-lsp
$Defs = ".luau/globalTypes.d.luau"
function Get-LspOutput([string]$Out) {
    return ($Out -split "`n" | Where-Object { $_ -notmatch "^\[INFO\]" -and $_ -notmatch "^\[WARN\] client does not allow" }) -join "`n"
}
if ((Have "rojo") -and (Have "luau-lsp") -and (Test-Path $Defs)) {
    $sm = Invoke-Tool "rojo" @("sourcemap", "--absolute", "packages/core/default.project.json", "-o", "sourcemap.json")
    if ($sm.Code -eq 0) {
        $coreTargets = @()
        foreach ($p in @("packages/core/src", "packages/ui/src")) {
            if ((Test-Path $p) -and (Get-ChildItem $p -Recurse -Filter "*.luau" | Where-Object { $_.FullName -notmatch "[\\/]vendor[\\/]" } | Select-Object -First 1)) { $coreTargets += $p }
        }
        if ($coreTargets.Count -gt 0) {
            $r = Invoke-Tool "luau-lsp" (@("analyze", "--definitions=$Defs", "--sourcemap=sourcemap.json", "--base-luaurc=.luaurc", "--ignore", "**/vendor/**") + $coreTargets)
            if ($r.Code -eq 0) { Record "luau-lsp core+ui" "PASS" "typecheck clean" }
            else { (Get-LspOutput $r.Out) -split "`n" | Select-Object -First 60 | ForEach-Object { Write-Host $_ }; Record "luau-lsp core+ui" "FAIL" "diagnostics" }
        } else { Record "luau-lsp core+ui" "SKIP" "no non-vendor .luau yet" }
    } else { Write-Host $sm.Out; Record "luau-lsp core+ui" "FAIL" "rojo sourcemap failed for packages/core/default.project.json" }

    foreach ($g in $Games) {
        $gd = Join-Path $Root "games/$g"
        $hasLuau = (Test-Path (Join-Path $gd "src")) -and (Get-ChildItem (Join-Path $gd "src") -Recurse -Filter "*.luau" | Select-Object -First 1)
        if (-not $hasLuau) { Record "luau-lsp $g" "SKIP" "no .luau under games/$g/src"; continue }
        $sm = Invoke-Tool "rojo" @("sourcemap", "--absolute", "default.project.json", "-o", "sourcemap.json") $gd
        if ($sm.Code -ne 0) { Write-Host $sm.Out; Record "luau-lsp $g" "FAIL" "rojo sourcemap failed"; continue }
        $r = Invoke-Tool "luau-lsp" @("analyze", "--definitions=../../$Defs", "--sourcemap=sourcemap.json", "--base-luaurc=../../.luaurc", "--ignore", "**/vendor/**", "src") $gd
        if ($r.Code -eq 0) { Record "luau-lsp $g" "PASS" "typecheck clean" }
        else { (Get-LspOutput $r.Out) -split "`n" | Select-Object -First 60 | ForEach-Object { Write-Host $_ }; Record "luau-lsp $g" "FAIL" "diagnostics" }
    }
} else { Record "luau-lsp" "SKIP" "rojo/luau-lsp/$Defs missing" }

# ---------------------------------------------------------------------------- e. lune tests
if ((Have "lune") -and (Test-Path "scripts/test.luau")) {
    $r = Invoke-Tool "lune" @("run", "scripts/test")
    ($r.Out -split "`n" | Select-Object -Last 20) | ForEach-Object { Write-Host $_ }
    $line = ($r.Out -split "`n" | Where-Object { $_ -match "^tests:" } | Select-Object -First 1)
    if ($r.Code -eq 0) { Record "lune tests" "PASS" "$line" } else { Record "lune tests" "FAIL" "$line" }
} else { Record "lune tests" "SKIP" "lune or scripts/test.luau missing" }

# ---------------------------------------------------------------------------- f. rojo build
if ($Fast) { Record "rojo build" "SKIP" "--fast" }
elseif (Have "rojo") {
    New-Item -ItemType Directory -Force -Path "build" | Out-Null
    if ($Games.Count -eq 0) { Record "rojo build" "SKIP" "no games with default.project.json" }
    foreach ($g in $Games) {
        $outFile = "build/$g.rbxl"
        $r = Invoke-Tool "rojo" @("build", "games/$g/default.project.json", "-o", $outFile)
        if ($r.Code -eq 0 -and (Test-Path $outFile) -and (Get-Item $outFile).Length -gt 0) {
            Record "rojo build $g" "PASS" ("{0} ({1} bytes)" -f $outFile, (Get-Item $outFile).Length)
        } else { ($r.Out -split "`n" | Select-Object -First 20) | ForEach-Object { Write-Host $_ }; Record "rojo build $g" "FAIL" "see output" }
    }
} else { Record "rojo build" "SKIP" "rojo missing" }

# ---------------------------------------------------------------------------- g. safety gates
if ($Py) {
    $sgArgs = @("-I", "scripts/checks/safety_gate.py")
    if ($IncludeTemplates) { $sgArgs += "--include-templates" }
    if ($Game) { $sgArgs += @("--game", $Game) }
    $r = Invoke-Tool $Py ($PyArgs + $sgArgs)
    ($r.Out -split "`n" | Where-Object { $_ -notmatch "^safety_gate:" } | Select-Object -First 80) | ForEach-Object { Write-Host $_ }
    $summary = ($r.Out -split "`n" | Where-Object { $_ -match "^safety_gate:" } | Select-Object -First 1) -replace "^safety_gate: ", ""
    if ($r.Code -eq 0) { Record "safety gates" "PASS" "$summary" } else { Record "safety gates" "FAIL" "$summary" }
} else { Record "safety gates" "SKIP" "python missing" }

# ---------------------------------------------------------------------------- h. mesh gate
if ($Py) {
    if (Test-Path "assets") {
        $r = Invoke-Tool $Py ($PyArgs + @("-I", "scripts/checks/mesh_gate.py", "assets"))
        ($r.Out -split "`n" | Where-Object { $_ -notmatch "^mesh_gate:" } | Select-Object -First 40) | ForEach-Object { Write-Host $_ }
        $summary = ($r.Out -split "`n" | Where-Object { $_ -match "^mesh_gate:" } | Select-Object -First 1) -replace "^mesh_gate: ", ""
        if ($r.Code -eq 0) { Record "mesh gate" "PASS" "$summary" } else { Record "mesh gate" "FAIL" "$summary" }
    } else { Record "mesh gate" "SKIP" "no assets/ directory" }
} else { Record "mesh gate" "SKIP" "python missing" }

# ---------------------------------------------------------------------------- i. agent copies
# AGENTS.md, .agents/skills and .codex/agents must match their Claude originals.
if ($Py) {
    $r = Invoke-Tool $Py ($PyArgs + @("-I", "scripts/checks/agent_mirror.py"))
    ($r.Out -split "`n" | Where-Object { $_ -notmatch "^agent_mirror:" } | Select-Object -First 60) | ForEach-Object { Write-Host $_ }
    $summary = ($r.Out -split "`n" | Where-Object { $_ -match "^agent_mirror:" } | Select-Object -First 1) -replace "^agent_mirror: ", ""
    if ($r.Code -eq 0) { Record "agent copies" "PASS" "$summary" } else { Record "agent copies" "FAIL" "$summary" }
} else { Record "agent copies" "SKIP" "python missing" }

# ---------------------------------------------------------------------------- j. summary
Write-Host ""
Write-Host ("== summary ({0}s)" -f [int]((Get-Date) - $StartAll).TotalSeconds)
Write-Host ("   {0,-6} {1,-28} {2}" -f "STATUS", "STEP", "NOTE")
foreach ($s in $script:Steps) { Write-Host ("   {0,-6} {1,-28} {2}" -f $s.Status, $s.Step, $s.Note) }
Write-Host ""
if ($script:Fails -eq 0) { Write-Host "RESULT: PASS"; exit 0 }
else { Write-Host ("RESULT: FAIL ({0} step(s))" -f $script:Fails); exit 1 }
