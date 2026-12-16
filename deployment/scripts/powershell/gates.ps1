#Requires -Version 5.1
<#
.SYNOPSIS
  Offline gates and builds (sprint-5-fresh-deploy.md Part B). Touches AWS only for `sam validate`.
.DESCRIPTION
  B.1  cargo fmt --check, clippy -D warnings, cargo test --workspace (counts vs expected)
  B.2  the five PostgreSQL 16 suites (Docker)            -SkipPg
  B.3  coverage of domain, threshold on 2 files           -SkipCoverage
  B.4  pnpm install / lint / test / build                 -SkipFrontend
  B.5  sam validate --lint on the 3 templates
  B.6  cargo lambda build of the 11 packages (15 binaries) -SkipBuilds

  Stops at the first failing command. Test counts that differ from the expected numbers are
  warnings (new commits change them); a coverage below the threshold fails.
.EXAMPLE
  ./gates.ps1
  ./gates.ps1 -SkipPg -SkipCoverage
#>
[CmdletBinding()]
param([switch]$SkipPg, [switch]$SkipCoverage, [switch]$SkipFrontend, [switch]$SkipBuilds)
$ErrorActionPreference = 'Stop'
$HH_NO_AUTOLOAD = $true
. (Join-Path $PSScriptRoot 'env.ps1')

Assert-HHTools 'cargo', 'sam'
Assert-HHRepos
$oldSqlxOffline = $env:SQLX_OFFLINE   # pwsh scripts share the session's environment: restored at the end
$env:SQLX_OFFLINE = 'true'
try {
$target = Join-Path $BACKEND_DIR 'target'
New-Item -ItemType Directory -Force -Path $target | Out-Null
$summary = [System.Collections.Generic.List[string]]::new()

# Sums "test result: ok. N passed; F failed; I ignored; ..." lines of a log.
function Get-TestTotals([string]$Log) {
  $totals = [ordered]@{ Passed = 0; Failed = 0; Ignored = 0 }
  foreach ($line in Select-String -Path $Log -Pattern '^test result:') {
    if ($line.Line -match '(\d+) passed; (\d+) failed; (\d+) ignored') {
      $totals.Passed += [int]$Matches[1]; $totals.Failed += [int]$Matches[2]; $totals.Ignored += [int]$Matches[3]
    }
  }
  return $totals
}

# Runs a native command, copies its output to a log and the console, throws on a non-zero exit.
function Invoke-Logged([string]$Log, [scriptblock]$LoggedCommand, [string]$What) {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & $LoggedCommand 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $Log -Append
  } finally {
    $ErrorActionPreference = $prev
  }
  if ($LASTEXITCODE -ne 0) { Stop-HH "$What failed (exit code $LASTEXITCODE, log: $Log)" }
}

Write-HHStep 'B.1 cargo fmt, clippy, cargo test --workspace'
Push-Location $BACKEND_DIR
try {
  Invoke-HHNative { cargo fmt --all --check } 'cargo fmt'
  Invoke-HHNative { cargo clippy --workspace --all-targets -- -D warnings } 'cargo clippy'
  $log = Join-Path $target 'gates-cargo-test.log'
  Remove-Item $log -ErrorAction SilentlyContinue
  Invoke-Logged $log { cargo test --workspace } 'cargo test'
  $t = Get-TestTotals $log
  if ($t.Failed -gt 0) { Stop-HH "$($t.Failed) test(s) failed (log: $log)" }
  if ($t.Passed -eq $EXPECTED_TESTS_PASSED -and $t.Ignored -eq $EXPECTED_TESTS_IGNORED) {
    Write-HHOk "$($t.Passed) passed, 0 failed, $($t.Ignored) ignored"
  } else {
    Write-HHWarn "$($t.Passed) passed, $($t.Ignored) ignored (expected $EXPECTED_TESTS_PASSED / $EXPECTED_TESTS_IGNORED; fine if new tests were added since)"
  }
  $summary.Add("B.1 tests: $($t.Passed) passed, $($t.Failed) failed, $($t.Ignored) ignored")

  if (-not $SkipPg) {
    Write-HHStep 'B.2 PostgreSQL 16 suites (Docker)'
    Invoke-HHQuiet { docker info *> $null }
    if ($LASTEXITCODE -ne 0) { Stop-HH 'Docker is not running' }
    $pgLog = Join-Path $target 'gates-pg.log'
    Remove-Item $pgLog -ErrorAction SilentlyContinue
    Invoke-Logged $pgLog { cargo test -p infrastructure -- --ignored --test-threads=1 } 'infrastructure PG tests'
    Invoke-Logged $pgLog { cargo test -p ledger_service --test ledger_events_pg -- --ignored --test-threads=1 } 'ledger_events_pg'
    Invoke-Logged $pgLog { cargo test -p debt_planner_service --test debt_events_pg -- --ignored --test-threads=1 } 'debt_events_pg'
    Invoke-Logged $pgLog { cargo test -p recurring_service --test recurring_events_pg -- --ignored --test-threads=1 } 'recurring_events_pg'
    Invoke-Logged $pgLog { cargo test -p planning_service --test planning_events_pg -- --ignored --test-threads=1 } 'planning_events_pg'
    $pg = Get-TestTotals $pgLog
    if ($pg.Failed -gt 0) { Stop-HH "$($pg.Failed) PostgreSQL test(s) failed (log: $pgLog)" }
    if ($pg.Passed -eq $EXPECTED_PG_PASSED) { Write-HHOk "$($pg.Passed) passed" }
    else { Write-HHWarn "$($pg.Passed) passed (expected $EXPECTED_PG_PASSED)" }
    $summary.Add("B.2 PostgreSQL 16: $($pg.Passed) passed")
  }

  if (-not $SkipCoverage) {
    Write-HHStep "B.3 coverage (domain), threshold $COVERAGE_THRESHOLD % on lines"
    Assert-HHTools 'cargo-llvm-cov'
    $report = Join-Path $target 'llvm-cov-domain-summary.txt'
    Remove-Item $report -ErrorAction SilentlyContinue
    Invoke-Logged $report { cargo llvm-cov -p domain --summary-only } 'cargo llvm-cov'
    foreach ($file in 'debt/repayment/mod.rs', 'fx/mod.rs') {
      # llvm-cov summary columns: Filename Regions Missed Cover Functions Missed Executed Lines Missed Cover ...
      $row = Get-Content $report | Where-Object { ($_ -split '\s+')[0] -replace '\\', '/' -like "*$file" } | Select-Object -First 1
      if (-not $row) { Stop-HH "$file not found in $report" }
      $pct = [double](($row -split '\s+')[9].TrimEnd('%'))
      if ($pct -ge $COVERAGE_THRESHOLD) { Write-HHOk "$file $pct %" }
      else { Stop-HH "$file $pct % is below $COVERAGE_THRESHOLD % (do not lower the threshold; report the uncovered lines)" }
      $summary.Add("B.3 coverage ${file}: $pct %")
    }
    Write-HHInfo "saved for the PR: $report"
  }
} finally { Pop-Location }

if (-not $SkipFrontend) {
  Write-HHStep 'B.4 frontend lint, test, build'
  Assert-HHTools 'pnpm'
  Push-Location $FRONTEND_DIR
  try {
    Invoke-HHNative { pnpm install --frozen-lockfile } 'pnpm install'
    Invoke-HHNative { pnpm lint } 'pnpm lint'
    Invoke-HHNative { pnpm test } 'pnpm test'
    $buildLog = Join-Path $target 'gates-spa-build.log'
    Remove-Item $buildLog -ErrorAction SilentlyContinue
    Invoke-Logged $buildLog { pnpm build } 'pnpm build'
    $initial = (Select-String -Path $buildLog -Pattern 'Initial total' | Select-Object -First 1).Line -split '\|'
    $initialSize = if ($initial.Count -ge 3) { $initial[2].Trim() } else { '?' }
    if (Select-String -Path $buildLog -Pattern 'budget|warning' -Quiet) { Write-HHWarn 'the build printed a warning (see above)' }
    Write-HHOk "initial bundle $initialSize"
    $summary.Add("B.4 frontend: build green, initial $initialSize")
  } finally { Pop-Location }
}

Write-HHStep 'B.5 sam validate --lint (3 templates)'
Push-Location $SAM_DIR
try {
  foreach ($t in 'template.yaml', 'data-stream-template.yaml', 'services-template.yaml') {
    Invoke-HHNative { sam validate -t $t --lint --region $REGION } "sam validate $t"
  }
} finally { Pop-Location }
$summary.Add('B.5 sam validate: 3 templates valid')

if (-not $SkipBuilds) {
  Write-HHStep 'B.6 ARM64 Lambda builds (11 packages -> 15 binaries)'
  Assert-HHTools 'cargo-lambda'
  Push-Location $BACKEND_DIR
  try {
    foreach ($pkg in $HH_LAMBDA_PACKAGES) {
      Invoke-HHNative { cargo lambda build --release --arm64 --package $pkg } "cargo lambda build $pkg"
    }
    $hasFile = [bool](Get-Command file -ErrorAction SilentlyContinue)   # not on Windows: then existence only
    foreach ($bin in $HH_LAMBDA_BINARIES) {
      $bootstrap = Join-Path $target "lambda/$bin/bootstrap"
      if (-not (Test-Path $bootstrap)) { Stop-HH "missing target/lambda/$bin/bootstrap" }
      if ($hasFile -and -not ((file $bootstrap) -match 'aarch64')) { Stop-HH "$bin/bootstrap is not ARM aarch64" }
    }
  } finally { Pop-Location }
  Write-HHOk '15 binaries in target/lambda/'
  $summary.Add('B.6 Lambda builds: 15 ARM64 binaries')
}

Write-HHStep 'Gates passed'
$summary | ForEach-Object { Write-HHInfo $_ }
} finally {
  $env:SQLX_OFFLINE = $oldSqlxOffline
}
