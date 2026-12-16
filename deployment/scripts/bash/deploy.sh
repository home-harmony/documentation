#!/usr/bin/env bash
# Deploys FamilyLedger to AWS from zero, or resumes a deploy (sprint-5-fresh-deploy.md Part D,
# runbook §3 Steps 1–8, Gate 2 checklist §8.4 and §9).
#
# Usage: deploy.sh [--from <step>] [--only <step>] [--callback cloudfront|localhost]
#                  [--dsql-id <id>] [--yes] [--skip-spa-checks]
#
# Steps, in order (--from starts at one, --only runs one):
#   build     cargo lambda build of the 11 packages, sam validate --lint of the 3 templates
#   cluster   find the Aurora DSQL cluster tagged for this ENV, or create one; wait until ACTIVE
#   core      deploy familyledger-core-{env}; with --callback cloudfront (default) a second pass
#             points the Cognito callback and logout URLs at the CloudFront URL
#   data      deploy familyledger-data-{env}
#   migrate   invoke familyledger-migrate-{env}; expects EXPECTED_MIGRATIONS (48) applied
#   grants    create familyledger_app + familyledger_fx_writer DB roles, map IAM roles, grant tables
#   services  deploy familyledger-services-{env}
#   outputs   load the stack outputs, write backend/.env.{env}, check the API answers 401
#   checks    wiring checks: 6 schedules, fetcher retries + DLQ, 14 alarms, 5 queue mappings
#   fetch     first exchange-rate fetch, then a second one that must insert nothing
#   spa       deploy-spa.sh (build, upload to S3, invalidate CloudFront)
#
#   --dsql-id <id>     use this cluster (default: the data stack's, or the one tagged
#                      Project=FamilyLedger, Environment=$ENV; a new one when there is none)
#   --yes              deploy change sets without asking (default: sam asks for each stack)
#   --skip-spa-checks  pnpm build only, without lint and test (gates.sh ran them)
#
# Extra core parameters (e.g. the Google IdP client ID; client_secret is resolved from
# Secrets Manager familyledger/{env}/google-oauth) can be passed in CORE_EXTRA_PARAMS:
#   CORE_EXTRA_PARAMS="GoogleClientId=..." deploy.sh --only core
# The cluster identifier is passed with --parameter-overrides and never written to samconfig.
set -euo pipefail
HH_NO_AUTOLOAD=1 source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

STEPS="build cluster core data migrate grants services outputs checks fetch spa"
from=""; only=""; callback="cloudfront"; confirm_flag=""; spa_flags=""; explicit_dsql=""
while [ $# -gt 0 ]; do
  case "$1" in
    --from) shift; from="${1:?--from needs a step}" ;;
    --only) shift; only="${1:?--only needs a step}" ;;
    --callback) shift; callback="${1:?--callback needs cloudfront or localhost}" ;;
    --dsql-id) shift; explicit_dsql="${1:?--dsql-id needs a value}" ;;
    --yes) confirm_flag="--no-confirm-changeset" ;;
    --skip-spa-checks) spa_flags="--skip-checks" ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) hh_die "unknown option: $1" ;;
  esac
  shift
done
case "$callback" in cloudfront|localhost) ;; *) hh_die "--callback must be cloudfront or localhost" ;; esac
if [ "$callback" = "localhost" ] && [ "$ENV" != "dev" ]; then
  hh_die "--callback localhost is allowed only when ENV=dev (ENV is '$ENV')"
fi
for s in $from $only; do
  case " $STEPS " in *" $s "*) ;; *) hh_die "unknown step '$s' (steps: $STEPS)" ;; esac
done
# A DSQL_ID inherited from the shell may belong to a torn-down environment: only --dsql-id counts.
if [ -n "$explicit_dsql" ]; then
  export DSQL_ID="$explicit_dsql" HH_DSQL_ID_EXPLICIT=1
else
  unset DSQL_ID HH_DSQL_ID_EXPLICIT
fi

hh_require aws sam jq curl
hh_require_repos
hh_account_id || hh_die "AWS CLI is not signed in"
mkdir -p "$BACKEND_DIR/target"

# ── helpers ─────────────────────────────────────────────────────────────────────────────
sam_deploy() {  # sam_deploy <core|data|services> <template> <config> <overrides> [extra sam args...]
  local name="$1" template="$2" config="$3" overrides="$4"; shift 4
  (cd "$SAM_DIR" && sam deploy --template-file "$template" --config-file "$config" \
    --stack-name "familyledger-$name-$ENV" --s3-prefix "familyledger-$name-$ENV" --region "$REGION" \
    --parameter-overrides "$overrides" --no-fail-on-empty-changeset ${confirm_flag:+"$confirm_flag"} "$@")
}

need_dsql() {
  [ -n "${DSQL_ID:-}" ] || hh_load_outputs
  [ -n "${DSQL_ID:-}" ] || hh_die "no Aurora DSQL cluster found: run the 'cluster' step or pass --dsql-id"
  export DSQL_ENDPOINT="$DSQL_ID.dsql.$REGION.on.aws"
}

core_overrides() {  # core_overrides <base url>
  echo "Environment=$ENV CognitoCallbackUrl=$1/auth/callback CognitoLogoutUrl=$1/auth/logout${CORE_EXTRA_PARAMS:+ $CORE_EXTRA_PARAMS}"
}

run_sql() {  # run_sql <psql args...>   (as admin; uses psql, or Docker when psql is missing)
  if command -v psql >/dev/null 2>&1; then
    psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres -v ON_ERROR_STOP=1 "$@"
  else
    docker run --rm -e PGPASSWORD -e PGSSLMODE postgres:16-alpine \
      psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres -v ON_ERROR_STOP=1 "$@"
  fi
}

# ── steps ───────────────────────────────────────────────────────────────────────────────
step_build() {
  hh_require cargo-lambda
  cd "$BACKEND_DIR"
  for pkg in $HH_LAMBDA_PACKAGES; do cargo lambda build --release --arm64 --package "$pkg"; done
  for bin in $HH_LAMBDA_BINARIES; do
    [ -f "target/lambda/$bin/bootstrap" ] || hh_die "missing target/lambda/$bin/bootstrap"
  done
  hh_ok "15 binaries in target/lambda/"
  cd "$SAM_DIR"
  for t in template.yaml data-stream-template.yaml services-template.yaml; do
    sam validate -t "$t" --lint --region "$REGION"
  done
}

step_cluster() {
  if [ -z "${DSQL_ID:-}" ]; then
    DSQL_ID="$(hh_stack_param "familyledger-data-$ENV" DsqlClusterIdentifier)"
  fi
  if [ -z "${DSQL_ID:-}" ]; then
    local found count
    found="$(hh_find_dsql_clusters)"
    count="$(printf '%s\n' "$found" | grep -c . || true)"
    if [ "$count" -gt 1 ]; then
      hh_die "several clusters are tagged for $ENV: $(echo "$found" | tr '\n' ' ')— pass --dsql-id"
    elif [ "$count" -eq 1 ]; then
      DSQL_ID="$found"; hh_info "reusing the cluster tagged for $ENV: $DSQL_ID"
    else
      DSQL_ID="$(aws dsql create-cluster --region "$REGION" --tags "Environment=$ENV,Project=FamilyLedger" \
        --query identifier --output text)"
      hh_ok "created cluster $DSQL_ID (deletion protection on)"
    fi
  fi
  export DSQL_ID DSQL_ENDPOINT="$DSQL_ID.dsql.$REGION.on.aws" HH_DSQL_ID_EXPLICIT=1
  local status i
  for i in $(seq 1 80); do
    status="$(aws dsql get-cluster --identifier "$DSQL_ID" --region "$REGION" --query status --output text)"
    case "$status" in
      ACTIVE) hh_ok "cluster $DSQL_ID is ACTIVE"; return 0 ;;
      FAILED|DELETING|DELETED) hh_die "cluster $DSQL_ID is $status" ;;
    esac
    hh_info "cluster status $status, waiting ($i/80) ..."; sleep 15
  done
  hh_die "cluster $DSQL_ID did not become ACTIVE in 20 minutes"
}

step_core() {
  local base=""
  if [ ! -f "$BACKEND_DIR/target/lambda/cognito_pre_signup/bootstrap" ]; then
    hh_require cargo-lambda
    (cd "$BACKEND_DIR" && cargo lambda build --release --arm64 --package cognito_pre_signup)
  fi
  [ "$callback" = cloudfront ] && base="$(hh_cfn_output "familyledger-core-$ENV" CloudFrontUrl)"
  if [ -z "$base" ]; then
    if [ "$ENV" = "dev" ]; then
      base="http://localhost:4200"
    else
      hh_die "CloudFrontUrl missing in $ENV: first-pass localhost callback is disallowed outside dev; pass explicit CognitoCallbackUrl/CognitoLogoutUrl"
    fi
  fi
  hh_info "Cognito callback base: $base"
  sam_deploy core template.yaml samconfig.toml "$(core_overrides "$base")"
  if [ "$callback" = cloudfront ] && [ "$base" = "http://localhost:4200" ]; then
    base="$(hh_cfn_output "familyledger-core-$ENV" CloudFrontUrl)"
    [ -n "$base" ] || hh_die "core has no CloudFrontUrl output"
    hh_step "core, second pass: Cognito callback on $base (change set: the user pool client only)"
    sam_deploy core template.yaml samconfig.toml "$(core_overrides "$base")"
  fi
  hh_ok "core deployed; sign-in returns to $base"
}

step_data() {
  need_dsql
  if [ ! -f "$BACKEND_DIR/target/lambda/migrate_runner/bootstrap" ]; then
    hh_require cargo-lambda
    (cd "$BACKEND_DIR" && cargo lambda build --release --arm64 --package migrate_runner)
  fi
  sam_deploy data data-stream-template.yaml samconfig-data.toml "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID" \
    --capabilities CAPABILITY_NAMED_IAM
}

step_migrate() {
  local out="$BACKEND_DIR/target/migrate-response.json" err attempt
  for attempt in 1 2 3; do
    err="$(aws lambda invoke --function-name "familyledger-migrate-$ENV" --region "$REGION" \
      --cli-binary-format raw-in-base64-out --cli-read-timeout 900 --payload '{}' "$out" \
      --query FunctionError --output text)"
    cat "$out"; echo
    if [ "$err" = "None" ] && jq -e --argjson n "$EXPECTED_MIGRATIONS" \
         '.total_migrations == $n and (.applied_now + .already_applied) == $n and .active_async_jobs == 0' "$out" >/dev/null; then
      hh_ok "$(jq -r '"\(.total_migrations) migrations: \(.applied_now) applied now, \(.already_applied) already applied"' "$out")"
      rm -f "$out"; return 0
    fi
    if [ "$err" = "None" ] && jq -e '.total_migrations' "$out" >/dev/null 2>&1; then
      hh_die "unexpected migration result (expected $EXPECTED_MIGRATIONS); see runbook §4.6"
    fi
    hh_warn "attempt $attempt failed ($err); async indexes may still be building, retrying in 30 s"
    sleep 30
  done
  hh_die "migrate_runner failed 3 times: aws logs tail /aws/lambda/familyledger-migrate-$ENV --since 15m --region $REGION"
}

ensure_dsql_role() {  # ensure_dsql_role <pg_role>
  local pg_role="$1"
  if [ "$(run_sql -tAc "SELECT 1 FROM pg_roles WHERE rolname = '$pg_role'")" = "1" ]; then
    hh_info "role $pg_role exists"
  else
    run_sql -c "CREATE ROLE $pg_role WITH LOGIN;"
    hh_ok "role $pg_role created"
  fi
}

ensure_iam_mapping() {  # ensure_iam_mapping <pg_role> <iam_role_arn>
  local pg_role="$1" iam_arn="$2"
  if run_sql -tAc "SELECT * FROM sys.iam_pg_role_mappings" | grep -Fq "$iam_arn"; then
    hh_info "$pg_role is already mapped to $iam_arn"
  else
    run_sql -c "AWS IAM GRANT $pg_role TO '$iam_arn';"
    hh_ok "$pg_role mapped to $iam_arn"
  fi
}

step_grants() {
  need_dsql
  local service_role_arn="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-${ENV}"
  local worker_role_arn="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-worker-role-${ENV}"
  local fx_role_arn="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-fx-fetcher-role-${ENV}"
  command -v psql >/dev/null 2>&1 || docker info >/dev/null 2>&1 || hh_die "needs psql or a running Docker"
  PGPASSWORD="$(aws dsql generate-db-connect-admin-auth-token --region "$REGION" --hostname "$DSQL_ENDPOINT" --expires-in 300)"
  export PGPASSWORD PGSSLMODE=require   # 5-minute admin token, only in this process; unset below

  # One statement per call: Aurora DSQL runs each DDL / auth statement in its own transaction.
  ensure_dsql_role familyledger_app
  ensure_dsql_role familyledger_fx_writer
  ensure_iam_mapping familyledger_app "$service_role_arn"
  ensure_iam_mapping familyledger_app "$worker_role_arn"
  ensure_iam_mapping familyledger_fx_writer "$fx_role_arn"

  # exchange_rates: read-only for HTTP/workers; SELECT+INSERT only for dedicated exchange_rate_fetcher role.
  run_sql -c "REVOKE INSERT, UPDATE, DELETE ON TABLE exchange_rates FROM familyledger_app;"
  run_sql -c "GRANT SELECT ON TABLE exchange_rates TO familyledger_app;"
  run_sql -c "GRANT SELECT, INSERT ON TABLE exchange_rates TO familyledger_fx_writer;"
  # Append-only tables: SELECT + INSERT.
  run_sql -c "GRANT SELECT, INSERT ON TABLE debt_repayment_plans TO familyledger_app;"
  # Draft budget envelope replace-all (PUT /budget/{year}/{month}/envelopes; active budgets reject edits in domain).
  run_sql -c "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE budget_envelopes TO familyledger_app;"
  # Mutable / soft-deletable tables (never _sqlx_migrations); no DELETE: soft deletes only.
  run_sql -c "GRANT SELECT, INSERT, UPDATE ON TABLE family_families, family_members, family_invite_tokens, payment_accounts, account_balance_snapshots, ledger_categories, ledger_transactions, debt_loan_kinds, debt_loans, debt_loan_payments, recurring_payments, recurring_payment_records, budget_monthly_budgets, planning_savings_goals, goal_contributions TO familyledger_app;"
  run_sql -c "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE ON TABLES TO familyledger_app;"

  local mappings
  mappings="$(run_sql -tAc "SELECT * FROM sys.iam_pg_role_mappings")"
  for expected_arn in "$service_role_arn" "$worker_role_arn" "$fx_role_arn"; do
    echo "$mappings" | grep -Fq "$expected_arn" || hh_die "IAM mapping for $expected_arn is missing"
  done
  unset PGPASSWORD
  hh_ok "grants applied"
}

step_services() {
  need_dsql
  sam_deploy services services-template.yaml samconfig-services.toml \
    "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV"
}

step_outputs() {
  need_dsql
  hh_load_outputs
  [ -n "${API_URL:-}" ] && [ -n "${CLIENT_ID:-}" ] || hh_die "core or services outputs missing"
  cat > "$BACKEND_DIR/.env.$ENV" <<EOF
AWS_REGION=$REGION
ENVIRONMENT=$ENV

COGNITO_USER_POOL_ID=$USER_POOL_ID
COGNITO_CLIENT_ID=$CLIENT_ID
COGNITO_ISSUER=https://cognito-idp.$REGION.amazonaws.com/$USER_POOL_ID

API_GATEWAY_URL=$API_URL
CLOUDFRONT_URL=$CLOUDFRONT_URL

DSQL_CLUSTER_ID=$DSQL_ID
DSQL_ENDPOINT=$DSQL_ENDPOINT
DSQL_USER=familyledger_app
# admin is only for migrate_runner and Step 5 grants bootstrap:
DATABASE_URL=postgres://familyledger_app@${DSQL_ENDPOINT}:5432/postgres?sslmode=require

EVENT_BUS_NAME=$EVENT_BUS_NAME
EOF
  hh_ok "wrote backend/.env.$ENV (gitignored)"
  aws events describe-event-bus --name "$EVENT_BUS_NAME" --region "$REGION" >/dev/null ||
    hh_die "event bus $EVENT_BUS_NAME not found"
  hh_ok "event bus $EVENT_BUS_NAME"
  local code
  code="$(curl -s -o /dev/null --max-time 30 -w '%{http_code}' "${API_URL%/}/profile/families" || true)"
  [ "$code" = "401" ] && hh_ok "API without a token answers 401" || hh_die "API answered $code instead of 401"
  hh_show_session
}

step_checks() {
  local failures=0 name state cfg retries dest count role policies
  for name in debt-sweep recurring-sweep planning-sweep snapshot-sweep snapshot-month-close exchange-rate-fetch; do
    state="$(aws scheduler get-schedule --name "familyledger-$name-$ENV" --region "$REGION" --query State --output text 2>/dev/null || echo MISSING)"
    if [ "$state" = ENABLED ]; then hh_ok "schedule familyledger-$name-$ENV ENABLED"
    else hh_err "schedule familyledger-$name-$ENV is $state"; failures=$((failures + 1)); fi
  done

  cfg="$(aws lambda get-function-event-invoke-config --function-name "familyledger-exchange-rate-fetcher-$ENV" \
    --region "$REGION" --query '[MaximumRetryAttempts, DestinationConfig.OnFailure.Destination]' --output text 2>/dev/null ||
    printf 'MISSING\tMISSING')"
  retries="$(echo "$cfg" | cut -f1)"; dest="$(echo "$cfg" | cut -f2)"
  if [ "$retries" = 2 ] && case "$dest" in *familyledger-exchange-rate-fetch-dlq-$ENV) true ;; *) false ;; esac; then
    hh_ok "fetcher: 2 async retries, on-failure destination the fetch DLQ"
  else
    hh_err "fetcher event invoke config: retries=$retries destination=$dest"; failures=$((failures + 1))
  fi

  count="$(aws cloudwatch describe-alarms --alarm-name-prefix "familyledger-" --region "$REGION" \
    --query "length(MetricAlarms[?ends_with(AlarmName, '-$ENV')])" --output text 2>/dev/null || echo 0)"
  if [ "$count" = 14 ]; then hh_ok "14 CloudWatch alarms"
  else hh_err "$count CloudWatch alarms (expected 14)"; failures=$((failures + 1)); fi

  for name in ledger-events debt-events recurring-events planning-events snapshot-worker; do
    state="$(aws lambda list-event-source-mappings --function-name "familyledger-$name-$ENV" --region "$REGION" \
      --query 'EventSourceMappings[0].State' --output text 2>/dev/null || echo MISSING)"
    if [ "$state" = Enabled ]; then hh_ok "queue mapping of familyledger-$name-$ENV Enabled"
    else hh_err "queue mapping of familyledger-$name-$ENV is $state"; failures=$((failures + 1)); fi
  done

  role="$(aws scheduler get-schedule --name "familyledger-exchange-rate-fetch-$ENV" --region "$REGION" \
    --query Target.RoleArn --output text 2>/dev/null | awk -F/ '{print $NF}' || true)"
  policies=""
  if [ -n "$role" ]; then
    for p in $(aws iam list-role-policies --role-name "$role" --query PolicyNames --output text 2>/dev/null || true); do
      policies="$policies $(aws iam get-role-policy --role-name "$role" --policy-name "$p" --query PolicyDocument --output json)"
    done
  fi
  if echo "$policies" | grep -q 'sqs:SendMessage'; then
    hh_ok "fetch schedule role may send to its DLQ"
  else
    hh_warn "fetch schedule role has no sqs:SendMessage: record it (sprint-5-fresh-deploy.md D.8), do not patch the role"
  fi
  [ "$failures" -eq 0 ] || hh_die "$failures wiring check(s) failed"
}

step_fetch() {
  local out="$BACKEND_DIR/target/fx-fetch.json" err run
  for run in first second; do
    err="$(aws lambda invoke --function-name "familyledger-exchange-rate-fetcher-$ENV" --region "$REGION" \
      --cli-binary-format raw-in-base64-out --cli-read-timeout 300 --payload '{"job":"daily_fetch"}' "$out" \
      --query FunctionError --output text)"
    hh_info "$run fetch: $(cat "$out")"
    [ "$err" = "None" ] || hh_die "fetch failed: aws logs tail /aws/lambda/familyledger-exchange-rate-fetcher-$ENV --since 10m --region $REGION"
    if [ "$run" = first ]; then
      jq -e '.bnm_inserted > 0 and .ecb_inserted > 0' "$out" >/dev/null ||
        hh_warn "a provider inserted 0 rows (normal only if this date was fetched before)"
    else
      jq -e '.bnm_inserted == 0 and .ecb_inserted == 0' "$out" >/dev/null &&
        hh_ok "second fetch inserted nothing (insert-only)" || hh_warn "second fetch inserted rows"
    fi
  done
  rm -f "$out"
}

step_spa() {
  "$HH_SCRIPTS_DIR/deploy-spa.sh" ${spa_flags:+"$spa_flags"}
}

# ── run ─────────────────────────────────────────────────────────────────────────────────
hh_step "Deploy FamilyLedger $ENV to account $ACCOUNT_ID ($REGION), Cognito callback on $callback"
started=false
[ -n "$from$only" ] || started=true
for s in $STEPS; do
  if [ -n "$only" ]; then [ "$s" = "$only" ] || continue
  elif ! $started; then [ "$s" = "$from" ] && started=true || continue
  fi
  hh_step "Step $s"
  "step_$s"
done
hh_step "Deploy finished. Next: smoke tests (smoke-tests.md §1–§2E), then browser checks at ${CLOUDFRONT_URL:-the CloudFront URL}"
