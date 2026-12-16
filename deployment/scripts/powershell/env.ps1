#Requires -Version 5.1
<#
.SYNOPSIS
  FamilyLedger deploy scripts — session variables and shared helpers (PowerShell 5.1+ / 7+).

.DESCRIPTION
  Dot-source it into your session to get the variables the runbooks and smoke tests use:

    . documentation/deployment/scripts/powershell/env.ps1

  The other scripts in this folder dot-source it themselves. Override the defaults by setting
  $REGION / $ENV / $WORKSPACE (or the environment variables REGION / ENV / WORKSPACE) first:
  REGION us-east-1, ENV dev, WORKSPACE = the folder holding backend/, frontend-web/ and
  documentation/ side by side.

  Sets: $WORKSPACE $BACKEND_DIR $SAM_DIR $FRONTEND_DIR $DOCS_DIR $REGION $ENV $ACCOUNT_ID
  $SPA_BUCKET $COGNITO_DOMAIN, and for the stacks that exist: $USER_POOL_ID $CLIENT_ID
  $CLOUDFRONT_URL $API_URL $EVENT_BUS_NAME $DIST_ID $DSQL_ID $DSQL_ENDPOINT.
  Never prints or stores credentials. Changes no preference variables of your session.
#>

function Get-HHSetting([string]$Name, [string]$Default) {
  # $env:X first: the globals below persist in the session after a script, and must not
  # override a value the user has set since (e.g. $env:ENV = 'staging').
  $fromEnv = [Environment]::GetEnvironmentVariable($Name)
  if ($fromEnv) { return $fromEnv }
  $existing = Get-Variable -Name $Name -Scope Global -ValueOnly -ErrorAction SilentlyContinue
  if ($existing) { return [string]$existing }
  return $Default
}

$global:HH_SCRIPTS_DIR = $PSScriptRoot
$global:WORKSPACE = Get-HHSetting 'WORKSPACE' (Resolve-Path (Join-Path $PSScriptRoot '../../../..')).Path
$global:BACKEND_DIR = Join-Path $global:WORKSPACE 'backend'
$global:SAM_DIR = Join-Path $global:BACKEND_DIR 'infrastructure/sam'
$global:FRONTEND_DIR = Join-Path $global:WORKSPACE 'frontend-web'
$global:DOCS_DIR = Join-Path $global:WORKSPACE 'documentation'
$global:REGION = Get-HHSetting 'REGION' 'us-east-1'
$global:ENV = Get-HHSetting 'ENV' 'dev'

# Values the Sprint 6 release is expected to produce (sprint-6-gate-2-checklist.md).
$global:EXPECTED_MIGRATIONS = [int](Get-HHSetting 'EXPECTED_MIGRATIONS' '48')
$global:EXPECTED_TESTS_PASSED = [int](Get-HHSetting 'EXPECTED_TESTS_PASSED' '772')
$global:EXPECTED_TESTS_IGNORED = [int](Get-HHSetting 'EXPECTED_TESTS_IGNORED' '91')
$global:EXPECTED_PG_PASSED = [int](Get-HHSetting 'EXPECTED_PG_PASSED' '91')
$global:COVERAGE_THRESHOLD = [double](Get-HHSetting 'COVERAGE_THRESHOLD' '95')

# The 11 Lambda packages (15 binaries: ledger_service also builds ledger_events,
# debt_planner_service also builds debt_events, recurring_service also builds recurring_events,
# planning_service also builds planning_events).
$global:HH_LAMBDA_PACKAGES = @('migrate_runner', 'cognito_pre_signup', 'family_service', 'accounts_service',
  'ledger_service', 'debt_planner_service', 'snapshot_worker', 'exchange_rate_fetcher',
  'recurring_service', 'budget_service', 'planning_service')
$global:HH_LAMBDA_BINARIES = @('accounts_service', 'budget_service', 'cognito_pre_signup', 'debt_events',
  'debt_planner_service', 'exchange_rate_fetcher', 'family_service', 'ledger_events', 'ledger_service',
  'migrate_runner', 'planning_events', 'planning_service', 'recurring_events', 'recurring_service', 'snapshot_worker')

# ── Output ──────────────────────────────────────────────────────────────────────────────
function Write-HHStep([string]$Text) { Write-Host ""; Write-Host "==> $Text" -ForegroundColor Blue }
function Write-HHInfo([string]$Text) { Write-Host "    $Text" }
function Write-HHOk([string]$Text) { Write-Host "    OK   " -ForegroundColor Green -NoNewline; Write-Host $Text }
function Write-HHWarn([string]$Text) { Write-Host "    WARN " -ForegroundColor Yellow -NoNewline; Write-Host $Text }
function Write-HHErr([string]$Text) { Write-Host "    FAIL " -ForegroundColor Red -NoNewline; Write-Host $Text }
function Stop-HH([string]$Text) { Write-HHErr $Text; throw $Text }

# Runs a native command and throws when it exits non-zero. Output passes through.
function Invoke-HHNative([scriptblock]$HhCommand, [string]$What = 'command') {
  & $HhCommand
  if ($LASTEXITCODE -ne 0) { Stop-HH "$What failed (exit code $LASTEXITCODE)" }
}

# Runs a noisy or expected-to-fail probe without PS 5.1 terminating on redirected stderr.
function Invoke-HHQuiet([scriptblock]$HhQuietCommand) {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & $HhQuietCommand
  } finally {
    $ErrorActionPreference = $prev
  }
}

# Converts native CLI JSON output arrays/strings safely in both PS 5.1 and PS 7+.
function ConvertFrom-HHJson([object]$InputLines) {
  $text = ($InputLines | Out-String).Trim()
  if (-not $text) { return $null }
  return ($text | ConvertFrom-Json)
}

# Writes UTF-8 without BOM (PS 5.1 Set-Content -Encoding utf8 writes a BOM).
function Write-HHUtf8([string]$Path, [string]$Content) {
  $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
  [System.IO.File]::WriteAllText($resolved, $Content, [System.Text.UTF8Encoding]::new($false))
}

# Returns the HTTP status code without throwing on 4xx/5xx in either PS 5.1 or PS 7+.
function Get-HHHttpStatus([string]$Uri, [int]$TimeoutSec = 30) {
  if ($PSVersionTable.PSVersion.Major -ge 7) {
    return [int](Invoke-WebRequest -Uri $Uri -SkipHttpErrorCheck -UseBasicParsing -TimeoutSec $TimeoutSec).StatusCode
  }
  [System.Net.ServicePointManager]::SecurityProtocol =
    [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
  try {
    return [int](Invoke-WebRequest -Uri $Uri -UseBasicParsing -TimeoutSec $TimeoutSec).StatusCode
  } catch [System.Net.WebException] {
    if ($_.Exception.Response) {
      return [int]$_.Exception.Response.StatusCode
    }
    throw
  }
}

# ── Guards ──────────────────────────────────────────────────────────────────────────────
function Assert-HHTools([string[]]$Names) {
  $missing = $Names | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) }
  if ($missing) { Stop-HH "missing tools: $($missing -join ', ') (see sprint-5-fresh-deploy.md A.1)" }
}

function Assert-HHDev {
  if ($global:ENV -ne 'dev') { Stop-HH "this script only runs against ENV=dev (ENV is '$($global:ENV)')" }
}

function Assert-HHRepos {
  foreach ($dir in $global:BACKEND_DIR, $global:FRONTEND_DIR, $global:DOCS_DIR) {
    if (-not (Test-Path (Join-Path $dir '.git'))) {
      Stop-HH "not a git clone: $dir (set `$WORKSPACE to the folder that holds the 3 repositories)"
    }
  }
}

function Confirm-HH([string]$Prompt, [string]$Expected) {
  Write-Host ""
  Write-Host $Prompt
  $answer = Read-Host "Type $Expected to continue"
  if ($answer -ne $Expected) { Stop-HH 'not confirmed' }
}

# ── AWS lookups ─────────────────────────────────────────────────────────────────────────
function Get-HHAccountId {
  # Always asked again: the profile may have changed since the last script in this session.
  $global:ACCOUNT_ID = $null
  $id = Invoke-HHQuiet { aws sts get-caller-identity --query Account --output text 2>$null }
  if ($LASTEXITCODE -ne 0 -or -not $id) { return $false }
  $global:ACCOUNT_ID = ($id | Out-String).Trim()
  return [bool]$global:ACCOUNT_ID
}

function ConvertFrom-HHNone([string]$Value) {
  if (-not $Value -or $Value.Trim() -eq 'None') { return '' }
  return $Value.Trim()
}

function Test-HHStack([string]$Stack) {
  Invoke-HHQuiet { aws cloudformation describe-stacks --stack-name $Stack --region $global:REGION *> $null }
  return ($LASTEXITCODE -eq 0)
}

function Get-HHCfnOutput([string]$Stack, [string]$Key) {
  $value = Invoke-HHQuiet {
    aws cloudformation describe-stacks --stack-name $Stack --region $global:REGION `
      --query "Stacks[0].Outputs[?OutputKey=='$Key'].OutputValue | [0]" --output text 2>$null
  }
  if ($LASTEXITCODE -ne 0) { return '' }
  return ConvertFrom-HHNone ($value | Out-String)
}

function Get-HHStackParam([string]$Stack, [string]$Key) {
  $value = Invoke-HHQuiet {
    aws cloudformation describe-stacks --stack-name $Stack --region $global:REGION `
      --query "Stacks[0].Parameters[?ParameterKey=='$Key'].ParameterValue | [0]" --output text 2>$null
  }
  if ($LASTEXITCODE -ne 0) { return '' }
  return ConvertFrom-HHNone ($value | Out-String)
}

# Ids of the live clusters tagged Project=FamilyLedger, Environment=$ENV.
function Find-HHDsqlClusters {
  $arns = ConvertFrom-HHJson (Invoke-HHQuiet { aws dsql list-clusters --region $global:REGION --query 'clusters[].arn' --output json })
  foreach ($arn in @($arns)) {
    if (-not $arn) { continue }
    $rawTags = ConvertFrom-HHJson (Invoke-HHQuiet { aws dsql list-tags-for-resource --resource-arn $arn --region $global:REGION --output json 2>$null })
    $tags = if ($rawTags) { $rawTags.tags } else { $null }
    if (-not $tags -or $tags.Project -ne 'FamilyLedger' -or $tags.Environment -ne $global:ENV) { continue }
    $id = $arn.Split('/')[-1]
    $status = Invoke-HHQuiet { aws dsql get-cluster --identifier $id --region $global:REGION --query status --output text 2>$null }
    if ($status -and ($status | Out-String).Trim() -notin @('DELETING', 'DELETED')) { $id }
  }
}

# Sets the stack-derived variables for the stacks that exist. Returns $false when not signed in.
function Import-HHOutputs {
  if (-not (Get-HHAccountId)) { return $false }
  # Start clean, so values from an environment that was torn down meanwhile are not reused.
  # $DSQL_ID survives only when a script was given -DsqlId ($global:HH_DSQL_ID_EXPLICIT).
  foreach ($name in 'USER_POOL_ID', 'CLIENT_ID', 'CLOUDFRONT_URL', 'DIST_ID', 'EVENT_BUS_NAME', 'API_URL', 'DSQL_ENDPOINT') {
    Set-Variable -Name $name -Scope Global -Value ''
  }
  if (-not $global:HH_DSQL_ID_EXPLICIT) { $global:DSQL_ID = '' }
  $global:SPA_BUCKET = "familyledger-spa-$($global:ENV)-$($global:ACCOUNT_ID)"
  $global:COGNITO_DOMAIN = "https://familyledger-$($global:ENV)-$($global:ACCOUNT_ID).auth.$($global:REGION).amazoncognito.com"
  $core = "familyledger-core-$($global:ENV)"
  $data = "familyledger-data-$($global:ENV)"
  $services = "familyledger-services-$($global:ENV)"
  if (Test-HHStack $core) {
    $global:USER_POOL_ID = Get-HHCfnOutput $core 'CognitoUserPoolId'
    $global:CLIENT_ID = Get-HHCfnOutput $core 'CognitoWebAppClientId'
    $global:CLOUDFRONT_URL = Get-HHCfnOutput $core 'CloudFrontUrl'
    $global:DIST_ID = ConvertFrom-HHNone ((Invoke-HHQuiet {
          aws cloudformation list-stack-resources --stack-name $core --region $global:REGION `
            --query "StackResourceSummaries[?LogicalResourceId=='FamilyLedgerCdn'].PhysicalResourceId | [0]" --output text
        }) | Out-String)
  }
  if (Test-HHStack $data) {
    $global:EVENT_BUS_NAME = Get-HHCfnOutput $data 'EventBusName'
    if (-not $global:DSQL_ID) { $global:DSQL_ID = Get-HHStackParam $data 'DsqlClusterIdentifier' }
  }
  if (Test-HHStack $services) {
    $global:API_URL = Get-HHCfnOutput $services 'ApiGatewayUrl'
  }
  if (-not $global:DSQL_ID) {
    $found = @(Find-HHDsqlClusters)
    if ($found.Count -eq 1) { $global:DSQL_ID = $found[0] }
  }
  if ($global:DSQL_ID) { $global:DSQL_ENDPOINT = "$($global:DSQL_ID).dsql.$($global:REGION).on.aws" }
  return $true
}

function Show-HHSession {
  foreach ($name in 'WORKSPACE', 'REGION', 'ENV', 'ACCOUNT_ID', 'DSQL_ID', 'DSQL_ENDPOINT', 'USER_POOL_ID', 'CLIENT_ID',
    'CLOUDFRONT_URL', 'API_URL', 'EVENT_BUS_NAME', 'SPA_BUCKET', 'DIST_ID') {
    $value = Get-Variable -Name $name -Scope Global -ValueOnly -ErrorAction SilentlyContinue
    Write-Host ("    {0,-15} {1}" -f $name, $(if ($value) { $value } else { '<not deployed>' }))
  }
}

# When dot-sourced into a session (not by another script), load and show the session.
# The scripts set $HH_NO_AUTOLOAD in their own scope before dot-sourcing this file.
if (-not (Get-Variable -Name HH_NO_AUTOLOAD -ValueOnly -ErrorAction SilentlyContinue)) {
  $global:HH_DSQL_ID_EXPLICIT = $false
  if ((Get-Command aws -ErrorAction SilentlyContinue) -and (Import-HHOutputs)) {
    Show-HHSession
  } else {
    Write-Warning 'env.ps1: AWS CLI missing or not signed in; only the folder variables are set.'
  }
}
