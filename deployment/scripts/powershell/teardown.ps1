#Requires -Version 5.1
<#
.SYNOPSIS
  Deletes the FamilyLedger dev environment (sprint-5-fresh-deploy.md Part C, runbook §5).
  ALL dev DATA IS LOST: stacks, Cognito users, the SPA bucket, the Aurora DSQL cluster, Lambda logs.
.DESCRIPTION
  Order: services -> data -> empty SPA bucket -> core -> DSQL cluster -> Lambda log groups -> verify.
  Runs only with ENV=dev. Leaves the aws-sam-cli-managed-default stack (sam deploy reuses it).
.PARAMETER KeepCluster
  Delete the stacks but keep the Aurora DSQL cluster (then drop its tables as in Sprint 4
  checklist §5A before the next deploy).
.PARAMETER DsqlId
  The cluster to delete, when it cannot be found from the data stack or its tags.
.PARAMETER Yes
  Do not ask to type the account id (for a run you have already checked).
.EXAMPLE
  ./teardown.ps1
#>
[CmdletBinding()]
param([switch]$KeepCluster, [string]$DsqlId, [switch]$Yes)
$ErrorActionPreference = 'Stop'
$HH_NO_AUTOLOAD = $true
. (Join-Path $PSScriptRoot 'env.ps1')

Assert-HHTools 'aws', 'sam'
Assert-HHDev
if (-not (Get-HHAccountId)) { Stop-HH 'AWS CLI is not signed in' }

function Remove-Stack([string]$Stack) {
  if (Test-HHStack $Stack) {
    Write-HHInfo "deleting $Stack ..."
    Invoke-HHNative { sam delete --stack-name $Stack --region $REGION --no-prompts } "sam delete $Stack"
    Write-HHOk "$Stack deleted"
  } else {
    Write-HHInfo "$Stack does not exist"
  }
}

Write-HHStep "C.1 What exists in account $ACCOUNT_ID, region $REGION"
aws cloudformation list-stacks --region $REGION `
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED `
  --query "StackSummaries[?starts_with(StackName, 'familyledger-') && ends_with(StackName, '-$ENV')].[StackName,StackStatus]" --output table
$dsqlIds = @()
if ($DsqlId) { $dsqlIds = @($DsqlId) }   # an inherited $DSQL_ID is ignored: only -DsqlId
elseif (-not $KeepCluster) {
  # The data stack names the cluster it was deployed with; tagged clusters cover a half-deployed environment.
  $fromStack = Get-HHStackParam "familyledger-data-$ENV" 'DsqlClusterIdentifier'
  $dsqlIds = @(@($fromStack) + @(Find-HHDsqlClusters) | Where-Object { $_ -and -not $_.StartsWith('<') } | Sort-Object -Unique)
}
$allClusters = @(ConvertFrom-HHJson (Invoke-HHQuiet { aws dsql list-clusters --region $REGION --query 'clusters[].identifier' --output json }))
if ($KeepCluster) {
  Write-HHInfo "Aurora DSQL cluster(s) kept: $(if ($allClusters) { $allClusters -join ' ' } else { 'none' })"
} else {
  Write-HHInfo "Aurora DSQL cluster(s) to delete: $(if ($dsqlIds) { $dsqlIds -join ' ' } else { 'none found' })"
  $other = @($allClusters | Where-Object { $_ -and $_ -notin $dsqlIds })
  if ($other) { Write-HHWarn "other clusters in the region are left alone: $($other -join ' ') (pass -DsqlId to delete one of them)" }
}

if (-not $Yes) {
  Confirm-HH "This deletes the FamilyLedger $ENV environment and all its data in account $ACCOUNT_ID ($REGION)." $ACCOUNT_ID
}

Write-HHStep 'C.2 Delete services, then data'
Remove-Stack "familyledger-services-$ENV"
Remove-Stack "familyledger-data-$ENV"

Write-HHStep 'C.3 Empty the SPA bucket, delete core'
$bucket = "familyledger-spa-$ENV-$ACCOUNT_ID"
Invoke-HHQuiet { aws s3api head-bucket --bucket $bucket --region $REGION *> $null }
if ($LASTEXITCODE -eq 0) {
  Invoke-HHNative { aws s3 rm "s3://$bucket" --recursive --region $REGION --only-show-errors } 'aws s3 rm'
  $versions = ConvertFrom-HHJson (Invoke-HHNative { aws s3api list-object-versions --bucket $bucket --region $REGION --output json } 'list-object-versions')
  if ($versions) {
    foreach ($item in @($versions.Versions) + @($versions.DeleteMarkers) | Where-Object { $_ }) {
      Invoke-HHNative { aws s3api delete-object --bucket $bucket --key $item.Key --version-id $item.VersionId --region $REGION | Out-Null } 'delete-object'
    }
  }
  Write-HHOk "$bucket emptied (objects, versions, delete markers)"
} else {
  Write-HHInfo "$bucket does not exist"
}
Remove-Stack "familyledger-core-$ENV"

if (-not $KeepCluster) {
  Write-HHStep 'C.4 Delete the Aurora DSQL cluster'
  foreach ($id in $dsqlIds) {
    Invoke-HHNative { aws dsql update-cluster --identifier $id --no-deletion-protection-enabled --region $REGION | Out-Null } "update-cluster $id"
    Invoke-HHNative { aws dsql delete-cluster --identifier $id --region $REGION | Out-Null } "delete-cluster $id"
    Write-HHOk "${id}: deletion started (status DELETING)"
  }
  if (-not $dsqlIds) { Write-HHInfo 'no cluster to delete' }
}

Write-HHStep "C.5 Lambda log groups (/aws/lambda/familyledger-*-$ENV)"
$groups = ConvertFrom-HHJson (Invoke-HHQuiet {
    aws logs describe-log-groups --log-group-name-prefix '/aws/lambda/familyledger-' --region $REGION `
      --query 'logGroups[].logGroupName' --output json
  })
# Only this environment's functions.
foreach ($group in @($groups) | Where-Object { $_ -like "*/familyledger-*-$ENV" }) {
  Invoke-HHNative { aws logs delete-log-group --log-group-name $group --region $REGION } "delete-log-group $group"
  Write-HHOk "deleted $group"
}

Write-HHStep 'C.6 Verify nothing is left'
$leftovers = 0
$stacks = aws cloudformation list-stacks --region $REGION `
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED DELETE_IN_PROGRESS `
  --query "StackSummaries[?starts_with(StackName, 'familyledger-') && ends_with(StackName, '-$ENV')].[StackName,StackStatus]" --output text
if ($stacks) { Write-HHErr "stacks left: $stacks"; $leftovers++ } else { Write-HHOk "no familyledger-*-$ENV stacks" }
$buses = aws events list-event-buses --region $REGION --query "EventBuses[?Name == 'familyledger-events-$ENV'].Name" --output text
if ($buses) { Write-HHErr "event bus left: $buses"; $leftovers++ } else { Write-HHOk "no familyledger-events-$ENV bus" }
$pools = aws cognito-idp list-user-pools --max-results 60 --region $REGION --query "UserPools[?Name == 'familyledger-users-$ENV'].Name" --output text
if ($pools) { Write-HHErr "user pool left: $pools"; $leftovers++ } else { Write-HHOk "no familyledger-users-$ENV user pool" }
foreach ($id in @(ConvertFrom-HHJson (Invoke-HHQuiet { aws dsql list-clusters --region $REGION --query 'clusters[].identifier' --output json }))) {
  if ($id) { Write-HHInfo "cluster ${id}: $(aws dsql get-cluster --identifier $id --region $REGION --query status --output text)" }
}

if ($leftovers -gt 0) { Stop-HH 'fix the leftovers above before deploying (a DELETE_FAILED stack: see describe-stack-events)' }
Write-HHStep 'Teardown complete. Next: deploy.ps1'
