# Sprint Roadmap (S1 – S8) — FamilyLedger

Total estimated timeline: **~21 weeks** (part-time, with agent support). It was ~16 weeks. Sprint 4 grew by one week (`S4-P0-1`). Sprint 5 was cut and extended by one week (`S5-P0-1` = B, 2026-12-10), which moved its remaining contexts into a 4-week Sprint 6 and added Sprint 8.

*Last updated 2026-12-14 (Sprint 5 closed, Sprint 6 Phase 0 decided).*

---

## Status at a glance

| Sprint | Weeks | Theme | Status |
| :--- | :--- | :--- | :--- |
| 1 | 1–2 | AWS infrastructure, schema, Rust workspace | ✅ Done |
| 2 | 3–4 | Identity & Family, multi-family auth, Angular SPA | ✅ Done |
| 3 | 5–7 | Payment Accounts, snapshots, Ledger Core, FX transfers | ✅ Done (merged to `main` 2026-12-04) |
| 4 | 8–11 | Debt Planner core | ✅ Done (merged 2026-12-10) |
| 5 | 12–14 | Debt Planner completion, ADR-0025 pilot, FX fetcher | ✅ Done (closed and merged 2026-12-14) |
| 6 | 15–18 | Recurring Payments, Monthly Budget, Savings Goals (backend) | 🔄 Phase 0 done 2026-12-14 (Gate 1 passed: decisions, ADR amendments, rules approved); B0 after Gate 0 |
| 7 | 19–20 | Scheduled automation, notifications, Sprint 6 carry-overs, resilience | ⏳ Planned (scope grew, see below) |
| 8 | 21 | E2E tests, security audit, family beta | ⏳ Planned |

```
Sprint 1 (Weeks 1–2)  ──► AWS Infra, Aurora DSQL schema (34 migrations), EventBridge, Rust workspace, migration runner
Sprint 2 (Weeks 3–4)  ──► Identity & Family, multi-family auth (X-Family-Id), roles + Guest permissions, Angular SPA
Sprint 3 (Weeks 5–7)  ──► Payment Accounts & snapshots, Ledger Core (immutable, amendments), FX transfers
Sprint 4 (Weeks 8–11) ──► Debt Planner: loan kinds, LoanPayment, event-driven ledger rows, Avalanche/Snowball, reversal
Sprint 5 (Weeks 12–14)──► Card linking, stored plans, chart, cross-currency payments, ADR-0025 pilot, daily FX fetcher
Sprint 6 (Weeks 15–18)──► Recurring Payments + loan-bound insurance, Monthly Budget + Owner approval + TDS, Savings Goals
Sprint 7 (Weeks 19–20)──► Scheduler, notifications, Goals UI, ADR-0025 rollout, /join + OIDC, offline cache, OCC hardening
Sprint 8 (Week 21)    ──► E2E test suite, multi-tenant security audit, load testing, family beta launch
```

---

## Detailed deliverables by sprint

### Sprint 1 (2 weeks) — ✅ Done
* **AWS infrastructure**: Cognito User Pool (identity only), API Gateway HTTP API (`X-Family-Id` CORS), S3 + CloudFront hosting, Aurora DSQL cluster, custom EventBridge bus (`$0.00` idle cost; Kinesis removed per ADR-0017).
* **Rust multi-crate workspace**: Clean Architecture (`domain/`, `infrastructure/`, `api/`, `lambdas/`) with pinned dependencies (`sqlx 0.9.0`, `aurora-dsql-sqlx-connector 0.2.2`).
* **Migration runner Lambda (`migrate_runner`)**: embedded SQLx migrator and the initial 34 SQL migrations (18 tables, 16 async indexes). The schema has since grown to 46 migrations and 28 async indexes (Sprints 3–5).

### Sprint 2 (2 weeks) — ✅ Done
* **Identity & Family context**: `Family`, `FamilyMember` and `InviteToken` aggregates, RPITIT ports, `lambdas/family_service`.
* **Multi-family workspaces**: users can belong to several families, chosen with the `X-Family-Id` header (ADR-0011) and `GET /profile/families`.
* **Roles and permissions**: fixed roles `Owner`, `Member`, `Child`, and `Guest` with Owner-assigned `GuestPermission` flags (ADR-0011).
* **3-stack SAM deployment & Angular web UI**: `core` + `data` + `services` stacks with a non-admin `DSQL_USER`, and the Angular SPA ([ADR-0021](../decisions/0021-angular-spa-architecture-and-ui-library.md), [ADR-0022](../decisions/0022-frontend-web-structure-and-styling.md)) in `frontend-web/` (`spartan/ui`, Cognito Hosted UI PKCE, family switcher, member management, EN/RU). *(The mobile UI stays deferred to `frontend-mobile/`; Expo per [ADR-0026](../decisions/0026-expo-react-native-mobile-app.md).)*

### Sprint 3 (3 weeks) — ✅ Done (merged to `main` 2026-12-04; [`sprint_3_plan.md`](./sprint-3/sprint_3_plan.md))
* **Payment Accounts context**: `PaymentAccount` aggregate (credit cards, debit cards, cash, bank accounts) and `accounts_service`.
* **Monthly balance snapshots**: `AccountBalanceSnapshot` and monthly closing balances (ADR-0006), kept as a watermarked cache (`as_of`) by the `snapshot_worker` Lambda (ledger events through SQS + DLQ, nightly sweep, month-end schedule), so `current_balance` stays exact after backdated writes.
* **Ledger Core context**: immutable transactions, double-entry movements and the amendment flow (`POST /transactions/{id}/amend`, ADR-0012).
* **Cross-currency transfers**: both amounts recorded (deducted and received) and the implied FX spread (ADR-0015).
* **Keyset pagination** with time-sortable UUID v7.
* **Domain events** published to EventBridge after the DSQL commit (ADR-0017).
* *After the sprint:* the domain crate was reorganised into bounded-context modules ([ADR-0023](../decisions/0023-domain-crate-bounded-context-modules.md), merged before Sprint 4).

### Sprint 4 (4 weeks, extended from 3 by `S4-P0-1`) — ✅ Done (merged to `main` 2026-12-10; [`sprint_4_plan.md`](./sprint-4/sprint_4_plan.md))
* **Debt Planner context**: loan registry and the `RepaymentPlanCalculator` domain service.
* **Extensible loan kinds**: system seed kinds and custom per-family kinds (`debt_loan_kinds`, ADR-0007).
* **`LoanPayment` child entity** with `principal_portion + interest_portion == amount` (ADR-0008).
* **Event-driven ledger rows**: `LoanPaymentRecorded` → EventBridge → `ledger_events` consumer writes a `loan_payment` row → `LoanPaymentLedgerized` (ADR-0009), with a reconciliation sweep; payment reversal.
* **Payoff engine**: Avalanche and Snowball against a no-extra baseline, ≥ 95 % unit coverage, plans computed on demand. `DebtServiceCost` is wired through the `LinkedObligationsReader` port, which returns 0 until Recurring Payments exist (Sprint 6).
* **Debt Planner web UI**: loan portfolio, loan detail with record and reverse payment, planner tables.
* *Moved to Sprint 5:* credit-card linking, stored plans with staleness, planner chart.

### Sprint 5 (3 weeks, extended from 2 by `S5-P0-1` = B) — ✅ Done (closed 2026-12-14; deployed from zero to `dev` 2026-12-12; [`sprint_5_plan.md`](./sprint-5/sprint_5_plan.md))
* **Debt Planner completion**: credit-card loans linked to a card account (`linked_account_id`) with the loan balance derived from the card's ledger balance (ADR-0014 revision), stored repayment plans with staleness, planner chart, cross-currency loan payments (`S4-P0-4`).
* **ADR-0025 pilot**: `_date` renames (`paid_date`, `opened_date`), `deny_unknown_fields` on all request DTOs, Zod response validation on the Debt Planner.
* **Currency & Exchange Rates context**: `exchange_rate_fetcher` Lambda with the pluggable `ExchangeRateProvider` (BNM or ECB Frankfurter, ADR-0015, ADR-0016) and its daily EventBridge Scheduler rule; domain module `fx`.
* **Deploy scripts** in Bash and PowerShell (`deployment/scripts/`).
* *Not done, back in the backlog:* manual loan balance adjustments, plan history.
* *Open:* verification of `main` on a second workstation ([`sprint_5_plan.md` §12](./sprint-5/sprint_5_plan.md)); findings become Sprint 6 W0 fixes.

### Sprint 6 (4 weeks) — 🔄 Phase 0 ([`sprint_6_plan.md`](./sprint-6/sprint_6_plan.md))
Scope cut `S6-P0-1` = A (decided 2026-12-14): all three contexts in the backend; Recurring and Budget in the web UI; Goals UI moves to Sprint 7 if time runs out (it is the first cut).

* **Prefactoring (B0)**: `DomainError` / `DomainEvent` split per context with an unchanged wire format; module rows `recurring`, `budget`, `planning` (ADR-0023 amendment); in-place schema edits; new capabilities and route policies; three new Lambdas `recurring_service`, `budget_service`, `planning_service`.
* **Recurring Payments context**: registry of bills, subscriptions, rent and insurance with schedules (`monthly`, `quarterly`, `annual`, `irregular`) and `next_due_date`. Recording a payment writes an `expense` row through `ledger_events`, as loan payments do, and can be reversed.
* **Loan-bound insurance** (ADR-0010 amendment): insurance linked to a loan in the same currency; the planner reads it through `LinkedObligationsReader` (one query per family), so `DebtServiceCost` = loan minimum + monthly insurance share. Insurance is a cost, not repayment: it never shortens a payoff date. After payoff the loan page asks the Owner to review linked insurance.
* **Monthly Budget & governance** (ADR-0013 amendment): the Owner creates the month's draft (`POST /budget/{y}/{m}`; the Sprint 7 scheduler will call the same service), adjusts envelopes and approves; committed envelopes from recurring payments plus a computed loan-payments line; one home currency; `spent` from the ledger converted at each row's date; spending before approval tracked against the draft with a "Pending Owner Approval" banner.
* **True Disposable Surplus**: income expected in the month's budget − unlinked recurring − discretionary limits − Σ `DebtServiceCost`. The planner's `extra_budget` becomes optional and defaults to `max(0, TDS)`.
* **Savings Goals context**: goals with optional target date, pace (`on_track` / `behind`) computed on read, contributions (a ledger `transfer` when money moves between accounts), Child may contribute from own accounts.
* **Ledger protection**: rows created from a recurring payment or goal contribution carry their source and cannot be edited directly; they are corrected by reversing the source (decided 2026-12-14).
* **Web UI**: recurring payments, insurance on the loan page, budget month view with approval; Goals UI if it fits.
* *In from Sprint 5:* `--font-mono`, `LD-31` wording, W0 fixes.

### Sprint 7 (2 weeks) — ⏳ Planned
Its scope grew with the Sprint 5 and 6 cuts and is re-sized in its own Phase 0.

* **Scheduled automation**: 1st-of-month EventBridge Scheduler rule that calls the Sprint 6 draft-seeding service; `RecurringPaymentMissed`. (Daily FX fetch shipped in Sprint 5; month-end snapshots in Sprint 3.)
* **Notification service**: web push (Angular) and mobile push via `expo-notifications` (FCM on Android) for bill reminders, budget threshold warnings (> 80 %) and the linked-insurance review on `LoanPaidOff`.
* **Carried from Sprint 6** (`S6-P0-1`, `S6-P0-14`): Goals UI if cut; ADR-0025 rollout to the `accounts`, `ledger` and `family` features; `/join` sign-up for invited new users and the Google OIDC decision.
* **Resilience & caching**: offline client caching and OCC conflict retry hardening with `aurora-dsql-sqlx-connector`.

### Sprint 8 (1 week) — ⏳ Planned
* **E2E test suite** against a real AWS test environment.
* **Security & multi-tenant isolation audit**: role enforcement (`Child` blocks, `Guest` permission checks), cross-family isolation, the new Sprint 6 capabilities.
* **Release readiness**: performance validation, documentation check, family beta launch.

---

## Backlog (not scheduled)

* **Analytics**: `GET /analytics/monthly-surplus` (TDS over a trailing average of real income; needs income classification), category spending reports, balance history views.
* **Debt Planner**: manual loan balance adjustments; plan history / `?preview=true`.
* **Budget**: reopening an approved budget; per-currency envelopes.
* **Expo mobile app** (`frontend-mobile/`, [ADR-0026](../decisions/0026-expo-react-native-mobile-app.md)): Android first through APK / Firebase App Distribution, Google Play and iOS later.

## Post-MVP investigations

Tracked for Phase 2 / post-MVP security and compliance spikes (`documentation/research/`):

* **STRIDE threat modelling**: Spoofing, Tampering, Repudiation, Information Disclosure, Denial of Service and Elevation of Privilege across Cognito JWT + `X-Family-Id` isolation, Aurora DSQL / IAM roles, EventBridge flows, the Angular SPA (CloudFront CSP, OAuth2 PKCE) and future AWS Bedrock / MCP tool surfaces (`ADR-0018`).
* **GDPR & privacy (incl. child protection)**: GDPR Article 8 parental consent and age verification for `Child` accounts, data minimisation for minors, right to erasure (DSAR anonymisation or crypto-shredding reconciled with soft delete and the immutable ledger, `ADR-0012`), export and portability, retention policies, EU region residency.
