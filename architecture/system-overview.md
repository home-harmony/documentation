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
    Scheduler -->|Month-Start Draft| BudgetLambda[Budget Service Lambda]
    Scheduler -->|Month-End Snapshot| AccountsLambda[Accounts Service Lambda]
    Scheduler -->|Daily Rate Fetch| ExchangeLambda[Exchange Rate Fetcher Lambda]
    
    EventBridge -->|Async Reactions| NotifLambda[Notification Service Lambda]
    EventBridge -->|Async Reactions| PlanningLambda[Planning Service Lambda]
    EventBridge -->|Cross-Context Choreography| LedgerLambda[Ledger Service Lambda]
    EventBridge -->|Cross-Context Choreography| DebtLambda[Debt Planner Lambda]
    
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
| `ledger_service` | Transactions, amendments/reversals, P2P transfers, cash withdrawals | API Gateway, EventBridge (`LoanPaymentRecorded`) |
| `debt_planner_service` | Loans, custom loan kinds, payments, avalanche/snowball plan generation | API Gateway, EventBridge (`LoanPaymentLedgerized`, `LoanPaymentReversalLedgerized`), EventBridge Scheduler (reconciliation sweep) |
| `recurring_service` | Fixed bills, subscriptions, rent, loan-bound insurance, committed amounts. *Sprint 6 B0 skeleton: the routes of `RECURRING_ROUTE_POLICIES` (`api/src/auth.rs`) are mounted behind the real auth middleware and answer `501 NOT_IMPLEMENTED` until B1–B2.* | API Gateway; planned: EventBridge (`LoanPaidOff`) |
| `budget_service` | Monthly budgets, draft approval flow, envelope tracking, alert thresholds. *Sprint 6 B0 skeleton: `BUDGET_ROUTE_POLICIES`, `501 NOT_IMPLEMENTED` until B3–B4.* | API Gateway; planned: EventBridge Scheduler, EventBridge (`TransactionRecorded`) |
| `planning_service` | Goal-based savings timelines and contribution tracking. *Sprint 6 B0 skeleton: `GOALS_ROUTE_POLICIES`, `501 NOT_IMPLEMENTED` until B5.* | API Gateway; planned: EventBridge |
| `notification_service` | Web push & FCM push notifications | EventBridge, Scheduler |
| `exchange_rate_fetcher` | Daily rate fetching (BNM / ECB Frankfurter) $\rightarrow$ upserts `exchange_rates` | EventBridge Scheduler (daily) |
| `migrate_runner` | Runs embedded SQLx schema migrations on deploy | Direct Invoke (CI/CD) |

---

## 4. Scheduler-Driven Automated Flows

| Schedule | Target Service | Action Description |
| :--- | :--- | :--- |
| **1st of month, 00:05 UTC** | `budget_service` | Creates `MonthlyBudget` in `Draft` status, pre-seeds committed envelopes from active `recurring_payments` and loan minimums, emits `BudgetDraftCreated` (push notification to Owner). |
| **Last day of month, 23:00 UTC** | `accounts_service` | Iterates over active `payment_accounts`, computes final monthly closing balances from ledger transactions, and writes `account_balance_snapshots`. |
| **Daily, 08:00 UTC** | `exchange_rate_fetcher` | Fetches latest official rates from National Bank of Moldova (BNM) or configured provider, upserts `exchange_rates`, and emits `ExchangeRatesRefreshed`. |
