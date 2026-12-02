# Sprint 3 AWS Deployment & Redeploy Guide — FamilyLedger

> **Scope**: Curated, copy-pasteable workstation & CI runbook for deploying or upgrading **FamilyLedger Sprint 3** (`family_service` with `Role::Guest` + `accounts_service` + `ledger_service` + `snapshot_worker` + `47` Aurora DSQL migrations / `24` async indexes + `16` system categories) under the **Option B2 (3-Stack 1-Way DAG)** architecture (`services` $\rightarrow$ `core` & `data`).
>
> Designed for a workstation or CI runner equipped with **AWS CLI v2**, **AWS SAM CLI**, **Docker**, **`sqlx-cli`**, **`cargo-lambda`**, **`zig`**, and authenticated AWS credentials.
> For full multi-environment architecture, IAM policies, and teardown procedures, see [`aws-deployment-and-teardown.md`](../../architecture/aws-deployment-and-teardown.md).
>
> **Watermarked Snapshots & Async Worker (ADR-0006, revised 2026-12-02)**: `services-template.yaml` deploys `FamilyLedgerSnapshotWorkerFunction` (`snapshot_worker`) triggered by `LedgerEventsToSnapshotQueueRule` $\rightarrow$ `SnapshotRebuildQueue` (`MaximumBatchingWindowInSeconds: 5`, `ReportBatchItemFailures`, redrive to `SnapshotRebuildDlq` after 5 receives) plus two EventBridge Scheduler schedules (`SnapshotNightlySweepSchedule` at `02:00 UTC` daily, `SnapshotMonthEndCloseSchedule` at `00:10 UTC` on the 1st). Because Sprint 3 has not launched yet, `20260616000005_create_account_balance_snapshots.sql` includes `as_of TIMESTAMPTZ NOT NULL` directly in the initial `CREATE TABLE`, paired with 4 async `ledger_transactions` index migrations (`20261202000001`–`20261202000004`).

---

## Quick Decision Matrix

| Path | When to Use | Execution Order |
| :--- | :--- | :--- |
| **Path A — Upgrade Existing Sprint 2 $\rightarrow$ Sprint 3** | You already have live `familyledger-{core,data,services}-dev` stacks and an Aurora DSQL cluster from Sprint 2. | [§1 Pre-Flight](#1-workstation-pre-flight--local-verification-gate) $\rightarrow$ [§2 ARM64 Build](#2-cross-compile-all-5-arm64-lambda-binaries-providedal2023) $\rightarrow$ [§3 Path A (`data` $\rightarrow$ `migrate` $\rightarrow$ DSQL `GRANT` $\rightarrow$ `services`)](#3-path-a-upgrade--redeploy-existing-sprint-2-environment) $\rightarrow$ [§5 Smoke Tests](#5-live-aws-smoke-test-verification-cognito-idtoken--x-family-id) |
| **Path B — Fresh End-to-End AWS Bootstrap (Zero to Sprint 3)** | Provisioning a brand-new `dev`, `staging`, or `prod` environment with no existing DSQL cluster or SAM stacks. | [§1 Pre-Flight](#1-workstation-pre-flight--local-verification-gate) $\rightarrow$ [§2 ARM64 Build](#2-cross-compile-all-5-arm64-lambda-binaries-providedal2023) $\rightarrow$ [§4 Path B (DSQL $\rightarrow$ `core` $\rightarrow$ `data` $\rightarrow$ `migrate` $\rightarrow$ `familyledger_app` $\rightarrow$ `services` $\rightarrow$ `.env` $\rightarrow$ SPA)](#4-path-b-fresh-end-to-end-aws-bootstrap-zero-to-sprint-3) $\rightarrow$ [§5 Smoke Tests](#5-live-aws-smoke-test-verification-cognito-idtoken--x-family-id) |
| **Path C — Routine Services-Only Redeploy** | Sprint 3 schema, `GRANT`s, and `core`/`data` stacks are already live; only Rust handlers or routes in `family_service`, `accounts_service`, or `ledger_service` changed. | [§1.2 Offline Gate](#12-offline-rust-verification-gate-already-verified-on-dev-laptop) $\rightarrow$ [§2 Build modified Lambda(s)](#2-cross-compile-all-5-arm64-lambda-binaries-providedal2023) $\rightarrow$ [§3.5 Path C (`services` only)](#35-path-c-routine-services-only-redeploy) $\rightarrow$ [§5 Smoke Tests](#5-live-aws-smoke-test-verification-cognito-idtoken--x-family-id) |

---

## 1. Workstation Pre-Flight & Local Verification Gate

Sprint 3 Phase 1 (`Slice B0`–`B6`) offline Rust checks were verified during development, while workstation-only checks requiring **Docker**, **`sqlx-cli`**, **AWS SAM CLI**, and **`cargo-lambda`** must be executed here before deploying to AWS.

### 1.1 Verify Toolchain & Initialize Session Variables

**PowerShell (Windows):**
```powershell
aws --version          # AWS CLI v2
sam --version          # AWS SAM CLI
docker --version       # Docker Desktop / daemon running (for PG16 Testcontainers & optional psql)
sqlx --version         # sqlx-cli (optional: only if refreshing backend/.sqlx/)
cargo lambda --version # cargo-lambda >= 1.9.2
zig version            # zig >= 0.17.1
aws sts get-caller-identity

# Run from backend/
$BACKEND_DIR = (Get-Location).Path
$SAM_DIR     = Join-Path $BACKEND_DIR "infrastructure\sam"
$REGION      = "us-east-1"
$ENV         = "dev"   # dev | staging | prod
$ACCOUNT_ID  = (aws sts get-caller-identity --query Account --output text)

# Inspect existing DSQL clusters (Path A/C) or leave blank for Path B Step 1
aws dsql list-clusters --region $REGION --query "clusters[].{identifier:identifier,status:status}" --output table
$DSQL_ID          = "<YOUR_DSQL_CLUSTER_ID>"
$DSQL_ENDPOINT    = "$DSQL_ID.dsql.$REGION.on.aws"
$SERVICE_ROLE_ARN = "arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-$ENV"
```

**Bash / Zsh (macOS / Linux):**
```bash
aws --version && sam --version && docker --version && cargo lambda --version && zig version
aws sts get-caller-identity

# Run from backend/
export BACKEND_DIR="$(pwd)"
export SAM_DIR="${BACKEND_DIR}/infrastructure/sam"
export REGION="us-east-1"
export ENV="dev"   # dev | staging | prod
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

aws dsql list-clusters --region "$REGION" --query "clusters[].{identifier:identifier,status:status}" --output table
export DSQL_ID="<YOUR_DSQL_CLUSTER_ID>"
export DSQL_ENDPOINT="${DSQL_ID}.dsql.${REGION}.on.aws"
export SERVICE_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-${ENV}"
```

### 1.2 Offline Rust Verification Gate *(Verified Locally)*

Confirm zero lints, all unit/spec/router tests passing (including `domain --test spec_traceability` and `infrastructure --test migration_invariants` for `47` migrations / `24` indexes), and offline SQLx compilation:

```bash
cd "$BACKEND_DIR"
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
SQLX_OFFLINE=true cargo check --workspace --all-targets
```

### 1.3 Docker PostgreSQL 16 Layer 2a Suite *(Workstation Gate)*

With Docker running, execute the Testcontainers PostgreSQL 16 integration tests (`migrations_pg` verifying all `47` migrations / `24` indexes / `16` seeded system categories, `family_repository_pg`, `payment_account_repository_pg`, `ledger_repository_pg`, and `account_snapshot_repository_pg` acceptance tests `T1`–`T16`):

```bash
cd "$BACKEND_DIR"
cargo test -p infrastructure -- --ignored --test-threads=1
```

### 1.4 Optional `.sqlx/` Offline Cache Refresh *(Workstation Gate)*

Sprint 3 repositories use runtime `sqlx::query*` queries while Sprint 2 `family_repository` uses compile-time checked metadata in `backend/.sqlx/`. Refresh `backend/.sqlx/` whenever any compile-time checked `sqlx::query!` / `sqlx::query_as!` query changes:

```bash
# Point DATABASE_URL at a local Docker PG16 database migrated with backend/migrations/
export DATABASE_URL="postgres://postgres:postgres@localhost:5432/familyledger_dev"
cd "$BACKEND_DIR"
cargo sqlx prepare --workspace -- --all-targets
SQLX_OFFLINE=true cargo check --workspace --all-targets
```

### 1.5 AWS SAM Template Validation & Linting *(Workstation Gate)*

Validate all three Option B2 SAM templates with `cfn-lint`:

```bash
cd "$SAM_DIR"
sam validate -t template.yaml --lint
sam validate -t data-stream-template.yaml --lint
sam validate -t services-template.yaml --lint
```

---

## 2. Cross-Compile All 6 ARM64 Lambda Binaries (`provided.al2023`)

Compile the ARM64 Linux musl bootstrap binaries into `backend/target/lambda/<package>/bootstrap` before running `sam deploy`. Omit `cognito_pre_signup` when doing a Path A upgrade or Path C services-only redeploy where `core` did not change.

**PowerShell:**
```powershell
Set-Location $BACKEND_DIR

# Build cognito_pre_signup only for Path B (fresh bootstrap) or when core changed:
cargo lambda build --release --arm64 --package cognito_pre_signup

# Build data + services + worker Lambdas (required for Path A & Path B):
cargo lambda build --release --arm64 --package migrate_runner
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service
cargo lambda build --release --arm64 --package snapshot_worker
```

**Bash / Zsh:**
```bash
cd "$BACKEND_DIR"

# Build cognito_pre_signup only for Path B (fresh bootstrap) or when core changed:
cargo lambda build --release --arm64 --package cognito_pre_signup

# Build data + services + worker Lambdas (required for Path A & Path B):
cargo lambda build --release --arm64 --package migrate_runner
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service
cargo lambda build --release --arm64 --package snapshot_worker
```

Verify each required binary exists at `backend/target/lambda/<package>/bootstrap`.

---

## 3. Path A: Upgrade / Redeploy Existing Sprint 2 Environment

Execute Steps **A1 $\rightarrow$ A4** strictly in order to upgrade a live Sprint 2 environment (`36` migrations, `family_service` only) to Sprint 3 (`47` migrations, `16` system categories, `Role::Guest`, `accounts_service`, `ledger_service`, `snapshot_worker`).

> [!WARNING]
> **Frontend Coordination (`"other"` $\rightarrow$ `"guest"`, `FM-32`)**:
> After Step A4 completes, `family_service` enforces wire role `"guest"` and rejects legacy `"other"` (`400 INVALID_JSON` / `FM-32`), and `GET /profile/families` adds `membership.member_id` and `membership.permissions`. The **Sprint 2** `frontend-web/` SPA still sends/expects `"other"` until Phase 2 `Slice U0` is deployed. Coordinate the SPA rollout or verify backend endpoints via CLI ([§5](#5-live-aws-smoke-test-verification-cognito-idtoken--x-family-id)) before directing browser users to the upgraded `dev` environment.

### Step A1: Deploy `familyledger-data-{env}` (Updated `migrate_runner`)

Deploys the updated `migrate_runner` binary containing:
- **11 new Sprint 3 1-DDL migrations** (`36` $\rightarrow$ `47` total, `20` $\rightarrow$ `24` indexes): dropping/re-adding `role` `CHECK` constraints (`NOT VALID`) on `family_members` and `family_invite_tokens`, adding `payment_accounts.opening_balance`, creating `account_balance_snapshots` directly with `as_of TIMESTAMPTZ NOT NULL`, creating async indexes `idx_categories_family` and `idx_tx_amendment_of`, plus the 4 watermark visibility async indexes (`idx_tx_account_src_created`, `idx_tx_account_dst_created`, `idx_tx_account_src_deleted`, `idx_tx_account_dst_deleted`).
- Post-migration Rust normalizer rewriting any legacy `'other'` rows to `'guest'`, idempotent `ALTER TABLE ASYNC ... VALIDATE CONSTRAINT`, and idempotent seeding of **16 global system categories** (`family_id IS NULL`).

**PowerShell:**
```powershell
Set-Location $SAM_DIR
sam validate -t data-stream-template.yaml --lint
sam deploy `
  --template-file data-stream-template.yaml `
  --config-file samconfig-data.toml `
  --stack-name "familyledger-data-$ENV" `
  --s3-prefix "familyledger-data-$ENV" `
  --capabilities CAPABILITY_NAMED_IAM `
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID"
```

**Bash / Zsh:**
```bash
cd "$SAM_DIR"
sam validate -t data-stream-template.yaml --lint
sam deploy \
  --template-file data-stream-template.yaml \
  --config-file samconfig-data.toml \
  --stack-name "familyledger-data-${ENV}" \
  --s3-prefix "familyledger-data-${ENV}" \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides "Environment=${ENV} DsqlClusterIdentifier=${DSQL_ID}"
```

### Step A2: Invoke `familyledger-migrate-{env}` & Verify Migrations + Seeding

**PowerShell:**
```powershell
Set-Location $BACKEND_DIR
aws lambda invoke `
  --function-name "familyledger-migrate-$ENV" `
  --region $REGION `
  --log-type Tail `
  --cli-binary-format raw-in-base64-out `
  --payload '{}' `
  target\migrate-response.json

Get-Content target\migrate-response.json
Remove-Item target\migrate-response.json -Force

# Verify structured JSON logs (normalized_roles + seeded_categories: 16)
aws logs tail "/aws/lambda/familyledger-migrate-$ENV" --since 5m --region $REGION
```

**Bash / Zsh:**
```bash
cd "$BACKEND_DIR"
aws lambda invoke \
  --function-name "familyledger-migrate-${ENV}" \
  --region "$REGION" \
  --log-type Tail \
  --cli-binary-format raw-in-base64-out \
  --payload '{}' \
  target/migrate-response.json

cat target/migrate-response.json && rm -f target/migrate-response.json
aws logs tail "/aws/lambda/familyledger-migrate-${ENV}" --since 5m --region "$REGION"
```

**Expected Verification Output (Upgrading from Sprint 2):**
1. Lambda JSON response:
   ```json
   {"message":"Schema migrations completed successfully","total_migrations":47,"applied_now":11,"already_applied":36,"active_async_jobs":0}
   ```
2. CloudWatch structured log entry containing `"message":"Schema migrations completed"`, `normalized_roles` (count of legacy `'other'` rows updated to `'guest'`, `0` if none), and `seeded_categories: 16` (`0` on subsequent idempotent re-invocations).
3. Optional DSQL job audit (while connected in Step A3 below): `SELECT * FROM sys.jobs;` should report zero pending async index/validation jobs.

### Step A3: CRITICAL One-Time Aurora DSQL `GRANT` Upgrade

> [!CAUTION]
> **Mandatory Before Deploying `accounts_service`**:
> Sprint 2's bootstrap granted only `SELECT, INSERT` on `account_balance_snapshots` to `familyledger_app`. Sprint 3 Slice B5 (`DsqlAccountSnapshotRepository::upsert`) uses `INSERT ... ON CONFLICT (account_id, year_month) DO UPDATE` so month-end balance snapshots can be recomputed idempotently, which requires PostgreSQL **`UPDATE`** privilege on `account_balance_snapshots`. Without this one-time `GRANT`, snapshot upserts fail with `42501 permission denied for table account_balance_snapshots`.

Connect to Aurora DSQL as `admin` (via native `psql` or Docker `postgres:16-alpine`):

**PowerShell:**
```powershell
$env:PGPASSWORD = (aws dsql generate-db-connect-admin-auth-token --region $REGION --hostname $DSQL_ENDPOINT --expires-in 3600)
$env:PGSSLMODE  = "require"

# Native psql (or Docker fallback: docker run --rm -it -e PGPASSWORD=$env:PGPASSWORD -e PGSSLMODE=require postgres:16-alpine psql --host $DSQL_ENDPOINT --username admin --dbname postgres)
psql --host $DSQL_ENDPOINT --username admin --dbname postgres
```

**Bash / Zsh:**
```bash
export PGPASSWORD="$(aws dsql generate-db-connect-admin-auth-token --region "$REGION" --hostname "$DSQL_ENDPOINT" --expires-in 3600)"
export PGSSLMODE="require"

# Native psql (or Docker fallback: docker run --rm -it -e PGPASSWORD -e PGSSLMODE postgres:16-alpine psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres)
psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
```

Execute in autocommit mode (one statement at a time):

```sql
GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;
```

Verify active jobs, IAM mapping, and seeded categories, then disconnect and clear `PGPASSWORD`:

```sql
SELECT * FROM sys.jobs;
SELECT * FROM sys.iam_pg_role_mappings;
SELECT COUNT(*) AS system_categories FROM ledger_categories WHERE family_id IS NULL;
\q
```

```powershell
# PowerShell: clear ephemeral token
Remove-Item Env:\PGPASSWORD
```
```bash
# Bash / Zsh: clear ephemeral token
unset PGPASSWORD
```

### Step A4: Deploy `familyledger-services-{env}` (All 4 Lambdas / 24 HTTP Routes + Snapshot Worker)

Deploys the updated `family_service` (`9` routes), `accounts_service` (`6` routes), `ledger_service` (`9` routes, including `PUT /transactions/{id}` wired to emit RFC 9457 `405 METHOD_NOT_ALLOWED`), and `snapshot_worker` (`SnapshotRebuildQueue` + `SnapshotRebuildDlq`, `LedgerEventsToSnapshotQueueRule`, `SnapshotNightlySweepSchedule`, `SnapshotMonthEndCloseSchedule`) — **24** HTTP routes total on `FamilyLedgerApi` plus async snapshot rebuilds.

**PowerShell:**
```powershell
Set-Location $SAM_DIR
sam validate -t services-template.yaml --lint
sam deploy `
  --template-file services-template.yaml `
  --config-file samconfig-services.toml `
  --stack-name "familyledger-services-$ENV" `
  --s3-prefix "familyledger-services-$ENV" `
  --capabilities CAPABILITY_NAMED_IAM `
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV"

aws cloudformation describe-stacks `
  --stack-name "familyledger-services-$ENV" `
  --region $REGION `
  --query "Stacks[0].Outputs" `
  --output table
```

**Bash / Zsh:**
```bash
cd "$SAM_DIR"
sam validate -t services-template.yaml --lint
sam deploy \
  --template-file services-template.yaml \
  --config-file samconfig-services.toml \
  --stack-name "familyledger-services-${ENV}" \
  --s3-prefix "familyledger-services-${ENV}" \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides "Environment=${ENV} DsqlClusterIdentifier=${DSQL_ID} CoreStackName=familyledger-core-${ENV} DataStackName=familyledger-data-${ENV}"

aws cloudformation describe-stacks \
  --stack-name "familyledger-services-${ENV}" \
  --region "$REGION" \
  --query "Stacks[0].Outputs" \
  --output table
```

> [!IMPORTANT]
> **One-Time DSQL IAM Binding for `snapshot_worker`**:
> `FamilyLedgerSnapshotWorkerFunction` runs under its own least-privilege role (`familyledger-snapshot-worker-role-${ENV}`, created in `services-template.yaml`) with `DSQL_USER=familyledger_app`. After deploying `services-template.yaml` for the first time (in Path A or Path B), connect to Aurora DSQL as `admin` once and run:
> ```sql
> AWS IAM GRANT familyledger_app TO 'arn:aws:iam::<ACCOUNT_ID>:role/familyledger-snapshot-worker-role-<ENV>';
> ```
> Then confirm `SELECT * FROM sys.iam_pg_role_mappings;` lists both `familyledger-service-role-<ENV>` and `familyledger-snapshot-worker-role-<ENV>` before clearing `PGPASSWORD`.

Proceed to [§5 Live AWS Smoke-Test Verification](#5-live-aws-smoke-test-verification-cognito-idtoken--x-family-id).

### 3.5 Path C: Routine Services-Only Redeploy

Once Sprint 3 migrations and `GRANT`s are already in place, routine handler/domain changes only rebuild the modified service crate(s) and redeploy `familyledger-services-{env}`:

```bash
cd "$BACKEND_DIR"
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service
cargo lambda build --release --arm64 --package snapshot_worker

cd "$SAM_DIR"
sam validate -t services-template.yaml --lint
sam deploy \
  --template-file services-template.yaml \
  --config-file samconfig-services.toml \
  --stack-name "familyledger-services-${ENV}" \
  --s3-prefix "familyledger-services-${ENV}" \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides "Environment=${ENV} DsqlClusterIdentifier=${DSQL_ID} CoreStackName=familyledger-core-${ENV} DataStackName=familyledger-data-${ENV}"
```

---

## 4. Path B: Fresh End-to-End AWS Bootstrap (Zero to Sprint 3)

For a brand-new `dev`, `staging`, or `prod` environment with zero existing resources, follow the exact forward DAG order below (full command listings and IAM prerequisites live in [`aws-deployment-and-teardown.md` §2–§3](../../architecture/aws-deployment-and-teardown.md#3-clean-end-to-end-bootstrap-from-zero-to-working-system)):

1. **Provision Aurora DSQL Cluster**:
   - Run `aws dsql create-cluster --region $REGION --tags Environment=$ENV,Project=FamilyLedger` and wait until `status == ACTIVE`. Record `$DSQL_ID` and `$DSQL_ENDPOINT`.
2. **Deploy `familyledger-core-{env}` (`template.yaml`)**:
   - Ensure `cognito_pre_signup` is compiled ([§2](#2-cross-compile-all-6-arm64-lambda-binaries-providedal2023)), then `sam deploy --template-file template.yaml --config-file samconfig.toml --stack-name "familyledger-core-$ENV" ...`.
3. **Deploy `familyledger-data-{env}` (`data-stream-template.yaml`)**:
   - Ensure `migrate_runner` is compiled ([§2](#2-cross-compile-all-6-arm64-lambda-binaries-providedal2023)), then `sam deploy --template-file data-stream-template.yaml --config-file samconfig-data.toml --stack-name "familyledger-data-$ENV" --capabilities CAPABILITY_NAMED_IAM --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID"`.
4. **Invoke `familyledger-migrate-{env}`**:
   - Invoke with payload `'{}'` and verify:
     ```json
     {"message":"Schema migrations completed successfully","total_migrations":47,"applied_now":47,"already_applied":0,"active_async_jobs":0}
     ```
   - Confirm CloudWatch logs show `seeded_categories: 16` and zero active async jobs.
5. **Bootstrap `familyledger_app` DSQL Role as `admin`** *(1 statement per transaction; note `account_balance_snapshots` is included in `SELECT, INSERT, UPDATE`)*:
   ```sql
   CREATE ROLE familyledger_app WITH LOGIN;
   ```
   ```sql
   AWS IAM GRANT familyledger_app TO '<SERVICE_ROLE_ARN>';
   ```
   ```sql
   GRANT USAGE ON SCHEMA public TO familyledger_app;

   -- Read-only reference table (no write access to _sqlx_migrations)
   GRANT SELECT ON TABLE
     exchange_rates
   TO familyledger_app;

   -- Append-only tables (SELECT + INSERT only; no UPDATE/DELETE)
   GRANT SELECT, INSERT ON TABLE
     debt_loan_payments,
     debt_repayment_plans,
     recurring_payment_records,
     goal_contributions
   TO familyledger_app;

   -- Mutable / soft-deletable domain tables & idempotent snapshot upserts (no DELETE, no _sqlx_migrations)
   GRANT SELECT, INSERT, UPDATE ON TABLE
     family_families,
     family_members,
     family_invite_tokens,
     payment_accounts,
     account_balance_snapshots,
     ledger_categories,
     ledger_transactions,
     debt_loan_kinds,
     debt_loans,
     recurring_payments,
     budget_monthly_budgets,
     budget_envelopes,
     planning_savings_goals
   TO familyledger_app;
   ```
   ```sql
   ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE ON TABLES TO familyledger_app;
   ```
   Verify `SELECT * FROM sys.iam_pg_role_mappings;` and clear `PGPASSWORD`.
6. **Deploy `familyledger-services-{env}` (`services-template.yaml`)**:
   - Ensure `family_service`, `accounts_service`, `ledger_service`, and `snapshot_worker` are compiled ([§2](#2-cross-compile-all-6-arm64-lambda-binaries-providedal2023)), then deploy `services-template.yaml` (see [Step A4](#step-a4-deploy-familyledger-services-env-all-4-lambdas--24-http-routes--snapshot-worker)).
7. **Sync All 3 Stack Outputs to `backend/.env.{env}`** (gitignored):
   - Follow [`aws-deployment-and-teardown.md` Step 7](../../architecture/aws-deployment-and-teardown.md#step-7-synchronize-all-3-stack-outputs-to-backendenvenv--smoke-check) to capture `COGNITO_USER_POOL_ID`, `COGNITO_CLIENT_ID`, `API_GATEWAY_URL`, `CLOUDFRONT_URL`, `DSQL_ENDPOINT`, and `EVENT_BUS_NAME`.
8. **Build & Deploy Frontend Angular SPA (`frontend-web/`)** *(after Phase 2 `Slice U0` aligns `"guest"`)*:
   - Follow [`aws-deployment-and-teardown.md` Step 8](../../architecture/aws-deployment-and-teardown.md#step-8-build--deploy-frontend-angular-spa-frontend-web-to-s3--cloudfront) and always `git checkout -- src/environments/` after building so zero real AWS IDs enter Git.

---

## 5. Live AWS Smoke-Test Verification (Cognito `IdToken` + `X-Family-Id`)

> [!IMPORTANT]
> **Always send Cognito `IdToken` (NOT `AccessToken`)**: `FamilyLedgerApi` validates `aud = CognitoWebAppClientId`, which Cognito includes only in `IdToken` (with `email_verified = true`). Sending an `AccessToken` fails at API Gateway with `401 Unauthorized`.

### 5.1 Fetch Live Outputs & Obtain a Smoke-Test Cognito `IdToken`

Fetch `$API_URL`, `$USER_POOL_ID`, and `$CLIENT_ID` from CloudFormation (or load from `backend/.env.$ENV`), then obtain an `IdToken` using Hosted UI OAuth2 or the temporary `ADMIN_USER_PASSWORD_AUTH` flow (with immediate revert to `ALLOW_USER_SRP_AUTH ALLOW_REFRESH_TOKEN_AUTH`) documented in [`sprint-2/aws-deployment-guide.md` §6.1](../sprint-2/aws-deployment-guide.md#61-create-two-test-users--obtain-idtokens-alice--owner-bob--member).

```powershell
$API_URL = aws cloudformation describe-stacks `
  --stack-name "familyledger-services-$ENV" `
  --region $REGION `
  --query "Stacks[0].Outputs[?OutputKey=='ApiGatewayUrl'].OutputValue" `
  --output text

# Set $ALICE_TOKEN to a valid Cognito IdToken (email_verified=true)
$ALICE_TOKEN = "<COGNITO_ID_TOKEN>"
```

### 5.2 End-to-End Sprint 3 API Verification Script (PowerShell)

Exercises `family_service` (`member_id` + `permissions`), `accounts_service` (`POST`/`GET`/`PUT /accounts`, `GET /accounts/{id}/snapshots`), and `ledger_service` (`GET /categories`, `POST /transactions` create + idempotent replay + `409` conflict, `GET /transactions` keyset cursor, `PUT /transactions/{id}` `405`, `POST /transactions/{id}/amend`, `DELETE /transactions/{id}`):

```powershell
function Invoke-FlApi {
    param(
        [string]$Method,
        [string]$Path,
        [string]$Token = "",
        [string]$FamilyId = "",
        [object]$Body = $null
    )
    $headers = @{}
    if ($Token)    { $headers["Authorization"] = "Bearer $Token" }
    if ($FamilyId) { $headers["X-Family-Id"]   = $FamilyId }

    $params = @{ Method = $Method; Uri = "$API_URL$Path"; Headers = $headers; ContentType = "application/json" }
    if ($null -ne $Body) { $params["Body"] = ($Body | ConvertTo-Json -Depth 6 -Compress) }

    try {
        $resp = Invoke-WebRequest @params
        $json = if ($resp.Content) { $resp.Content | ConvertFrom-Json } else { $null }
        [PSCustomObject]@{ Status = [int]$resp.StatusCode; Body = $json }
    } catch {
        $status = [int]$_.Exception.Response.StatusCode
        $raw = (New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd()
        $json = if ($raw) { try { $raw | ConvertFrom-Json } catch { $raw } } else { $null }
        [PSCustomObject]@{ Status = $status; Body = $json }
    }
}

# 1. Create or reuse a family, then verify GET /profile/families includes member_id & permissions
$fam = Invoke-FlApi POST "/families" -Token $ALICE_TOKEN -Body @{
    name = "Sprint 3 Smoke Family"; home_currency = "USD"; owner_display_name = "Alice"
}
$FAMILY_ID = $fam.Body.id
$prof = Invoke-FlApi GET "/profile/families" -Token $ALICE_TOKEN
$m = ($prof.Body.items | Where-Object { $_.family.id -eq $FAMILY_ID }).membership
"1. GET /profile/families -> $($prof.Status) (member_id=$($m.member_id), role=$($m.role), perms=$($m.permissions.Count))"

# 2. Payment Accounts: POST -> GET -> PUT /accounts
$accCreate = Invoke-FlApi POST "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Main Checking"; kind = "bank_account"; currency = "USD"; opening_balance = "1000.00"; included_in_budget = $true
}
$ACC_ID = $accCreate.Body.id
$accList = Invoke-FlApi GET "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$accPut = Invoke-FlApi PUT "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Primary Checking"; bank_name = "Demo Bank"; included_in_budget = $true
}
"2. Accounts POST/GET/PUT -> $($accCreate.Status)/$($accList.Status)/$($accPut.Status) (balance=$($accPut.Body.current_balance.amount) $($accPut.Body.current_balance.currency))"

# 3. Categories: GET /categories -> expect >= 16 global system categories
$cats = Invoke-FlApi GET "/categories" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$sysCount = ($cats.Body.items | Where-Object { $_.is_system -eq $true }).Count
$GROCERIES_ID = ($cats.Body.items | Where-Object { $_.name -eq "Groceries" -and $_.is_system -eq $true }).id
"3. GET /categories -> $($cats.Status) (system_categories=$sysCount, groceries_id=$GROCERIES_ID)"

# 4. POST /transactions -> 201 Created, identical replay -> 200 OK (0 dup events), payload mismatch -> 409 IDEMPOTENCY_CONFLICT
$IDEM_KEY = [guid]::NewGuid().Guid
$txBody = @{
    kind              = "expense"
    amount            = @{ amount = "45.50"; currency = "USD" }
    source_account_id = $ACC_ID
    category_id       = $GROCERIES_ID
    description       = "Weekly groceries"
    occurred_at       = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    idempotency_key   = $IDEM_KEY
}
$tx1 = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txBody
$TX_ID = $tx1.Body.id
$txReplay = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txBody
$txConflictBody = $txBody.Clone(); $txConflictBody["amount"] = @{ amount = "99.00"; currency = "USD" }
$txConflict = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txConflictBody
"4. POST /transactions -> create=$($tx1.Status), replay=$($txReplay.Status) (same_id=$($tx1.Body.id -eq $txReplay.Body.id)), conflict=$($txConflict.Status) ($($txConflict.Body.code))"

# 5. GET /transactions -> verify keyset pagination (limit=1)
$page1 = Invoke-FlApi GET "/transactions?limit=1" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"5. GET /transactions?limit=1 -> $($page1.Status) (count=$($page1.Body.items.Count), has_more=$($page1.Body.has_more), next_cursor=$($page1.Body.next_cursor))"

# 6. PUT /transactions/{id} -> expect 405 METHOD_NOT_ALLOWED (ADR-0012 immutability)
$txPut = Invoke-FlApi PUT "/transactions/$TX_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txBody
"6. PUT /transactions/{id} -> $($txPut.Status) ($($txPut.Body.code))"

# 7. POST /transactions/{id}/amend -> 201 Created { reversal, corrected } & verify derived balance (1000.00 - 50.00 = 950.00)
$amendBody = $txBody.Clone()
$amendBody["amount"] = @{ amount = "50.00"; currency = "USD" }
$amendBody["idempotency_key"] = [guid]::NewGuid().Guid
$amend = Invoke-FlApi POST "/transactions/$TX_ID/amend" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $amendBody
$CORRECTED_ID = $amend.Body.corrected.id
$accAfterAmend = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"7. POST /transactions/{id}/amend -> $($amend.Status) (rev=$($amend.Body.reversal.kind), corr_id=$CORRECTED_ID, derived_balance=$($accAfterAmend.Body.current_balance.amount))"

# 8. DELETE /transactions/{id} -> 204 No Content (soft-delete corrected entry -> derived balance returns to 1000.00)
$txDel = Invoke-FlApi DELETE "/transactions/$CORRECTED_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$accAfterDel = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"8. DELETE /transactions/{id} -> $($txDel.Status) (derived_balance=$($accAfterDel.Body.current_balance.amount))"

# 9. GET /accounts/{id}/snapshots -> 200 OK { items, next_cursor, has_more }
$snaps = Invoke-FlApi GET "/accounts/$ACC_ID/snapshots" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"9. GET /accounts/{id}/snapshots -> $($snaps.Status) (items=$($snaps.Body.items.Count), has_more=$($snaps.Body.has_more))"
```

*(Bash/Zsh users can execute the same sequence with `curl -sS -H "Authorization: Bearer $ALICE_TOKEN" -H "X-Family-Id: $FAMILY_ID" -H "Content-Type: application/json"` against `"$API_URL"`.)*

### 5.3 Verify CloudWatch Logs & Snapshot Worker (`SQS`, `DLQ`, Scheduler)

Confirm zero `ERROR` entries (verifying `familyledger_app` DSQL connectivity, `BEGIN READ ONLY`, OCC retries, EventBridge `PutEvents` delivery, and EMF `HomeHarmony/SnapshotWorker` metrics):

```bash
aws logs tail "/aws/lambda/familyledger-family-service-${ENV}"   --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-accounts-service-${ENV}" --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-ledger-service-${ENV}"   --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-snapshot-worker-${ENV}"  --since 10m --region "$REGION"

# Confirm zero messages sitting in the SnapshotRebuildDlq
DLQ_URL="$(aws cloudformation describe-stacks --stack-name "familyledger-services-${ENV}" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SnapshotRebuildDlqUrl'].OutputValue" --output text)"
aws sqs get-queue-attributes --queue-url "$DLQ_URL" --region "$REGION" \
  --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible
```

*(Optional manual sweep test `T16`)* Invoke `familyledger-snapshot-worker-${ENV}` with `'{"trigger":"nightly_sweep"}'` and confirm `"AccountsRepaired"` in CloudWatch EMF logs.

---

## 6. Troubleshooting, Rollback & Clean Teardown Pointers

| Symptom | Root Cause | Resolution |
| :--- | :--- | :--- |
| **`42501 permission denied for table account_balance_snapshots`** | Upgraded from Sprint 2 without granting `UPDATE` on `account_balance_snapshots` | Connect as `admin` and run `GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;` ([Step A3](#step-a3-critical-one-time-aurora-dsql-grant-upgrade)). |
| **`400 INVALID_JSON` when inviting/updating role `"other"`** | Sprint 2 SPA or legacy client still sends `"other"` after Sprint 3 `Role::Guest` (`FM-32`) deploy | Send `"guest"` from CLI/API clients and deploy Phase 2 `Slice U0` SPA update. |
| **`401 Unauthorized` before Lambda runs** | Sent Cognito `AccessToken` instead of `IdToken`, or `API_URL` points to a stale stack | Use `AuthenticationResult.IdToken` (`email_verified = true`) and refresh `API_URL` from `familyledger-services-{env}` outputs. |
| **`404 Not Found` on `PUT /transactions/{id}` instead of `405`** | Deployed older `services-template.yaml` lacking the explicit `PUT /transactions/{id}` event mapping | Confirm `services-template.yaml` maps `PUT /transactions/{id}` to `FamilyLedgerLedgerServiceFunction` and redeploy `services`. |
| **`migrate_runner` reports `active_async_jobs > 0` or times out** | Aurora DSQL `CREATE INDEX ASYNC` or `ALTER TABLE ASYNC ... VALIDATE CONSTRAINT` job is still running | Re-invoke `familyledger-migrate-{env}` with `'{}'` (idempotent; waits via `CALL sys.wait_for_job`) or inspect `SELECT * FROM sys.jobs;`. |
| **`500 INTERNAL_ERROR` on `accounts_service` or `ledger_service`** | Missing `familyledger_app` IAM mapping or missing `GRANT` on `public` tables | Verify `SELECT * FROM sys.iam_pg_role_mappings;` and re-run the `GRANT` statements in [§4 Step 5](#4-path-b-fresh-end-to-end-aws-bootstrap-zero-to-sprint-3). |
| **Non-zero `AccountsRepaired` metric or items in `SnapshotRebuildDlq`** | EventBridge delivery loss or repeated `snapshot_worker` failure (5 SQS receives exceeded) | Inspect `/aws/lambda/familyledger-snapshot-worker-${ENV}` logs for failing record errors, confirm EventBridge rule target permissions, and redrive DLQ after fixing. |

### Safe Rollback

`familyledger-services-{env}` is stateless (aside from ephemeral SQS retry messages in `SnapshotRebuildQueue`). Rolling back or deleting `familyledger-services-{env}` removes only API Gateway, the 4 Lambdas, the SQS queues, and the EventBridge/Scheduler triggers without affecting Cognito, S3, CloudFront, EventBridge bus, or Aurora DSQL data:

```bash
sam delete --stack-name "familyledger-services-${ENV}" --region "$REGION"
```

### Complete Clean Teardown (`$0.00` Guarantee)

To decommission an entire environment cleanly, always delete resources strictly in **reverse Option B2 DAG order** (`familyledger-services-{env}` $\rightarrow$ `familyledger-data-{env}` $\rightarrow$ empty versioned S3 SPA bucket $\rightarrow$ `familyledger-core-{env}` $\rightarrow$ disable deletion protection & delete Aurora DSQL cluster) using [`aws-deployment-and-teardown.md` §5](../../architecture/aws-deployment-and-teardown.md#5-complete-teardown-zero-leftover-resources--000-guarantee).
