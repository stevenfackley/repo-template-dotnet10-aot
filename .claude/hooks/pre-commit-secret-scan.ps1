#requires -Version 7
<#
.SYNOPSIS
  PreToolUse hook for `git commit` (wired in .claude/settings.json with "if": "Bash(git commit *)").
  Blocks the commit when a pending change adds a line that looks like a live credential.

.DESCRIPTION
  A PreToolUse hook runs BEFORE the command, so `git add x && git commit` has not staged x yet.
  The scan therefore covers every pending change, not only the index: added lines in staged and
  unstaged diffs, and the whole of untracked files (.gitignore'd files are skipped). A secret in a
  file that is not being committed still blocks; move it out, or set CLAUDE_ALLOW_SECRET_COMMIT=1
  for a deliberate false positive.

  Exit 2 blocks the tool call (stderr goes to Claude). Exit 1 would only warn, which is why the
  earlier git-hook-style version of this script never blocked anything.
#>
$ErrorActionPreference = 'SilentlyContinue'
if ($env:CLAUDE_ALLOW_SECRET_COMMIT -eq '1') { exit 0 }

$repo = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).Path }
if (-not (git -C $repo rev-parse --is-inside-work-tree 2>$null)) { exit 0 }

$pattern = @(
    'InstrumentationKey=[0-9a-fA-F-]{36}'
    'AKIA[0-9A-Z]{16}'
    'ASIA[0-9A-Z]{16}'
    'xox[bap]-[0-9]+-[0-9]+-[0-9A-Za-z]+'
    '(sk|rk)_live_[0-9A-Za-z]{16,}'
    'whsec_[0-9A-Za-z]{24,}'
    'sk-ant-[0-9A-Za-z_-]{20,}'
    'gh[pousr]_[0-9A-Za-z]{36,}'
    'github_pat_[0-9A-Za-z_]{40,}'
    'AIza[0-9A-Za-z_-]{35}'
    '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----'
) -join '|'

$hits = [System.Collections.Generic.List[string]]::new()

# Added lines of tracked changes, staged and not.
foreach ($diffArgs in @(@('diff', '--cached'), @('diff'))) {
    $file = $null
    foreach ($line in (git -C $repo @diffArgs --no-color --no-ext-diff -U0 --diff-filter=ACMR 2>$null)) {
        if ($line -like '+++ b/*') { $file = $line.Substring(6); continue }
        if ($line.StartsWith('+') -and -not $line.StartsWith('+++') -and $line -match $pattern) {
            $hits.Add("${file}: $($Matches[0].Substring(0, [Math]::Min(12, $Matches[0].Length)))...")
        }
    }
}

# Untracked, not ignored: the whole file.
foreach ($rel in (git -C $repo ls-files --others --exclude-standard 2>$null)) {
    $path = Join-Path $repo $rel
    if ((Get-Item -LiteralPath $path).Length -gt 1MB) { continue }
    $m = Select-String -LiteralPath $path -Pattern $pattern | Select-Object -First 1
    if ($m) { $hits.Add("${rel}:$($m.LineNumber): $($m.Matches[0].Value.Substring(0, [Math]::Min(12, $m.Matches[0].Value.Length)))...") }
}

if ($hits.Count -eq 0) { exit 0 }
[Console]::Error.WriteLine("Blocked commit: pending changes contain what looks like a live credential:")
$hits | Select-Object -Unique | ForEach-Object { [Console]::Error.WriteLine("  $_") }
[Console]::Error.WriteLine("Remove it (and rotate it if it was ever pushed), or set CLAUDE_ALLOW_SECRET_COMMIT=1 for a false positive.")
exit 2
