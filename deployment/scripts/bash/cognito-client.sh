#!/usr/bin/env bash
# Checks or repairs the Cognito web app client against what the core stack deployed
# (smoke-tests.md "Verify the client after the revert"), and removes the smoke-test users.
#
# Usage: cognito-client.sh verify | repair | delete-test-users
#
#   verify             exit 1 unless: auth flows exactly ALLOW_USER_SRP_AUTH + ALLOW_REFRESH_TOKEN_AUTH,
#                      COGNITO among the identity providers, PreventUserExistenceErrors ENABLED,
#                      token revocation on, callback / logout URLs = the core stack parameters
#   repair             save the client's whole configuration, set those values back, apply it, verify
#   delete-test-users  delete smoke-alice@example.com and smoke-bob@example.com (smoke-tests.md §1)
#
# update-user-pool-client resets every setting it is not given; this script always sends the
# client's full saved configuration. A core redeploy without template changes does not repair drift.
set -euo pipefail
HH_NO_AUTOLOAD=1 source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

action="${1:-}"
case "$action" in
  verify|repair|delete-test-users) ;;
  -h|--help|"") sed -n '2,15p' "$0"; [ -n "$action" ] && exit 0 || exit 1 ;;
  *) hh_die "unknown action: $action" ;;
esac

hh_require aws jq
hh_load_outputs || hh_die "AWS CLI is not signed in"
[ -n "${USER_POOL_ID:-}" ] && [ -n "${CLIENT_ID:-}" ] || hh_die "familyledger-core-$ENV is not deployed"
callback_url="$(hh_stack_param "familyledger-core-$ENV" CognitoCallbackUrl)"
logout_url="$(hh_stack_param "familyledger-core-$ENV" CognitoLogoutUrl)"

UPDATABLE='{UserPoolId, ClientId, ClientName, RefreshTokenValidity, AccessTokenValidity, IdTokenValidity,
  TokenValidityUnits, ReadAttributes, WriteAttributes, ExplicitAuthFlows, SupportedIdentityProviders,
  CallbackURLs, LogoutURLs, DefaultRedirectURI, AllowedOAuthFlows, AllowedOAuthScopes,
  AllowedOAuthFlowsUserPoolClient, AnalyticsConfiguration, PreventUserExistenceErrors, EnableTokenRevocation,
  EnablePropagateAdditionalUserContextData, AuthSessionValidity, RefreshTokenRotation}
  | with_entries(select(.value != null))'

describe() {
  aws cognito-idp describe-user-pool-client --user-pool-id "$USER_POOL_ID" --client-id "$CLIENT_ID" \
    --region "$REGION" --query UserPoolClient --output json
}

verify() {  # note: called as `verify || ...`, where set -e is off, so every failure is checked here
  local client problems
  client="$(describe)" || hh_die "cannot read the app client (describe-user-pool-client failed)"
  [ -n "$client" ] || hh_die "describe-user-pool-client returned nothing"
  echo "$client" | jq '{flows: .ExplicitAuthFlows, idps: .SupportedIdentityProviders,
    existence: .PreventUserExistenceErrors, revocation: .EnableTokenRevocation,
    callbacks: .CallbackURLs, logouts: .LogoutURLs}'
  problems="$(echo "$client" | jq -r --arg cb "$callback_url" --arg lo "$logout_url" '
    [ (if ((.ExplicitAuthFlows // []) | sort) != ["ALLOW_REFRESH_TOKEN_AUTH", "ALLOW_USER_SRP_AUTH"]
         then "auth flows are \(.ExplicitAuthFlows // [])" else empty end),
      (if ((.SupportedIdentityProviders // []) | index("COGNITO")) == null
         then "COGNITO is not an identity provider" else empty end),
      (if .PreventUserExistenceErrors != "ENABLED"
         then "PreventUserExistenceErrors is \(.PreventUserExistenceErrors // "unset")" else empty end),
      (if .EnableTokenRevocation != true then "token revocation is off" else empty end),
      (if (.CallbackURLs // []) != [$cb] then "callback URLs are \(.CallbackURLs // []), core has [\($cb)]" else empty end),
      (if (.LogoutURLs // []) != [$lo] then "logout URLs are \(.LogoutURLs // []), core has [\($lo)]" else empty end)
    ] | .[]')" || hh_die "cannot check the app client (jq failed)"
  if [ -z "$problems" ]; then
    hh_ok "the app client matches the core stack"
    return 0
  fi
  while IFS= read -r line; do hh_err "$line"; done <<< "$problems"
  return 1
}

case "$action" in
  verify)
    hh_step "Verify the Cognito app client of familyledger-core-$ENV"
    verify || hh_die "drift found: run 'cognito-client.sh repair'"
    ;;
  repair)
    hh_require_dev
    hh_step "Repair the Cognito app client of familyledger-core-$ENV"
    fix_file="$(mktemp)"
    trap 'rm -f "$fix_file"' EXIT
    describe | jq --arg cb "$callback_url" --arg lo "$logout_url" "$UPDATABLE
      | .PreventUserExistenceErrors = \"ENABLED\" | .EnableTokenRevocation = true
      | .SupportedIdentityProviders = ((.SupportedIdentityProviders // []) + [\"COGNITO\"] | unique)
      | .ExplicitAuthFlows = [\"ALLOW_USER_SRP_AUTH\", \"ALLOW_REFRESH_TOKEN_AUTH\"]
      | .CallbackURLs = [\$cb] | .LogoutURLs = [\$lo]" > "$fix_file"
    aws cognito-idp update-user-pool-client --cli-input-json "file://$fix_file" --region "$REGION" >/dev/null
    hh_ok "client updated"
    verify || hh_die "still not matching after the repair"
    ;;
  delete-test-users)
    hh_require_dev
    hh_step "Delete the smoke-test users"
    for user in smoke-alice@example.com smoke-bob@example.com; do
      if aws cognito-idp admin-delete-user --user-pool-id "$USER_POOL_ID" --username "$user" --region "$REGION" 2>/dev/null; then
        hh_ok "deleted $user"
      else
        hh_info "$user does not exist"
      fi
    done
    ;;
esac
