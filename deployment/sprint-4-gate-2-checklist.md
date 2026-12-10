# Sprint 4 — Gate 2 Workstation Checklist (dev)

Step-by-step list for the Gate 2 items that need a workstation with Docker, AWS SAM CLI, `cargo-lambda` and AWS access. Written 2026-12-09 after `B10` (implementation-time decisions `IMP-0`–`IMP-16`).

| # | Item | Section |
| :--- | :--- | :--- |
| 1 | Prepare the machine and pull | §0 |
| 2 | Offline gates (fmt, clippy, tests, PG16) | §1 |
| 3 | Engine coverage report (≥ 95 % on `debt/repayment`) | §2 |
| 4 | `sam validate --lint` (3 templates) | §3 |
| 5 | ARM64 builds (9 binaries, 7 packages) | §4 |
| 6 | Re-create the dev DSQL schema | §5 |
| 7 | Deploy `data`, run migrations, re-apply grants | §6 |
| 8 | Deploy `services` | §7 |
| 9 | Smoke tests | §8 |
| 10 | Record the results | §9 |

Commands are Bash / Zsh. Every step has a PowerShell 7 equivalent in [`aws-deployment-and-teardown.md`](./aws-deployment-and-teardown.md) and [`smoke-tests.md`](./smoke-tests.md) (the translation table is in its §2.1). Stop at the first step that does not give the expected result and report it; do not continue to the deploy steps with a red gate.

---

## 0. Prepare the machine

### 0.1 Tools

```bash
git --version
cargo --version                 # stable Rust
docker info > /dev/null && echo "docker OK"   # Docker Desktop / Rancher must be running
aws --version                   # AWS CLI v2
sam --version                   # AWS SAM CLI (includes cfn-lint for --lint)
cargo lambda --version          # cargo-lambda >= 1.9.2
zig version                     # zig >= 0.17.1 (ARM64 cross-compiler for cargo-lambda)
psql --version || echo "no psql: use the Docker postgres:16-alpine variant in §5"
jq --version; curl --version | head -1; uuidgen
```

Install what is missing:

| Tool | macOS | Linux | Windows |
| :--- | :--- | :--- | :--- |
| `cargo-lambda` + `zig` | `brew install cargo-lambda/tap/cargo-lambda zig` | `pip3 install cargo-lambda` + zig from ziglang.org | `scoop install cargo-lambda zig` |
| SAM CLI | `brew install aws-sam-cli` | AWS installer | `winget install Amazon.SAM-CLI` |
| `cargo-llvm-cov` | `rustup component add llvm-tools-preview && cargo install cargo-llvm-cov --locked` | same | same |
| `jq`, `psql` | `brew install jq libpq` | `apt install jq postgresql-client` | `winget install jqlang.jq` (+ Docker for `psql`) |

### 0.2 AWS credentials

```bash
aws sts get-caller-identity      # must show the deployer identity (permissions: aws-deployment-and-teardown.md §2.2)
```

### 0.3 Repositories

The repositories sit side by side (`backend/`, `documentation/`, optionally `frontend-web/`).

```bash
cd <workspace>
for r in backend documentation; do
  git -C "$r" fetch origin
  git -C "$r" checkout feature/sprint-4
  git -C "$r" pull --ff-only
  git -C "$r" log --oneline -1
done
```

Expected: `backend` at `ed0f4b3` (or later) and `documentation` at the commit that contains this file (or later). `git status` must be clean in both.

### 0.4 Session variables (used by every later step)

```bash
cd <workspace>/backend
export BACKEND_DIR="$(pwd)"
export SAM_DIR="$BACKEND_DIR/infrastructure/sam"
export REGION="us-east-1"
export ENV="dev"
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

aws dsql list-clusters --region "$REGION"          # find the dev cluster
export DSQL_ID="<dev cluster identifier>"          # currently 4bublzlvvtnwjpmgtotwrulv7m (samconfig-services.toml)
export DSQL_ENDPOINT="$DSQL_ID.dsql.$REGION.on.aws"
aws dsql get-cluster --identifier "$DSQL_ID" --region "$REGION"   # "status": "ACTIVE", tag Environment=dev
```

> If the terminal is closed later, re-run §0.4 (and §7.2 for `API_URL` etc.) before continuing.

---

## 1. Offline gates

```bash
cd "$BACKEND_DIR"
export SQLX_OFFLINE=true
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

Expected: no fmt diff; clippy `0 warnings`; tests **535 passed, 0 failed, 63 ignored** (sum over all `test result:` lines), including `spec_traceability` (9 passed).

PostgreSQL 16 suites (Docker must be running; they start their own containers):

```bash
cargo test -p infrastructure -- --ignored --test-threads=1                          # 55 passed
cargo test -p ledger_service --test ledger_events_pg -- --ignored --test-threads=1   # 2 passed
cargo test -p debt_planner_service --test debt_events_pg -- --ignored --test-threads=1   # 6 passed
```

Expected: **63 passed, 0 failed** in total (`migrations_pg` checks 44 migrations / 26 async indexes / 16 categories / 11 loan kinds).

Optional: `cargo audit` (no new advisories).

---

## 2. Engine coverage report (Gate 2: ≥ 95 % lines on `debt/repayment`)

```bash
cd "$BACKEND_DIR"
SQLX_OFFLINE=true cargo llvm-cov -p domain --summary-only
```

The tool runs the `domain` tests itself and prints one row per source file. Find the row ending in **`debt/repayment/mod.rs`** and read the **Lines** cover column. Expected: **≥ 95.00 %**.

Create the report to attach to the PR:

```bash
SQLX_OFFLINE=true cargo llvm-cov -p domain --html          # target/llvm-cov/html/index.html
SQLX_OFFLINE=true cargo llvm-cov -p domain --summary-only > target/llvm-cov-domain-summary.txt
```

If it is below 95 %, stop here and report the uncovered lines (the HTML report shows them in red); do not lower the threshold.

---

## 3. `sam validate --lint` (3 templates)

```bash
cd "$SAM_DIR"
sam validate -t template.yaml --lint --region "$REGION"
sam validate -t data-stream-template.yaml --lint --region "$REGION"
sam validate -t services-template.yaml --lint --region "$REGION"
```

Expected for each: `… is a valid SAM Template` and no cfn-lint errors. `services-template.yaml` changed in `B10` (alarm `familyledger-debt-stale-pending-payments-{env}` now `Period 1800` / `TreatMissingData: missing`; new alarm `familyledger-debt-failed-ledgerizations-{env}`), so pay attention to that one. A warning (`W…`) is acceptable only if it also appeared before `B10`; report any error (`E…`).

---

## 4. ARM64 builds (7 packages → 9 binaries)

```bash
cd "$BACKEND_DIR"
for pkg in migrate_runner cognito_pre_signup family_service accounts_service \
           ledger_service debt_planner_service snapshot_worker; do
  cargo lambda build --release --arm64 --package "$pkg" || { echo "FAILED: $pkg"; break; }
done

ls target/lambda/
# expected 9 folders: accounts_service cognito_pre_signup debt_events debt_planner_service family_service
#                     ledger_events ledger_service migrate_runner snapshot_worker
file target/lambda/*/bootstrap      # every line: ELF 64-bit LSB executable, ARM aarch64
```

`ledger_service` also produces `ledger_events`; `debt_planner_service` also produces `debt_events`.

---

## 5. Re-create the dev DSQL schema

**Why:** `IMP-0` edited `20260616000010_create_debt_loan_payments.sql` and the two sweep-index migrations (`20261209000001/2`) in place. On the existing dev cluster `migrate_runner` would fail with `migration … was previously applied but has been modified`. **This deletes all dev data** (families, accounts, transactions, loans). Cognito users are not affected. Never do this on `staging` / `prod`.

Two ways — use **A** unless the cluster is broken.

### 5A. Keep the cluster, drop the tables (default)

Connect as `admin`:

```bash
export PGPASSWORD="$(aws dsql generate-db-connect-admin-auth-token --region "$REGION" --hostname "$DSQL_ENDPOINT" --expires-in 3600)"
export PGSSLMODE=require
psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
# without local psql:
# docker run --rm -it -e PGPASSWORD -e PGSSLMODE postgres:16-alpine psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
```

First check you are on the right database (expect 42 or 44 rows, from the earlier Sprint 4 schema):

```sql
SELECT count(*) FROM _sqlx_migrations;
```

Then drop, **one statement per line** (psql runs each in its own transaction; Aurora DSQL allows one DDL per transaction), children before parents:

```sql
DROP TABLE IF EXISTS goal_contributions;
DROP TABLE IF EXISTS planning_savings_goals;
DROP TABLE IF EXISTS budget_envelopes;
DROP TABLE IF EXISTS budget_monthly_budgets;
DROP TABLE IF EXISTS recurring_payment_records;
DROP TABLE IF EXISTS recurring_payments;
DROP TABLE IF EXISTS debt_repayment_plans;
DROP TABLE IF EXISTS debt_loan_payments;
DROP TABLE IF EXISTS debt_loans;
DROP TABLE IF EXISTS debt_loan_kinds;
DROP TABLE IF EXISTS account_balance_snapshots;
DROP TABLE IF EXISTS ledger_transactions;
DROP TABLE IF EXISTS ledger_categories;
DROP TABLE IF EXISTS payment_accounts;
DROP TABLE IF EXISTS family_invite_tokens;
DROP TABLE IF EXISTS family_members;
DROP TABLE IF EXISTS family_families;
DROP TABLE IF EXISTS exchange_rates;
DROP TABLE IF EXISTS _sqlx_migrations;
```

Verify nothing is left, then leave psql (keep the shell; the `PGPASSWORD` token is reused in §6.3):

```sql
SELECT table_name FROM information_schema.tables WHERE table_schema = 'public';   -- 0 rows
\q
```

The role `familyledger_app` and its IAM mapping survive; the **table grants do not** (they are re-applied in §6.3).

### 5B. New cluster (only if 5A is not possible)

1. `aws dsql create-cluster --region "$REGION" --tags Environment=dev,Project=FamilyLedger`, wait for `ACTIVE`, then set `DSQL_ID` / `DSQL_ENDPOINT` (§0.4) to the new identifier.
2. Replace the identifier in `samconfig-services.toml` (`DsqlClusterIdentifier=…`) — commit that change separately.
3. In §6.3 run the **full** [Step 5](./aws-deployment-and-teardown.md#step-5-bootstrap-least-privilege-aurora-dsql-role-familyledger_app) (`CREATE ROLE`, `AWS IAM GRANT`, grants, `ALTER DEFAULT PRIVILEGES`), not only the grants.
4. After the smoke tests pass, delete the old cluster ([§5.3](./aws-deployment-and-teardown.md#53-disable-deletion-protection--delete-aurora-dsql-cluster) of the runbook).

---

## 6. Deploy `data`, run migrations, re-apply grants

### 6.1 Deploy `familyledger-data-dev` with the new `migrate_runner` (built in §4)

```bash
cd "$SAM_DIR"
sam deploy \
  --template-file data-stream-template.yaml \
  --config-file samconfig-data.toml \
  --stack-name "familyledger-data-$ENV" \
  --s3-prefix "familyledger-data-$ENV" \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID"
```

Confirm the change set (only the migrate function code should change for 5A).

### 6.2 Run the migrations

```bash
cd "$BACKEND_DIR"
aws lambda invoke --function-name "familyledger-migrate-$ENV" --region "$REGION" \
  --log-type Tail --cli-binary-format raw-in-base64-out --payload '{}' target/migrate-response.json
cat target/migrate-response.json; rm -f target/migrate-response.json
```

Expected exactly:

```json
{"message":"Schema migrations completed successfully","total_migrations":44,"applied_now":44,"already_applied":0,"active_async_jobs":0}
```

The CloudWatch log of `familyledger-migrate-dev` also shows `seeded_categories: 16` and `seeded_loan_kinds: 11`. If the Lambda times out while async indexes build, invoke it again: the second run must report `applied_now: 0, already_applied: 44, active_async_jobs: 0`.

### 6.3 Re-apply the `familyledger_app` table grants

Connect as `admin` again (same commands as §5A; regenerate `PGPASSWORD` if more than an hour passed) and run each statement separately:

```sql
SELECT * FROM sys.iam_pg_role_mappings;   -- must map ...:role/familyledger-service-role-dev to familyledger_app
```
```sql
GRANT SELECT ON TABLE exchange_rates TO familyledger_app;
```
```sql
GRANT SELECT, INSERT ON TABLE debt_repayment_plans, recurring_payment_records, goal_contributions TO familyledger_app;
```
```sql
GRANT SELECT, INSERT, UPDATE ON TABLE
  family_families, family_members, family_invite_tokens, payment_accounts, account_balance_snapshots,
  ledger_categories, ledger_transactions, debt_loan_kinds, debt_loans, debt_loan_payments,
  recurring_payments, budget_monthly_budgets, budget_envelopes, planning_savings_goals
TO familyledger_app;
```
```sql
\q
```
```bash
unset PGPASSWORD
```

If the mapping query returns no row, run the full [Step 5](./aws-deployment-and-teardown.md#step-5-bootstrap-least-privilege-aurora-dsql-role-familyledger_app) instead. Missing grants show up later as `42501 permission denied` in the service logs.

---

## 7. Deploy `services`

### 7.1 Deploy (binaries from §4)

```bash
cd "$SAM_DIR"
sam deploy \
  --template-file services-template.yaml \
  --config-file samconfig-services.toml \
  --stack-name "familyledger-services-$ENV" \
  --s3-prefix "familyledger-services-$ENV" \
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV"
```

Expected change set: code updates for `debt_planner_service`, `ledger_service`, `ledger_events`, `debt_events` (and any other rebuilt function), the modified alarm `familyledger-debt-stale-pending-payments-dev`, and the **new** alarm `familyledger-debt-failed-ledgerizations-dev`. Nothing should be deleted except replaced alarm properties.

### 7.2 Load the stack outputs

```bash
cfn_output() { aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text; }
export USER_POOL_ID="$(cfn_output "familyledger-core-$ENV" CognitoUserPoolId)"
export CLIENT_ID="$(cfn_output "familyledger-core-$ENV" CognitoWebAppClientId)"
export CLOUDFRONT_URL="$(cfn_output "familyledger-core-$ENV" CloudFrontUrl)"
export API_URL="$(cfn_output "familyledger-services-$ENV" ApiGatewayUrl)"
export EVENT_BUS_NAME="$(cfn_output "familyledger-data-$ENV" EventBusName)"
curl -s -o /dev/null -w "%{http_code}\n" "$API_URL/profile/families"   # 401 (JWT authorizer works)
```

Update `backend/.env.dev` as in [Step 7](./aws-deployment-and-teardown.md#step-7-synchronize-all-3-stack-outputs-to-backendenvenv--smoke-check) if the values changed (they do not for 5A).

### 7.3 Wiring checks

```bash
aws scheduler list-schedules --name-prefix "familyledger-debt-" --region "$REGION" --query "Schedules[].[Name,State]"   # debt-sweep ENABLED
for f in ledger-events debt-events snapshot-worker; do
  aws lambda list-event-source-mappings --function-name "familyledger-$f-$ENV" --region "$REGION" --query "EventSourceMappings[].State"   # ["Enabled"]
done
aws cloudwatch describe-alarms --alarm-name-prefix "familyledger-debt-" --region "$REGION" \
  --query "MetricAlarms[].[AlarmName,StateValue,Period,TreatMissingData]" --output table
```

Expected alarms: `familyledger-debt-events-dlq-dev`, `familyledger-debt-stale-pending-payments-dev` (`1800`, `missing`; `INSUFFICIENT_DATA` until the first sweep is normal) and `familyledger-debt-failed-ledgerizations-dev`.

---

## 8. Smoke tests

The database is empty, so run the sections **in order** — §2C reuses `FAMILY_ID`, `ACC_ID` and `A` from §2. Use the **Bash / Zsh** blocks of [`smoke-tests.md`](./smoke-tests.md) in the same shell (they need the variables from §0.4 and §7.2).

1. **§1 Obtain test `IdToken`s** — Option B (CLI). The `admin-create-user` calls fail with `UsernameExistsException` if the users exist from earlier runs; that is fine, continue with `admin-set-user-password`. **Run the "revert" command at the end of §1** even if something failed.
2. **§2 API verification** — expected per line: `1. profile -> 200`, `2. accounts -> 201/200/200 (balance=1000.00)`, `3. categories -> 200 (system=16)`, `4. create=201 replay=200 same_id=true conflict=409 (IDEMPOTENCY_CONFLICT)`, `5. list -> 200`, `6. put -> 405`, `7. amend -> 201 (derived_balance=950.00)`, `8. delete -> 204 (derived_balance=1000.00)`, `9. snapshots -> 200`.
3. **§2C Debt Planner** — the payment body includes the required `"purpose":"installment"` (added 2026-12-09). Expected:

   | Line | Expected |
   | :--- | :--- |
   | `1. loan-kinds` | `200 (system=11)` |
   | `2. loan` | `create=201 get=200 source=manual due_day=<today's day of month>`, `suggested_interest=10.00` |
   | `3. pay` | `pay=201 replay=200 same_id=true loan_bal=760.00` |
   | `4.` (after 5 s) | `ledger_status=ledgerized`, `tx_desc=Smoke Mortgage`, `acc_bal=750.00` — if still `pending`, wait 10 s and repeat the step-4 commands |
   | `5. plan` | `200`, `months` and `baseline` numbers present, `interest_saved` ≥ `0.00` |
   | `6. reverse` | `reverse=200`, `restored_loan_bal=1000.00`, `restored_acc_bal=1000.00` (wait and repeat if the account still shows `750.00`) |

4. **Extra B10 checks** (same shell, after §2C):

   ```bash
   # LN-50: a payment dated in the future -> 422 INVALID_PAYMENT_DATE
   BAD_DATE="$(jq -c --arg d "2099-01-01" --arg key "$(uuid)" '.paid_at=$d | .idempotency_key=$key' <<<"$PAY_BODY")"
   fl_api POST "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID" "$BAD_DATE"; echo "LN-50 -> $STATUS $(jq -r .code <<<"$BODY")"
   # Required purpose: missing field -> 400
   NO_PURPOSE="$(jq -c --arg key "$(uuid)" 'del(.purpose) | .idempotency_key=$key' <<<"$PAY_BODY")"
   fl_api POST "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID" "$NO_PURPOSE"; echo "purpose missing -> $STATUS $(jq -r .code <<<"$BODY")"
   # LN-49: due day inconsistent with next_payment_date -> 422 INVALID_PAYMENT_DUE_DAY
   fl_api GET "/loans/$LOAN_ID" "$A" "$FAMILY_ID"
   BAD_DUE="$(jq -c '{name, lender, loan_kind_id, annual_interest_rate_percent, monthly_payment, next_payment_date, expected_payoff_date, status, payment_due_day: (if .payment_due_day == 1 then 2 else 1 end)}' <<<"$BODY")"
   fl_api PUT "/loans/$LOAN_ID" "$A" "$FAMILY_ID" "$BAD_DUE"; echo "LN-49 -> $STATUS $(jq -r .code <<<"$BODY")"
   ```

   Expected: `LN-50 -> 422 INVALID_PAYMENT_DATE`, `purpose missing -> 400 INVALID_JSON`, `LN-49 -> 422 INVALID_PAYMENT_DUE_DAY` (the script always sends a due day different from the loan's, which can never match `next_payment_date`).

5. **Logs, DLQs and the sweep:**

   ```bash
   for f in debt-planner-service ledger-events debt-events ledger-service accounts-service; do
     echo "== $f"; aws logs tail "/aws/lambda/familyledger-$f-$ENV" --since 15m --region "$REGION" | grep -E "ERROR|panicked" || echo "no errors"
   done
   for key in LedgerEventsDeadLetterQueueUrl DebtEventsDeadLetterQueueUrl SnapshotEventsDeadLetterQueueUrl; do
     url="$(cfn_output "familyledger-services-$ENV" "$key")"
     echo "$key -> $(aws sqs get-queue-attributes --queue-url "$url" --attribute-names ApproximateNumberOfMessages \
       --query Attributes.ApproximateNumberOfMessages --output text --region "$REGION")"   # 0
   done
   aws lambda invoke --function-name "familyledger-debt-events-$ENV" --region "$REGION" \
     --cli-binary-format raw-in-base64-out --payload '{"job":"reconciliation_sweep"}' /dev/stdout
   ```

   Expected: no `ERROR` lines (the `400`/`422` from step 4 are logged as warnings at most), all DLQs `0`, and the sweep response shows `"pending_count":0`, `"stale_count":0` and an empty `"failed_payment_ids":[]` (the smoke payment and its reversal are already ledgerized).

6. **Clean up:** delete the two Cognito test users (`aws cognito-idp admin-delete-user …`, end of smoke-tests §1) and make sure the user-pool client is back to `ALLOW_USER_SRP_AUTH ALLOW_REFRESH_TOKEN_AUTH` only:

   ```bash
   aws cognito-idp describe-user-pool-client --user-pool-id "$USER_POOL_ID" --client-id "$CLIENT_ID" \
     --region "$REGION" --query "UserPoolClient.ExplicitAuthFlows"
   ```

---

## 9. Record the results

1. In [`sprint_4_plan.md`](../roadmap/sprint-4/sprint_4_plan.md) §5 "Phase 1 Definition of Done (Gate 2)": tick the PG16, coverage and `sam validate` / ARM64 / dev deploy items, with the date and the numbers (coverage %, test counts).
2. In §10 of the plan: B9 and B10 rows → ✅ with "dev schema re-created, deployed, smoke tests §2/§2C passed (date)".
3. Attach `target/llvm-cov-domain-summary.txt` (or the HTML report) to the PR description.
4. Commit in `documentation` (and in `backend` only if §5B changed `samconfig-services.toml`).

If anything failed, write down the step number, the command, and the exact output, and stop; Gate 2 stays open.
