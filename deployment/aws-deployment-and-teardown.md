# AWS Deployment, Operations & Teardown Guide — FamilyLedger

> **Scope**: Authoritative product-wide runbook for bootstrapping, operating, scaling across environments (`dev`, `staging`, `prod`), upgrading, recreating, and completely tearing down all FamilyLedger AWS infrastructure under the **Option B2 (3-Stack 1-Way DAG)** architecture (`services` $\rightarrow$ `core` & `data`). Every component operates at **`$0.00` idle cost**.
>
> New here? Read the [Deployment Hub](./README.md) first for a one-page overview and a "which runbook do I need?" table.
>
> Upgrading an environment created before Sprint 4? See [§4.4](#44-upgrading-an-existing-sprint-23-environment-to-sprint-4). It needs a **one-time schema recreate**. Verifying a live deployment? See [`smoke-tests.md`](./smoke-tests.md).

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
        WorkerRole["IAM Role: familyledger-worker-role-{env}\n(dsql:DbConnect + events:PutEvents + SQS)"]
        FxRole["IAM Role: familyledger-fx-fetcher-role-{env}\n(dsql:DbConnect)"]
        MigrateRole["IAM Role: familyledger-migration-runner-role-{env}\n(dsql:DbConnect + dsql:DbConnectAdmin)"]
        MigrateFn["Lambda: familyledger-migrate-{env}\n(ARM64 provided.al2023)"]
        MigrateRole --> MigrateFn
    end

    subgraph ServicesStack["3. SAM Stack: familyledger-services-{env} (services-template.yaml)"]
        HttpApi["API Gateway HTTP API + Stage {env}\n(Cognito JWT Authorizer + X-Family-Id CORS)"]
        FamilyFn["Lambda: familyledger-family-service-{env}\n(DSQL_USER=familyledger_app)"]
        AccountsFn["Lambda: familyledger-accounts-service-{env}\n(DSQL_USER=familyledger_app)"]
        LedgerFn["Lambda: familyledger-ledger-service-{env}\n(DSQL_USER=familyledger_app)"]
        DebtFn["Lambda: familyledger-debt-planner-service-{env}\n(DSQL_USER=familyledger_app)"]
        RecurringFn["Lambda: familyledger-recurring-service-{env}\n(DSQL_USER=familyledger_app)"]
        BudgetFn["Lambda: familyledger-budget-service-{env}\n(DSQL_USER=familyledger_app)"]
        PlanningFn["Lambda: familyledger-planning-service-{env}\n(DSQL_USER=familyledger_app)"]
        SnapQueue["SQS: familyledger-snapshot-events-{env}\n(+ DLQ, redrive after 5 receives)"]
        SnapRule["EventBridge Rule (on imported bus)\nTransactionRecorded / Reversed / Deleted / *ReversalLedgerized"]
        SnapSchedules["EventBridge Scheduler\nnightly sweep 02:30 UTC\nmonth-end close 1st 00:10 UTC"]
        SnapshotFn["Lambda: familyledger-snapshot-worker-{env}\n(DSQL_USER=familyledger_app)"]
        LedgerEvQueue["SQS: familyledger-ledger-events-{env}\n(+ DLQ) <- LoanPayment* / RecurringPayment* / GoalContribution*"]
        LedgerEvFn["Lambda: familyledger-ledger-events-{env}\n(DSQL_USER=familyledger_app)"]
        DebtEvQueue["SQS: familyledger-debt-events-{env}\n(+ DLQ) <- LoanPayment*Ledgerized"]
        DebtSweep["EventBridge Scheduler\nrate(15 minutes) reconciliation_sweep"]
        DebtEvFn["Lambda: familyledger-debt-events-{env}\n(DSQL_USER=familyledger_app)"]
        RecEvQueue["SQS: familyledger-recurring-events-{env}\n(+ DLQ) <- RecurringPayment*Ledgerized"]
        RecSweep["EventBridge Scheduler\nrate(15 minutes) reconciliation_sweep"]
        RecEvFn["Lambda: familyledger-recurring-events-{env}\n(DSQL_USER=familyledger_app)"]
        PlanEvQueue["SQS: familyledger-planning-events-{env}\n(+ DLQ) <- GoalContribution*Ledgerized"]
        PlanSweep["EventBridge Scheduler\nrate(15 minutes) reconciliation_sweep"]
        PlanEvFn["Lambda: familyledger-planning-events-{env}\n(DSQL_USER=familyledger_app)"]
        FxFn["Lambda: familyledger-exchange-rate-fetcher-{env}\n(DSQL_USER=familyledger_fx_writer, daily 16:30 UTC)"]
        FutureFns["Planned Sprint 7:\nnotification_service + budget scheduler"]
        HttpApi --> FamilyFn
        HttpApi --> AccountsFn
        HttpApi --> LedgerFn
        HttpApi --> DebtFn
        HttpApi --> RecurringFn
        HttpApi --> BudgetFn
        HttpApi --> PlanningFn
        HttpApi -.-> FutureFns
        SnapRule --> SnapQueue --> SnapshotFn
        SnapSchedules --> SnapshotFn
        LedgerEvQueue --> LedgerEvFn
        DebtEvQueue --> DebtEvFn
        DebtSweep --> DebtEvFn
        RecEvQueue --> RecEvFn
        RecSweep --> RecEvFn
        PlanEvQueue --> PlanEvFn
        PlanSweep --> PlanEvFn
    end

    CoreStack -.->|"Fn::ImportValue (CognitoUserPoolId, CognitoWebClientId, CloudFrontUrl)"| ServicesStack
    DataStack -.->|"Fn::ImportValue (ServiceRoleArn, WorkerRoleArn, FxFetcherRoleArn, EventBusName)"| ServicesStack
    DSQL -->|"DsqlClusterIdentifier param"| ServiceRole
    DSQL -->|"DsqlClusterIdentifier param"| WorkerRole
    DSQL -->|"DsqlClusterIdentifier param"| FxRole
    DSQL -->|"DsqlClusterIdentifier param"| MigrateRole
    MigrateFn -->|"DDL Migrations + Seed (admin)"| DSQL
    FamilyFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    AccountsFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    LedgerFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    DebtFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    RecurringFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    BudgetFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    PlanningFn -->|"Read/Write OCC (familyledger_app)"| DSQL
    FxFn -->|"SELECT/INSERT (familyledger_fx_writer)"| DSQL
    FamilyFn -->|"events:PutEvents"| EventBus
    AccountsFn -->|"events:PutEvents"| EventBus
    LedgerFn -->|"events:PutEvents"| EventBus
    DebtFn -->|"events:PutEvents"| EventBus
    RecurringFn -->|"events:PutEvents"| EventBus
    BudgetFn -->|"events:PutEvents"| EventBus
    PlanningFn -->|"events:PutEvents"| EventBus
    EventBus -->|"ledger / reversal events"| SnapRule
    EventBus -->|"LoanPayment* / RecurringPayment* / GoalContribution*"| LedgerEvQueue
    EventBus -->|"LoanPayment*Ledgerized"| DebtEvQueue
    EventBus -->|"RecurringPayment*Ledgerized"| RecEvQueue
    EventBus -->|"GoalContribution*Ledgerized"| PlanEvQueue
    LedgerEvFn -->|"Read/Write OCC + PutEvents"| DSQL
    LedgerEvFn -->|"TransactionRecorded / *Ledgerized"| EventBus
    DebtEvFn -->|"Link tx + sweep OCC"| DSQL
    DebtEvFn -->|"Republish pending"| EventBus
    RecEvFn -->|"Link tx + sweep OCC"| DSQL
    RecEvFn -->|"Republish pending"| EventBus
    PlanEvFn -->|"Link tx + sweep OCC"| DSQL
    PlanEvFn -->|"Republish pending"| EventBus
    SnapshotFn -->|"Rebuild snapshots OCC (familyledger_app)"| DSQL
    SnapshotFn -->|"AccountBalanceSnapshotted"| EventBus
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
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerServiceRole` (`familyledger-service-role-{env}`) | `AWS::IAM::Role` | Least-privilege HTTP microservice Lambda role (`dsql:DbConnect` + `events:PutEvents`) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerWorkerRole` (`familyledger-worker-role-{env}`) | `AWS::IAM::Role` | Least-privilege SQS/Scheduler worker Lambda role (`dsql:DbConnect` + `events:PutEvents`, plus inline SQS consume policies) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerFxFetcherRole` (`familyledger-fx-fetcher-role-{env}`) | `AWS::IAM::Role` | Dedicated FX fetcher role (`dsql:DbConnect` as `familyledger_fx_writer` + DLQ `sqs:SendMessage`, no `events:PutEvents`) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerMigrationRunnerRole` (`familyledger-migration-runner-role-{env}`) | `AWS::IAM::Role` | Schema migration role (`dsql:DbConnect` + `dsql:DbConnectAdmin`) | **$0.00** |
| **SAM `data`** (`data-stream-template.yaml`) | `FamilyLedgerMigrateRunnerFunction` (`familyledger-migrate-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda (`provided.al2023`) executing `48` embedded DSQL migrations (`30` async indexes), `CALL sys.wait_for_job`, `16` system categories seed, and `11` system loan kinds seed | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerApi` (stage `{env}`) | `AWS::Serverless::HttpApi` | HTTP API front-door with `CognitoJwtAuthorizer` + `X-Family-Id` CORS (`61` routes across `7` services) | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerFamilyServiceFunction` (`familyledger-family-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `9` Identity/Family endpoints (`Role::Guest`, `member_id`/`permissions`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerAccountsServiceFunction` (`familyledger-accounts-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `6` Payment Accounts & Monthly Snapshots endpoints (`ADR-0006`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerLedgerServiceFunction` (`familyledger-ledger-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `10` Categories, Immutable Ledger & Exchange Rate lookup endpoints (`ADR-0002`, `ADR-0012`, `ADR-0015`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerDebtPlannerServiceFunction` (`familyledger-debt-planner-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `16` Debt Planner endpoints (`loan-kinds`, `loans`, `link`/`unlink`, `payments`, `reverse`, `repayment-plan*`, `ADR-0007`/`0008`/`0009`/`0014`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerRecurringServiceFunction` (`familyledger-recurring-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `8` Recurring Payments & loan-bound insurance endpoints (`ADR-0010`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerBudgetServiceFunction` (`familyledger-budget-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `4` Monthly Budget & True Disposable Surplus endpoints (`ADR-0013`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerPlanningServiceFunction` (`familyledger-planning-service-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda serving `8` Savings Goals & contributions endpoints (`SG-01..36`) as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerSnapshotWorkerFunction` (`familyledger-snapshot-worker-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda (no HTTP routes) rebuilding watermarked `AccountBalanceSnapshot`s from the full ledger on ledger/reversal events, a nightly sweep and month-end close (`ADR-0006`). Runs under `WorkerRoleArn` as `DSQL_USER=familyledger_app` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `SnapshotEventsQueue` (`familyledger-snapshot-events-{env}`) + `SnapshotEventsDeadLetterQueue` (`…-dlq-{env}`) | `AWS::SQS::Queue` ×2 | Standard queue (visibility 720 s, SSE) feeding the worker with batch 10 / 5 s window / `ReportBatchItemFailures` / max concurrency 2; DLQ after 5 receives, 14-day retention | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `SnapshotLedgerEventsRule` + `SnapshotEventsQueuePolicy` | `AWS::Events::Rule` + `AWS::SQS::QueuePolicy` | Routes `familyledger.ledger_service` / `familyledger.ledger_events` `TransactionRecorded` / `TransactionReversed` / `TransactionDeleted` / `*ReversalLedgerized` to `SnapshotEventsQueue` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `familyledger-snapshot-sweep-{env}` + `familyledger-snapshot-month-close-{env}` | `AWS::Scheduler::Schedule` ×2 (SAM `ScheduleV2`) | `cron(30 2 * * ? *)` → `{"job":"nightly_sweep"}`; `cron(10 0 1 * ? *)` → `{"job":"month_end_close"}` (UTC, after the 6-minute watermark lag) | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerLedgerEventsFunction` (`familyledger-ledger-events-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda (`ledger_events` bin) creating idempotent `loan_payment` / `expense` / `transfer` / standalone `Reversal` transactions on debt, recurring, and goal events (`ADR-0009`) | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `LedgerEventsQueue` + `LedgerEventsDeadLetterQueue` + `LedgerLoanPaymentEventsRule` + policies | SQS ×2 + Rule + Policies | Standard queue (visibility 180 s, 14-day DLQ) fed by `LoanPayment*`, `RecurringPayment*`, and `GoalContribution*` events; grants SQS consume to `WorkerRole` | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerDebtEventsFunction`, `FamilyLedgerRecurringEventsFunction`, `FamilyLedgerPlanningEventsFunction` | `AWS::Serverless::Function` ×3 | ARM64 Rust Lambdas (`debt_events`, `recurring_events`, `planning_events`) linking `*Ledgerized` / `*ReversalLedgerized` transactions and running 15-min reconciliation sweeps | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `DebtEventsQueue`/`RecurringEventsQueue`/`PlanningEventsQueue` + DLQs + rules + `rate(15 minutes)` sweep schedules | SQS ×6 + Rules ×3 + `ScheduleV2` ×3 + Policies | Standard queues (visibility 360 s, 14-day DLQs) fed by `familyledger.ledger_events` `*Ledgerized` events + 15-min sweep schedules | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | `FamilyLedgerExchangeRateFetcherFunction` (`familyledger-exchange-rate-fetcher-{env}`) | `AWS::Serverless::Function` | ARM64 Rust Lambda fetching daily BNM + ECB/Frankfurter rates as `DSQL_USER=familyledger_fx_writer` (`cron(30 16 * * ? *)` UTC, async retries = 2, DLQ) | **$0.00** |
| **SAM `services`** (`services-template.yaml`) | **14 CloudWatch Alarms** (`SnapshotEventsDlqAlarm`, `LedgerEventsDlqAlarm`, 3× `Debt*`, 3× `Recurring*`, 3× `Planning*`, 3× `ExchangeRate*`) | `AWS::CloudWatch::Alarm` ×14 | Alerts on any DLQ message, stale pending items `> 1h`, exhausted ledgerization attempts (`>= 1`), or failed FX provider fetches | **$0.00** for first 10 alarms (AWS Free Tier); **~$0.40/mo** for 4 additional alarms (`$0.10`/alarm/mo) |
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
               "Sid": "AllowPassRoleToLambdaAndScheduler",
               "Effect": "Allow",
               "Action": "iam:PassRole",
               "Resource": "arn:aws:iam::<YOUR_ACCOUNT_ID>:role/familyledger-*",
               "Condition": {
                   "StringEquals": {
                       "iam:PassedToService": ["lambda.amazonaws.com", "scheduler.amazonaws.com"]
                   }
               }
           }
       ]
   }
   ```
   Since Sprint 3/4, `familyledger-services-{env}` also creates SAM-generated IAM roles for the `snapshot_worker`, `exchange_rate_fetcher`, `debt_events`, `recurring_events`, and `planning_events` schedules (`familyledger-*-{env}`, covered by `familyledger-*`) and passes them to EventBridge Scheduler. It also attaches inline SQS policies (`familyledger-snapshot-worker-sqs-{env}`, `familyledger-ledger-events-sqs-{env}`, `familyledger-debt-events-sqs-{env}`, `familyledger-recurring-events-sqs-{env}`, `familyledger-planning-events-sqs-{env}`) to `familyledger-worker-role-{env}` (and `familyledger-exchange-rate-fetcher-dlq-{env}` to `familyledger-fx-fetcher-role-{env}`). Hence `scheduler.amazonaws.com` in the `PassRole` condition and `CAPABILITY_IAM` in `samconfig-services.toml`. The deployer additionally needs `sqs:*`, `scheduler:*`, `events:PutRule`/`PutTargets`/`DeleteRule`/`RemoveTargets`/`DescribeRule` and `cloudwatch:PutMetricAlarm`/`DeleteAlarms` on `familyledger-*` resources (already included in `AdministratorAccess` / `PowerUserAccess`).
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

1. **Step A — Rust Lints, Unit Tests, Coverage & Spec Traceability**:
   ```bash
   cd backend
   SQLX_OFFLINE=true cargo clippy --workspace --all-targets -- -D warnings
   SQLX_OFFLINE=true cargo test --workspace
   cargo llvm-cov -p domain --summary-only   # Verify >= 95% line coverage on domain/src/debt/repayment/mod.rs and domain/src/fx/mod.rs
   ```
2. **Step B — Docker (or Rancher Desktop) PostgreSQL 16 Layer 2a Full Integration Suite (every `#[ignore]` test)**:
   ```bash
   # Requires Docker Desktop / daemon running (migrations_pg 48 migrations / 30 indexes / 16 categories / 11 loan kinds,
   # infrastructure *_pg repos, plus ledger_events_pg, debt_events_pg, recurring_events_pg, planning_events_pg)
   cargo test -p infrastructure -- --ignored --test-threads=1
   cargo test -p ledger_service --test ledger_events_pg -- --ignored --test-threads=1
   cargo test -p debt_planner_service --test debt_events_pg -- --ignored --test-threads=1
   cargo test -p recurring_service --test recurring_events_pg -- --ignored --test-threads=1
   cargo test -p planning_service --test planning_events_pg -- --ignored --test-threads=1
   # Optional: refresh offline SQLx metadata if sqlx::query!/query_as! queries changed
   cargo sqlx prepare --workspace -- --all-targets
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
5. **Step E — Cross-Compile All 15 ARM64 Lambda Binaries (`provided.al2023`, 11 packages)**:
   ```bash
   cd ../..
   cargo lambda build --release --arm64 --package migrate_runner
   cargo lambda build --release --arm64 --package cognito_pre_signup
   cargo lambda build --release --arm64 --package family_service
   cargo lambda build --release --arm64 --package accounts_service
   cargo lambda build --release --arm64 --package ledger_service        # outputs ledger_service + ledger_events
   cargo lambda build --release --arm64 --package debt_planner_service  # outputs debt_planner_service + debt_events
   cargo lambda build --release --arm64 --package recurring_service     # outputs recurring_service + recurring_events
   cargo lambda build --release --arm64 --package budget_service
   cargo lambda build --release --arm64 --package planning_service      # outputs planning_service + planning_events
   cargo lambda build --release --arm64 --package snapshot_worker
   cargo lambda build --release --arm64 --package exchange_rate_fetcher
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

Execute Steps 1–8 in order when provisioning a brand-new AWS environment (`dev`, `staging`, or `prod`). Commands use PowerShell variables so any environment stays self-contained.

> [!TIP]
> [`scripts/`](./scripts/README.md) has Steps 1–8 as one script, `deploy.sh` (Bash) / `deploy.ps1` (PowerShell). It checks each step's expected result and can resume at any step. The steps below stay the reference.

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
> For `dev`, record the cluster JSON in `backend/.aws-resources.md` (gitignored if kept local). Keep the `<YOUR_DSQL_CLUSTER_ID>` placeholder in `samconfig-data.toml` and `samconfig-services.toml`: the deploy commands pass the identifier with `--parameter-overrides`, and real AWS identifiers are never committed.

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

# 3. Deploy familyledger-core-dev (for Google IdP, store client_secret in Secrets Manager familyledger/{env}/google-oauth and pass GoogleClientId=...)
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
# Expected on fresh cluster (Sprint 6 baseline):
# {"message":"Schema migrations completed successfully","total_migrations":48,"applied_now":48,"already_applied":0,"active_async_jobs":0}
# CloudWatch structured logs also report seeded_categories: 16 and seeded_loan_kinds: 11.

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

### Step 5: Bootstrap Least-Privilege Aurora DSQL Roles (`familyledger_app` & `familyledger_fx_writer`)

Runtime Lambdas assume either `FamilyLedgerServiceRole` (HTTP APIs) or `FamilyLedgerWorkerRole` (SQS/Scheduler workers), both mapped to `familyledger_app` (`dsql:DbConnect` only). The internet-facing `exchange_rate_fetcher` assumes `FamilyLedgerFxFetcherRole`, mapped to `familyledger_fx_writer` with `SELECT, INSERT` on `exchange_rates` only. Connect once as `admin` (`--expires-in 300`) after tables exist and create/bind both roles (`DELETE` is omitted to enforce soft-deletes at the DB layer):

```powershell
$SERVICE_ROLE_ARN = "arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-$ENV"
$WORKER_ROLE_ARN  = "arn:aws:iam::${ACCOUNT_ID}:role/familyledger-worker-role-$ENV"
$FX_ROLE_ARN      = "arn:aws:iam::${ACCOUNT_ID}:role/familyledger-fx-fetcher-role-$ENV"
$env:PGPASSWORD = (aws dsql generate-db-connect-admin-auth-token --region $REGION --hostname $DSQL_ENDPOINT --expires-in 300)
$env:PGSSLMODE = "require"

$SERVICE_ROLE_ARN; $WORKER_ROLE_ARN; $FX_ROLE_ARN

# Connect via native psql (or use Docker: docker run --rm -it -e PGPASSWORD=$env:PGPASSWORD -e PGSSLMODE=require postgres:16-alpine psql --host $DSQL_ENDPOINT --username admin --dbname postgres)
psql --host $DSQL_ENDPOINT --username admin --dbname postgres
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
SERVICE_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-service-role-${ENV}"
WORKER_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-worker-role-${ENV}"
FX_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/familyledger-fx-fetcher-role-${ENV}"
export PGPASSWORD="$(aws dsql generate-db-connect-admin-auth-token --region "$REGION" --hostname "$DSQL_ENDPOINT" --expires-in 300)"
export PGSSLMODE=require

echo "$SERVICE_ROLE_ARN"
echo "$WORKER_ROLE_ARN"
echo "$FX_ROLE_ARN"

# Native psql:
psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
# ...or Docker:
# docker run --rm -it -e PGPASSWORD -e PGSSLMODE postgres:16-alpine psql --host "$DSQL_ENDPOINT" --username admin --dbname postgres
```

</details>

Execute **each SQL statement individually** (1 DDL/auth statement per transaction in autocommit mode — replace `<SERVICE_ROLE_ARN>`, `<WORKER_ROLE_ARN>`, `<FX_ROLE_ARN>` with the ARNs printed above):

```sql
CREATE ROLE familyledger_app WITH LOGIN;
```
```sql
CREATE ROLE familyledger_fx_writer WITH LOGIN;
```
```sql
AWS IAM GRANT familyledger_app TO '<SERVICE_ROLE_ARN>';
```
```sql
AWS IAM GRANT familyledger_app TO '<WORKER_ROLE_ARN>';
```
```sql
AWS IAM GRANT familyledger_fx_writer TO '<FX_ROLE_ARN>';
```
```sql
-- Aurora DSQL grants USAGE on `public` by default and rejects explicit `GRANT USAGE ON SCHEMA public` ("feature not supported on system entity").

-- Read-only exchange_rates for HTTP/workers; SELECT + INSERT isolated to familyledger_fx_writer
GRANT SELECT ON TABLE exchange_rates TO familyledger_app;
GRANT SELECT, INSERT ON TABLE exchange_rates TO familyledger_fx_writer;

-- Append-only tables for familyledger_app (SELECT + INSERT only; no UPDATE/DELETE)
GRANT SELECT, INSERT ON TABLE debt_repayment_plans TO familyledger_app;

-- Draft budget envelope replace-all (`PUT /budget/{year}/{month}/envelopes`; active budgets reject edits in domain)
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE budget_envelopes TO familyledger_app;

-- Mutable / soft-deletable domain tables & idempotent snapshot/choreography upserts (never grant privileges on _sqlx_migrations)
-- Note: recurring_payment_records and goal_contributions receive ledger IDs/reversals via UPDATE since Sprint 6 B0.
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
  debt_loan_payments,
  recurring_payments,
  recurring_payment_records,
  budget_monthly_budgets,
  planning_savings_goals,
  goal_contributions
TO familyledger_app;
```
```sql
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE ON TABLES TO familyledger_app;
```

> [!NOTE]
> **Upgrading from Sprint 2/3?** Existing environments need a one-time schema recreate and must have `GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;` before deploying (see [§4.4](#44-upgrading-an-existing-sprint-23-environment-to-sprint-4)).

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

Compiles every microservice crate configured in `services-template.yaml` and deploys `FamilyLedgerApi` + service functions importing `core` and `data` stack exports. The same stack also creates `snapshot_worker`, `ledger_events`, `debt_events`, `recurring_events`, `planning_events`, and `exchange_rate_fetcher` with their SQS queues, DLQs, EventBridge rules, Scheduler schedules (`snapshot-sweep`, `snapshot-month-close`, `debt-sweep`, `recurring-sweep`, `planning-sweep`, `exchange-rate-fetch`), and alarms (see [§4.7](#47-snapshot-worker-operations-snapshot_worker), [§4.8](#48-choreography-dlqs--reconciliation-sweep-operations-ledger_events-debt_events-recurring_events--planning_events) and [§4.9](#49-exchange-rate-fetcher-operations-exchange_rate_fetcher)). Run [Step 5](#step-5-bootstrap-least-privilege-aurora-dsql-roles-familyledger_app--familyledger_fx_writer) first: workers write `account_balance_snapshots`, `ledger_transactions`, `debt_loan_payments`, `recurring_payment_records`, `goal_contributions`, and `exchange_rates` and need the table grants (including `DELETE` on `budget_envelopes` for draft replace-all).

```powershell
Set-Location $BACKEND_DIR
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service
cargo lambda build --release --arm64 --package debt_planner_service
cargo lambda build --release --arm64 --package recurring_service
cargo lambda build --release --arm64 --package budget_service
cargo lambda build --release --arm64 --package planning_service
cargo lambda build --release --arm64 --package snapshot_worker
cargo lambda build --release --arm64 --package exchange_rate_fetcher
# (Future Sprint 7: build additional lambda packages before deploying services-template.yaml)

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
cargo lambda build --release --arm64 --package debt_planner_service
cargo lambda build --release --arm64 --package recurring_service
cargo lambda build --release --arm64 --package budget_service
cargo lambda build --release --arm64 --package planning_service
cargo lambda build --release --arm64 --package snapshot_worker
cargo lambda build --release --arm64 --package exchange_rate_fetcher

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
DSQL_USER=familyledger_app
# admin is only for migrate_runner and Step 5 grants bootstrap:
DATABASE_URL=postgres://familyledger_app@${DSQL_ENDPOINT}:5432/postgres?sslmode=require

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
DSQL_USER=familyledger_app
# admin is only for migrate_runner and Step 5 grants bootstrap:
DATABASE_URL=postgres://familyledger_app@${DSQL_ENDPOINT}:5432/postgres?sslmode=require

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

# 1. Generate gitignored local deploy environment config (from Step 7 outputs)
Set-Location $FRONTEND_DIR
@"
import type { AppConfig } from '../app/core/config/models/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '$($API_URL.TrimEnd('/'))',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$CLOUDFRONT_URL/auth/callback',
  logoutUrl: '$CLOUDFRONT_URL/auth/logout',
};
"@ | Set-Content -Path "src/environments/environment.deploy.local.ts" -Encoding utf8

# 2. Install, verify lint/tests, and build deploy bundle (dist/family-ledger-web/browser)
pnpm install --frozen-lockfile
pnpm lint
pnpm test
pnpm exec ng build --configuration=deploy
Remove-Item "src/environments/environment.deploy.local.ts" -Force -ErrorAction SilentlyContinue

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

# 5. Invalidate CloudFront edge distribution
aws cloudfront create-invalidation --distribution-id $DIST_ID --paths "/*"
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
export COGNITO_DOMAIN="https://familyledger-${ENV}-${ACCOUNT_ID}.auth.${REGION}.amazoncognito.com"
export SPA_BUCKET="familyledger-spa-${ENV}-${ACCOUNT_ID}"
export DIST_ID="$(aws cloudformation list-stack-resources --stack-name "familyledger-core-$ENV" --region "$REGION" --query "StackResourceSummaries[?LogicalResourceId=='FamilyLedgerCdn'].PhysicalResourceId" --output text)"

# 1. Generate gitignored local deploy environment config (from Step 7 outputs)
cd "$FRONTEND_DIR"
cat > src/environments/environment.deploy.local.ts <<EOF
import type { AppConfig } from '../app/core/config/models/app-config';

export const environment: AppConfig = {
  production: true,
  apiUrl: '${API_URL%/}',
  cognitoDomain: '$COGNITO_DOMAIN',
  cognitoClientId: '$CLIENT_ID',
  callbackUrl: '$CLOUDFRONT_URL/auth/callback',
  logoutUrl: '$CLOUDFRONT_URL/auth/logout',
};
EOF

# 2. Install, verify lint/tests, and build the deploy bundle
pnpm install --frozen-lockfile
pnpm lint
pnpm test
pnpm exec ng build --configuration=deploy
rm -f src/environments/environment.deploy.local.ts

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

# 5. Invalidate CloudFront
aws cloudfront create-invalidation --distribution-id "$DIST_ID" --paths "/*"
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
cargo lambda build --release --arm64 --package debt_planner_service
cargo lambda build --release --arm64 --package recurring_service
cargo lambda build --release --arm64 --package budget_service
cargo lambda build --release --arm64 --package planning_service
cargo lambda build --release --arm64 --package snapshot_worker
cargo lambda build --release --arm64 --package exchange_rate_fetcher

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
cargo lambda build --release --arm64 --package debt_planner_service
cargo lambda build --release --arm64 --package recurring_service
cargo lambda build --release --arm64 --package budget_service
cargo lambda build --release --arm64 --package planning_service
cargo lambda build --release --arm64 --package snapshot_worker
cargo lambda build --release --arm64 --package exchange_rate_fetcher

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

Scripted: [`scripts/`](./scripts/README.md) `deploy-spa.sh` / `deploy-spa.ps1` does 1–3. It takes the SPA's callback URLs from the `core` stack, so sign-in matches Cognito, and it restores `environment.prod.ts` even when the build fails.

### 4.2 Applying New Schema Migrations

Because `ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE ON TABLES TO familyledger_app;` is configured during bootstrap, newly created `public` tables automatically grant access to runtime services:

1. Create 1-DDL-per-file SQL migrations in `backend/migrations/` (see [`aurora-dsql.md`](../architecture/aurora-dsql.md)).
2. Refresh offline SQLx metadata against Docker PG16 (`cargo sqlx prepare --workspace -- --all-targets`).
3. Rebuild `migrate_runner`, deploy `familyledger-data-{env}`, and invoke `familyledger-migrate-{env}` (Steps 3–4 of Section 3).

### 4.3 Full-Product Expansion Roadmap (Sprints 4–7 & Custom Domains)

As remaining bounded contexts and clients ship across Sprints 4–7 (`accounts_service`, `ledger_service` and the `snapshot_worker` with its queue, rule and month-end/nightly schedules shipped in Sprint 3; reuse that block in `services-template.yaml` as the pattern for new event-driven or scheduled workers):

1. **New Bounded-Context Lambdas (Sprints 4–5)**: Add each new crate (`debt_planner_service`, `recurring_service`, `budget_service`, `planning_service`, `notification_service`, `exchange_rate_fetcher`) under `backend/lambdas/<service>/` wrapping Axum with `tower::ServiceBuilder::new().map_request(api::auth::strip_apigw_stage_prefix)`, wire its `AWS::Serverless::Function` block in `services-template.yaml` reusing `ServiceRoleArn`, `DSQL_ENDPOINT`, `DSQL_USER: familyledger_app`, and `EventBusName`, compile with `cargo lambda build --release --arm64 --package <service>`, and deploy `familyledger-services-{env}`.
2. **EventBridge Schedules & Bus Rules (Sprint 7+)**: Define the 1st-of-month draft budget seeding EventBridge Scheduler rule (daily FX sync, snapshot schedules, and 15-minute reconciliation sweeps already exist) and notification bus rules on `FamilyLedgerEventBus` inside `services-template.yaml`.
3. **AI-Native / SDUI Capabilities (Sprint 6+, `ADR-0018`)**: Add least-privilege `bedrock:InvokeModel` IAM statements on the dedicated AI assistant Lambda role and verify CSP `connect-src` in `template.yaml` covers any streaming endpoint introduced.
4. **Custom Production Domain & Mobile OAuth Callbacks (`prod`)**: For a custom web domain (`app.<domain>`), attach an ACM certificate in `us-east-1` (`Aliases` + `ViewerCertificate`) to `FamilyLedgerCdn`, point Route 53 Alias records to CloudFront, and update `CognitoCallbackUrl`/`CognitoLogoutUrl`. When the Expo mobile app ships ([ADR-0026](../decisions/0026-expo-react-native-mobile-app.md)), add a **dedicated public mobile app client** (no secret, Authorization Code + PKCE only) with its custom-scheme callback (for example `homeharmony://auth/callback`), and add its client ID to the API Gateway JWT authorizer audience next to the web client ID.

### 4.4 Upgrading an Existing Sprint 2/3 Environment to Sprint 4

Environments bootstrapped before Sprint 4 need the **44** migrations (adding `debt_loans.payment_due_day` and `debt_loans_same_currency` CHECK in `000009`, the 6 `debt_loan_payments` choreography/reversal columns + FKs and the 5 `purpose` / `prev_payment_due_day` / ledger sync bookkeeping columns (`ledger_attempts`, `last_republished_at`, `ledger_failed_at`, `IMP-0`/`IMP-12`) in `000010`, `(family_id, loan_id, paid_at, id)` index in `000027`, the 2 async reconciliation-sweep indexes `20261209000001`–`20261209000002`, PK UUID v4/v7 `CHECK` constraints, and `11` seeded system loan kinds) plus `debt_planner_service`, `ledger_events`, and `debt_events` (the `data` stack template is unchanged unless rebuilding `migrate_runner`; the `core` template changed on 2026-12-10, see step 6).

> [!IMPORTANT]
> **Dev schema recreation required (one-time, dev only, `S4-P0-15` B; again for `IMP-0`, 2026-12-09, which added the `debt_loan_payments` columns in place).** Both Sprint 3 (`as_of TIMESTAMPTZ NOT NULL`) and Sprint 4 (consolidated baseline `CREATE TABLE` tables, `payment_due_day`, `debt_loans_same_currency`, non-null `debt_loan_payments` columns, and PK UUID v4/v7 `CHECK`s across 44 migrations / 26 async indexes) edited existing baseline `CREATE TABLE` migrations in place because Aurora DSQL cannot `ALTER COLUMN … SET NOT NULL` and no production data existed. Against an older cluster, `migrate_runner` fails checksum verification (`migration ... was previously applied but has been modified`). Recreate the schema cleanly:
>
> 1. **Recommended: new cluster.** Tear down the old one ([§5.3](#53-disable-deletion-protection--delete-aurora-dsql-cluster)) and create a new one ([Step 1](#step-1-provision-the-amazon-aurora-dsql-cluster)). Pass the new identifier via `--parameter-overrides` (never commit it into the `samconfig-*.toml` files), and put it into `DSQL_ID`/`DSQL_ENDPOINT` in your shell and `.env.{env}`.
> 2. **Alternative: keep the cluster.** As `admin`, drop every application table plus `_sqlx_migrations` (`DROP TABLE IF EXISTS … ;` one statement per table, children before parents), then continue below. Re-run Step 5 afterwards, because the table grants disappear with the tables.
>
> Then run steps 1–7 below, checking `"total_migrations":44,"applied_now":44,"already_applied":0,"active_async_jobs":0` on `migrate_runner` (step 2) and including `debt_planner_service` when deploying `services` (step 4).

Then run, in this order:

1. **Deploy `data`** with the new `migrate_runner`, and the new `DsqlClusterIdentifier` if you created a cluster: [Step 3](#step-3-build-migrate_runner-arm64--deploy-the-data-stack-familyledger-data-env). The service role's `dsql:DbConnect` resource follows that parameter.
2. **Invoke the migration Lambda**: [Step 4](#step-4-invoke-migrate_runner--verify-schema-on-aurora-dsql). On the empty schema expect `"total_migrations":44,"applied_now":44,"already_applied":0,"active_async_jobs":0`.
3. **Bootstrap `familyledger_app`** ([Step 5](#step-5-bootstrap-least-privilege-aurora-dsql-roles-familyledger_app--familyledger_fx_writer)): IAM mapping, default privileges and table grants. Make sure the grants include the privilege Sprint 2 runbooks did not have. `account_balance_snapshots` is written with `INSERT … ON CONFLICT DO UPDATE … RETURNING` by both `accounts_service` and `snapshot_worker`, which requires `UPDATE`:
   ```sql
   GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;
   ```
   Without it, both Lambdas fail with `42501 permission denied for table account_balance_snapshots`.
4. **Deploy `services`**: [Step 6](#step-6-build-service-lambdas-arm64--deploy-the-services-stack-familyledger-services-env). This deploys `family_service`, `accounts_service`, `ledger_service`, `debt_planner_service`, `snapshot_worker`, `ledger_events`, and `debt_events` along with their SQS queues, DLQs, EventBridge rules, Scheduler jobs, and inline IAM policies on `familyledger-service-role-{env}`.
5. **Sync outputs**: [Step 7](#step-7-synchronize-all-3-stack-outputs-to-backendenvenv--smoke-check). On a new cluster, `DSQL_*` changes, and `API_GATEWAY_URL` changes too if you recreated `services`.
6. **Redeploy `core`, then deploy the SPA.** First redeploy `core` with the same command and parameters as [Step 2](#step-2-deploy-the-core-stack-familyledger-core-env). The 2026-12-10 template fixes the CloudFront CSP `connect-src`: it now names the region (`https://*.execute-api.<region>.amazonaws.com`, `https://*.auth.<region>.amazoncognito.com`). Browsers ignore a wildcard in the middle of a host name, so the old policy blocked the SPA's API calls on CloudFront. No resource is replaced: the response headers policy updates in place and CloudFront picks it up within minutes. Then deploy the SPA from the matching `frontend-web/` revision: [Step 8](#step-8-build--deploy-frontend-angular-spa-frontend-web-to-s3--cloudfront). Old SPA builds that still send the role `"other"` get `400 INVALID_JSON`.
7. **Verify** with [`smoke-tests.md`](./smoke-tests.md), including the snapshot worker checks (§4.7 below).

### 4.4B Upgrading a Sprint 4 Environment to Sprint 5

Sprint 5 B0 (2026-12-10, `IMP-0`) changed existing migrations **in place** before any production deployment, so a Sprint 4 schema cannot be upgraded by applying new files; sqlx would also reject the changed checksums. Total: **46** migrations / **28** async indexes.

- **Renamed columns (ADR-0025):** `debt_loans.opened_date`, `debt_loan_payments.paid_date`, `recurring_payment_records.paid_date`, `goal_contributions.contributed_date`, `budget_envelopes.alert_threshold_percent`, `debt_repayment_plans.estimated_payoff_date`.
- **New columns:** `debt_loan_payments.source_amount_value`, `source_amount_currency`, `destination_account_id`; `debt_repayment_plans.plan_currency`, `portfolio_hash`; `exchange_rates.provider`, `rate_date` with the new unique key `(provider, base_currency, quote_currency, rate_date)`.
- **New async indexes:** `idx_loans_linked_account` (`20261210000001`), `idx_repayment_plans_family` (`20261210000002`).

> [!IMPORTANT]
> **Dev schema recreation required (one-time, dev only).** Use one of the two options in §4.4 (new cluster, or drop every application table plus `_sqlx_migrations`), then run §4.4 steps 1–7, expecting `"total_migrations":46,"applied_now":46,"already_applied":0,"active_async_jobs":0` from `migrate_runner`.
>
> **Drain the event queues first.** Messages already queued in `ledger-events` / `debt-events` (and their DLQs) carry the old `paid_at` field and fail to parse after the deploy. Before recreating, check that the queues and DLQs are empty (`ApproximateNumberOfMessages` = 0, see §4.8); purge any DLQ messages you do not need, because their rows disappear with the schema anyway.
>
> **Deploy backend and SPA together.** The API now answers `paid_date` / `opened_date` / `has_negative_amortization` and rejects unknown request fields with `400 INVALID_JSON`; a Sprint 4 SPA build breaks against it.
>
> **Grant `INSERT` on `exchange_rates` (Sprint 5 B3).** The new `exchange_rate_fetcher` stores rates as `familyledger_fx_writer` (previously `familyledger_app`); Step 5 already includes the dedicated role and grants for new environments. Build the extra package with `cargo lambda build --release --arm64 --package exchange_rate_fetcher`; see §4.9.

### 4.4C Upgrading a Sprint 5 Environment to Sprint 6

Sprint 6 B0–B5 (`IMP-0`) edited existing baseline migrations in place and added two async indexes (`20261214000001_idx_recurring_records_pending_ledger.sql` and `20261215000001_idx_goal_contributions_pending_ledger.sql`). Total: **48** migrations / **30** async indexes.

- **In-place schema changes:** `recurring_payments.payment_account_id` `NOT NULL`, `idx_recurring_linked_loan` filtered with `deleted_at IS NULL`, `recurring_payment_records` and `goal_contributions` ledger/reversal/sweep columns, `budget_monthly_budgets.created_by`, `budget_envelopes.kind` (`committed`/`discretionary`), `ledger_transactions.source_type`/`source_id`, and `debt_repayment_plans.extra_budget_source`.
- **New `DELETE` grant on `budget_envelopes`:** `PUT /budget/{year}/{month}/envelopes` replaces draft envelopes via `DELETE FROM budget_envelopes ...` + `INSERT`. Step 5 now grants `SELECT, INSERT, UPDATE, DELETE ON TABLE budget_envelopes TO familyledger_app;` (all other 15 mutable tables keep `SELECT, INSERT, UPDATE` only).
- **New services & choreography:** `recurring_service` (+ `recurring_events`), `budget_service`, and `planning_service` (+ `planning_events`) — **11** packages / **15** ARM64 binaries total.

> [!IMPORTANT]
> **Dev schema recreation required (one-time, dev only).** Drain `LedgerEventsQueue` / `DebtEventsQueue` (and DLQs), then recreate the schema (new cluster or drop every table + `_sqlx_migrations` as in §4.4), run `migrate_runner` expecting `"total_migrations":48,"applied_now":48,"already_applied":0,"active_async_jobs":0`, apply Step 5 grants (including `DELETE` on `budget_envelopes`), build all 11 packages (15 binaries), and deploy `services`. Verify with [`smoke-tests.md` §2E](./smoke-tests.md#2e-sprint-6-recurring-payments-loan-bound-insurance-monthly-budget-tds--savings-goals).

### 4.5 Clean 3-Stack Recreation (Preserving Existing Aurora DSQL Cluster)

If your Aurora DSQL cluster (`$DSQL_ID`) already holds valid schema/data and you only want to recreate the SAM stacks cleanly in reverse-then-forward DAG order:

```powershell
# 1. Delete SAM stacks in reverse dependency order (services -> data -> core)
sam delete --stack-name "familyledger-services-$ENV" --region $REGION --no-prompts
sam delete --stack-name "familyledger-data-$ENV"     --region $REGION --no-prompts

# (Empty S3 SPA bucket if non-empty — see Section 5.2)
sam delete --stack-name "familyledger-core-$ENV"     --region $REGION --no-prompts

# 2. Rebuild all 15 ARM64 Lambdas (across 11 workspace packages)
Set-Location $BACKEND_DIR
cargo lambda build --release --arm64 --package cognito_pre_signup
cargo lambda build --release --arm64 --package migrate_runner
cargo lambda build --release --arm64 --package family_service
cargo lambda build --release --arm64 --package accounts_service
cargo lambda build --release --arm64 --package ledger_service
cargo lambda build --release --arm64 --package debt_planner_service
cargo lambda build --release --arm64 --package recurring_service
cargo lambda build --release --arm64 --package budget_service
cargo lambda build --release --arm64 --package planning_service
cargo lambda build --release --arm64 --package snapshot_worker
cargo lambda build --release --arm64 --package exchange_rate_fetcher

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

# 2. Rebuild all 15 ARM64 Lambdas (across 11 workspace packages)
cd "$BACKEND_DIR"
for pkg in cognito_pre_signup migrate_runner family_service accounts_service ledger_service debt_planner_service recurring_service budget_service planning_service snapshot_worker exchange_rate_fetcher; do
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
  - `aws logs tail "/aws/lambda/familyledger-debt-planner-service-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-recurring-service-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-budget-service-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-planning-service-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-ledger-events-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-debt-events-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-recurring-events-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-planning-events-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-snapshot-worker-$ENV" --since 30m --follow --region $REGION`
  - `aws logs tail "/aws/lambda/familyledger-exchange-rate-fetcher-$ENV" --since 30m --follow --region $REGION`
- **Inspect Async Index Jobs on DSQL**: Connect via `psql` and run `SELECT * FROM sys.jobs;`
- **Cognito JWT Validation**: API Gateway's `CognitoJwtAuthorizer` checks `aud = CognitoWebAppClientId`, so HTTP clients must present Cognito **`IdToken`** (not `AccessToken`).
- **API Gateway Stage Prefix**: `lambda_http` passes `/{env}/...` paths to Axum; all HTTP Lambdas strip the leading stage segment via `api::auth::strip_apigw_stage_prefix`.
- **Cross-Stack Exports**: Never delete or rename an exported output in `core` or `data` while `services` imports it; update or delete `services` first.

| Symptom | Likely cause | Fix |
| :--- | :--- | :--- |
| `42501 permission denied for table account_balance_snapshots` | Missing `UPDATE` grant (see [§4.4](#44-upgrading-an-existing-sprint-23-environment-to-sprint-4)) | Run `GRANT UPDATE ON TABLE account_balance_snapshots TO familyledger_app;` as `admin` |
| `42501 permission denied for table budget_envelopes` | Missing `DELETE` grant for draft envelope replace-all (see [Step 5](#step-5-bootstrap-least-privilege-aurora-dsql-roles-familyledger_app--familyledger_fx_writer)) | Run `GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE budget_envelopes TO familyledger_app;` as `admin` |
| `400 INVALID_JSON` when inviting or changing a role to `"other"` | Client still sends the pre-Sprint 3 role name | Send `"guest"`; deploy the current SPA |
| `401 Unauthorized` before the Lambda runs | Sent a Cognito `AccessToken`, or `API_URL` is stale | Send the `IdToken` (`email_verified = true`); refresh `API_URL` from the `services` stack outputs |
| `404` instead of `405` on `PUT /transactions/{id}` | Older `services-template.yaml` without the explicit route | Redeploy `services` from the current template |
| `migrate_runner` reports `active_async_jobs > 0` or times out | An async index/constraint job is still running | Re-invoke `familyledger-migrate-{env}` (idempotent), or inspect `SELECT * FROM sys.jobs;` |
| `500 INTERNAL_ERROR` from `accounts_service` / `ledger_service` / `debt_planner_service` | Missing `familyledger_app` IAM mapping or table grants | Check `SELECT * FROM sys.iam_pg_role_mappings;` and re-run the grants from [Step 5](#step-5-bootstrap-least-privilege-aurora-dsql-roles-familyledger_app--familyledger_fx_writer) |
| `migrate_runner` fails with `migration 20260616000005 was previously applied but has been modified` | Cluster schema predates the in-place `as_of` DDL change | Recreate the schema once (see the note in [§4.4](#44-upgrading-an-existing-sprint-23-environment-to-sprint-4)) |
| `column "as_of" does not exist` from `accounts_service` / `snapshot_worker` | Same cause, on a cluster whose `_sqlx_migrations` was edited by hand | Recreate the schema (§4.4); never patch `_sqlx_migrations` checksums |
| `services` deploy fails creating the SQS event source mapping: *execution role does not have permissions to call ReceiveMessage* | IAM propagation lag for `familyledger-snapshot-worker-sqs-{env}` (the function `DependsOn` it, but IAM is eventually consistent) | Re-run `sam deploy` for `services`; the second attempt succeeds |
| `services` deploy fails with `iam:PassRole … scheduler.amazonaws.com` | Deployer policy predates Sprint 3 | Add `scheduler.amazonaws.com` to the `PassRole` condition ([§2.2](#22-deployer-iam-permissions)) |
| Worker log shows `MonthNotClosed` after a manual `{"job":"month_end_close"}` | Invoked within the first `WATERMARK_LAG` (6 min) of a UTC month (ADR-0006 D7) | Expected; re-run after 00:06 UTC or let the 00:10 schedule do it |
| `SnapshotEventsDlqAlarm` in `ALARM` | Worker failed one message 5 times (DSQL outage, bad payload) | Read worker logs; balances stay exact anyway and the nightly sweep repairs snapshots. Redrive or purge the DLQ (§4.7) |
| `LedgerEventsDlqAlarm` / `DebtEventsDlqAlarm` / `RecurringEventsDlqAlarm` / `PlanningEventsDlqAlarm` in `ALARM` | Choreography consumer (`ledger_events`, `debt_events`, `recurring_events`, or `planning_events`) failed 5 times | Inspect logs for the failing function, verify DB grants (`debt_loan_payments`, `recurring_payment_records`, `goal_contributions`, `ledger_transactions`), fix root cause, then redrive DLQ or trigger `{"job":"reconciliation_sweep"}` (§4.8) |
| `DebtStalePendingPaymentsAlarm` / `RecurringStalePendingRecordsAlarm` / `PlanningStalePendingContributionsAlarm` in `ALARM` | One or more items or reversals stayed unlinked (`pending`) for `> 1h` | Run manual sweep `{"job":"reconciliation_sweep"}` on the affected worker and inspect `LedgerEventsQueue` and the matching consumer DLQ (§4.8) |
| `DebtStalePendingPaymentsAlarm` / `RecurringStalePendingRecordsAlarm` / `PlanningStalePendingContributionsAlarm` in `INSUFFICIENT_DATA` | The sweep emitted no metric for 30 min (schedule disabled, Lambda failing before EMF) | Check the matching `-sweep-{env}` schedule and `debt_events` / `recurring_events` / `planning_events` logs (§4.8) |
| `DebtFailedLoanPaymentLedgerizationsAlarm` / `RecurringFailedRecordLedgerizationsAlarm` / `PlanningFailedContributionLedgerizationsAlarm` in `ALARM` | An item used up its `8` republishes and got `ledger_failed_at` (`ledger_status: "failed"`) | Follow the failed-ledgerization runbook in §4.8: restore the cause and reset that row, or reverse it |
| Loan payment / recurring / budget / goal request returns `500` or fails FK/CHECK | Cluster still running pre-Sprint 6 schema | Re-create dev schema cleanly (§4.4C) and run `migrate_runner` (`48` migrations) + Step 5 grants |

`familyledger-services-{env}` is stateless: deleting or rolling it back removes only API Gateway, the Lambdas, the worker queues/DLQs/EventBridge rules/schedules, and inline SQS IAM policies, never Cognito, S3, CloudFront, the EventBridge bus, or database data. Messages still in the SQS queues are lost on delete; nightly snapshot sweeps and the 15-minute `debt_events` / `recurring_events` / `planning_events` reconciliation sweeps rebuild/republish any missed events automatically.

### 4.7 Snapshot Worker Operations (`snapshot_worker`)

`AccountBalanceSnapshot` rows are a **watermarked cache** (ADR-0006). Each row stores `as_of = now − 6 min`, and `GET /accounts/{id}` adds back every ledger row created or deleted after `as_of`, so **balances are exact even if the worker never runs**. The worker only keeps that delta small. It has three triggers, all rebuilding from the full ledger and idempotent:

| Trigger | Input | What it does |
| :--- | :--- | :--- |
| SQS (`familyledger-snapshot-events-{env}`) | `TransactionRecorded` / `TransactionReversed` / `TransactionDeleted` from `familyledger.ledger_service` and `LoanPaymentReversalLedgerized` / `RecurringPaymentReversalLedgerized` / `GoalContributionReversalLedgerized` from `familyledger.ledger_events` | Collapses the batch to the earliest affected business month per account and rebuilds that month forward, clamped to existing snapshots. Failed accounts are returned as `batchItemFailures`, so only their messages retry. |
| Schedule `familyledger-snapshot-sweep-{env}` (daily 02:30 UTC) | `{"job":"nightly_sweep"}` | Finds accounts with rows created or deleted after their latest snapshot's `as_of` and rebuilds them. Emits the EMF metric `StaleSnapshotAccountsRepaired` (namespace `FamilyLedger/Snapshots`). |
| Schedule `familyledger-snapshot-month-close-{env}` (1st of month 00:10 UTC) | `{"job":"month_end_close"}` | Closes the previous UTC month for every active account. |

Manual runs are safe at any time, for example right after a deploy or after a DLQ alarm:

```powershell
aws lambda invoke --function-name "familyledger-snapshot-worker-$ENV" --region $REGION `
  --cli-binary-format raw-in-base64-out --payload '{"job":"nightly_sweep"}' target/sweep.json
Get-Content target/sweep.json; Remove-Item target/sweep.json -Force

# Queue depth / DLQ inspection
$DLQ_URL = aws cloudformation describe-stacks --stack-name "familyledger-services-$ENV" --region $REGION --query "Stacks[0].Outputs[?OutputKey=='SnapshotEventsDeadLetterQueueUrl'].OutputValue" --output text
aws sqs get-queue-attributes --queue-url $DLQ_URL --attribute-names ApproximateNumberOfMessages --region $REGION
# After fixing the cause: redrive to the source queue (or purge; the sweep repairs anyway)
aws sqs start-message-move-task --source-arn (aws sqs get-queue-attributes --queue-url $DLQ_URL --attribute-names QueueArn --query Attributes.QueueArn --output text --region $REGION) --region $REGION
```

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
aws lambda invoke --function-name "familyledger-snapshot-worker-$ENV" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"nightly_sweep"}' target/sweep.json
cat target/sweep.json; rm -f target/sweep.json

DLQ_URL="$(aws cloudformation describe-stacks --stack-name "familyledger-services-$ENV" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SnapshotEventsDeadLetterQueueUrl'].OutputValue" --output text)"
aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names ApproximateNumberOfMessages --region "$REGION"
DLQ_ARN="$(aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names QueueArn --query Attributes.QueueArn --output text --region "$REGION")"
aws sqs start-message-move-task --source-arn "$DLQ_ARN" --region "$REGION"
```

</details>

Verify the triggers exist after a deploy:

```bash
aws scheduler list-schedules --name-prefix "familyledger-snapshot-" --region "$REGION" --query "Schedules[].{Name:Name,State:State}"
aws lambda list-event-source-mappings --function-name "familyledger-snapshot-worker-$ENV" --region "$REGION" --query "EventSourceMappings[].{State:State,Batch:BatchSize}"
```

### 4.8 Choreography, DLQs & Reconciliation Sweep Operations (`ledger_events`, `debt_events`, `recurring_events` & `planning_events`)

Loan payments (`POST /loans/{id}/payments`), recurring payment records (`POST /recurring/{id}/records`), linked goal contributions (`POST /goals/{id}/contributions` when `source_account_id` and `goal.linked_account_id` are both set), and their reversals commit synchronously in their owning HTTP service and ledgerize asynchronously across `ledger_events` and the matching context worker (`debt_events`, `recurring_events`, `planning_events`; ADR-0009, `LN-51`, `RC-33..34`, `SG-35..36`). If an EventBridge publish is dropped after commit or messages arrive out of order (reversal before original ledgerization), each worker's 15-minute scheduler job (`{"job":"reconciliation_sweep"}`) repairs items older than 10 minutes and emits CloudWatch EMF metrics:
- `FamilyLedger/Debt`: `PendingLoanPayments`, `StalePendingLoanPayments`, `FailedLoanPaymentLedgerizations`
- `FamilyLedger/Recurring`: `PendingRecurringRecords`, `StalePendingRecurringRecords`, `FailedRecurringRecordLedgerizations`
- `FamilyLedger/Planning`: `PendingGoalContributions`, `StalePendingGoalContributions`, `FailedGoalContributionLedgerizations`

| Trigger | Input | What it does |
| :--- | :--- | :--- |
| `LedgerEventsQueue` → `familyledger-ledger-events-{env}` | `LoanPaymentRecorded`/`Reversed`, `RecurringPaymentRecorded`/`RecordReversed`, `GoalContributionRecorded`/`Reversed` | Creates idempotent `loan_payment` / `expense` / `transfer` (`source_type` + `source_id`) or standalone `Reversal` transactions (`LD-28..47`), publishing `TransactionRecorded` + the corresponding `*Ledgerized` or `*ReversalLedgerized` event on every delivery (duplicates included). Reversal before original ledgerization acks without failure for sweep retry. |
| `DebtEventsQueue` / `RecurringEventsQueue` / `PlanningEventsQueue` → `debt_events` / `recurring_events` / `planning_events` | `*Ledgerized`, `*ReversalLedgerized` | Sets `linked_transaction_id` or `reversal_transaction_id` once (`WHERE ... IS NULL`) and resets sync bookkeeping (`ledger_attempts = 0`, `last_republished_at = NULL`, `ledger_failed_at = NULL`). Unknown IDs log a warning and are acknowledged. |
| Schedules `familyledger-{debt,recurring,planning}-sweep-{env}` (`rate(15 minutes)`) | `{"job":"reconciliation_sweep"}` | Takes at most 500 pending candidates per step in `last_republished_at ASC NULLS FIRST, created_at, id` order (skipping failed ones). Republishes `*Recorded` (`created_at <= now - 10m`) and `*Reversed` (`reversed_at <= now - 10m`), incrementing `ledger_attempts`. A candidate that already had `8` republishes gets `ledger_failed_at = now` instead and is counted once in `Failed*Ledgerizations`. |

**Alarms.** `*StalePending*Alarm` (`> 0`, `Period 1800`, missing data = `missing`, so a stopped sweep surfaces as `INSUFFICIENT_DATA`) and `*Failed*LedgerizationsAlarm` (`>= 1` in `30 min`).

**Failed ledgerization (`ledger_status: "failed"`).** An item whose ledger step kept failing (for example, a deleted account) stops being republished after `8` attempts. Restore the cause (or reverse the source item), then reset **only** that row as `admin` or `familyledger_app` (never reset in bulk):

```sql
-- Loan payment:
UPDATE debt_loan_payments        SET ledger_attempts = 0, ledger_failed_at = NULL WHERE family_id = $1 AND id = $2;
-- Recurring payment record:
UPDATE recurring_payment_records SET ledger_attempts = 0, ledger_failed_at = NULL WHERE family_id = $1 AND id = $2;
-- Goal contribution:
UPDATE goal_contributions        SET ledger_attempts = 0, ledger_failed_at = NULL WHERE family_id = $1 AND id = $2;
```

A late `*Ledgerized` delivery arriving after `ledger_failed_at` was set clears the failure by itself.

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
# 1. Verify EventBridge scheduler & SQS event source mappings
foreach ($prefix in "familyledger-debt-", "familyledger-recurring-", "familyledger-planning-") {
  aws scheduler list-schedules --name-prefix $prefix --region $REGION --query "Schedules[].{Name:Name,State:State}"
}
foreach ($fn in "ledger-events", "debt-events", "recurring-events", "planning-events") {
  aws lambda list-event-source-mappings --function-name "familyledger-$fn-$ENV" --region $REGION --query "EventSourceMappings[].{Fn:'$fn',State:State,Batch:BatchSize}"
}

# 2. Check all choreography DLQ depths
foreach ($key in "LedgerEventsDeadLetterQueueUrl", "DebtEventsDeadLetterQueueUrl", "RecurringEventsDeadLetterQueueUrl", "PlanningEventsDeadLetterQueueUrl") {
  $url = aws cloudformation describe-stacks --stack-name "familyledger-services-$ENV" --region $REGION --query "Stacks[0].Outputs[?OutputKey=='$key'].OutputValue" --output text
  $cnt = aws sqs get-queue-attributes --queue-url $url --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text --region $REGION
  "$key -> $cnt"
}

# 3. Trigger immediate reconciliation sweeps (safe & idempotent)
foreach ($fn in "debt-events", "recurring-events", "planning-events") {
  aws lambda invoke --function-name "familyledger-$fn-$ENV" --region $REGION `
    --cli-binary-format raw-in-base64-out --payload '{"job":"reconciliation_sweep"}' "target/$fn-sweep.json"
  Get-Content "target/$fn-sweep.json"; Remove-Item "target/$fn-sweep.json" -Force
}

# 4. Redrive a DLQ after fixing the root cause (replace $DLQ_URL with the target DLQ URL)
$DLQ_ARN = aws sqs get-queue-attributes --queue-url $DLQ_URL --attribute-names QueueArn --query Attributes.QueueArn --output text --region $REGION
aws sqs start-message-move-task --source-arn $DLQ_ARN --region $REGION
```

</details>

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
# 1. Verify EventBridge scheduler & SQS event source mappings
for prefix in familyledger-debt- familyledger-recurring- familyledger-planning-; do
  aws scheduler list-schedules --name-prefix "$prefix" --region "$REGION" --query "Schedules[].{Name:Name,State:State}"
done
for fn in ledger-events debt-events recurring-events planning-events; do
  aws lambda list-event-source-mappings --function-name "familyledger-$fn-$ENV" --region "$REGION" --query "EventSourceMappings[].{State:State,Batch:BatchSize}"
done

# 2. Check all choreography DLQ depths
for key in LedgerEventsDeadLetterQueueUrl DebtEventsDeadLetterQueueUrl RecurringEventsDeadLetterQueueUrl PlanningEventsDeadLetterQueueUrl; do
  url="$(aws cloudformation describe-stacks --stack-name "familyledger-services-$ENV" --region "$REGION" --query "Stacks[0].Outputs[?OutputKey=='$key'].OutputValue" --output text)"
  cnt="$(aws sqs get-queue-attributes --queue-url "$url" --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text --region "$REGION")"
  echo "$key -> $cnt"
done

# 3. Trigger immediate reconciliation sweeps (safe & idempotent)
for fn in debt-events recurring-events planning-events; do
  aws lambda invoke --function-name "familyledger-$fn-$ENV" --region "$REGION" \
    --cli-binary-format raw-in-base64-out --payload '{"job":"reconciliation_sweep"}' "target/${fn}-sweep.json"
  cat "target/${fn}-sweep.json"; rm -f "target/${fn}-sweep.json"
done

# 4. Redrive a DLQ after fixing the root cause
DLQ_ARN="$(aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names QueueArn --query Attributes.QueueArn --output text --region "$REGION")"
aws sqs start-message-move-task --source-arn "$DLQ_ARN" --region "$REGION"
```

</details>

### 4.9 Exchange-Rate Fetcher Operations (`exchange_rate_fetcher`)

`familyledger-exchange-rate-fetcher-{env}` stores official daily rates in `exchange_rates` (ADR-0016 amendment 2026-12-10, `FX-01..07`). The schedule `familyledger-exchange-rate-fetch-{env}` runs it at `cron(30 16 * * ? *)` UTC, after the ECB publication. Each run:

| Provider | Request | Stored rows |
| :--- | :--- | :--- |
| `bnm` | `{EXCHANGE_RATE_BNM_BASE_URL or https://www.bnm.md}/en/export-official-exchange-rates?date=DD.MM.YYYY` (CSV) | `base = MDL`, one per listed currency, `rate = Rate / Nominal`, `rate_date` = the requested day |
| `ecb` | `{EXCHANGE_RATE_FRANKFURTER_BASE_URL or https://api.frankfurter.app}/YYYY-MM-DD?from=EUR` (JSON) | `quote = EUR`, one per currency, `rate_date` = the date in the body (ECB has no weekend/holiday rates) |

Storage is insert-only on `(provider, base_currency, quote_currency, rate_date)`: rerunning a day stores nothing new and never changes a stored rate. Readers (`GET /exchange-rates`, plan generation, FX spread) take the latest `rate_date` on or before the wanted day, `bnm` before `ecb`, then the inverse, then a cross rate via MDL (`FX-04`); a missed day therefore only makes rates one day older. There is no back-fill.

**Failures.** The providers run independently; if one fails (HTTP, parse, or store error) the other's rows are still stored, the EMF metric `FamilyLedger/ExchangeRates` `FailedRateFetches` (dimensions `Environment`, `Provider`) is emitted, and the invocation returns an error. Lambda retries the async invocation twice; after that, the event goes to `familyledger-exchange-rate-fetch-dlq-{env}` (also the Scheduler's DLQ for undeliverable schedules). Alarms: `familyledger-exchange-rate-failed-fetches-bnm-{env}`, `…-ecb-{env}` (`>= 1` per hour) and `familyledger-exchange-rate-fetch-dlq-{env}` (DLQ not empty). A BNM format change shows up as a `bnm … could not be parsed` log line; nothing from that file is stored.

```bash
# Run today's fetch now (idempotent)
aws lambda invoke --function-name "familyledger-exchange-rate-fetcher-$ENV" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"daily_fetch"}' target/fx-fetch.json
cat target/fx-fetch.json; rm -f target/fx-fetch.json   # {"bnm_inserted":N,"ecb_inserted":M}

# Inspect, then purge the DLQ once the cause is fixed and a manual run succeeded
DLQ_URL="$(aws sqs get-queue-url --queue-name "familyledger-exchange-rate-fetch-dlq-$ENV" --query QueueUrl --output text --region "$REGION")"
aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names ApproximateNumberOfMessages --region "$REGION"
aws sqs purge-queue --queue-url "$DLQ_URL" --region "$REGION"
```

The fetcher always fetches *today*; a manual run cannot fill a past day. Redriving the DLQ is not useful for the same reason: purge it after a successful manual run.

---

## 5. Complete Teardown (Zero Leftover Resources / `$0.00` Guarantee)

Execute deletion strictly in **reverse DAG order** (`services` $\rightarrow$ `data` $\rightarrow$ `core` $\rightarrow$ `Aurora DSQL`). For `dev`, [`scripts/`](./scripts/README.md) `teardown.sh` / `teardown.ps1` runs §5.1–§5.3 and §5.5 in this order. It also deletes the environment's Lambda log groups, and it asks you to type the account id first (`--yes` / `-Yes` skips that).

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
