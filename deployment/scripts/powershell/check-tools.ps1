#Requires -Version 5.1
<#
.SYNOPSIS
  Checks the workstation for every tool the deploy needs (sprint-5-fresh-deploy.md A.1–A.3).
.DESCRIPTION
  Exits with code 1 when a required tool is missing, Docker is not running or AWS is not signed in.
.EXAMPLE
  ./check-tools.ps1
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$HH_NO_AUTOLOAD = $true
. (Join-Path $PSScriptRoot 'env.ps1')

$failures = 0
function Test-Tool([string]$Name, [bool]$Required, [scriptblock]$CheckCommand) {
  $lines = @()
  try { $lines = @(Invoke-HHQuiet { & $CheckCommand 2>&1 }) } catch { $lines = @() }
  $out = $lines | Select-Object -First 1
  if ($LASTEXITCODE -eq 0 -and $out) {
    Write-HHOk ("{0,-16} {1}" -f $Name, $out)
  } elseif ($Required) {
    Write-HHErr ("{0,-16} missing or not working" -f $Name); $script:failures++
  } else {
    Write-HHWarn ("{0,-16} missing (optional)" -f $Name)
  }
}
function Test-Command([string]$Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

Write-HHStep 'Tools'
$tools = @(
  @('git', $true, { git --version }),
  @('cargo', $true, { cargo --version }),
  @('cargo-lambda', $true, { cargo lambda --version }),
  @('zig', $true, { zig version }),
  @('cargo-llvm-cov', $true, { cargo llvm-cov --version }),
  @('cargo-audit', $false, { cargo audit --version }),
  @('docker', $true, { docker --version }),
  @('aws', $true, { aws --version }),
  @('sam', $true, { sam --version }),
  @('node', $true, { node --version }),
  @('pnpm', $true, { pnpm --version })
)
foreach ($t in $tools) {
  $cmd = $t[0].Split('-')[0]
  if (-not (Test-Command $cmd)) {
    if ($t[1]) { Write-HHErr ("{0,-16} missing" -f $t[0]); $failures++ } else { Write-HHWarn ("{0,-16} missing (optional)" -f $t[0]) }
    continue
  }
  Test-Tool $t[0] $t[1] $t[2]
}
if (Test-Command 'psql') { Test-Tool 'psql' $false { psql --version } }
else { Write-HHWarn 'psql             missing: the grants step uses Docker (postgres:16-alpine) instead' }

Write-HHStep 'Docker engine'
$server = if (Test-Command 'docker') { Invoke-HHQuiet { docker info --format '{{.ServerVersion}}' 2>$null } } else { $null }
if ($LASTEXITCODE -eq 0 -and $server) { Write-HHOk "running (server $server)" }
else { Write-HHErr 'not running: start Docker Desktop or Rancher Desktop'; $failures++ }

Write-HHStep 'AWS identity'
if ((Test-Command 'aws') -and (Get-HHAccountId)) { Write-HHOk "account $ACCOUNT_ID, region $REGION, ENV $ENV" }
else { Write-HHErr "not signed in: run 'aws configure' or 'aws sso login'"; $failures++ }

Write-HHStep "Repositories under $WORKSPACE"
foreach ($repo in 'backend', 'frontend-web', 'documentation') {
  $dir = Join-Path $WORKSPACE $repo
  if (Test-Path (Join-Path $dir '.git')) {
    Write-HHOk ("{0,-14} {1}  {2}" -f $repo, (git -C $dir branch --show-current), (git -C $dir log --oneline -1))
  } else {
    Write-HHErr "${repo}: not cloned"; $failures++
  }
}

if ($failures -gt 0) { Write-HHErr "$failures problem(s) above"; exit 1 }
Write-HHStep 'Workstation ready'
