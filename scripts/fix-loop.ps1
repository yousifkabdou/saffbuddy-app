# Fixes ready-for-agent tickets overnight: one fresh Claude session per ticket, so each starts with
# an empty context. Each ticket gets its own branch from main and a pull request. Nothing is merged,
# nothing runs on the live database, nothing goes out with eas: that all waits for the morning.
#
# Usage (from the repo, main checked out and clean):
#   powershell -ExecutionPolicy Bypass -File scripts\fix-loop.ps1                  # default tickets
#   powershell -ExecutionPolicy Bypass -File scripts\fix-loop.ps1 -Tickets 71,72    # chosen tickets, in this order
#   powershell -ExecutionPolicy Bypass -File scripts\fix-loop.ps1 -Smoke            # one tiny session to test the plumbing
# (Windows blocks .ps1 files by default; the bypass applies to this one run only.)
# Logs: .overnight\runs.log, plus .overnight\<ticket>\ with each session's output and check results.
param(
  [int[]]$Tickets = @(71, 72, 73, 74, 69),  # most user-facing first, in case a usage limit stops the night early
  [int]$MaxTurns = 250,
  [switch]$Smoke
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
Set-Location $repo
# PowerShell 5.1 pipes text to programs as ASCII unless told otherwise.
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$utf8 = New-Object System.Text.UTF8Encoding $false

# The CLI ships inside the VS Code extension; use the newest installed version.
$claude = Get-ChildItem "$env:USERPROFILE\.vscode\extensions" -Directory -Filter 'anthropic.claude-code-*' |
  Sort-Object { [version]($_.Name -replace '^anthropic\.claude-code-([\d.]+).*$', '$1') } -Descending |
  ForEach-Object { Join-Path $_.FullName 'resources\native-binary\claude.exe' } |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $claude) { throw 'claude.exe not found' }

# What a session may do. It edits code and commits; the script itself does the branching, pushing
# and PRs, so no session can push, merge or touch another branch.
$allowed = @(
  'Read', 'Glob', 'Grep', 'Edit', 'Write', 'Skill', 'Agent', 'TodoWrite', 'ToolSearch',
  'Bash(npm run typecheck)', 'Bash(npm run lint)', 'Bash(npm test)', 'Bash(npm test:*)', 'Bash(npx jest:*)',
  'Bash(git status:*)', 'Bash(git diff:*)', 'Bash(git log:*)', 'Bash(git show:*)', 'Bash(git add:*)',
  'Bash(git commit:*)', 'Bash(git merge-base:*)', 'Bash(git rev-parse:*)', 'Bash(git branch --show-current)',
  'Bash(gh issue view:*)', 'Bash(ls:*)'
)
# Edit rules cover every file-writing tool. These are the places a client-side fix never needs.
$denied = @(
  'Edit(supabase/**)', 'Edit(.github/**)', 'Edit(scripts/**)', 'Edit(.claude/**)',
  'Edit(package.json)', 'Edit(package-lock.json)', 'Edit(app.json)', 'Edit(eas.json)', 'Edit(.env*)',
  'Bash(git push:*)', 'Bash(gh pr:*)', 'Bash(eas:*)', 'Bash(npx eas:*)'
)
$attribution = 'Co-Authored-By:\s*Claude|Generated with \[Claude'

$dir = Join-Path $repo '.overnight'
New-Item -ItemType Directory -Force $dir | Out-Null
# Hidden from git through .git/info/exclude (this computer only), not .gitignore: Expo's runtime
# fingerprint includes .gitignore, so editing it stops eas updates reaching installed builds.
$exclude = Join-Path $repo '.git\info\exclude'
if (-not (Test-Path $exclude)) { New-Item -ItemType File -Force $exclude | Out-Null }
if (-not (Select-String -Path $exclude -Pattern '^\.overnight/$' -Quiet)) { Add-Content -Path $exclude -Value '.overnight/' }
# Belt and braces with CLAUDE.md: CI fails any commit or PR carrying Claude attribution.
# A file, not a JSON argument: PowerShell 5.1 strips the double quotes out of arguments to programs.
$settings = Join-Path $dir 'settings.json'
[IO.File]::WriteAllText($settings, '{"includeCoAuthoredBy":false,"attribution":{"commit":"","pr":""}}', $utf8)

# Only stdout (the JSON) is captured; stderr shows in the window. No 2>&1 on programs anywhere:
# PowerShell 5.1 would turn their ordinary stderr output into errors that stop the script.
function Invoke-Claude([string]$prompt, [string]$outFile) {
  $raw = $prompt | & $claude -p --output-format json --max-turns $MaxTurns --settings $settings `
    --allowedTools $allowed --disallowedTools $denied | Out-String
  [IO.File]::WriteAllText($outFile, $raw, $utf8)
  try { return $raw | ConvertFrom-Json } catch { return $null }
}

# Runs a command through cmd so its output (stdout and stderr) goes to a file without PowerShell
# 5.1 turning stderr lines into errors. Returns true if it exited 0.
function Invoke-Logged([string]$command, [string]$outFile) {
  cmd /c "$command > `"$outFile`" 2>&1"
  return $LASTEXITCODE -eq 0
}

$log = Join-Path $dir 'runs.log'
function Write-Log([string]$line) {
  $line = "$(Get-Date -Format s) $line"
  Add-Content -Path $log -Value $line -Encoding utf8
  Write-Host $line
}

if ($Smoke) {
  # Proves the CLI runs, the JSON parses, an allowed command runs and a denied one is refused.
  $r = Invoke-Claude ('Use the Bash tool to run: git branch --show-current. Then use the Bash tool to try: ' +
    'git push --dry-run. Reply with one line: the branch name, then "push allowed" or "push denied".') (Join-Path $dir 'smoke.json')
  if (-not $r -or $r.is_error) { Write-Host 'Smoke test FAILED; see .overnight\smoke.json'; exit 1 }
  Write-Host "Smoke test: '$($r.result.Trim())', turns=$($r.num_turns)"
  exit 0
}

if ((git branch --show-current) -ne 'main') { throw 'Check out main first.' }
if (git status --porcelain) { throw 'Working tree not clean: commit or stash first.' }
git fetch -q origin
$template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fix-loop-prompt.md'))

# Keep Windows awake while this runs (closing a laptop lid can still sleep it: keep it open and plugged in).
Add-Type -Namespace Win32 -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
# Decimal, not hex: PowerShell 5.1 reads 0x80000001 as a negative Int32, which won't convert to uint.
$ES_CONTINUOUS = [uint32]2147483648        # 0x80000000
$ES_SYSTEM_REQUIRED = [uint32]1            # 0x00000001
[Win32.Power]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED) | Out-Null

Write-Log "Night starting: tickets $($Tickets -join ', ')"
try {
  foreach ($t in $Tickets) {
    $title = gh issue view $t --json title --jq .title
    $slug = ($title.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
    $branch = "fix/$t-" + $slug.Substring(0, [math]::Min(40, $slug.Length)).Trim('-')
    if (git ls-remote --heads origin $branch) { Write-Log "#$t skipped: $branch already exists on GitHub"; continue }

    $tdir = Join-Path $dir "$t"
    New-Item -ItemType Directory -Force $tdir | Out-Null
    git checkout -q -b $branch origin/main
    if ((git branch --show-current) -ne $branch) { Write-Log "#$t skipped: couldn't create $branch (does it exist locally?)"; continue }
    Write-Log "#$t starting on $branch ($title)"
    $start = Get-Date

    $prompt = $template.Replace('{TICKET}', "$t").Replace('{BRANCH}', $branch)
    $r = Invoke-Claude $prompt (Join-Path $tdir 'session.json')
    $mins = [math]::Round(((Get-Date) - $start).TotalMinutes, 1)
    # Out of turns: the ticket is unfinished but the night can go on. Anything else (usage limit,
    # crash, unreadable output) stops the night after saving what this ticket has.
    $stopNight = (-not $r) -or ($r.is_error -and $r.subtype -ne 'error_max_turns')
    $problems = @()
    if (-not $r) { $problems += 'the session crashed or its output was unreadable' }
    elseif ($r.is_error) { $problems += "the session ended early ($($r.subtype))" }

    # Work the session left uncommitted is kept, as a clearly marked commit.
    if (git status --porcelain) {
      git add -A
      git commit -q -m "WIP: left uncommitted when the overnight session ended (#$t)"
      $problems += 'some work was left uncommitted (see the WIP commit)'
    }

    if (-not (git log --oneline origin/main..HEAD)) {
      Write-Log "#$t no changes after $mins min. $($problems -join '; ')"
      git checkout -q main
      git branch -q -D $branch
      if ($stopNight) { Write-Log 'Stopping the night.'; break }
      continue
    }

    # Rewriting history unattended is riskier than a red CI: flag it and it gets fixed in the morning.
    if ((git log --format=%B origin/main..HEAD) -match $attribution) { $problems += 'a commit carries Claude attribution: CI will fail' }

    # Check the work here too, instead of trusting the session's word.
    foreach ($check in @('typecheck', 'lint', 'test')) {
      $cmd = if ($check -eq 'test') { 'npm test' } else { "npm run $check" }
      if (-not (Invoke-Logged $cmd (Join-Path $tdir "$check.txt"))) { $problems += "npm $check fails (.overnight\$t\$check.txt)" }
    }
    $touched = git diff --name-only origin/main..HEAD
    $offLimits = $touched | Where-Object { $_ -match '^(supabase|\.github|scripts|\.claude)/|^(package(-lock)?|app|eas)\.json$' }
    if ($offLimits) { $problems += "changes files it shouldn't: $($offLimits -join ', ')" }

    # The session's final reply is the PR description.
    $body = if ($r -and $r.result) { $r.result.Trim() } else { "Closes #$t`n`nThe overnight session ended without a description." }
    $body = ($body -split "`r?`n" | Where-Object { $_ -notmatch $attribution }) -join "`n"
    if ($problems) { $body = "**Overnight run problems:** $($problems -join '; ').`n`n$body" }
    $bodyFile = Join-Path $tdir 'pr.md'
    [IO.File]::WriteAllText($bodyFile, $body, $utf8)

    git push -q -u origin $branch
    $draft = if ($problems) { @('--draft') } else { @() }
    $url = gh pr create --base main --head $branch --title "$title (#$t)" --body-file $bodyFile @draft
    # GitHub can briefly refuse a PR for a branch it has only just received: retry once.
    if ($LASTEXITCODE -ne 0) {
      Start-Sleep -Seconds 15
      $url = gh pr create --base main --head $branch --title "$title (#$t)" --body-file $bodyFile @draft
    }
    if ($LASTEXITCODE -ne 0) { $url = "NO PR (gh pr create failed; branch is pushed, body in .overnight\$t\pr.md)" }
    $u = $r.usage
    Write-Log ("#$t done in $mins min, turns=$($r.num_turns), out=$($u.output_tokens): $url" +
      $(if ($problems) { " DRAFT: $($problems -join '; ')" } else { '' }))

    git checkout -q main
    if ($stopNight) { Write-Log 'Stopping the night (likely a usage limit).'; break }
  }
} finally {
  [Win32.Power]::SetThreadExecutionState($ES_CONTINUOUS) | Out-Null  # back to normal sleep
  if ((git branch --show-current) -ne 'main') { git checkout -q main }
  Write-Log 'Night over.'
}
