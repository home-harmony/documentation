# Sprint Roadmap (S1 – S8) — FamilyLedger

Total Estimated Development Timeline: **~21 Weeks** (Part-time / Agentic acceleration). *(Was ~16 weeks: Sprint 4 grew by one week (`S4-P0-1`), and Sprint 5 was cut and extended by one week (`S5-P0-1` = B, 2026-12-10), which moved its remaining contexts into a 4-week Sprint 6 and added Sprint 8.)*

---

## Sprint Schedule

```
Sprint 1 (Weeks 1–2)  ──► AWS Infra, Aurora DSQL (34 Migrations), EventBridge, Rust Workspace, Migrations Runner
Sprint 2 (Weeks 3–4)  ──► Identity & Family Context, Multi-Family Auth (X-Family-Id), Granular Permissions
Sprint 3 (Weeks 5–7)  ──► Payment Accounts & Snapshots, Ledger Core (Immutable/Amendments), FX Transfers
Sprint 4 (Weeks 8–11) ──► Debt Planner: Extensible Kinds, LoanPayment Child Entity, EventBridge Sync, Avalanche/Snowball
Sprint 5 (Weeks 12–14)──► Debt Planner completion (Card Linking, Stored Plans, Chart, Cross-Currency Payments), ADR-0025 Rollout, Daily FX Fetcher (BNM/ECB)
Sprint 6 (Weeks 15–18)──► Recurring Payments & Loan-Bound Insurance, Budget Approval Flow, Savings Goals
Sprint 7 (Weeks 19–20)──► Scheduled Automation, Notifications (Push/FCM), Offline Caching, OCC Hardening
Sprint 8 (Week 21)    ──► E2E Test Suite, Multi-Tenant Security Audit, Load Testing, Family Beta Launch
```

---

## Detailed Deliverables by Sprint

### Sprint 1 (2 Weeks) — ✅ Completed
* **AWS Infrastructure Provisioning**: Cognito User Pool (identity only), API Gateway HTTP API (`X-Family-Id` CORS), S3 + CloudFront hosting, Aurora DSQL cluster, custom EventBridge bus (`$0.00` idle cost; Kinesis removed per ADR-0017).
* **Rust Multi-Crate Workspace**: Clean Architecture setup (`domain/`, `infrastructure/`, `api/`, `lambdas/`) with pinned dependencies (`sqlx 0.9.0`, `aurora-dsql-sqlx-connector 0.2.2`).
* **Migration Runner Lambda (`migrate_runner`)**: Deploy embedded SQLx migrator and initial **34 individual SQL migrations** applying all 18 tables and 16 asynchronous indexes.

### Sprint 2 (2 Weeks) — ✅ Completed
* **Identity & Family Bounded Context**: `Family`, `FamilyMember`, and `InviteToken` aggregate roots, RPITIT ports, and `lambdas/family_service`.
* **Multi-Family Workspace Support**: Support users participating in multiple families via `X-Family-Id` context header (ADR-0011) and `GET /profile/families`.
* **Granular Role-Based Permissions**: Implement fixed roles (`Owner`, `Member`, `Child`) and configurable `Permission` JSON flags for `Role::Other` (ADR-0011).
* **3-Stack SAM Deployment & Angular Web UI**: Deploy Option B2 (`core` + `data` + `services`) with non-admin `DSQL_USER` mapping, and deliver the Sprint 2 Angular Web SPA ([ADR-0021](../decisions/0021-angular-spa-architecture-and-ui-library.md), [ADR-0022](../decisions/0022-frontend-web-structure-and-styling.md)) in `frontend-web/` (`spartan/ui`, Cognito Hosted UI PKCE, multi-family switcher, member governance, EN/RU i18n). *(Flutter Mobile UI remains deferred to `frontend-mobile/`.)*

### Sprint 3 (3 Weeks) — ✅ Implementation complete (2026-12-04; dev deploy + merge pending, see [`sprint_3_plan.md`](./sprint-3/sprint_3_plan.md))
* **Payment Accounts Context**: `PaymentAccount` aggregate (Credit cards, Debit cards, Cash envelopes, Bank accounts) and `accounts_service`.
* **Monthly Balance Snapshots**: `AccountBalanceSnapshot` child entity and monthly closing balance calculation (ADR-0006). Snapshots are a watermarked cache (`as_of`) kept fresh by the `snapshot_worker` Lambda (ledger events via SQS + DLQ, nightly sweep, month-end close schedule), so `current_balance` is exact even for backdated writes.
* **Ledger Core Context**: Immutable transactions, double-entry financial movements, and accounting amendment flow (`POST /transactions/{id}/amend`, ADR-0012).
* **Cross-Currency Transfers**: Dual-amount recording (deducted source amount + received destination amount) and implicit FX spread calculation (ADR-0015).
* **Keyset Pagination**: Keyset cursor pagination with time-sortable UUID v7.
* **Domain Event Publishing**: Rust services publish typed domain events directly to EventBridge upon DSQL commit (ADR-0017).

### Sprint 4 (4 Weeks — extended from 3, see [`sprint_4_plan.md`](./sprint-4/sprint_4_plan.md) `S4-P0-1`) — ✅ Done (merged to `main` 2026-12-10; confirmed on `dev` by the Sprint 5 deploy from zero)
* **Debt Planner Context**: Loan registry and `RepaymentPlanCalculator` domain service.
* **Extensible Loan Kinds**: System-wide seed taxonomy and custom per-family loan kinds (`debt_loan_kinds`, ADR-0007).
* **LoanPayment Child Entity**: Dedicated child entity enforcing `principal_portion + interest_portion == amount` invariant (ADR-0008).
* **Event-Driven Ledgerization**: `LoanPaymentRecorded` $\rightarrow$ EventBridge $\rightarrow$ `ledger_service` creates `loan_payment` transaction $\rightarrow$ `LoanPaymentLedgerized` (ADR-0009).
* **Debt Payoff Engine**: Automated Avalanche and Snowball optimization algorithms factoring in composite `DebtServiceCost`. 95%+ unit test coverage. Plans computed on demand (stored plans move to Sprint 5).
* *Moved to Sprint 5 by the Sprint 4 cut line:* credit-card debt linking, stored plans with staleness, planner chart. Payment reversal (planned as Sprint 4 stretch) shipped in Sprint 4 (B6, with its UI).
* **Debt Planner web UI**: loans portfolio, loan detail with record and reverse payment, and repayment planner tables (Avalanche vs Snowball vs baseline).

### Sprint 5 (3 Weeks — extended from 2, `S5-P0-1` = B) — ✅ Done (closed 2026-12-14; deployed from zero to `dev` 2026-12-12; merged to `main`; [`sprint_5_plan.md`](./sprint-5/sprint_5_plan.md))
* **Debt Planner completion (carry-over from Sprint 4)**: Credit card debt linking (`linked_account_id`) with the loan balance **derived** from the card's ledger balance (ADR-0014 revision accepted), stored repayment plans with staleness, planner chart, cross-currency loan payments (`S4-P0-4`).
* **ADR-0025 rollout**: `_date` renames (`paid_date`, `opened_date`), `deny_unknown_fields` on all request DTOs, Zod response-validation pilot on the Debt Planner.
* **Currency & Exchange Rates Context**: `exchange_rate_fetcher` Lambda with pluggable `ExchangeRateProvider` trait fetching daily official rates from National Bank of Moldova (BNM) or ECB Frankfurter (ADR-0015, ADR-0016), including its daily EventBridge Scheduler rule.
* *Stretch (not done, back in the backlog):* manual loan balance adjustments, plan history.
* *Also shipped:* Bash and PowerShell deploy scripts (`deployment/scripts/`).

### Sprint 6 (4 Weeks) — 📝 Plan drafted 2026-12-14, Phase 0 open ([`sprint_6_plan.md`](./sprint-6/sprint_6_plan.md); carry-overs in [`sprint_5_plan.md` §9 and §11](./sprint-5/sprint_5_plan.md#11-sprint-5-close-out-2026-12-11))
* **Recurring Payments Context**: Utilities, subscriptions, rent registry, and loan-bound insurance (`linked_loan_id`, ADR-0010); `LinkedObligationsReader` feeds insurance into `DebtServiceCost`.
* **Monthly Budget & Governance**: `MonthlyBudget` lifecycle (`Draft` $\rightarrow$ `Active`) with Owner review, limit adjustments, and formal approval endpoint (`POST /budget/{y}/{m}/approve`, ADR-0013); True Disposable Surplus as the planner's default `extra_budget`.
* **Future Planning Context**: Savings goals timelines and `GoalContribution` child entity tracking.

### Sprint 7 (2 Weeks)
* **Scheduled Automation**: EventBridge Scheduler rule for 1st-of-month budget draft creation (daily exchange rate fetching ships in Sprint 5; month-end account balance snapshots shipped in Sprint 3 with `snapshot_worker`).
* **Notification Service**: Web push notifications (Angular) and FCM push notifications (Flutter) for bill reminders, budget threshold warnings (>80%), and loan payoff insurance cancellation notices.
* **Resilience & Caching**: Offline client caching and OCC conflict retry hardening with `aurora-dsql-sqlx-connector`.

### Sprint 8 (1 Week)
* **Comprehensive E2E Testing**: Automated test suite executing against real AWS test environment.
* **Security & Multi-Tenant Isolation Audit**: Verify strict role enforcement (`Role::Child` access blocks, `Role::Other` permission checks, and cross-family tenant boundary isolation).
* **Production Release Readiness**: Final performance validation, documentation verification, and family beta launch.

---

## Post-MVP Future Investigations

Tracked for Phase 2 / post-MVP security & compliance spikes (`documentation/research/`):

* **STRIDE Threat Modeling**: Systematic Spoofing, Tampering, Repudiation, Information Disclosure, Denial of Service, and Elevation of Privilege threat analysis across Cognito JWT + `X-Family-Id` multi-family isolation, Aurora DSQL / IAM roles, EventBridge event flows, Angular Web SPA (CloudFront CSP & OAuth2 PKCE), and future AWS Bedrock / MCP tool surfaces (`ADR-0018`).
* **GDPR & Privacy Compliance (incl. Child Protection)**: EU GDPR Article 8 parental consent & age-verification workflows for `Role::Child` accounts, data minimization for minor profiles, right to erasure (`DSAR` anonymization / crypto-shredding reconciled with soft-delete and immutable ledger `ADR-0012`), data export/portability, retention policies, and EU AWS region residency options.
