# Sprint 5 — Gate 2 Workstation Checklist (dev)

Step-by-step list for the Sprint 5 Gate 2 items that need a workstation with Docker, AWS SAM CLI, `cargo-lambda`, `cargo-llvm-cov` and AWS access ([`sprint_5_plan.md` §6](../roadmap/sprint-5/sprint_5_plan.md), slice **B5**). Written 2026-12-11 after `B4`. It follows the [Sprint 4 checklist](./sprint-4-gate-2-checklist.md); the differences are the Sprint 5 upgrade path ([runbook §4.4B](./aws-deployment-and-teardown.md#44b-upgrading-a-sprint-4-environment-to-sprint-5)), the new `exchange_rate_fetcher` Lambda ([§4.9](./aws-deployment-and-teardown.md#49-exchange-rate-fetcher-operations-exchange_rate_fetcher)), the SPA that must ship with the backend, and the Sprint 5 smoke tests ([`smoke-tests.md` §2D](./smoke-tests.md#2d-sprint-5-fx-rates-credit-card-linking-stored-plans-cross-currency-payments)).

| # | Item | Section |
| :--- | :--- | :--- |
| 1 | Sprint 4 close-out (W0), only if still wanted | §0 |
| 2 | Prepare the machine and pull | §1 |
| 3 | Offline gates (fmt, clippy, tests, PG16) | §2 |
| 4 | Coverage report | §3 |
| 5 | `sam validate --lint` (3 templates) | §4 |
| 6 | ARM64 builds (8 packages → 10 binaries) and SPA build | §5 |
| 7 | Drain the event queues, re-create the dev DSQL schema | §6 |
| 8 | Deploy `data`, run migrations, apply grants | §7 |
| 9 | Deploy `services` and the SPA, wiring checks | §8 |
| 10 | First exchange-rate fetch | §9 |
| 11 | Smoke tests | §10 |
| 12 | Record the results | §11 |

Commands are Bash / Zsh; PowerShell equivalents are in [`aws-deployment-and-teardown.md`](./aws-deployment-and-teardown.md) and [`smoke-tests.md`](./smoke-tests.md). Stop at the first step that does not give the expected result and report it; do not continue to the deploy steps with a red gate.

---

## 0. Sprint 4 close-out (W0) — decide first

[`sprint_5_plan.md` §3](../roadmap/sprint-5/sprint_5_plan.md) planned W0 (redeploy `familyledger-core-dev` with the CSP fix, Sprint 4 SPA upload, browser checks 7 and 8) **before** the Sprint 5 schema re-creation, so Sprint 4 is confirmed on `dev` against its own build. It is still open. Either:

- **Run W0 now**, from `feature/sprint-4` in all repos, with the [Sprint 4 checklist](./sprint-4-gate-2-checklist.md) §3 (`template.yaml` only), the SPA steps of [Deployment Hub](./README.md) step 8 and [`smoke-tests.md` §3](./smoke-tests.md#3-browser-checklist-and-running-the-spa-locally) checks 7–8; then continue here; or
- **Skip it** and record in the plan that Sprint 4 is confirmed only through the Sprint 5 deploy below (the CSP fix ships with `template.yaml` in §8.1 either way).

---

## 1. Prepare the machine

### 1.1 Tools

As [Sprint 4 checklist §0.1](./sprint-4-gate-2-checklist.md#01-tools) (`git`, `cargo`, Docker, `aws`, `sam`, `cargo lambda`, `zig`, `cargo llvm-cov`, `psql` or Docker, `jq`, `curl`, `uuidgen`), plus `node` ≥ 22 and `pnpm` for the SPA build.

### 1.2 AWS credentials

```bash
aws sts get-caller-identity      # the deployer identity (permissions: aws-deployment-and-teardown.md §2.2)
```

### 1.3 Repositories

```bash
cd <workspace>
for r in backend documentation frontend-web; do
  git -C "$r" fetch origin
  git -C "$r" checkout feature/sprint-5
  git -C "$r" pull --ff-only
  git -C "$r" log --oneline -1
done
```

Expected: `backend` at `bbc8043` (B4) or later, `frontend-web` at `fde6c46` (B0 renames) or later, `documentation` at the commit that contains this file or later. `git status` clean in all three.

### 1.4 Session variables

Same as [Sprint 4 checklist §0.4](./sprint-4-gate-2-checklist.md#04-session-variables-used-by-every-later-step) (`BACKEND_DIR`, `SAM_DIR`, `REGION`, `ENV=dev`, `ACCOUNT_ID`, `DSQL_ID`, `DSQL_ENDPOINT`), plus:

```bash
export FRONTEND_DIR="<workspace>/frontend-web"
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

Expected: no fmt diff; clippy `0 warnings`; tests **582 passed, 0 failed, 68 ignored** (580 before the `fx/mod.rs` coverage tests of 2026-12-12) (sum over all `test result:` lines), including `spec_traceability`, `module_boundaries` and `event_wire_format`.

PostgreSQL 16 suites (Docker running; they start their own containers):

```bash
cargo test -p infrastructure -- --ignored --test-threads=1                                # 60 passed
cargo test -p ledger_service --test ledger_events_pg -- --ignored --test-threads=1         # 2 passed
cargo test -p debt_planner_service --test debt_events_pg -- --ignored --test-threads=1    # 6 passed
```

Expected: **68 passed, 0 failed** (`migrations_pg` checks **46** migrations / **28** async indexes / 16 categories / 11 loan kinds). The agent ran the same gates on 2026-12-11 (macOS, Rancher Desktop) with these numbers.

Frontend:

```bash
cd "$FRONTEND_DIR"
pnpm install --frozen-lockfile && pnpm lint && pnpm test && pnpm build
```

Optional: `cargo audit` — `reqwest` (rustls) is new in Sprint 5 (B3).

---

## 3. Coverage report

```bash
cd "$BACKEND_DIR"
SQLX_OFFLINE=true cargo llvm-cov -p domain --summary-only
```

Read the **Lines** column for:

| File | Expected | Why |
| :--- | :--- | :--- |
| `debt/repayment/mod.rs` | ≥ 95.00 % | Sprint 4 engine threshold, kept |
| `fx/mod.rs` | ≥ 95.00 % *(proposed for Sprint 5; human to confirm)* | the pure rate-lookup rule (`FX-04`) every plan and `GET /exchange-rates` depends on |

Save the report for the PR:

```bash
SQLX_OFFLINE=true cargo llvm-cov -p domain --summary-only > target/llvm-cov-domain-summary.txt
SQLX_OFFLINE=true cargo llvm-cov -p domain --html          # target/llvm-cov/html/index.html
```

Below threshold: stop and report the uncovered lines (red in the HTML report); do not lower the threshold.

---

## 4. `sam validate --lint` (3 templates)

```bash
cd "$SAM_DIR"
sam validate -t template.yaml --lint --region "$REGION"
sam validate -t data-stream-template.yaml --lint --region "$REGION"
sam validate -t services-template.yaml --lint --region "$REGION"
```

Expected for each: `… is a valid SAM Template`, no cfn-lint errors (`E…`). `services-template.yaml` changed in B3 and has not been validated yet: route `GET /exchange-rates`, `ExchangeRateFetchDeadLetterQueue` + queue policy, the inline `AWS::IAM::Policy` on `familyledger-service-role-{env}`, `FamilyLedgerExchangeRateFetcherFunction` (the template's first `EventInvokeConfig` and first `ScheduleV2` with a `DeadLetterConfig`), three alarms, three outputs. A warning (`W…`) is acceptable if you can explain it; report any error.

---

## 5. Builds

### 5.1 ARM64 Lambdas (8 packages → 10 binaries)

```bash
cd "$BACKEND_DIR"
for pkg in migrate_runner cognito_pre_signup family_service accounts_service \
           ledger_service debt_planner_service snapshot_worker exchange_rate_fetcher; do
  cargo lambda build --release --arm64 --package "$pkg" || { echo "FAILED: $pkg"; break; }
done

ls target/lambda/
# expected 10 folders: accounts_service cognito_pre_signup debt_events debt_planner_service exchange_rate_fetcher
#                      family_service ledger_events ledger_service migrate_runner snapshot_worker
file target/lambda/*/bootstrap      # every line: ELF 64-bit LSB executable, ARM aarch64
```

### 5.2 SPA

The B0 renames (`paid_date`, `opened_date`, `has_negative_amortization`) and `deny_unknown_fields` make a Sprint 4 SPA fail against the Sprint 5 API, so the SPA from `feature/sprint-5` ships in §8.3. `pnpm build` already ran in §2.

---

## 6. Drain the queues, re-create the dev DSQL schema

**Why:** B0 changed applied migrations in place (runbook §4.4B); `migrate_runner` would fail with `migration … was previously applied but has been modified`. **This deletes all dev data.** Never on `staging` / `prod`.

### 6.1 Drain

Messages queued by the Sprint 4 build carry `paid_at` and would fail to parse after the deploy:

```bash
cfn_output() { aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text; }
for key in LedgerEventsQueueUrl LedgerEventsDeadLetterQueueUrl DebtEventsQueueUrl DebtEventsDeadLetterQueueUrl \
           SnapshotEventsQueueUrl SnapshotEventsDeadLetterQueueUrl; do
  url="$(cfn_output "familyledger-services-$ENV" "$key")"
  [ -z "$url" ] || [ "$url" = "None" ] && { echo "$key -> (no output)"; continue; }
  echo "$key -> $(aws sqs get-queue-attributes --queue-url "$url" --attribute-names ApproximateNumberOfMessages \
    --query Attributes.ApproximateNumberOfMessages --output text --region "$REGION")"
done
```

Expected: every queue `0`. If a DLQ is not empty, look at the messages (runbook §4.8) and purge them; their rows disappear with the schema.

### 6.2 Re-create

Follow [Sprint 4 checklist §5A](./sprint-4-gate-2-checklist.md#5a-keep-the-cluster-drop-the-tables-default) unchanged (same `DROP TABLE` list). Before dropping, `SELECT count(*) FROM _sqlx_migrations;` shows **44** (the Sprint 4 schema). Use §5B there only if the cluster is broken.

---

## 7. Deploy `data`, run migrations, apply grants

### 7.1 Deploy `familyledger-data-dev`

As [Sprint 4 checklist §6.1](./sprint-4-gate-2-checklist.md#61-deploy-familyledger-data-dev-with-the-new-migrate_runner-built-in-4) (only the migrate function code changes).

### 7.2 Run the migrations

```bash
cd "$BACKEND_DIR"
aws lambda invoke --function-name "familyledger-migrate-$ENV" --region "$REGION" \
  --log-type Tail --cli-binary-format raw-in-base64-out --payload '{}' target/migrate-response.json
cat target/migrate-response.json; rm -f target/migrate-response.json
```

Expected exactly:

```json
{"message":"Schema migrations completed successfully","total_migrations":46,"applied_now":46,"already_applied":0,"active_async_jobs":0}
```

If it times out while async indexes build, invoke again: `applied_now: 0, already_applied: 46, active_async_jobs: 0`.

### 7.3 Grants

As [Sprint 4 checklist §6.3](./sprint-4-gate-2-checklist.md#63-re-apply-the-familyledger_app-table-grants), with **one change**: `exchange_rates` needs `INSERT` for the fetcher (B3):

```sql
GRANT SELECT, INSERT ON TABLE exchange_rates TO familyledger_app;
```

(instead of `GRANT SELECT ON TABLE exchange_rates …`). The other two `GRANT` statements are unchanged.

---

## 8. Deploy `services`, `core` and the SPA

### 8.1 `core` (CSP fix from Sprint 4 W0.1)

```bash
cd "$SAM_DIR"
sam deploy --template-file template.yaml --config-file samconfig.toml --stack-name "familyledger-core-$ENV"
```

Expected change set: the CloudFront response-headers policy (CSP `connect-src`) only, or no changes if W0 already deployed it.

### 8.2 `services`

As [Sprint 4 checklist §7.1](./sprint-4-gate-2-checklist.md#71-deploy-binaries-from-4). Expected change set:

- **Modified:** code of every function; route list of the HTTP API (new `GET /exchange-rates`; `POST /loans/{id}/link`, `/unlink`, `GET /loans/repayment-plan` from B1/B2).
- **Added:** `FamilyLedgerExchangeRateFetcherFunction` (+ its `EventInvokeConfig`, the `ScheduleV2` schedule `familyledger-exchange-rate-fetch-dev` and the role SAM generates for it), `ExchangeRateFetchDeadLetterQueue`, `ExchangeRateFetchDlqPolicy`, `ExchangeRateFetcherDlqSendPolicy`, alarms `familyledger-exchange-rate-fetch-dlq-dev`, `…-failed-fetches-bnm-dev`, `…-failed-fetches-ecb-dev`.
- **Removed:** nothing.

Then load the outputs as [Sprint 4 checklist §7.2](./sprint-4-gate-2-checklist.md#72-load-the-stack-outputs).

### 8.3 SPA

[Deployment Hub](./README.md) step 8 (S3 upload + CloudFront invalidation) with the build from §2, from `frontend-web` `feature/sprint-5`.

### 8.4 Wiring checks

```bash
aws scheduler list-schedules --name-prefix "familyledger-" --region "$REGION" --query "Schedules[].[Name,State]" --output table
# expected ENABLED: familyledger-debt-sweep-dev, familyledger-snapshot-sweep-dev, familyledger-snapshot-month-close-dev,
#                   familyledger-exchange-rate-fetch-dev

# The fetch schedule dead-letters into the fetch DLQ, and its execution role may send there
aws scheduler get-schedule --name "familyledger-exchange-rate-fetch-$ENV" --region "$REGION" \
  --query "{cron: ScheduleExpression, tz: ScheduleExpressionTimezone, dlq: Target.DeadLetterConfig.Arn, role: Target.RoleArn, input: Target.Input}"
SCHED_ROLE="$(aws scheduler get-schedule --name "familyledger-exchange-rate-fetch-$ENV" --region "$REGION" --query Target.RoleArn --output text | awk -F/ '{print $NF}')"
for p in $(aws iam list-role-policies --role-name "$SCHED_ROLE" --query PolicyNames --output text); do
  aws iam get-role-policy --role-name "$SCHED_ROLE" --policy-name "$p" --query PolicyDocument.Statement --output json
done   # expect lambda:InvokeFunction on the fetcher and sqs:SendMessage on familyledger-exchange-rate-fetch-dlq-dev

# Async retries + on-failure destination of the fetcher
aws lambda get-function-event-invoke-config --function-name "familyledger-exchange-rate-fetcher-$ENV" --region "$REGION"
# expect MaximumRetryAttempts 2 and DestinationConfig.OnFailure.Destination = the fetch DLQ ARN

aws cloudwatch describe-alarms --alarm-name-prefix "familyledger-exchange-rate-" --region "$REGION" \
  --query "MetricAlarms[].[AlarmName,StateValue]" --output table      # 3 alarms
for f in ledger-events debt-events snapshot-worker; do
  aws lambda list-event-source-mappings --function-name "familyledger-$f-$ENV" --region "$REGION" --query "EventSourceMappings[].State"   # ["Enabled"]
done
```

If the scheduler role has **no** `sqs:SendMessage` on the fetch DLQ, report it: undeliverable schedules would then be lost silently (failed *invocations* still reach the DLQ through the Lambda's on-failure destination). The fix would be an explicit scheduler role in `services-template.yaml`; do not patch the role by hand.

---

## 9. First exchange-rate fetch

[Runbook §4.9](./aws-deployment-and-teardown.md#49-exchange-rate-fetcher-operations-exchange_rate_fetcher):

```bash
cd "$BACKEND_DIR"
aws lambda invoke --function-name "familyledger-exchange-rate-fetcher-$ENV" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"daily_fetch"}' target/fx-fetch.json
cat target/fx-fetch.json; rm -f target/fx-fetch.json
```

Expected: `{"bnm_inserted":N,"ecb_inserted":M}` with `N > 0` and `M > 0` (one row per currency the provider lists, a few dozen each). Invoke again: `{"bnm_inserted":0,"ecb_inserted":0}` (insert-only). On a weekend or ECB holiday `M` is the count for the last business day on the first run of that date and `0` afterwards. An error response names the provider; check `aws logs tail "/aws/lambda/familyledger-exchange-rate-fetcher-$ENV" --since 10m --region "$REGION"` (outbound HTTPS from Lambda to `www.bnm.md` and `api.frankfurter.app` must work; the function is not in a VPC).

---

## 10. Smoke tests

Empty database, so in order and in one shell — later sections reuse variables of earlier ones. Bash / Zsh blocks of [`smoke-tests.md`](./smoke-tests.md):

1. **§1 IdTokens** — Option B (CLI); `UsernameExistsException` is fine. **Run the "revert" command at the end of §1** even if something failed.
2. **§2 API verification** — as Sprint 4: `1. profile -> 200`, `2. accounts -> 201/200/200 (balance=1000.00)`, `3. categories -> 200 (system=16)`, `4. create=201 replay=200 same_id=true conflict=409 (IDEMPOTENCY_CONFLICT)`, `5. list -> 200`, `6. put -> 405`, `7. amend -> 201 (derived_balance=950.00)`, `8. delete -> 204 (derived_balance=1000.00)`, `9. snapshots -> 200`.
3. **§2C Debt Planner** — as [Sprint 4 checklist §8](./sprint-4-gate-2-checklist.md#8-smoke-tests) step 3 (`loan_bal=760.00`, `ledgerized`, `acc_bal=750.00`, plan `200`, reverse restores `1000.00`/`1000.00`).
4. **§2D Sprint 5** — expected:

   | Line | Expected |
   | :--- | :--- |
   | `1. fx` | `mdl_usd=200 provider=bnm derived=false rate>0` · `usd_eur=200 provider=ecb` · `bad_pair=422 EXCHANGE_RATE_UNAVAILABLE` |
   | `2. card loan` | `card=201 spend=201 loan=201 source=linked_account linked=true bal=300.00` |
   | `3. linked pay` | `pay=201 dest_is_card=true ledger_status=ledgerized card_bal=-200.00 loan_bal=200.00 acc_bal=900.00` (the line prints after a 5 s wait) |
   | `4. stored plan` | `generate=200 stale=false`, `get=200 same_plan=true stale=false` |
   | `5. cross-currency` | `missing_source=422 CROSS_CURRENCY_SOURCE_AMOUNT_REQUIRED`, `pay=201 source_amount=4400.00 MDL loan_bal=760.00` |
   | `6.` (after 5 s) | `ledger_status=ledgerized tx_amount=4400.00 MDL tx_dest=250.00 USD mdl_bal=5600.00`; `plan stale=true` |
   | `7. reverse` | `reverse=200`; after 5 s `loan_bal=1000.00 mdl_bal=10000.00` |

   If a `ledger_status` is still `pending`, wait 10 s and repeat that step's `GET`s.
5. **Logs, DLQs and the sweep** — as [Sprint 4 checklist §8](./sprint-4-gate-2-checklist.md#8-smoke-tests) step 5, with `exchange-rate-fetcher` added to the log loop and `ExchangeRateFetchDeadLetterQueueUrl` to the DLQ loop. Expected: no `ERROR` lines, all DLQs `0`, sweep `"pending_count":0,"stale_count":0,"failed_payment_ids":[]`.
6. **Browser** — [`smoke-tests.md` §3](./smoke-tests.md#3-browser-checklist-and-running-the-spa-locally) checks 1–9. Check 7 confirms the renamed fields render (`paid_date`, `opened_date`); check 9 covers the Sprint 5 UI (U1–U4b, built after this checklist was first written).
7. **Clean up** — delete the two Cognito test users and confirm the app client is back to its template settings with [`smoke-tests.md` "Verify the client after the revert"](./smoke-tests.md#verify-the-client-after-the-revert): `ALLOW_USER_SRP_AUTH ALLOW_REFRESH_TOKEN_AUTH`, the `COGNITO` provider, `PreventUserExistenceErrors` `ENABLED`.

---

## 11. Record the results

1. [`sprint_5_plan.md`](../roadmap/sprint-5/sprint_5_plan.md) §10: B0–B5 rows → ✅ with "dev schema re-created, deployed, smoke tests §2/§2C/§2D passed (date)", the coverage numbers and the `sam validate` result; W0 → ✅ or "skipped (confirmed through the Sprint 5 deploy)".
2. Answer the open item of §3 (`fx/mod.rs` coverage threshold) in the plan.
3. Attach `target/llvm-cov-domain-summary.txt` to the PR description.
4. Commit in `documentation` (and in `backend` only if something in `infrastructure/sam` had to change).

If anything failed, write down the step number, the command and the exact output, and stop; Gate 2 stays open.
