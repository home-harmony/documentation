#!/usr/bin/env bash
# Builds the Angular SPA against the deployed stacks and publishes it (runbook §3 Step 8,
# sprint-5-fresh-deploy.md D.10). Also the routine way to ship a new SPA build (runbook §4.1B).
#
# Usage: deploy-spa.sh [--skip-checks]
#
#   --skip-checks   run pnpm build only (skip pnpm lint and pnpm test, e.g. after gates.sh)
#
# Writes src/environments/environment.prod.ts from the stack outputs for the build and always
# restores it with `git checkout` afterwards, so no AWS identifier reaches Git. The SPA's
# callback and logout URLs are the ones the core stack was deployed with, so sign-in matches
# Cognito. Uploads hashed assets with a 1-year immutable cache, index.html with no-cache,
# then invalidates CloudFront.
set -euo pipefail
HH_NO_AUTOLOAD=1 source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

skip_checks=false
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-checks) skip_checks=true ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) hh_die "unknown option: $1" ;;
  esac
  shift
done

hh_require aws pnpm git
hh_require_repos
hh_load_outputs || hh_die "AWS CLI is not signed in"
[ -n "${API_URL:-}" ] || hh_die "familyledger-services-$ENV has no ApiGatewayUrl output (deploy services first)"
[ -n "${CLIENT_ID:-}" ] && [ -n "${DIST_ID:-}" ] || hh_die "familyledger-core-$ENV outputs missing (deploy core first)"
callback_url="$(hh_stack_param "familyledger-core-$ENV" CognitoCallbackUrl)"
logout_url="$(hh_stack_param "familyledger-core-$ENV" CognitoLogoutUrl)"
[ -n "$callback_url" ] && [ -n "$logout_url" ] || hh_die "cannot read the core stack's Cognito URLs"
case "$callback_url" in
  "$CLOUDFRONT_URL"/*) ;;
  *) hh_warn "Cognito returns to $callback_url, not to $CLOUDFRONT_URL: sign-in works only from that origin (sprint-5-fresh-deploy.md 0.4)" ;;
esac

env_file="src/environments/environment.prod.ts"
cd "$FRONTEND_DIR"
git diff --quiet -- "$env_file" || hh_die "$env_file has local changes; commit or discard them first"
restore_env() { git -C "$FRONTEND_DIR" checkout -- "$env_file"; }
trap restore_env EXIT

hh_step "Write $env_file for $ENV (restored after the build)"
cat > "$env_file" <<EOF
import type { AppConfig } from '../app/core/config/models/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '${API_URL%/}',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$callback_url',
  logoutUrl: '$logout_url',
};
EOF

hh_step "Build"
pnpm install --frozen-lockfile
if ! $skip_checks; then
  pnpm lint
  pnpm test
fi
pnpm build
dist="dist/family-ledger-web/browser"
[ -f "$dist/index.html" ] || hh_die "build output $dist/index.html not found"
restore_env
hh_ok "$env_file restored"

hh_step "Upload to s3://$SPA_BUCKET"
aws s3 sync "$dist" "s3://$SPA_BUCKET" --region "$REGION" --delete --exclude "index.html" \
  --cache-control "public,max-age=31536000,immutable" --only-show-errors
aws s3 cp "$dist/index.html" "s3://$SPA_BUCKET/index.html" --region "$REGION" \
  --content-type "text/html; charset=utf-8" --cache-control "no-cache,no-store,must-revalidate" --only-show-errors
hh_ok "assets and index.html uploaded"

hh_step "Invalidate CloudFront"
inv="$(aws cloudfront create-invalidation --distribution-id "$DIST_ID" --paths "/*" --query Invalidation.Id --output text)"
hh_ok "invalidation $inv started (a few minutes)"
hh_step "SPA deployed: $CLOUDFRONT_URL"
