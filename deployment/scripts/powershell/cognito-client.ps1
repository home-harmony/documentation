#Requires -Version 7.2
<#
.SYNOPSIS
  Checks or repairs the Cognito web app client against what the core stack deployed
  (smoke-tests.md "Verify the client after the revert"), and removes the smoke-test users.
.DESCRIPTION
  verify             exit 1 unless: auth flows exactly ALLOW_USER_SRP_AUTH + ALLOW_REFRESH_TOKEN_AUTH,
                     COGNITO among the identity providers, PreventUserExistenceErrors ENABLED,
                     token revocation on, callback / logout URLs = the core stack parameters
  repair             save the client's whole configuration, set those values back, apply it, verify
  delete-test-users  delete smoke-alice@example.com and smoke-bob@example.com (smoke-tests.md §1)

  update-user-pool-client resets every setting it is not given; this script always sends the
  client's full saved configuration. A core redeploy without template changes does not repair drift.
.EXAMPLE
  ./cognito-client.ps1 verify
  ./cognito-client.ps1 repair
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, Position = 0)]
  [ValidateSet('verify', 'repair', 'delete-test-users')]
  [string]$Action
)
$ErrorActionPreference = 'Stop'
$HH_NO_AUTOLOAD = $true
. (Join-Path $PSScriptRoot 'env.ps1')

Assert-HHTools 'aws'
if (-not (Import-HHOutputs)) { Stop-HH 'AWS CLI is not signed in' }
if (-not $USER_POOL_ID -or -not $CLIENT_ID) { Stop-HH "familyledger-core-$ENV is not deployed" }
$callbackUrl = Get-HHStackParam "familyledger-core-$ENV" 'CognitoCallbackUrl'
$logoutUrl = Get-HHStackParam "familyledger-core-$ENV" 'CognitoLogoutUrl'

$Updatable = 'UserPoolId', 'ClientId', 'ClientName', 'RefreshTokenValidity', 'AccessTokenValidity', 'IdTokenValidity',
'TokenValidityUnits', 'ReadAttributes', 'WriteAttributes', 'ExplicitAuthFlows', 'SupportedIdentityProviders',
'CallbackURLs', 'LogoutURLs', 'DefaultRedirectURI', 'AllowedOAuthFlows', 'AllowedOAuthScopes',
'AllowedOAuthFlowsUserPoolClient', 'AnalyticsConfiguration', 'PreventUserExistenceErrors', 'EnableTokenRevocation',
'EnablePropagateAdditionalUserContextData', 'AuthSessionValidity', 'RefreshTokenRotation'

function Get-Client {
  $json = Invoke-HHNative { aws cognito-idp describe-user-pool-client --user-pool-id $USER_POOL_ID --client-id $CLIENT_ID `
      --region $REGION --query UserPoolClient --output json } 'describe-user-pool-client'
  return ($json | Out-String | ConvertFrom-Json)
}

function Get-Prop($Object, [string]$Name) {
  $p = $Object.PSObject.Properties[$Name]
  if ($p) { return $p.Value } else { return $null }
}

function Test-Client {
  $c = Get-Client
  [pscustomobject]@{
    flows      = Get-Prop $c 'ExplicitAuthFlows'
    idps       = Get-Prop $c 'SupportedIdentityProviders'
    existence  = Get-Prop $c 'PreventUserExistenceErrors'
    revocation = Get-Prop $c 'EnableTokenRevocation'
    callbacks  = Get-Prop $c 'CallbackURLs'
    logouts    = Get-Prop $c 'LogoutURLs'
  } | Format-List | Out-Host

  $problems = @()
  $flows = @(Get-Prop $c 'ExplicitAuthFlows') | Sort-Object
  if (($flows -join ',') -ne 'ALLOW_REFRESH_TOKEN_AUTH,ALLOW_USER_SRP_AUTH') { $problems += "auth flows are $($flows -join ', ')" }
  if ('COGNITO' -notin @(Get-Prop $c 'SupportedIdentityProviders')) { $problems += 'COGNITO is not an identity provider' }
  if ((Get-Prop $c 'PreventUserExistenceErrors') -ne 'ENABLED') {
    $problems += "PreventUserExistenceErrors is $(Get-Prop $c 'PreventUserExistenceErrors')"
  }
  if ((Get-Prop $c 'EnableTokenRevocation') -ne $true) { $problems += 'token revocation is off' }
  if ((@(Get-Prop $c 'CallbackURLs') -join ' ') -ne $callbackUrl) {
    $problems += "callback URLs are $(@(Get-Prop $c 'CallbackURLs') -join ' '), core has $callbackUrl"
  }
  if ((@(Get-Prop $c 'LogoutURLs') -join ' ') -ne $logoutUrl) {
    $problems += "logout URLs are $(@(Get-Prop $c 'LogoutURLs') -join ' '), core has $logoutUrl"
  }
  if (-not $problems) { Write-HHOk 'the app client matches the core stack'; return $true }
  $problems | ForEach-Object { Write-HHErr $_ }
  return $false
}

switch ($Action) {
  'verify' {
    Write-HHStep "Verify the Cognito app client of familyledger-core-$ENV"
    if (-not (Test-Client)) { Stop-HH "drift found: run './cognito-client.ps1 repair'" }
  }
  'repair' {
    Assert-HHDev
    Write-HHStep "Repair the Cognito app client of familyledger-core-$ENV"
    $c = Get-Client
    $fixed = $c | Select-Object -Property ($Updatable | Where-Object { $null -ne (Get-Prop $c $_) })
    $idps = @(@(Get-Prop $c 'SupportedIdentityProviders') + 'COGNITO' | Where-Object { $_ } | Select-Object -Unique)
    $set = @{
      PreventUserExistenceErrors = 'ENABLED'
      EnableTokenRevocation      = $true
      SupportedIdentityProviders = $idps
      ExplicitAuthFlows          = @('ALLOW_USER_SRP_AUTH', 'ALLOW_REFRESH_TOKEN_AUTH')
      CallbackURLs               = @($callbackUrl)
      LogoutURLs                 = @($logoutUrl)
    }
    foreach ($k in $set.Keys) { $fixed | Add-Member -Force -NotePropertyName $k -NotePropertyValue $set[$k] }
    $fixFile = Join-Path ([IO.Path]::GetTempPath()) "familyledger-$([IO.Path]::GetRandomFileName()).json"
    try {
      $fixed | ConvertTo-Json -Depth 5 | Set-Content -Path $fixFile
      Invoke-HHNative { aws cognito-idp update-user-pool-client --cli-input-json "file://$fixFile" --region $REGION | Out-Null } 'update-user-pool-client'
    } finally {
      Remove-Item $fixFile -ErrorAction SilentlyContinue
    }
    Write-HHOk 'client updated'
    if (-not (Test-Client)) { Stop-HH 'still not matching after the repair' }
  }
  'delete-test-users' {
    Assert-HHDev
    Write-HHStep 'Delete the smoke-test users'
    foreach ($user in 'smoke-alice@example.com', 'smoke-bob@example.com') {
      aws cognito-idp admin-delete-user --user-pool-id $USER_POOL_ID --username $user --region $REGION 2>$null
      if ($LASTEXITCODE -eq 0) { Write-HHOk "deleted $user" } else { Write-HHInfo "$user does not exist" }
    }
  }
}
