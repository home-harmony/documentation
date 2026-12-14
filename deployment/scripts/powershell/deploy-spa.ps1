#Requires -Version 7.2
<#
.SYNOPSIS
  Builds the Angular SPA against the deployed stacks and publishes it (runbook §3 Step 8,
  sprint-5-fresh-deploy.md D.10). Also the routine way to ship a new SPA build (runbook §4.1B).
.DESCRIPTION
  Writes src/environments/environment.prod.ts from the stack outputs for the build and always
  restores it with `git checkout` afterwards, so no AWS identifier reaches Git. The SPA's
  callback and logout URLs are the ones the core stack was deployed with, so sign-in matches
  Cognito. Uploads hashed assets with a 1-year immutable cache, index.html with no-cache, then
  invalidates CloudFront.
.PARAMETER SkipChecks
  Run pnpm build only (skip pnpm lint and pnpm test, e.g. after gates.ps1).
.EXAMPLE
  ./deploy-spa.ps1
#>
[CmdletBinding()]
param([switch]$SkipChecks)
$ErrorActionPreference = 'Stop'
$HH_NO_AUTOLOAD = $true
. (Join-Path $PSScriptRoot 'env.ps1')

Assert-HHTools 'aws', 'pnpm', 'git'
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

$envFile = 'src/environments/environment.prod.ts'
Push-Location $FRONTEND_DIR
try {
  git diff --quiet -- $envFile
  if ($LASTEXITCODE -ne 0) { Stop-HH "$envFile has local changes; commit or discard them first" }

  Write-HHStep "Write $envFile for $ENV (restored after the build)"
  try {
    @"
import type { AppConfig } from '../app/core/config/models/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '$($API_URL.TrimEnd('/'))',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$callbackUrl',
  logoutUrl: '$logoutUrl',
};
"@ | Set-Content -Path $envFile -Encoding utf8

    Write-HHStep 'Build'
    Invoke-HHNative { pnpm install --frozen-lockfile } 'pnpm install'
    if (-not $SkipChecks) {
      Invoke-HHNative { pnpm lint } 'pnpm lint'
      Invoke-HHNative { pnpm test } 'pnpm test'
    }
    Invoke-HHNative { pnpm build } 'pnpm build'
  } finally {
    git checkout -- $envFile
    Write-HHOk "$envFile restored"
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
