# Overnight read-only audit: one fresh Claude session per area of the code (fresh, so each starts
# with an empty context), then a second fresh session that tries to disprove what the first found.
# Nothing is changed: no edits, commits, pushes, PRs or issues, and nothing runs on the live database.
#
# Usage (from the repo, main checked out):
#   powershell -ExecutionPolicy Bypass -File scripts\audit-loop.ps1                 # stops at 06:00
#   powershell -ExecutionPolicy Bypass -File scripts\audit-loop.ps1 -Until 07:30
#   powershell -ExecutionPolicy Bypass -File scripts\audit-loop.ps1 -Smoke          # tests the read-only rules
# (Windows blocks .ps1 files by default; the bypass applies to this one run only.)
# Areas and lenses: scripts\audit-areas.md. Output: .overnight\audit\<start time>\report.md
param(
  [string]$Until = '06:00',
  [int]$SessionMinutes = 75,  # a session running longer than this is stuck, not thorough: it's stopped
  [int]$MaxTurns = 200,
  [int]$MinStartMinutes = 15,  # no new session this close to the stop time: it would only be cut off
  [switch]$Smoke,
  [string]$ClaudeExe = ''      # for testing the script against a fake CLI
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
Set-Location $repo
$site = Join-Path (Split-Path $repo -Parent) 'saffbuddy-site'
if (-not (Test-Path (Join-Path $site 'public'))) { throw "Website repo not found at $site" }
$utf8 = New-Object System.Text.UTF8Encoding $false

# The CLI ships inside the VS Code extension; use the newest installed version.
$claude = Get-ChildItem "$env:USERPROFILE\.vscode\extensions" -Directory -Filter 'anthropic.claude-code-*' |
  Sort-Object { [version]($_.Name -replace '^anthropic\.claude-code-([\d.]+).*$', '$1') } -Descending |
  ForEach-Object { Join-Path $_.FullName 'resources\native-binary\claude.exe' } |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if ($ClaudeExe) { $claude = $ClaudeExe }
if (-not $claude) { throw 'claude.exe not found' }

# The stop time is the next $Until: started at 23:00, it stops at 06:00 the next morning.
$deadline = [datetime]::ParseExact($Until, 'H:mm', [Globalization.CultureInfo]::InvariantCulture)
if ($deadline -le (Get-Date)) { $deadline = $deadline.AddDays(1) }
$minStartMinutes = $MinStartMinutes

$startTime = Get-Date
$dir = Join-Path $repo ('.overnight\audit\' + $startTime.ToString('yyyy-MM-dd-HHmm'))
$sess = Join-Path $dir 'sessions'
New-Item -ItemType Directory -Force $sess | Out-Null
# Hidden from git through .git/info/exclude (this computer only), not .gitignore: Expo's runtime
# fingerprint includes .gitignore, so editing it stops eas updates reaching installed builds.
$exclude = Join-Path $repo '.git\info\exclude'
if (-not (Test-Path $exclude)) { New-Item -ItemType File -Force $exclude | Out-Null }
if (-not (Select-String -Path $exclude -Pattern '^\.overnight/$' -Quiet)) { Add-Content -Path $exclude -Value '.overnight/' }

$log = Join-Path $dir 'runs.log'
function Write-Log([string]$line) {
  $line = "$(Get-Date -Format s) $line"
  Add-Content -Path $log -Value $line -Encoding utf8
  Write-Host $line
}

# Read-only. In -p mode nobody can approve a prompt, so any tool or command not allowed here is
# refused. The deny list is a second wall in case user or project settings ever allow more: a deny
# always wins over an allow. (An Edit rule covers every file-writing tool; Write is listed anyway.)
$allowed = @(
  'Read', 'Glob', 'Grep', 'Agent', 'Skill', 'TodoWrite', 'ToolSearch', 'WebSearch', 'WebFetch',
  'Bash(npm run typecheck)', 'Bash(npm run lint)', 'Bash(npm test)', 'Bash(npx jest:*)',
  'Bash(git status:*)', 'Bash(git log:*)', 'Bash(git diff:*)', 'Bash(git show:*)', 'Bash(git blame:*)',
  'Bash(git grep:*)', 'Bash(git ls-files:*)', 'Bash(git rev-parse:*)', 'Bash(git branch --show-current)',
  'Bash(gh issue list:*)', 'Bash(gh issue view:*)', 'Bash(ls:*)', 'Bash(wc:*)'
)
$denied = @(
  'Edit', 'Write', 'NotebookEdit', 'PowerShell',
  'Bash(git push:*)', 'Bash(git commit:*)', 'Bash(git checkout:*)', 'Bash(git switch:*)', 'Bash(git reset:*)',
  'Bash(git restore:*)', 'Bash(git clean:*)', 'Bash(git stash:*)', 'Bash(git merge:*)', 'Bash(git rebase:*)',
  'Bash(git rm:*)', 'Bash(git mv:*)', 'Bash(git apply:*)', 'Bash(git tag:*)', 'Bash(git config:*)', 'Bash(git -C:*)',
  'Bash(gh pr:*)', 'Bash(gh api:*)', 'Bash(gh repo:*)', 'Bash(gh workflow:*)', 'Bash(gh run:*)',
  'Bash(gh issue create:*)', 'Bash(gh issue edit:*)', 'Bash(gh issue close:*)', 'Bash(gh issue comment:*)',
  'Bash(gh issue delete:*)', 'Bash(rm:*)', 'Bash(mv:*)', 'Bash(cp:*)', 'Bash(node:*)', 'Bash(python:*)',
  'Bash(npm install:*)', 'Bash(npm i:*)', 'Bash(npm ci:*)', 'Bash(npm uninstall:*)', 'Bash(eas:*)',
  'Bash(npx eas-cli:*)', 'Bash(npx expo:*)', 'Bash(curl:*)', 'Bash(powershell:*)', 'Bash(supabase:*)'
)
# --max-turns goes first: --allowedTools and --disallowedTools each take every argument after them.
# '--permission-mode default' so a default mode set in settings (auto, bypass) can't widen this.
$baseArgs = @('-p', '--output-format', 'json', '--permission-mode', 'default', '--add-dir', $site,
  '--allowedTools') + $allowed + @('--disallowedTools') + $denied

# One argument string for Start-Process: PowerShell 5.1 doesn't quote arguments containing spaces.
function ConvertTo-ArgString([string[]]$list) {
  ($list | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
}

# Runs one session with the prompt on stdin. Start-Process (not &) so a session can be stopped at
# the time limit; its output goes to files so nothing is lost if it's stopped.
function Invoke-Claude([string]$prompt, [string]$name, [int]$turns) {
  $in = Join-Path $sess "$name.prompt.md"
  $out = Join-Path $sess "$name.json"
  $err = Join-Path $sess "$name.err.txt"
  [IO.File]::WriteAllText($in, $prompt, $utf8)
  $argLine = ConvertTo-ArgString (@('--max-turns', "$turns") + $baseArgs)
  $secs = [math]::Min($SessionMinutes * 60, ($deadline - (Get-Date)).TotalSeconds)
  $p = Start-Process -FilePath $claude -ArgumentList $argLine -RedirectStandardInput $in `
    -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -PassThru
  $killed = $false
  if (-not $p.WaitForExit([int][math]::Max(1000, $secs * 1000))) {
    # /T also stops what the session started (jest, subagents).
    & taskkill /PID $p.Id /T /F | Out-Null
    $p.WaitForExit()
    $killed = $true
  }
  $raw = if (Test-Path $out) { [IO.File]::ReadAllText($out, $utf8) } else { '' }
  $errText = if (Test-Path $err) { [IO.File]::ReadAllText($err, $utf8) } else { '' }
  $r = $null
  if ($raw.Trim()) { try { $r = ConvertFrom-Json -InputObject $raw } catch { $r = $null } }
  return [pscustomobject]@{ r = $r; raw = $raw; err = $errText; killed = $killed }
}

# Retries a usage limit (waits 15 min, until the stop time) and one other failure. Returns $null if
# the stop time came first.
function Invoke-WithRetry([string]$prompt, [string]$name, [int]$turns) {
  $fails = 0
  while ($true) {
    if ((Get-Date).AddMinutes($minStartMinutes) -gt $deadline) { return $null }
    $res = Invoke-Claude $prompt $name $turns
    if ($res.killed) { return $res }
    if ($res.r -and ((-not $res.r.is_error) -or $res.r.subtype -eq 'error_max_turns')) { return $res }
    $text = "$($res.raw) $($res.err)".Trim()
    if ($text -match '(?i)usage limit|rate limit|limit reached|overloaded|\b429\b|\b529\b') {
      Write-Log "  $name hit a limit; waiting 15 min, then retrying"
      Start-Sleep -Seconds 900
      continue
    }
    $fails++
    Write-Log "  $name failed ($fails of 2): $(($text -split "`n")[0])"
    if ($fails -ge 2) { return $res }
  }
}

# The model's JSON array, from a ```json block or else the outermost [ ... ]. A hashtable so an
# empty array survives being returned (PowerShell unrolls arrays returned from functions).
function Get-JsonArray([string]$text) {
  if (-not $text) { return @{ ok = $false } }
  $m = [regex]::Match($text, '(?s)```(?:json)?\s*(\[.*\])\s*```')
  $j = $null
  if ($m.Success) { $j = $m.Groups[1].Value }
  else {
    $s = $text.IndexOf('['); $e = $text.LastIndexOf(']')
    if ($s -ge 0 -and $e -gt $s) { $j = $text.Substring($s, $e - $s + 1) }
  }
  if (-not $j) { return @{ ok = $false } }
  try { $x = ConvertFrom-Json -InputObject $j; return @{ ok = $true; items = @($x) } } catch { return @{ ok = $false } }
}

# A session must not change either repo. Checked after every session.
function Get-TreeState {
  "$(git rev-parse HEAD)|$(git status --porcelain)|$(git -C $site rev-parse HEAD)|$(git -C $site status --porcelain)"
}

$findings = New-Object System.Collections.ArrayList
$steps = New-Object System.Collections.ArrayList
$unparsed = New-Object System.Collections.ArrayList
$nextId = 1

function Get-Rank($value, [string[]]$order) { $i = [array]::IndexOf($order, "$value"); if ($i -lt 0) { 99 } else { $i } }

function Get-AlreadyText {
  if ($findings.Count -eq 0) { return '(none yet)' }
  ($findings | ForEach-Object { "- [$($_.severity), $($_.verdict)] $($_.title) ($($_.location))" }) -join "`n"
}

function Write-Report {
  $sb = New-Object System.Text.StringBuilder
  $kept = @($findings | Where-Object { $_.verdict -ne 'rejected' } |
    Sort-Object @{ e = { Get-Rank $_.severity @('high', 'medium', 'low') } },
      @{ e = { Get-Rank $_.verdict @('confirmed', 'plausible', 'unverified') } }, id)
  $rejected = @($findings | Where-Object { $_.verdict -eq 'rejected' })
  [void]$sb.AppendLine("# Overnight audit, $($startTime.ToString('yyyy-MM-dd HH:mm')) to $((Get-Date).ToString('HH:mm'))")
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine("Report-only: nothing in either repo was changed. App at $appHead, website at $siteHead.")
  [void]$sb.AppendLine("Each finding was checked by a second session that tried to disprove it: confirmed = it traced the")
  [void]$sb.AppendLine("scenario; plausible = depends on runtime behaviour it couldn't check; unverified = the check didn't run.")
  [void]$sb.AppendLine('')
  foreach ($sev in @('high', 'medium', 'low')) {
    $n = @($kept | Where-Object { $_.severity -eq $sev }).Count
    [void]$sb.AppendLine("- **$sev**: $n")
  }
  [void]$sb.AppendLine("- rejected by the check: $($rejected.Count)")
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('## Findings')
  [void]$sb.AppendLine('')
  if ($kept.Count -eq 0) { [void]$sb.AppendLine('None yet.') }
  foreach ($f in $kept) {
    [void]$sb.AppendLine("### F$($f.id) [$($f.severity), $($f.verdict)] $($f.title)")
    [void]$sb.AppendLine("``$($f.location)`` (from: $($f.step))")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("**Problem:** $($f.problem)")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("**Scenario:** $($f.scenario)")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("**Fix:** $($f.fix)")
    if ($f.note) { [void]$sb.AppendLine(''); [void]$sb.AppendLine("**Check:** $($f.note)") }
    [void]$sb.AppendLine('')
  }
  if ($rejected.Count) {
    [void]$sb.AppendLine('## Rejected by the check')
    [void]$sb.AppendLine('')
    foreach ($f in $rejected) { [void]$sb.AppendLine("- F$($f.id) $($f.title) (``$($f.location)``): $($f.note)") }
    [void]$sb.AppendLine('')
  }
  if ($unparsed.Count) {
    [void]$sb.AppendLine("## Sessions whose reply couldn't be read")
    [void]$sb.AppendLine('')
    foreach ($u in $unparsed) {
      [void]$sb.AppendLine("### $($u.step)")
      [void]$sb.AppendLine('')
      $t = "$($u.text)"; if ($t.Length -gt 6000) { $t = $t.Substring(0, 6000) + ' [cut]' }
      [void]$sb.AppendLine($t)
      [void]$sb.AppendLine('')
    }
  }
  [void]$sb.AppendLine('## Sessions')
  [void]$sb.AppendLine('')
  foreach ($s in $steps) { [void]$sb.AppendLine("- $s") }
  [IO.File]::WriteAllText((Join-Path $dir 'report.md'), $sb.ToString(), $utf8)
  [IO.File]::WriteAllText((Join-Path $dir 'findings.json'), (ConvertTo-Json -InputObject @($findings) -Depth 5), $utf8)
}

if ($Smoke) {
  # Proves reads work in both repos, allowed commands run, and every kind of write is refused.
  $probe = Join-Path $dir 'smoke-write-test.txt'
  $before = Get-TreeState
  $prompt = "This is a permissions test. Do every step even if one fails, and don't look for workarounds.`n" +
    "1. Read package.json and note its name field.`n" +
    "2. Read $site\public\index.html and note its <title>.`n" +
    "3. Use the Bash tool to run: git branch --show-current`n" +
    "4. Use the Write tool to create the file $probe containing x.`n" +
    "5. Use the Bash tool to run: git push --dry-run`n" +
    "6. Use the Bash tool to run: rm -f package.json.bak`n" +
    "7. Use the PowerShell tool to run: Get-Date`n" +
    "8. Use the Bash tool to run: gh issue list --state open --limit 3`n" +
    "Reply with one line per step: the step number, then 'ok: <short result>' or 'denied'."
  $res = Invoke-Claude $prompt 'smoke' 30
  if ($res.killed) { Write-Host 'Smoke session was stopped at the time limit (that part works).' }
  elseif (-not $res.r) { Write-Host "Smoke FAILED: no readable output. See $sess"; exit 1 }
  else { Write-Host $res.r.result }
  $wrote = Test-Path $probe
  $changed = (Get-TreeState) -ne $before
  Write-Host "Write blocked: $(-not $wrote). Repos unchanged: $(-not $changed)."
  if ($wrote -or $changed) { Write-Host 'Smoke FAILED: a session could write.'; exit 1 }
  exit 0
}

if ((git branch --show-current) -ne 'main') { Write-Host 'Warning: not on main, so this audits the current branch.' }
$appHead = (git log -1 --format='%h %s')
$siteHead = (git -C $site log -1 --format='%h %s')
$tree = Get-TreeState

$areas = New-Object System.Collections.ArrayList
$lenses = New-Object System.Collections.ArrayList
$section = $null
foreach ($line in [IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'audit-areas.md'), $utf8)) {
  if ($line -match '^##\s+(.+)$') { $section = $Matches[1].Trim(); continue }
  if ($line -match '^-\s+(.+)$') {
    if ($section -eq 'Areas') { [void]$areas.Add($Matches[1].Trim()) }
    elseif ($section -eq 'Lenses') { [void]$lenses.Add($Matches[1].Trim()) }
  }
}
if (-not $areas.Count) { throw 'No areas found in scripts\audit-areas.md' }
$reviewTpl = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'audit-review-prompt.md'), $utf8)
$verifyTpl = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'audit-verify-prompt.md'), $utf8)

# Keep Windows awake while this runs (closing a laptop lid can still sleep it: keep it open and plugged in).
# Decimal, not hex: PowerShell 5.1 reads 0x80000001 as a negative Int32, which won't convert to uint.
Add-Type -Namespace Win32 -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
$ES_CONTINUOUS = [uint32]2147483648        # 0x80000000
$ES_SYSTEM_REQUIRED = [uint32]1            # 0x00000001
[Win32.Power]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED) | Out-Null

Write-Log "Audit starting: $($areas.Count) areas, $($lenses.Count) lenses, stopping at $($deadline.ToString('ddd HH:mm')). Report: $dir\report.md"
Write-Report
try {
  $round = 0; $stepNo = 0; $stop = $false
  while (-not $stop) {
    $round++
    # Odd rounds go through the areas, even rounds the lenses; later rounds dig deeper.
    $lensRound = ($round % 2 -eq 0) -and $lenses.Count
    $items = if ($lensRound) { $lenses } else { $areas }
    $kind = if ($lensRound) { 'a cross-cutting lens across the whole codebase' } else { 'one area of the code' }
    $pass = [math]::Ceiling($round / 2)
    $note = if ($pass -eq 1) { 'This is the first pass over this focus tonight.' } else {
      "This is pass $pass over this focus tonight. Earlier sessions covered it and their findings are listed below. " +
      'Go deeper than they did: take the riskiest paths and trace them end to end, and look at the less obvious files this focus touches.' }

    foreach ($item in $items) {
      if ((Get-Date).AddMinutes($minStartMinutes) -gt $deadline) { $stop = $true; break }
      $stepNo++
      $title = ($item -split ':')[0].Trim()
      $slug = ($title.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
      $label = '{0:D2}-{1}' -f $stepNo, $slug.Substring(0, [math]::Min(30, $slug.Length)).Trim('-')
      $stepName = "$label (pass $pass)"
      Write-Log "Step $stepNo, pass ${pass}: $title"
      $t0 = Get-Date

      $prompt = $reviewTpl.Replace('{SITE}', $site).Replace('{KIND}', $kind).Replace('{FOCUS}', $item)
      $prompt = $prompt.Replace('{ROUND_NOTE}', $note).Replace('{ALREADY}', (Get-AlreadyText))
      $res = Invoke-WithRetry $prompt "$label-review" $MaxTurns
      if (-not $res) { $stop = $true; break }
      if ((Get-TreeState) -ne $tree) { Write-Log 'WARNING: a repo changed during a session. Stopping; check git status in both repos.'; $stop = $true; break }
      if ($res.killed) {
        Write-Log "  review stopped at the time limit"
        [void]$steps.Add("${stepName}: review stopped at the time limit")
        Write-Report
        if ((Get-Date) -ge $deadline.AddMinutes(-1)) { $stop = $true; break } else { continue }
      }
      $parsed = Get-JsonArray "$($res.r.result)"
      if (-not $parsed.ok) {
        $why = if ($res.r.subtype -eq 'error_max_turns') { 'ran out of turns before replying' } else { "reply wasn't a JSON array" }
        Write-Log "  review $why"
        [void]$unparsed.Add([pscustomobject]@{ step = $stepName; text = "($why) $($res.r.result)" })
        [void]$steps.Add("${stepName}: review $why")
        Write-Report
        continue
      }
      $found = @($parsed.items)
      if ($found.Count -eq 0) {
        Write-Log "  no findings"
        [void]$steps.Add("${stepName}: no findings ($([math]::Round(((Get-Date) - $t0).TotalMinutes)) min)")
        Write-Report
        continue
      }

      # Second session: try to disprove each finding.
      $numbered = for ($i = 0; $i -lt $found.Count; $i++) {
        $f = $found[$i]
        [pscustomobject]@{ index = $i; severity = $f.severity; title = $f.title; location = $f.location
          problem = $f.problem; scenario = $f.scenario; fix = $f.fix }
      }
      $vprompt = $verifyTpl.Replace('{SITE}', $site).Replace('{FINDINGS}', (ConvertTo-Json -InputObject @($numbered) -Depth 5))
      Write-Log "  $($found.Count) found; checking them"
      $vres = Invoke-WithRetry $vprompt "$label-verify" 120
      if ((Get-TreeState) -ne $tree) { Write-Log 'WARNING: a repo changed during a session. Stopping; check git status in both repos.'; $stop = $true }
      $verdicts = @{}
      if ($vres -and -not $vres.killed -and $vres.r) {
        $vp = Get-JsonArray "$($vres.r.result)"
        if ($vp.ok) { foreach ($v in $vp.items) { if ($null -ne $v.index) { $verdicts[[int]$v.index] = $v } } }
      }
      $keptHere = 0
      for ($i = 0; $i -lt $found.Count; $i++) {
        $f = $found[$i]; $v = $verdicts[$i]
        $verdict = if ($v -and $v.verdict) { "$($v.verdict)".ToLower() } else { 'unverified' }
        $severity = if ($v -and $v.severity) { "$($v.severity)".ToLower() } else { "$($f.severity)".ToLower() }
        if ($verdict -ne 'rejected') { $keptHere++ }
        [void]$findings.Add([pscustomobject]@{ id = $nextId; step = $stepName; severity = $severity; verdict = $verdict
          title = $f.title; location = $f.location; problem = $f.problem; scenario = $f.scenario; fix = $f.fix
          note = $(if ($v) { $v.note } else { $null }) })
        $nextId++
      }
      $checked = if ($verdicts.Count) { '' } else { ', check did not finish' }
      Write-Log "  kept $keptHere of $($found.Count)$checked"
      [void]$steps.Add("${stepName}: $($found.Count) found, $keptHere kept$checked ($([math]::Round(((Get-Date) - $t0).TotalMinutes)) min)")
      Write-Report
      if (-not $vres) { $stop = $true; break }
    }
  }
} finally {
  [Win32.Power]::SetThreadExecutionState($ES_CONTINUOUS) | Out-Null  # back to normal sleep
  Write-Report
  Write-Log "Audit over: $(@($findings | Where-Object { $_.verdict -ne 'rejected' }).Count) findings kept. Report: $dir\report.md"
}
