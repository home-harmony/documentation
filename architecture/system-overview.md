# System Architecture Overview — FamilyLedger

## 1. Cloud Architecture

FamilyLedger is built entirely on a serverless, event-driven AWS architecture designed for high availability, zero idle costs, and strong data consistency.

```mermaid
graph TD
    ClientWeb[Angular Web SPA] -->|HTTPS| CloudFront[CloudFront CDN]
    CloudFront -->|Static Assets| S3[S3 Static Hosting]
    
    ClientWeb -->|API Requests with X-Family-Id| APIGW[API Gateway HTTP API]
    ClientMobile[Expo Mobile App - Android, iOS later] -->|API Requests with X-Family-Id| APIGW
    
    APIGW -->|JWT Validation| Cognito[AWS Cognito User Pool]
    APIGW -->|Proxy| ServiceLambdas[Rust Lambda Microservices]
    
    ServiceLambdas -->|Read / Write OCC| DSQL[(Amazon Aurora DSQL)]
    ServiceLambdas -->|Publish Domain Events| EventBridge[AWS EventBridge Bus]
    
    EventBridge -->|Scheduled Triggers| Scheduler[EventBridge Scheduler]
    Scheduler -.->|Month-Start Draft - Sprint 7| BudgetLambda[Budget Service Lambda]
    Scheduler -->|Month-End Snapshot| AccountsLambda[Snapshot Worker Lambda]
    Scheduler -->|Daily Rate Fetch| ExchangeLambda[Exchange Rate Fetcher Lambda]
    Scheduler -->|15-min Reconciliation Sweeps| DebtEventsLambda[Debt / Recurring / Planning Events]
    
    EventBridge -.->|Async Reactions - Sprint 7| NotifLambda[Notification Service Lambda]
    EventBridge -->|Cross-Context Choreography| LedgerEventsLambda[Ledger Events Consumer]
    EventBridge -->|Cross-Context Choreography| DebtEventsLambda
    EventBridge -->|HTTP API| RecurringLambda[Recurring Service Lambda]
    EventBridge -->|HTTP API| PlanningLambda[Planning Service Lambda]
    
    MigrateRunner[Migration Runner Lambda] -->|Schema DDL| DSQL
```

### 1.1 AWS Stack & Deployment Dependency Graph (3-Stack DAG)

Deployments follow a clean **3-stack 1-way DAG** separating stateful/edge infrastructure (`core`), data/event foundations (`data`), and stateless HTTP Lambdas (`services` — introduced in Sprint 2; see [`aws-deployment-and-teardown.md`](../deployment/aws-deployment-and-teardown.md) for full bootstrap/teardown commands):

```mermaid
flowchart TD
    DSQL[("Aurora DSQL Cluster\n(AWS CLI)")]
    Core["1. familyledger-core-dev\n(Cognito User Pool, S3 SPA, CloudFront CDN)"]
    Data["2. familyledger-data-dev\n(EventBridge Bus, IAM Roles, migrate_runner Lambda)"]
    Services["3. familyledger-services-dev\n(API Gateway HTTP API, family_service + S3-S6 Lambdas)"]

    Core -.->|"Fn::ImportValue (Cognito + CDN Origin)"| Services
    Data -.->|"Fn::ImportValue (ServiceRoleArn + EventBusName)"| Services
    Data -->|"DDL Migrations (admin)"| DSQL
    Services -->|"Read/Write OCC (DSQL_USER=familyledger_app)"| DSQL
    Services -->|"events:PutEvents"| Data
```

---

## 2. Infrastructure Components

### 2.1 Edge & Frontend Hosting
* **Amazon CloudFront**: Global CDN terminating HTTPS, caching frontend bundles, and enforcing SPA routing fallbacks (routing 403/404s to `index.html`).
* **Amazon S3**: Private bucket storing compiled Angular artifacts with CloudFront Origin Access Control (OAC).

### 2.2 API & Authentication
* **Amazon API Gateway (HTTP API)**: High-performance, low-latency API gateway routing requests to backend Lambdas.
* **AWS Cognito**: Managed user directory issuing signed JWT tokens (`sub`, `email`). The client supplies `X-Family-Id` to select the active family workspace, which Lambda authorization middleware validates against `family_members`.

### 2.3 Compute (Rust Microservices)
* **AWS Lambda (ARM64 / Graviton)**: Zero-idle microservices written in Rust using Axum and compiled via `cargo-lambda` for sub-200ms cold starts.

### 2.4 Database & Event Publishing
* **Amazon Aurora DSQL**: Distributed serverless PostgreSQL-compatible database with key-ordered storage and Optimistic Concurrency Control (OCC).
* **AWS EventBridge**: Enterprise event bus receiving typed domain events (`TransactionRecorded`, `LoanPaidOff`, `BudgetDraftCreated`, `ExchangeRatesRefreshed`) directly from Rust microservice Lambdas (`events:PutEvents`) at **$0.00 idle cost** (Kinesis CDC removed per ADR-0017).

---

## 3. Microservices Inventory

| Service Name | Primary Responsibility | Trigger Sources |
| :--- | :--- | :--- |
| `family_service` | Workspace, members, invite tokens, role permissions | API Gateway |
| `accounts_service` | Payment accounts (cards, bank, cash), monthly balance snapshots | API Gateway, EventBridge Scheduler |
| `ledger_service` | Transactions, amendments/reversals, P2P transfers, cash withdrawals, official FX rate lookup (`ledger_events` consumer writes sourced rows) | API Gateway, EventBridge (`LoanPaymentRecorded`/`Reversed`, `RecurringPaymentRecorded`/`RecordReversed`, `GoalContributionRecorded`/`Reversed` via `ledger_events`) |
| `debt_planner_service` | Loans, custom loan kinds, card linking, payments, reversals, avalanche/snowball plans with TDS default (`debt_events` consumer & 15-min sweep) | API Gateway, EventBridge (`LoanPaymentLedgerized`, `LoanPaymentReversalLedgerized` via `debt_events`), EventBridge Scheduler (15-min reconciliation sweep) |
| `recurring_service` | Fixed bills, subscriptions, rent, loan-bound insurance, records & reversals (`recurring_events` consumer & 15-min sweep) | API Gateway, EventBridge (`RecurringPaymentLedgerized`, `RecurringPaymentReversalLedgerized` via `recurring_events`), EventBridge Scheduler (15-min reconciliation sweep); *planned (Sprint 7): `LoanPaidOff` notification* |
| `budget_service` | Monthly budgets (`POST /budget/{year}/{month}` draft seeding), envelopes, Owner approval, spent & True Disposable Surplus evaluation | API Gateway; *planned (Sprint 7): 1st-of-month EventBridge Scheduler & threshold alerts* |
| `planning_service` | Savings goals, derived pace/progress, contributions & reversals (`planning_events` consumer & 15-min sweep) | API Gateway, EventBridge (`GoalContributionLedgerized`, `GoalContributionReversalLedgerized` via `planning_events`), EventBridge Scheduler (15-min reconciliation sweep) |
| `notification_service` *(planned, Sprint 7)* | Web push & FCM push notifications | EventBridge, Scheduler |
| `exchange_rate_fetcher` | Daily rate fetching (BNM / ECB Frankfurter) $\rightarrow$ upserts `exchange_rates` | EventBridge Scheduler (daily) |
| `migrate_runner` | Runs embedded SQLx schema migrations on deploy | Direct Invoke (CI/CD) |

---

## 4. Scheduler-Driven Automated Flows

| Schedule | Target Service | Action Description |
| :--- | :--- | :--- |
| **1st of month, 00:05 UTC** *(planned, Sprint 7)* | `budget_service` | Calls the B3 draft-seeding service for `MonthlyBudget` in `Draft` status and emits `BudgetDraftCreated` (push notification to Owner). |
| **Every 15 minutes** | `debt_events`, `recurring_events`, `planning_events` | Runs `{"job":"reconciliation_sweep"}` to republish pending ledgerization or reversal events (`>= 10 min`, max 8 attempts) and emit CloudWatch EMF metrics (`FamilyLedger/Debt`, `FamilyLedger/Recurring`, `FamilyLedger/Planning`). |
| **Last day / 1st of month, 00:10 UTC** | `snapshot_worker` | `{"job":"month_end_close"}` closes the previous UTC month for active `payment_accounts` and writes `account_balance_snapshots` (after `WATERMARK_LAG`). |
| **Daily, 02:30 UTC** | `snapshot_worker` | `{"job":"nightly_sweep"}` repairs stale `account_balance_snapshots` affected by backdated writes. |
| **Daily, 16:30 UTC** | `exchange_rate_fetcher` | Fetches latest official rates from BNM (MDL) and Frankfurter/ECB (EUR), upserts `exchange_rates` insert-only. |
