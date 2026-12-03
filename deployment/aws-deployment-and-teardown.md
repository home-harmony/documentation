# AWS Deployment, Operations & Teardown Guide — FamilyLedger

> **Scope**: Authoritative product-wide runbook for bootstrapping, operating, scaling across environments (`dev`, `staging`, `prod`), upgrading, recreating, and completely tearing down all FamilyLedger AWS infrastructure under the **Option B2 (3-Stack 1-Way DAG)** architecture (`services` $\rightarrow$ `core` & `data`). Every component operates at **`$0.00` idle cost**.
>
> New here? Read the [Deployment Hub](./README.md) first for a one-page overview and a "which runbook do I need?" table.
>
> Upgrading an environment created before Sprint 3? See [§4.4](#44-upgrading-an-existing-sprint-2-environment-to-sprint-3). Verifying a live deployment? See [`smoke-tests.md`](./smoke-tests.md).

---

## 1. Architecture & Provisioned AWS Objects (Option B2)

FamilyLedger isolates stateful/edge assets, shared IAM/event foundations, and stateless compute across **one AWS CLI-managed Aurora DSQL cluster** and **three AWS SAM stacks** in [`backend/infrastructure/sam/`](../../backend/infrastructure/sam/README.md). This 1-way Directed Acyclic Graph ensures frequent Lambda/API deployments in `services` never touch Cognito User Pools, S3, CloudFront, or database state.

```mermaid
flowchart TD
    subgraph CLI["AWS CLI (Stateful Database)"]
        DSQL[("Amazon Aurora DSQL Cluster\nPostgreSQL 16 Compatible\ndeletionProtectionEnabled: true")]
    end

    subgraph CoreStack["1. SAM Stack: familyledger-core-{env} (template.yaml)"]
        CognitoPool["Cognito User Pool\nfamilyledger-users-{env}\n(Identity only: sub, email)"]
        CognitoClient["Cognito Web App Client\nfamilyledger-web-{env}"]
        CognitoDomain["Cognito Hosted UI Domain\nfamilyledger-{env}-{AccountId}"]
        SpaBucket["S3 Bucket (Private, Versioned, AES256)\nfamilyledger-spa-{env}-{AccountId}"]
        SpaBucketPolicy["S3 Bucket Policy (CloudFront OAC)"]
        CdnOac["CloudFront OAC (SigV4)"]
        Cdn["CloudFront Distribution\n(HTTPS + 403/404 -> /index.html)"]
        CognitoPool --> CognitoClient
        CognitoPool --> CognitoDomain
        SpaBucket --> SpaBucketPolicy
        CdnOac --> Cdn
        SpaBucketPolicy --> Cdn
    end

    subgraph DataStack["2. SAM Stack: familyledger-data-{env} (data-stream-template.yaml)"]
        EventBus["EventBridge Custom Bus\nfamilyledger-events-{env}"]
        ServiceRole["IAM Role: familyledger-service-role-{env}\n(dsql:DbConnect + events:PutEvents)"]
        MigrateRole["IAM Role: familyledger-migration-runner-role-{env}\n(dsql:DbConnect + dsql:DbConnectAdmin)"]
        MigrateFn["Lambda: familyledger-migrate-{env}\n(ARM64 provided.al2023)"]
        MigrateRole --> MigrateFn
    end

    subgraph ServicesStack["3. SAM Stack: familyledger-services-{env} (services-template.yaml)"]
        HttpApi["API Gateway HTTP API + Stage {env}\n(Cognito JWT Authorizer + X-Family-Id CORS)"]
        FamilyFn["Lambda: familyledger-family-service-{env}\n(DSQL_USER=familyledger_app)"]
        AccountsFn["Lambda: familyledger-accounts-service-{env}\n(DSQL_USER=familyledger_app)"]
        LedgerFn["Lambda: familyledger-ledger-service-{env}\n(DSQL_USER=familyledger_app)"]
        FutureFns["Planned S4-S7 Lambdas:\ndebt, budget, recurring,\nplanning, notif, fx"]
        HttpApi --> FamilyFn
        HttpApi --> AccountsFn
        HttpApi --> LedgerFn
        HttpApi -.-> FutureFns
    end

    CoreStack -.->|"Fn::ImportValue (CognitoUserPoolId, CognitoWebClientId, CloudFrontUrl)"| ServicesStack
    DataStack -.->|"Fn::ImportValue (ServiceRoleArn, EventBusName)"| ServicesStack
    DSQL -->|"DsqlClusterIdentifier param"| ServiceRole
    DSQL -->|"DsqlClusterIdentifier param"| MigrateRole
    MigrateFn -->|"DDL Migrations + Seed (admin)"| DSQL
    FamilyFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    AccountsFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    LedgerFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    FamilyFn -->|"events:PutEvents"| EventBus
    AccountsFn -->|"events:PutEvents"| EventBus
    LedgerFn -->|"events:PutEvents"| EventBus
    FutureFns -.->|"Read/Write OCC + PutEvents"| DSQL
    FutureFns -.-> EventBus
```

### Complete AWS Resource Inventory

| Provisioning Layer | Logical / Physical Resource | AWS Resource Type | Role & ADR Alignment | Idle Cost |
| :--- | :--- | :--- | :--- | :--- |
| **AWS CLI** | `<DSQL_CLUSTER_ID>` | `AWS::DSQL::Cluster` | Serverless active-active PostgreSQL 16 database ([`ADR-0001`](../decisions/0001-aurora-dsql-serverless-db.md)) | **$0.00** |
| **SAM `core`** (`template.yaml`) | `FamilyLedgerUserPool` (`familyledger-users-{env}`) | `AWS::Cognito::UserPool` | Identity-only Cognito user pool (`sub`, `email`); no tenant schema attributes ([`ADR-0011`](../decisions/0011-multi-family-membership.md)) | **$0.00** |
| **SAM `core`** (`template.yaml`) | `FamilyLedgerWebAppClient` (`familyledger-web-{env}`) | `AWS::Cognito::UserPoolClient` | Public OAuth2 Authorization Code + SRP client (`IdToken`/`AccessToken` 1h, refresh 30d) | **$0.00** |
| **SAM `core`** (`template.yaml`) | `FamilyLedgerUserPoolDomain` (`familyledger-{env}-{AccountId}`) | `AWS::Cognito::UserPoolDomain` | Cognito Hosted UI OAuth2 endpoints | **$0.00** |
| **SAM `core`** (`template.yaml`) | `FamilyLedgerSpaBucket` (`familyledger-spa-{env}-{AccountId}`) | `AWS::S3::Bucket` | Private, AES-256 encrypted, versioned bucket for Angular SPA assets | **$0.00** |
| **SAM `core`** (`template.yaml`) | `FamilyLedgerSpaBucketPolicy` + `FamilyLedgerCdnOac` | `BucketPolicy` + `OriginAccessControl` | SigV4 OAC restricting `s3:GetObject` to CloudFront | **$0.00** |
| **SAM `core`** (`template.yaml`) | `FamilyLedgerCdn` | `AWS::CloudFront::Distribution` | Edge HTTPS CDN with `403`/`404` $\rightarrow$ `/index.html` SPA fallback | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerEventBus` (`familyledger-events-{env}`) | `AWS::Events::EventBus` | Custom domain event bus replacing Kinesis Data Streams ([`ADR-0017`](../decisions/0017-cdc-and-event-publishing-strategies.md)) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerServiceRole` (`familyledger-service-role-{env}`) | `AWS::IAM::Role` | Least-privilege microservice Lambda role (`dsql:DbConnect` + `events:PutEvents`) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerMigrationRunnerRole` (`familyledger-migration-runner-role-{env}`) | `AWS::IAM::Role` | Schema migration role (`dsql:DbConnect` + `dsql:DbConnectAdmin`) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerMigrateRunnerFunction` (`familyledger-migrate-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda (`provided.al2023`) executing `43` embedded DSQL migrations, `CALL sys.wait_for_job`, role normalization, and `16` system categories seed | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerApi` (stage `{env}`) | `AWS::Serverless::HttpApi` | HTTP API front-door with `CognitoJwtAuthorizer` + `X-Family-Id` CORS (`24` routes across `3` services in Sprint 3+) | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerFamilyServiceFunction` (`familyledger-family-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `9` Identity/Family endpoints (`Role::Guest`, `member_id`/`permissions`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerAccountsServiceFunction` (`familyledger-accounts-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `6` Payment Accounts & Monthly Snapshots endpoints (`ADR-0006`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerLedgerServiceFunction` (`familyledger-ledger-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `9` Categories & Immutable Ledger endpoints (`ADR-0002`, `ADR-0012`, `ADR-0015`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM CLI Managed** | `aws-sam-cli-managed-default` | CloudFormation + S3 | Shared SAM deployment staging bucket (`resolve_s3 = true`) | **$0.00** |

> [!NOTE]
> **Historical Refactoring Context (`ADR-0011` & `ADR-0017`)**: Early Sprint 1 stacks placed `FamilyLedgerApi` in `template.yaml`, custom `family_id`/`family_role` attributes on Cognito, and a Kinesis stream in `data-stream-template.yaml`. Because Cognito cannot delete schema attributes in place and Kinesis incurred fixed hourly charges, `core` was stripped down to identity-only Cognito + static CDN, `data` moved to direct EventBridge publishing, and `services` assumed ownership of `FamilyLedgerApi` and all Rust HTTP Lambdas.

---

## 2. Prerequisites, Toolchain & Multi-Environment Configuration

### 2.1 Local Toolchain (Backend & Frontend)

**Shell & OS conventions (Windows, macOS, Linux):**

- Command listings in this runbook are written for **PowerShell 7+ (`pwsh`)**, which runs identically on Windows, macOS and Linux (install: `winget install Microsoft.PowerShell`, `brew install powershell`, or the [Linux packages](https://learn.microsoft.com/powershell/scripting/install/installing-powershell)). Paths use forward slashes (`/`), which PowerShell accepts on every OS.
- **Bash / Zsh users:** every runbook step also has a collapsible **Bash / Zsh** block (or a `bash` block right after the PowerShell one) — use whichever you prefer. The commands translate mechanically:

  | PowerShell | Bash / Zsh |
  | :--- | :--- |
  | `$ENV = "dev"` | `export ENV="dev"` |
  | `$X = (aws ... --output text)` | `X=$(aws ... --output text)` |
  | `` ` `` at end of line (continuation) | `\` at end of line |
  | `Set-Location $DIR` | `cd "$DIR"` |
  | `Get-Content f` / `Remove-Item f -Force` | `cat f` / `rm -f f` |
  | `$env:PGPASSWORD = "..."` / `Remove-Item Env:\PGPASSWORD` | `export PGPASSWORD="..."` / `unset PGPASSWORD` |
  | `Join-Path $A "b"` | `"$A/b"` |

- The three repositories are assumed to be cloned **side by side** (`backend/`, `documentation/`, `frontend-web/` — [ADR-0004](../decisions/0004-multi-repo-organization.md)); the guide derives all paths from your current directory and never hardcodes absolute paths.

**Prerequisite check:**

```powershell
aws --version          # AWS CLI v2
sam --version          # AWS SAM CLI
cargo --version        # Rust toolchain
cargo lambda --version # cargo-lambda >= 1.9.2 (install/update: Windows `scoop update cargo-lambda zig`; macOS `brew upgrade cargo-lambda zig`; Linux `pip3 install cargo-lambda` + zig from ziglang.org)
zig version            # zig >= 0.17.1 (ARM64 Linux musl cross-compiler)
node --version         # Node.js >= 22 (for frontend-web Angular SPA)
pnpm --version         # pnpm >= 12 (for frontend-web Angular SPA)
aws sts get-caller-identity
```

Connecting to Aurora DSQL as `admin` during database role bootstrapping also requires **either** native `psql` **or** Docker (`postgres:16-alpine` image).

### 2.2 Deployer IAM Permissions

Attach both of the following permissions to your deployer IAM identity (`programmer-user`, CI role, etc., replacing `<YOUR_ACCOUNT_ID>` and `<REGION>`):

1. **Named IAM Role Lifecycle Management** (required by `familyledger-data-{env}`):
   ```json
   {
       "Version": "2012-10-17",
       "Statement": [
           {
               "Sid": "AllowIamRoleLifecycleManagement",
               "Effect": "Allow",
               "Action": [
                   "iam:CreateRole",
                   "iam:DeleteRole",
                   "iam:GetRole",
                   "iam:AttachRolePolicy",
                   "iam:DetachRolePolicy",
                   "iam:PutRolePolicy",
                   "iam:DeleteRolePolicy",
                   "iam:GetRolePolicy",
                   "iam:TagRole"
               ],
               "Resource": "arn:aws:iam::<YOUR_ACCOUNT_ID>:role/familyledger-*"
           },
           {
               "Sid": "AllowPassRoleToLambda",
               "Effect": "Allow",
               "Action": "iam:PassRole",
               "Resource": "arn:aws:iam::<YOUR_ACCOUNT_ID>:role/familyledger-*",
               "Condition": {
                   "StringEquals": {
                       "iam:PassedToService": "lambda.amazonaws.com"
                   }
               }
           }
       ]
   }
   ```
2. **Aurora DSQL Admin Token Generation** (for bootstrapping the `familyledger_app` database role in fresh environments):
   - Action `dsql:DbConnectAdmin` (plus `dsql:CreateCluster`, `dsql:GetCluster`, `dsql:ListClusters`, `dsql:UpdateCluster`, `dsql:DeleteCluster`) on `arn:aws:dsql:<REGION>:<YOUR_ACCOUNT_ID>:cluster/*`.

### 2.3 Multi-Environment Naming (`dev` / `staging` / `prod`)

All three SAM templates accept `Environment` (`AllowedValues: [dev, staging, prod]`):

| Setting | `dev` | `staging` / `prod` |
| :--- | :--- | :--- |
| **Core / Data / Services Stacks** | `familyledger-{core,data,services}-dev` | `familyledger-{core,data,services}-{env}` |
| **Aurora DSQL Cluster** | Dedicated `dev` cluster | Provision a separate isolated cluster per environment |
| **Cognito Callback / Logout URLs** | `http://localhost:4200/auth/{callback,logout}` | Override `CognitoCallbackUrl` & `CognitoLogoutUrl` with your CloudFront/custom domain URL |

---

## 3A. Post-Pull Verification Checklist (Machine with Docker, AWS SAM CLI & `cargo-lambda`)

When pulling changes onto a workstation or CI runner that has **Docker**, **AWS SAM CLI**, **`cargo-lambda`**, and **`cargo-audit`** installed, run these checks in order before deploying:

1. **Step A — Rust Lints, Unit Tests & Spec Traceability**:
   ```bash
   cd backend
   cargo clippy --workspace --all-targets -- -D warnings
   cargo test --workspace
   ```
2. **Step B — Docker (or Rancher Desktop) PostgreSQL 16 Layer 2a Full Integration Suite (`40` tests)**:
   ```bash
   # Requires Docker Desktop / daemon running (migrations_pg 43 migrations / 20 indexes / 16 system categories,
   # family_repository_pg, payment_account_repository_pg, ledger_repository_pg, account_snapshot_repository_pg)
   cargo test -p infrastructure -- --ignored --test-threads=1
   ```
3. **Step C — Dependency Vulnerability Audit**:
   ```bash
   cargo audit
   ```
4. **Step D — AWS SAM Template Validation & Linting (`cfn-lint`)**:
   ```bash
   cd infrastructure/sam
   sam validate -t template.yaml --lint
   sam validate -t data-stream-template.yaml --lint
   sam validate -t services-template.yaml --lint
   ```
5. **Step E — Cross-Compile All 5 ARM64 Lambda Binaries (`provided.al2023`)**:
   ```bash
   cd ../..
   cargo lambda build --release --arm64 --package migrate_runner
   cargo lambda build --release --arm64 --package cognito_pre_signup
   cargo lambda build --release --arm64 --package family_service
   cargo lambda build --release --arm64 --package accounts_service
   cargo lambda build --release --arm64 --package ledger_service
   # Sprints 4-7: also build debt_planner_service, recurring_service, budget_service, etc.
   ```
6. **Step F — Angular Web SPA Lint, Tests & Production Build (`frontend-web/`)**:
   ```bash
   cd ../frontend-web
   pnpm install --frozen-lockfile
   pnpm lint && pnpm test && pnpm build
   ```
7. **Step G — (Optional) Deploy & Verify Against Live AWS (`dev`)**:
   - Deploy `familyledger-core-dev`, `familyledger-data-dev`, invoke `familyledger-migrate-dev`, deploy `familyledger-services-dev`, and sync `frontend-web/dist/family-ledger-web/browser` to S3 + CloudFront (see Section 3).

---

## 3. Clean End-to-End Bootstrap (From Zero to Working System)

Execute Steps 1–8 in order when provisioning a brand-new AWS environment (`dev`, `staging`, or `prod`). Commands use PowerShell variables so any environment stays self-contained:

```powershell
# Run from the root of your local clone of the backend/ repository
$BACKEND_DIR = (Get-Location).Path
$SAM_DIR = Join-Path $BACKEND_DIR "infrastructure/sam"
$REGION = "us-east-1"
$ENV = "dev"   # or "staging" / "prod"
$ACCOUNT_ID = (aws sts get-caller-identity --query Account --output text)
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
# Run from the root of your local clone of the backend/ repository
export BACKEND_DIR="$(pwd)"
export SAM_DIR="$BACKEND_DIR/infrastructure/sam"
export FRONTEND_DIR="$(cd "$BACKEND_DIR/.." && pwd)/frontend-web"   # sibling clone (ADR-0004)
export REGION="us-east-1"
export ENV="dev"   # or "staging" / "prod"
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
```

</details>

### Step 1: Provision the Amazon Aurora DSQL Cluster

Provision Aurora DSQL first because IAM policies in `familyledger-data-{env}` scope access to its 26-character cluster identifier (`DsqlClusterIdentifier`).

```powershell
aws dsql list-clusters --region $REGION

# Create a new cluster if none exists for this environment:
aws dsql create-cluster --region $REGION --tags Environment=$ENV,Project=FamilyLedger
```

Assign the returned `"identifier"` to `$DSQL_ID` and wait until `"status"` reaches `"ACTIVE"`:

```powershell
$DSQL_ID = "<YOUR_DSQL_CLUSTER_ID>"
$DSQL_ENDPOINT = "$DSQL_ID.dsql.$REGION.on.aws"
aws dsql get-cluster --identifier $DSQL_ID --region $REGION
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
aws dsql list-clusters --region "$REGION"

# Create a new cluster if none exists for this environment:
aws dsql create-cluster --region "$REGION" --tags Environment="$ENV",Project=FamilyLedger

# Use the returned "identifier"; wait until "status" is "ACTIVE"
export DSQL_ID="<YOUR_DSQL_CLUSTER_ID>"
export DSQL_ENDPOINT="$DSQL_ID.dsql.$REGION.on.aws"
aws dsql get-cluster --identifier "$DSQL_ID" --region "$REGION"
```

</details>

> [!TIP]
> For `dev`, record the cluster JSON in `backend/.aws-resources.md` (gitignored if kept local) and update `DsqlClusterIdentifier` in `backend/infrastructure/sam/samconfig-data.toml` and `samconfig-services.toml`.

---

### Step 2: Deploy the Core Stack (`familyledger-core-{env}`)

Compiles the ARM64 Rust Cognito `PreSignUp` binary (`target/lambda/cognito_pre_signup/bootstrap`) and provisions the Cognito User Pool (identity-only `sub`/`email`, MFA, optional Google OIDC IdP and safe account-linking trigger), Web App Client, Hosted UI Domain, private S3 SPA Bucket, CloudFront OAC, Security Response Headers Policy, and CloudFront Distribution. *(API Gateway is intentionally **not** in `core`; it lives in the services stack with stage throttling and environment-gated CORS.)*

```powershell
# 1. Build the ARM64 Cognito PreSignUp Lambda binary
Set-Location $BACKEND_DIR
cargo lambda build --release --arm64 --package cognito_pre_signup

Set-Location $SAM_DIR

# 2. Validate the CloudFormation/SAM template
sam validate -t template.yaml --lint

# 3. Deploy familyledger-core-dev (optionally pass GoogleClientId / GoogleClientSecret via parameter-overrides)
sam deploy `
  --template-file template.yaml `
  --config-file samconfig.toml `
  --stack-name "familyledger-core-$ENV" `
  --s3-prefix "familyledger-core-$ENV" `
  --parameter-overrides "Environment=$ENV CognitoCallbackUrl=http://localhost:4200/auth/callback CognitoLogoutUrl=http://localhost:4200/auth/logout"
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
cd "$BACKEND_DIR"
cargo lambda build --release --arm64 --package cognito_pre_signup

cd "$SAM_DIR"
sam validate -t template.yaml --lint

sam deploy \
  --template-file template.yaml \
  --config-file samconfig.toml \
  --stack-name "familyledger-core-$ENV" \
  --s3-prefix "familyledger-core-$ENV" \
  --parameter-overrides "Environment=$ENV CognitoCallbackUrl=http://localhost:4200/auth/callback CognitoLogoutUrl=http://localhost:4200/auth/logout"
```

</details>

---

### Step 3: Build `migrate_runner` (ARM64) & Deploy the Data Stack (`familyledger-data-{env}`)

Builds the ARM64 Rust Migration Runner binary (`target/lambda/migrate_runner/bootstrap`) and deploys EventBridge, least-privilege IAM roles, and `familyledger-migrate-{env}`.

```powershell
Set-Location $BACKEND_DIR
cargo lambda build --release --arm64 --package migrate_runner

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

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
cd "$BACKEND_DIR"
cargo lambda build --release --arm64 --package migrate_runner

cd "$SAM_DIR"
sam validate -t data-stream-template.yaml --lint

sam deploy \
  --template-file data-stream-template.yaml \
  --config-file samconfig-data.toml \
  --stack-name "familyledger-data-$ENV" \
  --s3-prefix "familyledger-data-$ENV" \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID"
```

</details>

---

### Step 4: Invoke `migrate_runner` & Verify Schema on Aurora DSQL

Trigger the Migration Runner Lambda to execute all embedded SQL files (`backend/migrations/*.sql`) and wait for every `CREATE INDEX ASYNC` job to complete (`CALL sys.wait_for_job`):

```powershell
Set-Location $BACKEND_DIR
aws lambda invoke `
  --function-name "familyledger-migrate-$ENV" `
  --region $REGION `
  --log-type Tail `
  --cli-binary-format raw-in-base64-out `
  --payload '{}' `
  target/migrate-response.json

Get-Content target/migrate-response.json
# Expected on fresh cluster (Sprint 3):
# {"message":"Schema migrations completed successfully","total_migrations":43,"applied_now":43,"already_applied":0,"active_async_jobs":0}
# CloudWatch structured logs also report normalized_roles and seeded_categories: 16 (global system categories).

Remove-Item target/migrate-response.json -Force
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
cd "$BACKEND_DIR"
aws lambda invoke \
  --function-name "familyledger-migrate-$ENV" \
  --region "$REGION" \
  --log-type Tail \
  --cli-binary-format raw-in-base64-out \
  --payload '{}' \
  target/migrate-response.json

cat target/migrate-response.json   # same expected output as above
rm -f target/migrate-response.json
```

</details>

---

### Step 5: Bootstrap Least-Privilege Aurora DSQL Role (`familyledger_app`)

Service Lambdas assume `FamilyLedgerServiceRole` (`dsql:DbConnect` only, no `dsql:DbConnectAdmin`), so they cannot connect as `"admin"`. Connect once as `admin` after tables exist and create/bind the `familyledger_app` role (`DELETE` is omitted to enforce soft-deletes at the DB layer):

```powershell
$SERVICE_ROLE_ARN = "arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-$ENV"
$env:PGPASSWORD = (aws dsql generate-db-connect-admin-auth-token --region $REGION --hostname $DSQL_ENDPOINT --expires-in 3600)
$env:PGSSLMODE = "require"

$SERVICE_ROLE_ARN

# Connect via native psql (or use Docker: docker run --rm -it -e PGPASSWORD=$env:PGPASSWORD -e PGSSLMODE=require postgres:16-alpine psql --host $DSQL_ENDPOINT --username admin --dbname postgres)
psql --host $DSQL_ENDPOINT --username admin --dbname postgres
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
SERVICE_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-${ENV}"
export PGPASSWORD="$(aws dsql generate-db-connect-admin-auth-token --region "$REGION" --hostname "$DSQL_ENDPOINT" --expires-in 3600)"
export PGSSLMODE=require

echo "$SERVICE_ROLE_ARN"

# Native psql:
psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
# ...or Docker:
# docker run --rm -it -e PGPASSWORD -e PGSSLMODE postgres:16-alpine psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
```

</details>

Execute **each SQL statement individually** (1 DDL/auth statement per transaction in autocommit mode — replace `<SERVICE_ROLE_ARN>` with the ARN printed above):

```sql
CREATE ROLE familyledger_app WITH LOGIN;
```
```sql
AWS IAM GRANT familyledger_app TO '<SERVICE_ROLE_ARN>';
```
```sql
GRANT USAGE ON SCHEMA public TO familyledger_app;

-- Read-only reference / system tables (no write access to _sqlx_migrations)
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

-- Mutable / soft-deletable domain tables & idempotent snapshot upserts (never grant privileges on _sqlx_migrations)
-- Note: account_balance_snapshots requires UPDATE for INSERT ... ON CONFLICT (account_id, year_month) DO UPDATE (Sprint 3 Slice B5).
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

> [!NOTE]
> **Upgrading from Sprint 2?** Existing environments must run the one-time statement `GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;` as `admin` before deploying `accounts_service` (see [§4.4](#44-upgrading-an-existing-sprint-2-environment-to-sprint-3)).

Verify the IAM mapping and clear the ephemeral password:

```sql
SELECT * FROM sys.iam_pg_role_mappings;
\q
```
```powershell
Remove-Item Env:\PGPASSWORD
```
```bash
unset PGPASSWORD   # Bash / Zsh
```

---

### Step 6: Build Service Lambdas (ARM64) & Deploy the Services Stack (`familyledger-services-{env}`)

Compiles every microservice crate configured in `services-template.yaml` and deploys `FamilyLedgerApi` + service functions importing `core` and `data` stack exports:

```powershell
Set-Location $BACKEND_DIR
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service
# (Future Sprints 4-7: build additional lambda packages before deploying services-template.yaml)

Set-Location $SAM_DIR
sam validate -t services-template.yaml --lint

sam deploy `
  --template-file services-template.yaml `
  --config-file samconfig-services.toml `
  --stack-name "familyledger-services-$ENV" `
  --s3-prefix "familyledger-services-$ENV" `
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV"
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
cd "$BACKEND_DIR"
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service

cd "$SAM_DIR"
sam validate -t services-template.yaml --lint

sam deploy \
  --template-file services-template.yaml \
  --config-file samconfig-services.toml \
  --stack-name "familyledger-services-$ENV" \
  --s3-prefix "familyledger-services-$ENV" \
  --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV"
```

</details>

---

### Step 7: Synchronize All 3 Stack Outputs to `backend/.env.{env}` & Smoke-Check

```powershell
$USER_POOL_ID  = aws cloudformation describe-stacks --stack-name "familyledger-core-$ENV"     --region $REGION --query "Stacks[0].Outputs[?OutputKey=='CognitoUserPoolId'].OutputValue"     --output text
$CLIENT_ID     = aws cloudformation describe-stacks --stack-name "familyledger-core-$ENV"     --region $REGION --query "Stacks[0].Outputs[?OutputKey=='CognitoWebAppClientId'].OutputValue" --output text
$CLOUDFRONT_URL= aws cloudformation describe-stacks --stack-name "familyledger-core-$ENV"     --region $REGION --query "Stacks[0].Outputs[?OutputKey=='CloudFrontUrl'].OutputValue"         --output text
$API_URL       = aws cloudformation describe-stacks --stack-name "familyledger-services-$ENV" --region $REGION --query "Stacks[0].Outputs[?OutputKey=='ApiGatewayUrl'].OutputValue"         --output text
$EVENT_BUS_NAME= aws cloudformation describe-stacks --stack-name "familyledger-data-$ENV"     --region $REGION --query "Stacks[0].Outputs[?OutputKey=='EventBusName'].OutputValue"          --output text

$ENV_FILE = Join-Path $BACKEND_DIR ".env.$ENV"
@"
AWS_REGION=$REGION
ENVIRONMENT=$ENV

COGNITO_USER_POOL_ID=$USER_POOL_ID
COGNITO_CLIENT_ID=$CLIENT_ID
COGNITO_ISSUER=https://cognito-idp.$REGION.amazonaws.com/$USER_POOL_ID

API_GATEWAY_URL=$API_URL
CLOUDFRONT_URL=$CLOUDFRONT_URL

DSQL_CLUSTER_ID=$DSQL_ID
DSQL_ENDPOINT=$DSQL_ENDPOINT
DATABASE_URL=postgres://admin@${DSQL_ENDPOINT}:5432/postgres?sslmode=require

EVENT_BUS_NAME=$EVENT_BUS_NAME
"@ | Set-Content -Path $ENV_FILE -Encoding utf8

# Verify EventBridge bus & API Gateway JWT authorizer (expect 401 without Authorization header)
aws events describe-event-bus --name $EVENT_BUS_NAME --region $REGION
try { Invoke-WebRequest "$API_URL/profile/families" | Out-Null } catch { [int]$_.Exception.Response.StatusCode }
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
cfn_output() {  # usage: cfn_output <stack> <OutputKey>
  aws cloudformation describe-stacks --stack-name "$1" --region "$REGION" \
    --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text
}
export USER_POOL_ID="$(cfn_output "familyledger-core-$ENV" CognitoUserPoolId)"
export CLIENT_ID="$(cfn_output "familyledger-core-$ENV" CognitoWebAppClientId)"
export CLOUDFRONT_URL="$(cfn_output "familyledger-core-$ENV" CloudFrontUrl)"
export API_URL="$(cfn_output "familyledger-services-$ENV" ApiGatewayUrl)"
export EVENT_BUS_NAME="$(cfn_output "familyledger-data-$ENV" EventBusName)"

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
DATABASE_URL=postgres://admin@${DSQL_ENDPOINT}:5432/postgres?sslmode=require

EVENT_BUS_NAME=$EVENT_BUS_NAME
EOF

# Verify EventBridge bus & API Gateway JWT authorizer (expect 401 without Authorization header)
aws events describe-event-bus --name "$EVENT_BUS_NAME" --region "$REGION"
curl -s -o /dev/null -w "%{http_code}\n" "$API_URL/profile/families"
```

</details>

---

### Step 8: Build & Deploy Frontend Angular SPA (`frontend-web/`) to S3 + CloudFront

Configures Cognito OAuth callback URLs for the deployed CDN domain (or your custom Route 53 + ACM HTTPS domain in `staging`/`prod`), injects runtime AWS stack outputs into `src/environments/environment.prod.ts`, compiles the production bundle, uploads hashed assets with immutable cache headers, and invalidates CloudFront.

> [!IMPORTANT]
> **CloudFront / Custom Domain Cognito Alignment (`staging` / `prod` and CloudFront-hosted `dev`)**:
> Before signing in through the deployed CDN URL, confirm `familyledger-core-{env}` was deployed with `--parameter-overrides "Environment=$ENV CognitoCallbackUrl=https://<YOUR_APP_HOST>/auth/callback CognitoLogoutUrl=https://<YOUR_APP_HOST>/auth/logout"`, where `<YOUR_APP_HOST>` matches `$CLOUDFRONT_URL` (or your custom domain). Never commit real AWS endpoints into Git.

```powershell
$FRONTEND_DIR = Join-Path (Split-Path $BACKEND_DIR -Parent) "frontend-web"
$COGNITO_DOMAIN = "https://familyledger-$ENV-$ACCOUNT_ID.auth.$REGION.amazoncognito.com"
$SPA_BUCKET = "familyledger-spa-$ENV-$ACCOUNT_ID"
$DIST_ID = aws cloudformation list-stack-resources --stack-name "familyledger-core-$ENV" --region $REGION --query "StackResourceSummaries[?LogicalResourceId=='FamilyLedgerCdn'].PhysicalResourceId" --output text

# 1. Generate production environment config (from Step 7 outputs)
Set-Location $FRONTEND_DIR
@"
import type { AppConfig } from '../app/core/config/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '$($API_URL.TrimEnd('/'))',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$CLOUDFRONT_URL/auth/callback',
  logoutUrl: '$CLOUDFRONT_URL/auth/logout',
};
"@ | Set-Content -Path "src/environments/environment.prod.ts" -Encoding utf8

# 2. Install, verify lint/tests, and build production bundle (dist/family-ledger-web/browser)
pnpm install --frozen-lockfile
pnpm lint
pnpm test
pnpm build

# 3. Upload hashed static assets with 1-year immutable cache control
aws s3 sync "dist/family-ledger-web/browser" "s3://$SPA_BUCKET" `
  --region $REGION `
  --delete `
  --exclude "index.html" `
  --cache-control "public,max-age=31536000,immutable"

# 4. Upload index.html with no-cache so edge clients always pick up new hashed bundles
aws s3 cp "dist/family-ledger-web/browser/index.html" "s3://$SPA_BUCKET/index.html" `
  --region $REGION `
  --content-type "text/html; charset=utf-8" `
  --cache-control "no-cache,no-store,must-revalidate"

# 5. Invalidate CloudFront edge distribution & restore placeholder env file in git working tree
aws cloudfront create-invalidation --distribution-id $DIST_ID --paths "/*"
git checkout -- src/environments/environment.prod.ts
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
export COGNITO_DOMAIN="https://familyledger-${ENV}-${ACCOUNT_ID}.auth.${REGION}.amazoncognito.com"
export SPA_BUCKET="familyledger-spa-${ENV}-${ACCOUNT_ID}"
export DIST_ID="$(aws cloudformation list-stack-resources --stack-name "familyledger-core-$ENV" --region "$REGION" --query "StackResourceSummaries[?LogicalResourceId=='FamilyLedgerCdn'].PhysicalResourceId" --output text)"

# 1. Generate production environment config (from Step 7 outputs)
cd "$FRONTEND_DIR"
cat > src/environments/environment.prod.ts <<EOF
import type { AppConfig } from '../app/core/config/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '${API_URL%/}',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$CLOUDFRONT_URL/auth/callback',
  logoutUrl: '$CLOUDFRONT_URL/auth/logout',
};
EOF

# 2. Install, verify lint/tests, and build the production bundle
pnpm install --frozen-lockfile
pnpm lint
pnpm test
pnpm build

# 3. Upload hashed static assets with 1-year immutable cache control
aws s3 sync "dist/family-ledger-web/browser" "s3://$SPA_BUCKET" \
  --region "$REGION" \
  --delete \
  --exclude "index.html" \
  --cache-control "public,max-age=31536000,immutable"

# 4. Upload index.html with no-cache so edge clients always pick up new hashed bundles
aws s3 cp "dist/family-ledger-web/browser/index.html" "s3://$SPA_BUCKET/index.html" \
  --region "$REGION" \
  --content-type "text/html; charset=utf-8" \
  --cache-control "no-cache,no-store,must-revalidate"

# 5. Invalidate CloudFront & restore the placeholder env file in the git working tree
aws cloudfront create-invalidation --distribution-id "$DIST_ID" --paths "/*"
git checkout -- src/environments/environment.prod.ts
```

</details>

Verify `$CLOUDFRONT_URL` in a browser: check DevTools Console for **zero CSP violations** against `FamilyLedgerSecurityHeadersPolicy` (`script-src 'self'`, `style-src 'self' 'unsafe-inline'`, `connect-src` allowing API Gateway & Cognito), verify deep-link reload on routes like `/workspace/members` and `/join`, and complete a login + workspace smoke check.

*(To run the SPA locally against a live `dev` backend, and for the browser checklist, see [`smoke-tests.md`](./smoke-tests.md#3-browser-checklist-and-running-the-spa-locally).)*

---

## 4. Day-2 Operational Workflows

### 4.1 Routine Backend Service Deployments (`services` Stack Only)

Most application changes only touch Rust Lambda handlers, domain logic, or routes in [`services-template.yaml`](../../backend/infrastructure/sam/services-template.yaml). Deploying only `services` leaves Cognito, S3, CloudFront, EventBridge, and DSQL untouched:

```powershell
# 1. Verify offline compilation & tests locally
Set-Location $BACKEND_DIR
$env:SQLX_OFFLINE = "true"
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

# 2. Rebuild modified ARM64 Lambda binary (or all service Lambdas)
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service

# 3. Validate & deploy services stack
Set-Location $SAM_DIR
sam validate -t services-template.yaml --lint
sam deploy --template-file services-template.yaml --config-file samconfig-services.toml --stack-name "familyledger-services-$ENV"
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
cd "$BACKEND_DIR"
export SQLX_OFFLINE=true
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service

cd "$SAM_DIR"
sam validate -t services-template.yaml --lint
sam deploy --template-file services-template.yaml --config-file samconfig-services.toml --stack-name "familyledger-services-$ENV"
```

</details>

### 4.1B Routine Frontend SPA Deployments (`frontend-web/`)

Whenever Angular SPA code in `frontend-web/` changes without requiring Cognito or API Gateway changes, deploy directly to S3 + CloudFront (leaving `core`, `data`, and `services` untouched):

1. Inject the target `$ENV` outputs into `frontend-web/src/environments/environment.prod.ts` (Step 8 above).
2. Run `pnpm lint && pnpm test && pnpm build`.
3. Sync `dist/family-ledger-web/browser` (2-step cache headers) to `s3://familyledger-spa-$ENV-$ACCOUNT_ID`, run `aws cloudfront create-invalidation --distribution-id $DIST_ID --paths "/*"`, and `git checkout -- src/environments/environment.prod.ts`.

### 4.2 Applying New Schema Migrations

Because `ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE ON TABLES TO familyledger_app;` is configured during bootstrap, newly created `public` tables automatically grant access to runtime services:

1. Create 1-DDL-per-file SQL migrations in `backend/migrations/` (see [`aurora-dsql.md`](../architecture/aurora-dsql.md)).
2. Refresh offline SQLx metadata against Docker PG16 (`cargo sqlx prepare --workspace -- --all-targets`).
3. Rebuild `migrate_runner`, deploy `familyledger-data-{env}`, and invoke `familyledger-migrate-{env}` (Steps 3–4 of Section 3).

### 4.3 Full-Product Expansion Roadmap (Sprints 4–7 & Custom Domains)

As remaining bounded contexts and clients ship across Sprints 4–7 (`accounts_service` and `ledger_service` shipped in Sprint 3):

1. **New Bounded-Context Lambdas (Sprints 4–5)**: Add each new crate (`debt_planner_service`, `recurring_service`, `budget_service`, `planning_service`, `notification_service`, `exchange_rate_fetcher`) under `backend/lambdas/<service>/` wrapping Axum with `tower::ServiceBuilder::new().map_request(api::auth::strip_apigw_stage_prefix)`, wire its `AWS::Serverless::Function` block in `services-template.yaml` reusing `ServiceRoleArn`, `DSQL_ENDPOINT`, `DSQL_USER: familyledger_app`, and `EventBusName`, compile with `cargo lambda build --release --arm64 --package <service>`, and deploy `familyledger-services-{env}`.
2. **EventBridge Schedules & Bus Rules (Sprints 4–6)**: Define EventBridge Scheduler rules (daily FX sync, month-end account snapshots, 1st-of-month draft budget seeding) and custom bus target rules on `FamilyLedgerEventBus` inside `services-template.yaml`.
3. **AI-Native / SDUI Capabilities (Sprint 6+, `ADR-0018`)**: Add least-privilege `bedrock:InvokeModel` IAM statements on the dedicated AI assistant Lambda role and verify CSP `connect-src` in `template.yaml` covers any streaming endpoint introduced.
4. **Custom Production Domain & Flutter Mobile OAuth Callbacks (`prod`)**: For a custom web domain (`app.<domain>`), attach an ACM certificate in `us-east-1` (`Aliases` + `ViewerCertificate`) to `FamilyLedgerCdn`, point Route 53 Alias records to CloudFront, and update `CognitoCallbackUrl`/`CognitoLogoutUrl` (and append Flutter Android custom scheme callbacks to `FamilyLedgerWebAppClient` or a dedicated mobile app client when mobile ships).

### 4.4 Upgrading an Existing Sprint 2 Environment to Sprint 3

Environments bootstrapped before Sprint 3 (36 migrations, only `family_service`) need these changes: 43 migrations (`'other'` → `'guest'` role normalization, 16 seeded system categories), one extra database privilege, and two new Lambdas (`accounts_service`, `ledger_service`). `core` is unchanged. Run, in this order:

1. **Deploy `data`** with the new `migrate_runner` — [Step 3](#step-3-build-migrate_runner-arm64--deploy-the-data-stack-familyledger-data-env).
2. **Invoke the migration Lambda** — [Step 4](#step-4-invoke-migrate_runner--verify-schema-on-aurora-dsql). Expect `"total_migrations":43,"applied_now":7,"already_applied":36,"active_async_jobs":0`.
3. **Grant the new privilege** (once, as `admin`; connect as in [Step 5](#step-5-bootstrap-least-privilege-aurora-dsql-role-familyledger_app)). `account_balance_snapshots` is written with `INSERT … ON CONFLICT DO UPDATE`, which requires `UPDATE`:
   ```sql
   GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;
   ```
   Skipping this makes `accounts_service` fail with `42501 permission denied for table account_balance_snapshots`.
4. **Deploy `services`** — [Step 6](#step-6-build-service-lambdas-arm64--deploy-the-services-stack-familyledger-services-env).
5. **Deploy the SPA** from the matching `frontend-web/` revision — [Step 8](#step-8-build--deploy-frontend-angular-spa-frontend-web-to-s3--cloudfront). Old SPA builds that still send the role `"other"` get `400 INVALID_JSON` after step 4.
6. **Verify** with [`smoke-tests.md`](./smoke-tests.md).

### 4.5 Clean 3-Stack Recreation (Preserving Existing Aurora DSQL Cluster)

If your Aurora DSQL cluster (`$DSQL_ID`) already holds valid schema/data and you only want to recreate the SAM stacks cleanly in reverse-then-forward DAG order:

```powershell
# 1. Delete SAM stacks in reverse dependency order (services -> data -> core)
sam delete --stack-name "familyledger-services-$ENV" --region $REGION --no-prompts
sam delete --stack-name "familyledger-data-$ENV"     --region $REGION --no-prompts

# (Empty S3 SPA bucket if non-empty — see Section 5.2)
sam delete --stack-name "familyledger-core-$ENV"     --region $REGION --no-prompts

# 2. Rebuild all 5 ARM64 Lambdas
Set-Location $BACKEND_DIR
cargo lambda build --release --arm64 --package cognito_pre_signup
cargo lambda build --release --arm64 --package migrate_runner
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service

# 3. Redeploy in forward DAG order (core -> data -> migrate -> services)
Set-Location $SAM_DIR
sam deploy --template-file template.yaml             --config-file samconfig.toml          --stack-name "familyledger-core-$ENV"     --no-confirm-changeset
sam deploy --template-file data-stream-template.yaml --config-file samconfig-data.toml     --stack-name "familyledger-data-$ENV"     --capabilities CAPABILITY_NAMED_IAM --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID" --no-confirm-changeset
sam deploy --template-file services-template.yaml    --config-file samconfig-services.toml --stack-name "familyledger-services-$ENV" --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV" --no-confirm-changeset
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
# 1. Delete stacks in reverse dependency order (services -> data -> core)
sam delete --stack-name "familyledger-services-$ENV" --region "$REGION" --no-prompts
sam delete --stack-name "familyledger-data-$ENV"     --region "$REGION" --no-prompts
# (Empty the S3 SPA bucket first if non-empty — see §5.2)
sam delete --stack-name "familyledger-core-$ENV"     --region "$REGION" --no-prompts

# 2. Rebuild all 5 ARM64 Lambdas
cd "$BACKEND_DIR"
for pkg in cognito_pre_signup migrate_runner family_service accounts_service ledger_service; do
  cargo lambda build --release --arm64 --package "$pkg"
done

# 3. Redeploy in forward DAG order (core -> data -> migrate -> services)
cd "$SAM_DIR"
sam deploy --template-file template.yaml             --config-file samconfig.toml          --stack-name "familyledger-core-$ENV"     --no-confirm-changeset
sam deploy --template-file data-stream-template.yaml --config-file samconfig-data.toml     --stack-name "familyledger-data-$ENV"     --capabilities CAPABILITY_NAMED_IAM --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID" --no-confirm-changeset
sam deploy --template-file services-template.yaml    --config-file samconfig-services.toml --stack-name "familyledger-services-$ENV" --parameter-overrides "Environment=$ENV DsqlClusterIdentifier=$DSQL_ID CoreStackName=familyledger-core-$ENV DataStackName=familyledger-data-$ENV" --no-confirm-changeset
```

</details>

After recreation, re-run Step 7 (`backend/.env.{env}` sync — `COGNITO_USER_POOL_ID`, `COGNITO_CLIENT_ID`, `API_GATEWAY_URL`, and `CLOUDFRONT_URL` will have fresh IDs) and confirm `SELECT * FROM sys.iam_pg_role_mappings;` still maps `arn:aws:iam::<ACCOUNT_ID>:role/familyledger-service-role-<env>` to `familyledger_app`.

### 4.6 Observability & Common Pitfalls

- **Tail Lambda Logs**:
  - `aws logs tail "/aws/lambda/familyledger-family-service-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-accounts-service-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-ledger-service-$ENV" --since 30m --follow --region $REGION`
- **Inspect Async Index Jobs on DSQL**: Connect via `psql` and run `SELECT * FROM sys.jobs;`
- **Cognito JWT Validation**: API Gateway's `CognitoJwtAuthorizer` checks `aud = CognitoWebAppClientId`, so HTTP clients must present Cognito **`IdToken`** (not `AccessToken`).
- **API Gateway Stage Prefix**: `lambda_http` passes `/{env}/...` paths to Axum; all HTTP Lambdas strip the leading stage segment via `api::auth::strip_apigw_stage_prefix`.
- **Cross-Stack Exports**: Never delete or rename an exported output in `core` or `data` while `services` imports it; update or delete `services` first.

| Symptom | Likely cause | Fix |
| :--- | :--- | :--- |
| `42501 permission denied for table account_balance_snapshots` | Missing `UPDATE` grant (see [§4.4](#44-upgrading-an-existing-sprint-2-environment-to-sprint-3)) | Run `GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;` as `admin` |
| `400 INVALID_JSON` when inviting or changing a role to `"other"` | Client still sends the pre-Sprint 3 role name | Send `"guest"`; deploy the current SPA |
| `401 Unauthorized` before the Lambda runs | Sent a Cognito `AccessToken`, or `API_URL` is stale | Send the `IdToken` (`email_verified = true`); refresh `API_URL` from the `services` stack outputs |
| `404` instead of `405` on `PUT /transactions/{id}` | Older `services-template.yaml` without the explicit route | Redeploy `services` from the current template |
| `migrate_runner` reports `active_async_jobs > 0` or times out | An async index/constraint job is still running | Re-invoke `familyledger-migrate-{env}` (idempotent), or inspect `SELECT * FROM sys.jobs;` |
| `500 INTERNAL_ERROR` from `accounts_service` / `ledger_service` | Missing `familyledger_app` IAM mapping or table grants | Check `SELECT * FROM sys.iam_pg_role_mappings;` and re-run the grants from [Step 5](#step-5-bootstrap-least-privilege-aurora-dsql-role-familyledger_app) |

`familyledger-services-{env}` is stateless: deleting or rolling it back removes only API Gateway and the HTTP Lambdas, never Cognito, S3, CloudFront, EventBridge or database data.

---

## 5. Complete Teardown (Zero Leftover Resources / `$0.00` Guarantee)

Execute deletion strictly in **reverse DAG order** (`services` $\rightarrow$ `data` $\rightarrow$ `core` $\rightarrow$ `Aurora DSQL`).

> [!WARNING]
> **Two AWS Safeguards Block Deletion Until Cleared**:
> 1. **S3 Versioning (`FamilyLedgerSpaBucket`)**: CloudFormation cannot delete an S3 bucket containing objects, historical versions, or delete markers.
> 2. **Aurora DSQL Deletion Protection**: Enabled (`true`) by default on cluster creation; disable it explicitly before calling `delete-cluster`.

### 5.1 Delete Services & Data Stacks (`services` $\rightarrow$ `data`)

Deleting `familyledger-services-{env}` first releases `Fn::ImportValue` references and removes `FamilyLedgerApi` + microservice Lambdas; deleting `familyledger-data-{env}` removes EventBridge, IAM roles, and `familyledger-migrate-{env}`:

```powershell
sam delete --stack-name "familyledger-services-$ENV" --region $REGION --no-prompts
sam delete --stack-name "familyledger-data-$ENV"     --region $REGION --no-prompts
```
```bash
# Bash / Zsh
sam delete --stack-name "familyledger-services-$ENV" --region "$REGION" --no-prompts
sam delete --stack-name "familyledger-data-$ENV"     --region "$REGION" --no-prompts
```

### 5.2 Empty Versioned S3 SPA Bucket & Delete Core Stack (`core`)

1. Empty all current objects, historical object versions, and delete markers from `familyledger-spa-{env}-{AccountId}`:
   ```powershell
   $ACCOUNT_ID = (aws sts get-caller-identity --query Account --output text)
   $SPA_BUCKET = "familyledger-spa-$ENV-$ACCOUNT_ID"

   aws s3 rm "s3://$SPA_BUCKET" --recursive --region $REGION

   # Remove any remaining non-current versions and delete markers
   $VERSIONS = aws s3api list-object-versions --bucket $SPA_BUCKET --region $REGION --output json | ConvertFrom-Json
   foreach ($item in @($VERSIONS.Versions) + @($VERSIONS.DeleteMarkers) | Where-Object { $_ }) {
       aws s3api delete-object --bucket $SPA_BUCKET --key $item.Key --version-id $item.VersionId --region $REGION | Out-Null
   }
   ```
   ```bash
   # Bash / Zsh (requires jq)
   SPA_BUCKET="familyledger-spa-${ENV}-${ACCOUNT_ID}"
   aws s3 rm "s3://$SPA_BUCKET" --recursive --region "$REGION"

   # Remove any remaining non-current versions and delete markers
   aws s3api list-object-versions --bucket "$SPA_BUCKET" --region "$REGION" --output json \
     | jq -r '((.Versions // []) + (.DeleteMarkers // []))[] | [.Key, .VersionId] | @tsv' \
     | while IFS=$'\t' read -r key version_id; do
         aws s3api delete-object --bucket "$SPA_BUCKET" --key "$key" --version-id "$version_id" --region "$REGION" >/dev/null
       done
   ```
2. Delete `familyledger-core-{env}` (removes CloudFront CDN, OAC, S3 bucket & policy, and Cognito User Pool/Client/Domain; CloudFront deprovisioning typically takes 3–8 minutes):
   ```powershell
   sam delete --stack-name "familyledger-core-$ENV" --region $REGION --no-prompts
   ```
   ```bash
   # Bash / Zsh
   sam delete --stack-name "familyledger-core-$ENV" --region "$REGION" --no-prompts
   ```

### 5.3 Disable Deletion Protection & Delete Aurora DSQL Cluster

```powershell
aws dsql list-clusters --region $REGION
$DSQL_ID = "<YOUR_DSQL_CLUSTER_ID>"

aws dsql update-cluster --identifier $DSQL_ID --no-deletion-protection-enabled --region $REGION
aws dsql delete-cluster --identifier $DSQL_ID --region $REGION
```
```bash
# Bash / Zsh
aws dsql list-clusters --region "$REGION"
export DSQL_ID="<YOUR_DSQL_CLUSTER_ID>"

aws dsql update-cluster --identifier "$DSQL_ID" --no-deletion-protection-enabled --region "$REGION"
aws dsql delete-cluster --identifier "$DSQL_ID" --region "$REGION"
```

### 5.4 (Optional) Remove SAM CLI Staging Stack

Only delete `aws-sam-cli-managed-default` when decommissioning the entire AWS account (all SAM deployments in the region share it):

```powershell
sam delete --stack-name aws-sam-cli-managed-default --region $REGION --no-prompts
```

### 5.5 Verify Zero Remaining Resources

```powershell
aws cloudformation list-stacks `
  --region $REGION `
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED `
  --query "StackSummaries[?starts_with(StackName, 'familyledger')].[StackName,StackStatus]" `
  --output table

aws dsql list-clusters --region $REGION
aws events list-event-buses --region $REGION --query "EventBuses[?starts_with(Name, 'familyledger')]"
aws cognito-idp list-user-pools --max-results 20 --region $REGION --query "UserPools[?starts_with(Name, 'familyledger')]"
```
```bash
# Bash / Zsh
aws cloudformation list-stacks \
  --region "$REGION" \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE ROLLBACK_COMPLETE DELETE_FAILED \
  --query "StackSummaries[?starts_with(StackName, 'familyledger')].[StackName,StackStatus]" \
  --output table

aws dsql list-clusters --region "$REGION"
aws events list-event-buses --region "$REGION" --query "EventBuses[?starts_with(Name, 'familyledger')]"
aws cognito-idp list-user-pools --max-results 20 --region "$REGION" --query "UserPools[?starts_with(Name, 'familyledger')]"
```
