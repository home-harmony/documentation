# shellcheck shell=bash
#
# FamilyLedger deploy scripts — session variables and shared helpers (Bash 3.2+ / Zsh).
#
# Source it into your shell to get the variables the runbooks and smoke tests use:
#
#   source documentation/deployment/scripts/bash/env.sh
#
# The other scripts in this folder source it themselves. Override the defaults by exporting
# them first: REGION (us-east-1), ENV (dev), WORKSPACE (the folder that holds backend/,
# frontend-web/ and documentation/ side by side).
#
# Sets: WORKSPACE BACKEND_DIR SAM_DIR FRONTEND_DIR DOCS_DIR REGION ENV ACCOUNT_ID SPA_BUCKET
#       COGNITO_DOMAIN, and for the stacks that exist: USER_POOL_ID CLIENT_ID CLOUDFRONT_URL
#       API_URL EVENT_BUS_NAME DIST_ID DSQL_ID DSQL_ENDPOINT.
# Never prints or stores credentials. Sourcing it changes no shell options.

if [ -n "${BASH_SOURCE:-}" ]; then
  _hh_src="${BASH_SOURCE[0]}"
elif [ -n "${ZSH_VERSION:-}" ]; then
  eval '_hh_src="${(%):-%x}"'
else
  _hh_src="$0"
fi
HH_SCRIPTS_DIR="$(cd "$(dirname "$_hh_src")" && pwd)"
unset _hh_src

export WORKSPACE="${WORKSPACE:-$(cd "$HH_SCRIPTS_DIR/../../../.." && pwd)}"
export BACKEND_DIR="$WORKSPACE/backend"
export SAM_DIR="$BACKEND_DIR/infrastructure/sam"
export FRONTEND_DIR="$WORKSPACE/frontend-web"
export DOCS_DIR="$WORKSPACE/documentation"
export REGION="${REGION:-us-east-1}"
export ENV="${ENV:-dev}"

# Values the Sprint 5 release is expected to produce (sprint-5-fresh-deploy.md).
export EXPECTED_MIGRATIONS="${EXPECTED_MIGRATIONS:-46}"
export EXPECTED_TESTS_PASSED="${EXPECTED_TESTS_PASSED:-582}"
export EXPECTED_TESTS_IGNORED="${EXPECTED_TESTS_IGNORED:-68}"
export EXPECTED_PG_PASSED="${EXPECTED_PG_PASSED:-68}"
export COVERAGE_THRESHOLD="${COVERAGE_THRESHOLD:-95}"

# The 11 Lambda packages (14 binaries: ledger_service also builds ledger_events,
# debt_planner_service also builds debt_events, recurring_service also builds recurring_events).
# budget_service (B3+B4) & recurring_service (B1) are implemented; planning_service is Sprint 6 B5.
HH_LAMBDA_PACKAGES="migrate_runner cognito_pre_signup family_service accounts_service ledger_service debt_planner_service snapshot_worker exchange_rate_fetcher recurring_service budget_service planning_service"
HH_LAMBDA_BINARIES="accounts_service budget_service cognito_pre_signup debt_events debt_planner_service exchange_rate_fetcher family_service ledger_events ledger_service migrate_runner planning_service recurring_events recurring_service snapshot_worker"

# ── Output ──────────────────────────────────────────────────────────────────────────────
hh_step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
hh_info() { printf '    %s\n' "$*"; }
hh_ok()   { printf '    \033[32mOK\033[0m   %s\n' "$*"; }
hh_warn() { printf '    \033[33mWARN\033[0m %s\n' "$*" >&2; }
hh_err()  { printf '    \033[31mFAIL\033[0m %s\n' "$*" >&2; }
hh_die()  { hh_err "$*"; exit 1; }

# ── Guards ──────────────────────────────────────────────────────────────────────────────
hh_require() {  # hh_require <command>...
  local missing="" c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  [ -z "$missing" ] || hh_die "missing tools:$missing (see sprint-5-fresh-deploy.md A.1)"
}

hh_require_dev() {
  [ "$ENV" = "dev" ] || hh_die "this script only runs against ENV=dev (ENV is '$ENV')"
}

hh_require_repos() {
  local d
  for d in "$BACKEND_DIR" "$FRONTEND_DIR" "$DOCS_DIR"; do
    [ -d "$d/.git" ] || hh_die "not a git clone: $d (set WORKSPACE to the folder that holds the 3 repositories)"
  done
}

hh_confirm() {  # hh_confirm <prompt> <exact answer>
  local answer
  printf '\n%s\nType %s to continue: ' "$1" "$2" > /dev/tty
  read -r answer < /dev/tty
  [ "$answer" = "$2" ] || hh_die "not confirmed"
}

# ── AWS lookups ─────────────────────────────────────────────────────────────────────────
hh_account_id() {  # always asked again: the profile may have changed since env.sh was sourced
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" || { unset ACCOUNT_ID; return 1; }
  export ACCOUNT_ID
}

hh_none_to_empty() { [ "$1" = "None" ] && echo "" || echo "$1"; }

hh_stack_exists() {  # hh_stack_exists <stack>
  aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" >/dev/null 2>&1
}

hh_cfn_output() {  # hh_cfn_output <stack> <OutputKey>
  hh_none_to_empty "$(aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
    --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue | [0]" --output text 2>/dev/null)"
}

hh_stack_param() {  # hh_stack_param <stack> <ParameterKey>
  hh_none_to_empty "$(aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
    --query "Stacks[0].Parameters[?ParameterKey=='$2'].ParameterValue | [0]" --output text 2>/dev/null)"
}

hh_find_dsql_clusters() {  # prints the ids of live clusters tagged Project=FamilyLedger, Environment=$ENV
  # Prefixed locals: zsh runs the loop in this shell, and `status` is read-only there.
  local _hh_arn _hh_tags _hh_id _hh_status
  aws dsql list-clusters --region "$REGION" --query 'clusters[].arn' --output text | tr '\t' '\n' |
    while read -r _hh_arn; do
      [ -n "$_hh_arn" ] && [ "$_hh_arn" != "None" ] || continue
      _hh_tags="$(aws dsql list-tags-for-resource --resource-arn "$_hh_arn" --region "$REGION" \
        --query '[tags.Project, tags.Environment]' --output text 2>/dev/null || true)"
      [ "$_hh_tags" = "$(printf 'FamilyLedger\t%s' "$ENV")" ] || continue
      _hh_id="${_hh_arn##*/}"
      _hh_status="$(aws dsql get-cluster --identifier "$_hh_id" --region "$REGION" --query status --output text 2>/dev/null || true)"
      case "$_hh_status" in DELETING|DELETED|"") continue ;; esac
      echo "$_hh_id"
    done
}

hh_load_outputs() {  # sets the stack-derived variables for the stacks that exist
  hh_account_id || return 1
  # Start clean, so values from an environment that was torn down meanwhile are not reused.
  # DSQL_ID survives only when a script was given --dsql-id (HH_DSQL_ID_EXPLICIT=1).
  unset USER_POOL_ID CLIENT_ID CLOUDFRONT_URL DIST_ID EVENT_BUS_NAME API_URL DSQL_ENDPOINT
  [ -n "${HH_DSQL_ID_EXPLICIT:-}" ] || unset DSQL_ID
  export SPA_BUCKET="familyledger-spa-${ENV}-${ACCOUNT_ID}"
  export COGNITO_DOMAIN="https://familyledger-${ENV}-${ACCOUNT_ID}.auth.${REGION}.amazoncognito.com"
  if hh_stack_exists "familyledger-core-$ENV"; then
    export USER_POOL_ID="$(hh_cfn_output "familyledger-core-$ENV" CognitoUserPoolId)"
    export CLIENT_ID="$(hh_cfn_output "familyledger-core-$ENV" CognitoWebAppClientId)"
    export CLOUDFRONT_URL="$(hh_cfn_output "familyledger-core-$ENV" CloudFrontUrl)"
    export DIST_ID="$(hh_none_to_empty "$(aws cloudformation list-stack-resources --stack-name "familyledger-core-$ENV" \
      --region "$REGION" --query "StackResourceSummaries[?LogicalResourceId=='FamilyLedgerCdn'].PhysicalResourceId | [0]" \
      --output text)")"
  fi
  if hh_stack_exists "familyledger-data-$ENV"; then
    export EVENT_BUS_NAME="$(hh_cfn_output "familyledger-data-$ENV" EventBusName)"
    [ -n "${DSQL_ID:-}" ] || export DSQL_ID="$(hh_stack_param "familyledger-data-$ENV" DsqlClusterIdentifier)"
  fi
  if hh_stack_exists "familyledger-services-$ENV"; then
    export API_URL="$(hh_cfn_output "familyledger-services-$ENV" ApiGatewayUrl)"
  fi
  if [ -z "${DSQL_ID:-}" ]; then
    local found
    found="$(hh_find_dsql_clusters)"
    [ "$(printf '%s\n' "$found" | grep -c .)" = "1" ] && export DSQL_ID="$found"
  fi
  [ -z "${DSQL_ID:-}" ] || export DSQL_ENDPOINT="$DSQL_ID.dsql.$REGION.on.aws"
}

hh_show_session() {
  local v val
  for v in WORKSPACE REGION ENV ACCOUNT_ID DSQL_ID DSQL_ENDPOINT USER_POOL_ID CLIENT_ID CLOUDFRONT_URL API_URL \
           EVENT_BUS_NAME SPA_BUCKET DIST_ID; do
    val="$(printenv "$v" 2>/dev/null || true)"
    printf '    %-15s %s\n' "$v" "${val:-<not deployed>}"
  done
}

# When sourced interactively (not by another script), load and show the session.
if [ -z "${HH_NO_AUTOLOAD:-}" ]; then
  if command -v aws >/dev/null 2>&1 && hh_load_outputs; then
    hh_show_session
  else
    printf 'env.sh: AWS CLI missing or not signed in; only the folder variables are set.\n' >&2
  fi
fi
