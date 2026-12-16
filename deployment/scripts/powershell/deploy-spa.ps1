#Requires -Version 5.1
<#
.SYNOPSIS
  Builds the Angular SPA against the deployed stacks and publishes it (runbook §3 Step 8,
  sprint-5-fresh-deploy.md D.10). Also the routine way to ship a new SPA build (runbook §4.1B).
.DESCRIPTION
  Writes gitignored src/environments/environment.deploy.local.ts from the stack outputs and
  builds with --configuration=deploy, then deletes the generated file, so tracked files never
  hold live AWS identifiers. The SPA's callback and logout URLs match the core stack.
  Uploads hashed assets with a 1-year immutable cache, index.html with no-cache, then
  invalidates CloudFront.
.PARAMETER SkipChecks
  Run pnpm exec ng build --configuration=deploy only (skip pnpm lint and pnpm test, e.g. after gates.ps1).
.EXAMPLE
  ./deploy-spa.ps1
#>
[CmdletBinding()]
param([switch]$SkipChecks)
$ErrorActionPreference = 'Stop'
$HH_NO_AUTOLOAD = $true
. (Join-Path $PSScriptRoot 'env.ps1')

Assert-HHTools 'aws', 'pnpm'
Assert-HHRepos
if (-not (Import-HHOutputs)) { Stop-HH 'AWS CLI is not signed in' }
if (-not $API_URL) { Stop-HH "familyledger-services-$ENV has no ApiGatewayUrl output (deploy services first)" }
if (-not $CLIENT_ID -or -not $DIST_ID) { Stop-HH "familyledger-core-$ENV outputs missing (deploy core first)" }
$callbackUrl = Get-HHStackParam "familyledger-core-$ENV" 'CognitoCallbackUrl'
$logoutUrl = Get-HHStackParam "familyledger-core-$ENV" 'CognitoLogoutUrl'
if (-not $callbackUrl -or -not $logoutUrl) { Stop-HH "cannot read the core stack's Cognito URLs" }
if (-not $callbackUrl.StartsWith("$CLOUDFRONT_URL/")) {
  Write-HHWarn "Cognito returns to $callbackUrl, not to ${CLOUDFRONT_URL}: sign-in works only from that origin (sprint-5-fresh-deploy.md 0.4)"
}

function Assert-SafeTsLiteral([string]$Label, [string]$Value, [string]$Pattern) {
  if ($Value -notmatch $Pattern) { Stop-HH "$Label contains unsafe or unexpected characters: $Value" }
}

$trimmedApiUrl = $API_URL.TrimEnd('/')
Assert-SafeTsLiteral 'API_URL' $trimmedApiUrl '^https://[a-zA-Z0-9._:/-]+$'
Assert-SafeTsLiteral 'COGNITO_DOMAIN' $COGNITO_DOMAIN '^https://[a-zA-Z0-9.-]+$'
Assert-SafeTsLiteral 'CLIENT_ID' $CLIENT_ID '^[a-zA-Z0-9-]+$'
Assert-SafeTsLiteral 'CognitoCallbackUrl' $callbackUrl '^https?://[a-zA-Z0-9.:/_-]+$'
Assert-SafeTsLiteral 'CognitoLogoutUrl' $logoutUrl '^https?://[a-zA-Z0-9.:/_-]+$'

$envFile = 'src/environments/environment.deploy.local.ts'
Push-Location $FRONTEND_DIR
try {
  Write-HHStep "Write gitignored $envFile for $ENV (removed after build)"
  try {
    $envContent = @"
import type { AppConfig } from '../app/core/config/models/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '$trimmedApiUrl',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$callbackUrl',
  logoutUrl: '$logoutUrl',
};
"@
    Write-HHUtf8 (Join-Path $FRONTEND_DIR $envFile) $envContent

    Write-HHStep 'Build'
    Invoke-HHNative { pnpm install --frozen-lockfile } 'pnpm install'
    if (-not $SkipChecks) {
      Invoke-HHNative { pnpm lint } 'pnpm lint'
      Invoke-HHNative { pnpm test } 'pnpm test'
    }
    Invoke-HHNative { pnpm exec ng build --configuration=deploy } 'pnpm build (deploy)'
  } finally {
    Remove-Item -Path $envFile -Force -ErrorAction SilentlyContinue
    Write-HHOk "$envFile removed"
  }

  $dist = 'dist/family-ledger-web/browser'
  if (-not (Test-Path (Join-Path $dist 'index.html'))) { Stop-HH "build output $dist/index.html not found" }

  Write-HHStep "Upload to s3://$SPA_BUCKET"
  Invoke-HHNative { aws s3 sync $dist "s3://$SPA_BUCKET" --region $REGION --delete --exclude 'index.html' `
      --cache-control 'public,max-age=31536000,immutable' --only-show-errors } 'aws s3 sync'
  Invoke-HHNative { aws s3 cp "$dist/index.html" "s3://$SPA_BUCKET/index.html" --region $REGION `
      --content-type 'text/html; charset=utf-8' --cache-control 'no-cache,no-store,must-revalidate' --only-show-errors } 'aws s3 cp index.html'
  Write-HHOk 'assets and index.html uploaded'
} finally { Pop-Location }

Write-HHStep 'Invalidate CloudFront'
$inv = Invoke-HHNative { aws cloudfront create-invalidation --distribution-id $DIST_ID --paths '/*' --query Invalidation.Id --output text } 'create-invalidation'
Write-HHOk "invalidation $inv started (a few minutes)"
Write-HHStep "SPA deployed: $CLOUDFRONT_URL"
