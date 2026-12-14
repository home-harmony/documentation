#!/usr/bin/env bash
# Deletes the FamilyLedger dev environment (sprint-5-fresh-deploy.md Part C, runbook §5).
# ALL dev DATA IS LOST: stacks, Cognito users, the SPA bucket, the Aurora DSQL cluster, Lambda logs.
#
# Usage: teardown.sh [--keep-cluster] [--dsql-id <id>] [--yes]
#
#   --keep-cluster   delete the stacks but keep the Aurora DSQL cluster (then drop its tables as in
#                    Sprint 4 checklist §5A before the next deploy)
#   --dsql-id <id>   the cluster to delete, when it cannot be found from the data stack or its tags
#   --yes            do not ask to type the account id (for a run you have already checked)
#
# Order: services -> data -> empty SPA bucket -> core -> DSQL cluster -> Lambda log groups -> verify.
# Runs only with ENV=dev. Leaves the aws-sam-cli-managed-default stack (sam deploy reuses it).
set -euo pipefail
HH_NO_AUTOLOAD=1 source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

keep_cluster=false; assume_yes=false; dsql_ids=""   # an inherited DSQL_ID is ignored: only --dsql-id
while [ $# -gt 0 ]; do
  case "$1" in
    --keep-cluster) keep_cluster=true ;;
    --dsql-id) shift; dsql_ids="${1:?--dsql-id needs a value}" ;;
    --yes) assume_yes=true ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) hh_die "unknown option: $1" ;;
  esac
  shift
done

hh_require aws sam jq
hh_require_dev
hh_account_id || hh_die "AWS CLI is not signed in"

delete_stack() {  # delete_stack <stack>
  if hh_stack_exists "$1"; then
    hh_info "deleting $1 ..."
    sam delete --stack-name "$1" --region "$REGION" --no-prompts
    hh_ok "$1 deleted"
  else
    hh_info "$1 does not exist"
  fi
}

hh_step "C.1 What exists in account $ACCOUNT_ID, region $REGION"
aws cloudformation list-stacks --region "$REGION" \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED \
  --query "StackSummaries[?starts_with(StackName, 'familyledger-') && ends_with(StackName, '-$ENV')].[StackName,StackStatus]" --output table
if ! $keep_cluster && [ -z "$dsql_ids" ]; then
  # The data stack names the cluster it was deployed with; tagged clusters cover a half-deployed environment.
  from_stack="$(hh_stack_param "familyledger-data-$ENV" DsqlClusterIdentifier)"
  from_tags="$(hh_find_dsql_clusters)"
  dsql_ids="$(printf '%s\n%s\n' "$from_stack" "$from_tags" | { grep -v -e '^<' -e '^$' || true; } | sort -u | tr '\n' ' ')"
fi
all_clusters="$(aws dsql list-clusters --region "$REGION" --query 'clusters[].identifier' --output text)"
if $keep_cluster; then
  hh_info "Aurora DSQL cluster(s) kept: ${all_clusters:-none}"
else
  hh_info "Aurora DSQL cluster(s) to delete: ${dsql_ids:-none found}"
  other=""
  for c in $all_clusters; do
    case " $dsql_ids " in *" $c "*) ;; *) other="$other$c " ;; esac
  done
  [ -z "$other" ] || hh_warn "other clusters in the region are left alone: $other(pass --dsql-id to delete one of them)"
fi

if ! $assume_yes; then
  hh_confirm "This deletes the FamilyLedger $ENV environment and all its data in account $ACCOUNT_ID ($REGION)." \
    "$ACCOUNT_ID"
fi

hh_step "C.2 Delete services, then data"
delete_stack "familyledger-services-$ENV"
delete_stack "familyledger-data-$ENV"

hh_step "C.3 Empty the SPA bucket, delete core"
bucket="familyledger-spa-${ENV}-${ACCOUNT_ID}"
if aws s3api head-bucket --bucket "$bucket" --region "$REGION" >/dev/null 2>&1; then
  aws s3 rm "s3://$bucket" --recursive --region "$REGION" --only-show-errors
  aws s3api list-object-versions --bucket "$bucket" --region "$REGION" --output json |
    jq -r '((.Versions // []) + (.DeleteMarkers // []))[] | [.Key, .VersionId] | @tsv' |
    while IFS=$'\t' read -r key version_id; do
      aws s3api delete-object --bucket "$bucket" --key "$key" --version-id "$version_id" --region "$REGION" >/dev/null
    done
  hh_ok "$bucket emptied (objects, versions, delete markers)"
else
  hh_info "$bucket does not exist"
fi
delete_stack "familyledger-core-$ENV"

if ! $keep_cluster; then
  hh_step "C.4 Delete the Aurora DSQL cluster"
  for id in $dsql_ids; do
    aws dsql update-cluster --identifier "$id" --no-deletion-protection-enabled --region "$REGION" >/dev/null
    aws dsql delete-cluster --identifier "$id" --region "$REGION" >/dev/null
    hh_ok "$id: deletion started (status DELETING)"
  done
  [ -n "$dsql_ids" ] || hh_info "no cluster to delete"
fi

hh_step "C.5 Lambda log groups (/aws/lambda/familyledger-*-$ENV)"
aws logs describe-log-groups --log-group-name-prefix "/aws/lambda/familyledger-" --region "$REGION" \
  --query "logGroups[].logGroupName" --output text | tr '\t' '\n' | while read -r group; do
    case "$group" in */familyledger-*-"$ENV") ;; *) continue ;; esac   # only this environment's functions
    aws logs delete-log-group --log-group-name "$group" --region "$REGION"
    hh_ok "deleted $group"
  done

hh_step "C.6 Verify nothing is left"
leftovers=0
stacks="$(aws cloudformation list-stacks --region "$REGION" \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED DELETE_IN_PROGRESS \
  --query "StackSummaries[?starts_with(StackName, 'familyledger-') && ends_with(StackName, '-$ENV')].[StackName,StackStatus]" --output text)"
if [ -n "$stacks" ]; then hh_err "stacks left: $stacks"; leftovers=$((leftovers + 1)); else hh_ok "no familyledger-*-$ENV stacks"; fi
buses="$(aws events list-event-buses --region "$REGION" --query "EventBuses[?Name == 'familyledger-events-$ENV'].Name" --output text)"
if [ -n "$buses" ]; then hh_err "event bus left: $buses"; leftovers=$((leftovers + 1)); else hh_ok "no familyledger-events-$ENV bus"; fi
pools="$(aws cognito-idp list-user-pools --max-results 60 --region "$REGION" --query "UserPools[?Name == 'familyledger-users-$ENV'].Name" --output text)"
if [ -n "$pools" ]; then hh_err "user pool left: $pools"; leftovers=$((leftovers + 1)); else hh_ok "no familyledger-users-$ENV user pool"; fi
for id in $(aws dsql list-clusters --region "$REGION" --query 'clusters[].identifier' --output text); do
  hh_info "cluster $id: $(aws dsql get-cluster --identifier "$id" --region "$REGION" --query status --output text)"
done

[ "$leftovers" -eq 0 ] || hh_die "fix the leftovers above before deploying (a DELETE_FAILED stack: see describe-stack-events)"
hh_step "Teardown complete. Next: deploy.sh"
