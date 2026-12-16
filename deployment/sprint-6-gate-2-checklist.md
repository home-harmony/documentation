# Sprint 6 — Gate 2 Workstation Checklist (dev)

Step-by-step list for the Sprint 6 Gate 2 items that need a workstation with Docker, AWS SAM CLI, `cargo-lambda`, `cargo-llvm-cov`, and AWS access ([`sprint_6_plan.md` §6](../roadmap/sprint-6/sprint_6_plan.md), slice **B6**). It follows the [Sprint 5 checklist](./sprint-5-gate-2-checklist.md); the differences are the Sprint 6 upgrade path ([runbook §4.4C](./aws-deployment-and-teardown.md#44c-upgrading-a-sprint-5-environment-to-sprint-6)), the three new HTTP services (`recurring_service`, `budget_service`, `planning_service`) and two new choreography workers (`recurring_events`, `planning_events`), the security hardening from [Phase 2–3](../security/2026-12-15-security-audit-and-remediation-plan.md#4-phased-remediation-plan) (`FamilyLedgerWorkerRole`, `FamilyLedgerFxFetcherRole` / `familyledger_fx_writer`, `DELETE` grant on `budget_envelopes`), and the Sprint 6 smoke tests ([`smoke-tests.md` §2E](./smoke-tests.md#2e-sprint-6-recurring-payments-loan-bound-insurance-monthly-budget-tds--savings-goals)).

> [!TIP]
> **Scripted alternative:** The [deploy scripts](./scripts/README.md) (`gates`, `teardown`, `deploy`, `cognito-client`) automate §§2–9 in both PowerShell (`deployment/scripts/powershell/`) and Bash/Zsh (`deployment/scripts/bash/`). When a script and the main runbook disagree, [`aws-deployment-and-teardown.md`](./aws-deployment-and-teardown.md) wins.

| # | Item | Section |
| :--- | :--- | :--- |
| 1 | Sprint 5 close-out (`W0`), if still wanted | §0 |
| 2 | Prepare the machine and pull `feature/sprint-6` | §1 |
| 3 | Offline gates (fmt, clippy, workspace tests, 5 PG16 suites) | §2 |
| 4 | Domain coverage report | §3 |
| 5 | `sam validate --lint` (3 templates) | §4 |
| 6 | ARM64 builds (11 packages → 15 binaries) | §5 |
| 7 | Drain the event queues, re-create the dev DSQL schema | §6 |
| 8 | Deploy `core` and `data`, run 48 migrations, apply grants | §7 |
| 9 | Deploy `services` and run wiring checks | §8 |
| 10 | First exchange-rate fetch | §9 |
| 11 | Smoke tests (§1, §2, §2C, §2D, §2E, logs/DLQs/sweeps, cleanup) | §10 |
| 12 | Record the results | §11 |

Commands below are Bash / Zsh; PowerShell equivalents are in [`aws-deployment-and-teardown.md`](./aws-deployment-and-teardown.md), [`smoke-tests.md`](./smoke-tests.md), and [`deployment/scripts/powershell/`](./scripts/powershell/). Stop at the first step that does not give the expected result and report it; do not continue to the deploy steps with a red gate.

---

## 0. Sprint 5 verification (`W0`) — decide first

[`sprint_6_plan.md` §3](../roadmap/sprint-6/sprint_6_plan.md#3-workstream-0--sprint-5-verification-on-main-human-parallel) left `W0` (redeploy from `main`, browser checks 4–9, Invite Member RU/EN check, smoke-test user cleanup, Cognito client verify) open. Since Sprint 6 B0–B5 modified baseline migrations in place and §6 recreates the `dev` schema:

- **Either run `W0` first** from `main` before §6 drops the Sprint 5 schema (and land any findings on `feature/sprint-6`);
- **Or mark `W0` superseded** by the Sprint 6 `dev` deploy + smoke tests (§10) and record that decision in [`sprint_6_plan.md` §10](../roadmap/sprint-6/sprint_6_plan.md#10-execution-tracker).

---

## 1. Prepare the machine

### 1.1 Tools

As [`sprint-5-fresh-deploy.md` §A.1](./sprint-5-fresh-deploy.md#a1-install-the-tools): `git`, `cargo`, Docker, `aws`, `sam`, `cargo-lambda`, `zig`, `cargo-llvm-cov`, `psql` (optional — scripts fall back to `postgres:16-alpine` via Docker), `jq`, `curl`, `uuidgen` (or PowerShell `[guid]::NewGuid()`), plus `node` ≥ 22 and `pnpm` if building the SPA.

### 1.2 AWS credentials

```bash
aws sts get-caller-identity      # deployer identity (permissions: aws-deployment-and-teardown.md §2.2)
```

### 1.3 Repositories

```bash
cd <workspace>
for r in backend documentation frontend-web; do
  git -C "$r" fetch origin
  git -C "$r" checkout feature/sprint-6
  git -C "$r" pull --ff-only
  git -C "$r" log --oneline -1
done
```

Expected: `git status` clean across all three clones on `feature/sprint-6`.

### 1.4 Session variables

Load all directory, region, stack, and DSQL session variables via [`env`](./scripts/README.md):

```bash
source documentation/deployment/scripts/bash/env.sh
```

PowerShell:

```powershell
. documentation/deployment/scripts/powershell/env.ps1
```

---

## 2. Offline gates

```bash
cd "$BACKEND_DIR"
export SQLX_OFFLINE=true
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

Expected: no fmt diff; clippy `0 warnings`; tests **772 passed, 0 failed, 91 ignored** (sum over all `test result:` lines), including `spec_traceability` (9), `module_boundaries` (7), and `event_wire_format` (4). *(Note: on Windows inside a proxy sandbox, set `NO_PROXY=127.0.0.1,localhost` for `exchange_rates::tests`, and use `-j 2` if parallel MSVC linking hits memory pressure.)*

PostgreSQL 16 suites (Docker running; they start their own containers):

```bash
cargo test -p infrastructure -- --ignored --test-threads=1                                # 73 passed
cargo test -p ledger_service --test ledger_events_pg -- --ignored --test-threads=1         # 7 passed
cargo test -p debt_planner_service --test debt_events_pg -- --ignored --test-threads=1    # 6 passed
cargo test -p recurring_service --test recurring_events_pg -- --ignored --test-threads=1  # 3 passed
cargo test -p planning_service --test planning_events_pg -- --ignored --test-threads=1    # 2 passed
```

Expected: **91 passed, 0 failed** (`migrations_pg` checks **48** migrations / **30** async indexes / **16** system categories / **11** system loan kinds).

*(Scripted equivalent for §§2–5: `./documentation/deployment/scripts/bash/gates.sh --skip-frontend` or `./documentation/deployment/scripts/powershell/gates.ps1 -SkipFrontend`.)*

---

## 3. Coverage report

```bash
cd "$BACKEND_DIR"
SQLX_OFFLINE=true cargo llvm-cov -p domain --summary-only > target/llvm-cov-domain-summary.txt
```

Check the **Lines** column for the threshold files (`≥ 95.00 %`):

| File | Verified (2026-12-16) | Threshold |
| :--- | ---: | ---: |
| `debt/repayment/mod.rs` | **96.01 %** (426 lines, 17 missed) | ≥ 95.00 % |
| `fx/mod.rs` | **99.25 %** (133 lines, 1 missed) | ≥ 95.00 % |
| `budget/evaluation.rs` | 94.31 % (527 lines, 30 missed) | — *(also covered in `budget_service` Layer 2b)* |
| `planning/savings_goal.rs` | 97.16 % (352 lines, 10 missed) | — |
| `planning/progress.rs` | 93.08 % (159 lines, 11 missed) | — |
| `recurring/recurring_payment.rs` | 98.32 % (416 lines, 7 missed) | — |
| `domain` TOTAL | 87.58 % (10,500 lines, 1,304 missed) | — |

Below threshold on `debt/repayment/mod.rs` or `fx/mod.rs`: stop and report the uncovered lines; do not lower the threshold.

---

## 4. `sam validate --lint` (3 templates)

```bash
cd "$SAM_DIR"
sam validate -t template.yaml --lint --region "$REGION"
sam validate -t data-stream-template.yaml --lint --region "$REGION"
sam validate -t services-template.yaml --lint --region "$REGION"
```

Expected for each: `… is a valid SAM Template` with zero cfn-lint `E…` errors.

---

## 5. ARM64 builds (11 packages → 15 binaries)

```bash
cd "$BACKEND_DIR"
for pkg in migrate_runner cognito_pre_signup family_service accounts_service \
           ledger_service debt_planner_service snapshot_worker exchange_rate_fetcher \
           recurring_service budget_service planning_service; do
  cargo lambda build --release --arm64 --package "$pkg" || { echo "FAILED: $pkg"; break; }
done

ls target/lambda/
# expected 15 folders:
#   accounts_service  budget_service       cognito_pre_signup  debt_events         debt_planner_service
#   exchange_rate_fetcher  family_service  ledger_events       ledger_service      migrate_runner
#   planning_events   planning_service     recurring_events    recurring_service   snapshot_worker
```

On macOS/Linux, confirm `file target/lambda/*/bootstrap` shows `ELF 64-bit LSB executable, ARM aarch64` for every binary.

---

## 6. Drain the queues, re-create the dev DSQL schema

**Why:** Sprint 6 B0–B5 edited existing baseline migrations in place (`IMP-0`, [runbook §4.4C](./aws-deployment-and-teardown.md#44c-upgrading-a-sprint-5-environment-to-sprint-6)); `migrate_runner` would fail checksum verification against a Sprint 5 schema. **This deletes all dev data.** Never run on `staging` / `prod`.

### 6.1 Drain queues

```bash
cfn_output() { aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text; }
for key in LedgerEventsQueueUrl LedgerEventsDeadLetterQueueUrl \
           DebtEventsQueueUrl DebtEventsDeadLetterQueueUrl \
           SnapshotEventsQueueUrl SnapshotEventsDeadLetterQueueUrl; do
  url="$(cfn_output "familyledger-services-$ENV" "$key")"
  [ -z "$url" ] || [ "$url" = "None" ] && { echo "$key -> (no output)"; continue; }
  echo "$key -> $(aws sqs get-queue-attributes --queue-url "$url" --attribute-names ApproximateNumberOfMessages \
    --query Attributes.ApproximateNumberOfMessages --output text --region "$REGION")"
done
```

Expected: every queue `0`. Purge any leftover DLQ messages before dropping the schema.

### 6.2 Re-create schema (or fresh teardown + deploy)

Follow [Sprint 4 checklist §5A](./sprint-4-gate-2-checklist.md#5a-keep-the-cluster-drop-the-tables-default) to drop all 18 tables + `_sqlx_migrations` (`SELECT count(*) FROM _sqlx_migrations;` shows **46** on a Sprint 5 schema) with an ephemeral 5-minute token (`--expires-in 300`), **or** recreate cleanly from zero with [`teardown` + `deploy`](./scripts/README.md). Never write `DsqlClusterIdentifier` into `samconfig-*.toml`; pass it via `--parameter-overrides`.

---

## 7. Deploy `core` and `data`, run 48 migrations, apply grants

### 7.1 `core`

```bash
cd "$SAM_DIR"
# On a fresh stack, deploy once first to create CloudFrontUrl, then pass it on pass 2 (automated by deploy.{sh,ps1}):
CLOUDFRONT_URL="$(aws cloudformation describe-stacks --stack-name "familyledger-core-$ENV" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='CloudFrontUrl'].OutputValue" --output text)"
sam deploy --template-file template.yaml --config-file samconfig.toml --stack-name "familyledger-core-$ENV" \
  --capabilities CAPABILITY_NAMED_IAM --parameter-overrides "Environment=$ENV CognitoCallbackUrl=$CLOUDFRONT_URL/auth/callback CognitoLogoutUrl=$CLOUDFRONT_URL/auth/logout" \
  --no-fail-on-empty-changeset
```

Expected: applies Phase 2 hardening (`DisallowLocalhostCallbacksOutsideDev` rule, narrowed CloudFront CSP `img-src 'self' data:` and exact Cognito origin, `RefreshTokenRotation`, `DenyInsecureTransport` on the SPA bucket, `CognitoPreSignUpLogGroup`). Remember: `deploy.{sh,ps1}` handles the two-pass callback update automatically when creating a brand-new stack.

### 7.2 `data`

```bash
cd "$SAM_DIR"
sam deploy --template-file data-stream-template.yaml --config-file samconfig-data.toml \
  --stack-name "familyledger-data-$ENV" --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID" --no-fail-on-empty-changeset
```

Expected: updates `migrate_runner` and provisions `FamilyLedgerWorkerRole` + `FamilyLedgerFxFetcherRole` (`WorkerRoleArn` / `FxFetcherRoleArn` exports).

### 7.3 Run migrations

```bash
cd "$BACKEND_DIR"
aws lambda invoke --function-name "familyledger-migrate-$ENV" --region "$REGION" \
  --log-type Tail --cli-binary-format raw-in-base64-out --cli-read-timeout 900 \
  --payload '{}' target/migrate-response.json
cat target/migrate-response.json; rm -f target/migrate-response.json
```

Expected:

```json
{"message":"Schema migrations completed successfully","total_migrations":48,"applied_now":48,"already_applied":0,"active_async_jobs":0}
```

### 7.4 Apply least-privilege grants (`familyledger_app` & `familyledger_fx_writer`)

Follow [runbook Step 5](./aws-deployment-and-teardown.md#step-5-bootstrap-least-privilege-aurora-dsql-roles-familyledger_app--familyledger_fx_writer) (`--expires-in 300`, 1 SQL statement per transaction):
- `familyledger_app` mapped to `familyledger-service-role-$ENV` and `familyledger-worker-role-$ENV`
- `familyledger_fx_writer` mapped to `familyledger-fx-fetcher-role-$ENV`
- `SELECT, INSERT ON TABLE exchange_rates TO familyledger_fx_writer` (`SELECT` only for `familyledger_app`)
- `SELECT, INSERT ON TABLE debt_repayment_plans TO familyledger_app`
- `SELECT, INSERT, UPDATE, DELETE ON TABLE budget_envelopes TO familyledger_app` (new in Sprint 6 for draft replace-all)
- `SELECT, INSERT, UPDATE ON TABLE ...` across the remaining 15 mutable tables (including `recurring_payments`, `recurring_payment_records`, `budget_monthly_budgets`, `planning_savings_goals`, `goal_contributions`)

Verify `SELECT * FROM sys.iam_pg_role_mappings;` shows all 3 IAM role ARNs, then clear `PGPASSWORD`.

---

## 8. Deploy `services` and run wiring checks

### 8.1 Deploy `services`

```bash
cd "$SAM_DIR"
sam deploy --template-file services-template.yaml --config-file samconfig-services.toml \
  --stack-name "familyledger-services-$ENV" \
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV" \
  --no-fail-on-empty-changeset
```

Expected: **61** HTTP routes across 7 HTTP Lambdas (`family_service`, `accounts_service`, `ledger_service`, `debt_planner_service`, `recurring_service`, `budget_service`, `planning_service`) + 6 worker/scheduled Lambdas (`snapshot_worker`, `ledger_events`, `debt_events`, `recurring_events`, `planning_events`, `exchange_rate_fetcher`), SQS queues/DLQs, EventBridge rules, **6** schedules, **14** CloudWatch alarms, and explicit LogGroups.

Reload session outputs (`source documentation/deployment/scripts/bash/env.sh` or `. documentation/deployment/scripts/powershell/env.ps1`) and confirm `curl -s -o /dev/null -w '%{http_code}\n' "${API_URL%/}/profile/families"` returns `401`.

### 8.2 Wiring checks

```bash
aws scheduler list-schedules --name-prefix "familyledger-" --region "$REGION" --query "Schedules[].[Name,State]" --output table
# expected 6 ENABLED schedules:
#   familyledger-debt-sweep-dev, familyledger-recurring-sweep-dev, familyledger-planning-sweep-dev,
#   familyledger-snapshot-sweep-dev, familyledger-snapshot-month-close-dev, familyledger-exchange-rate-fetch-dev

aws cloudwatch describe-alarms --alarm-name-prefix "familyledger-" --region "$REGION" \
  --query "MetricAlarms[?ends_with(AlarmName, '-$ENV')].[AlarmName,StateValue]" --output table
# expected 14 alarms

for f in ledger-events debt-events recurring-events planning-events snapshot-worker; do
  echo -n "$f -> "
  aws lambda list-event-source-mappings --function-name "familyledger-$f-$ENV" --region "$REGION" \
    --query "EventSourceMappings[].State" --output text
done
# expected Enabled for all 5
```

*(Note: Sprint 6 frontend UI `U0–U4` is not implemented yet; keep local `pnpm` gates green if any SPA changes were made, or deploy the current `frontend-web` build only if refreshing `dev`.)*

---

## 9. First exchange-rate fetch

[Runbook §4.9](./aws-deployment-and-teardown.md#49-exchange-rate-fetcher-operations-exchange_rate_fetcher):

```bash
cd "$BACKEND_DIR"
aws lambda invoke --function-name "familyledger-exchange-rate-fetcher-$ENV" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"daily_fetch"}' target/fx-fetch.json
cat target/fx-fetch.json; rm -f target/fx-fetch.json
```

Expected: `{"bnm_inserted":N,"ecb_inserted":M}` with `N > 0` and `M > 0`; a second invocation returns `{"bnm_inserted":0,"ecb_inserted":0}`.

---

## 10. Smoke tests

Empty database, so run in order in one shell against [`smoke-tests.md`](./smoke-tests.md):

1. **§1 IdTokens** — Option B (CLI). **Run the "revert" command at the end of §1** even if something fails.
2. **§2 API verification** — accounts, categories, transactions, idempotency, immutability, snapshots.
3. **§2C Debt Planner** — loan, payment, ledgerization, payoff plan, reversal.
4. **§2D Sprint 5** — FX rates, card linking, stored plans, cross-currency payments.
5. **§2E Sprint 6** — expected:

   | Line | Expected |
   | :--- | :--- |
   | `1. recurring` | `recurring=201 share=60.00 rec=201/200 same=true ledger=ledgerized acc=840.00 del_tx=422 CANNOT_MUTATE_SOURCED_TRANSACTION rev=200 acc_restored=900.00` |
   | `2. insurance` | `insurance=201 share=50.00 linked_list=1 loan_ins_count=1 plan_stale=true` |
   | `3. budget` | `create=201/200 put=200 tds=2190.00 approve=200 status=active locked=409 BUDGET_ALREADY_ACTIVE` |
   | `4. tds_plan` | `tds_plan=200 source=budget_active extra=2190.00 debt_service_cost=300.00` |
   | `5. goal` | `goal=201 contrib=201/200 achieved=achieved saved=200.00 ledger=ledgerized acc=700.00 vault=200.00 del_tx=422 CANNOT_MUTATE_SOURCED_TRANSACTION rev=200 final_status=in_progress acc_final=900.00 vault_final=0.00` |

   *(If `ledger_status` is still `pending` after 5 s, wait 10 s and repeat that step's `GET`s.)*

6. **Logs, DLQs, and sweeps** — run the Sprint 6 logs, DLQs (`LedgerEvents`, `DebtEvents`, `RecurringEvents`, `PlanningEvents`, `SnapshotEvents`, `ExchangeRateFetch`), and sweep checks (`{"job":"reconciliation_sweep"}` on `debt-events`, `recurring-events`, `planning-events` returning `"pending_count":0,"stale_count":0,"failed_payment_ids":[]` / `"failed_record_ids":[]` / `"failed_contribution_ids":[]`).
7. **Clean up** — delete the two Cognito test users and verify the app client matches the template (`cognito-client` `delete-test-users` then `verify`).

---

## 11. Record the results

1. Update [`sprint_6_plan.md` §10](../roadmap/sprint-6/sprint_6_plan.md#10-execution-tracker):
   - Mark **B6** `✅ Done` with the live deploy date and verified smoke-test sections (`§2`, `§2C`, `§2D`, `§2E`).
   - Record the **W0** status (`✅` or `superseded by Sprint 6 dev deploy`).
2. Attach `backend/target/llvm-cov-domain-summary.txt` to the Sprint 6 PR description.
3. Commit any remaining updates in `documentation/` (and in `backend/` only if SAM or code had to change).

If anything fails, write down the step number, the command, and the exact output, and stop; Gate 2 stays open.
