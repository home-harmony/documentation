# FamilyLedger — Sprint 5 Execution Plan (Debt Planner completion, ADR-0025 rollout, FX rates)

- **Status**: ✅ **Closed 2026-12-14** — all code done, deployed from zero to `dev` (2026-12-12), gates, API smoke tests and browser checks 1–3 passed; merged to `main` through one PR per repository (§11). The final redeploy from `main` and browser checks 4–9 run on the human's other workstation (§12 checklist); findings from them go to Sprint 6. Sprint 6 starts from `main`.
- **Phase 0**: ✅ **Gate 1 met 2026-12-10.** All `S5-P0-*` decided by the human (`S5-P0-1` = B, 3 weeks, Tiers 0–2; `S5-P0-2` … `-12` = A); ADR-0014 revision and ADR-0016 / ADR-0023 amendments accepted; Sprint 5 rules approved (status flips per slice with its tests). Next: W0 (Sprint 4 close-out on `dev`), then B0.
- **Target Duration**: **3 weeks** (Weeks 12–14), decided in `S5-P0-1`; S6–S8 shifted in [`sprint-roadmap.md`](../sprint-roadmap.md).
- **Branch**: `feature/sprint-5` (across `documentation/`, `backend/`, `frontend-web/`), cut from `main` on 2026-12-10 after the Sprint 4 merges.
- **Roadmap scope** ([`sprint-roadmap.md`](../sprint-roadmap.md)): Debt Planner carry-over, Recurring Payments + loan-bound insurance, Monthly Budget & approval, Savings Goals, daily FX fetcher — **in 2 weeks**. That is ≈ 34 dev-days of work for ≈ 10 working days (§2), so the first decision is the cut (`S5-P0-1`).
- **Governing ADRs**:
  - [`ADR-0025`](../../decisions/0025-api-contract-and-typescript-dto-conventions.md) — REST API contract & TS DTO conventions (`Accepted` 2026-12-10; rollout steps 2–3 land here)
  - [`ADR-0014`](../../decisions/0014-credit-card-explicit-loan-link.md) — Credit card ↔ loan link (**revision needed**: derived balance, `S4-P0-2`/`-10`/`-18`)
  - [`ADR-0015`](../../decisions/0015-multi-currency-live-exchange-rates.md), [`ADR-0016`](../../decisions/0016-pluggable-exchange-rate-providers.md) — FX rates, BNM / ECB providers
  - [`ADR-0023`](../../decisions/0023-domain-crate-bounded-context-modules.md) — module table (**amendment needed** for every new context)
  - [`ADR-0010`](../../decisions/0010-insurance-linked-recurring-payment.md), [`ADR-0013`](../../decisions/0013-budget-owner-approval-flow.md) — only if their contexts stay in Sprint 5
  - [`ADR-0007`](../../decisions/0007-loan-kind-dictionary.md), [`ADR-0008`](../../decisions/0008-loan-payment-child-entity.md), [`ADR-0009`](../../decisions/0009-event-driven-loan-payment-ledger.md), [`ADR-0017`](../../decisions/0017-cdc-and-event-publishing-strategies.md)

---

## 1. Where we are (after Sprint 4)

| Area | State (2026-12-10) |
| :--- | :--- |
| **Sprint 4** | ✅ Implemented and merged to `main` in all three repos. Gate 2 and Gate 3 met. |
| **Sprint 4 close-out** | 🔄 Still open on `dev`: redeploy `familyledger-core-dev` (CSP `connect-src` fix), SPA build + S3 upload + CloudFront invalidation, browser checks 7–8 in [`smoke-tests.md` §3](../../deployment/smoke-tests.md). `sam validate --lint` of the CSP change not run yet. |
| **Backend** | 7 Lambdas (`family`, `accounts`, `ledger`, `debt_planner` services, `snapshot_worker`, `migrate_runner`, `cognito_pre_signup`) + 2 consumer bins (`ledger_events`, `debt_events`). 44 migrations / 26 async indexes. Domain modules: `shared_kernel`, `family`, `accounts`, `ledger`, `debt`. |
| **Frontend** | Features `family`, `accounts`, `ledger`, `debt-planner`. No `zod` dependency yet; no `httpResource` uses `parse`. |
| **Schema for Sprint 5** | All tables already exist from Sprint 1: `recurring_payments`, `recurring_payment_records`, `budget_monthly_budgets`, `budget_envelopes`, `planning_savings_goals`, `goal_contributions`, `exchange_rates`, `debt_repayment_plans` (unused so far). In-place edits remain allowed until the first production data (`IMP-0`). |

### Sprint 4 hand-offs (from [`sprint_4_plan.md` §9](../sprint-4/sprint_4_plan.md))

- **Must:** B5 credit-card linking with derived balance and linked payments (`S4-P0-2`, `-10`, `-18` already decided as A; rules `LN-22..27` reserved; migration `idx_loans_linked_account`).
- Stored plans with `portfolio_hash` / `is_stale` (`S4-P0-13` A; migrations `portfolio_hash`, `plan_currency`, `idx_repayment_plans_family`), plan history, `?preview=true`, planner chart.
- Manual balance adjustments (`LoanBalanceAdjusted`).
- Cross-currency loan payments (`S4-P0-4`).
- `LinkedObligationsReader` real implementation (insurance → `DebtServiceCost`, ADR-0010).
- True Disposable Surplus as default `extra_budget` (needs budgets, ADR-0013).
- Frontend: i18n plural forms, record-payment date window past UTC midnight, arrow-key `role="radio"` groups in `accounts`/`ledger`/`family` dialogs, optional per-loan monthly balances.

---

## 2. Capacity and scope

Estimates are for one developer with agent support, in dev-days (d), at the Sprint 4 rate (Sprint 4: ≈ 25 d for one context end-to-end).

| Tier | Work | Backend | Frontend | Σ |
| :--- | :--- | ---: | ---: | ---: |
| **0** | Phase 0 decisions + ADR revisions + Draft specs | — | — | 1.0 |
| **0** | W0: Sprint 4 close-out on `dev` | — | — | 0.5 |
| **1** | R: ADR-0025 rollout + prefactoring (§4) | 2.0 | 1.5 | 3.5 |
| **1** | Credit-card linking + derived balance + linked payments (B1 / U1) | 2.5 | 0.75 | 3.25 |
| **1** | FX fetcher: providers, `exchange_rate_fetcher` Lambda, daily schedule (B3) | 2.0 | — | 2.0 |
| **2** | Stored plans + `is_stale` + planner chart (B2 / U2) | 1.0 | 1.0 | 2.0 |
| **2** | Cross-currency loan payments (B4 / U3) | 1.5 | 0.5 | 2.0 |
| **3** | Recurring Payments context + insurance link + `LinkedObligationsReader` | 4.0 | 2.5 | 6.5 |
| **4** | Monthly Budget + Owner approval (ADR-0013) | 4.0 | 2.5 | 6.5 |
| **4** | Savings Goals + contributions | 3.0 | 2.0 | 5.0 |
| Stretch | Manual balance adjustments; plan history / `?preview=true`; per-loan month balances | 1.25 | 0.5 | 1.75 |

- Tier 0 + 1 ≈ **10.25 d** · + Tier 2 ≈ **14.25 d** · + Tier 3 ≈ **20.75 d** · + Tier 4 ≈ **32.25 d** (+ stretch ≈ 34 d).

**Decided (`S5-P0-1` ✅ B, 2026-12-10):** 3 weeks, Tiers 0–2. This finishes the Debt Planner (linking, stored plans, chart, cross-currency payments), lands ADR-0025 before any new context is built on the old names, and fills `exchange_rates` so multi-currency plans stop returning `422 EXCHANGE_RATE_UNAVAILABLE`. Recurring Payments, Budget and Savings Goals become the next sprint, built on the new conventions from their first line.

---

## 3. Workstream 0 — Sprint 4 close-out (≈ 0.5 d, workstation/AWS)

| Step | Work | Status |
| :--- | :--- | :--- |
| W0.1 | `sam validate --lint` on `template.yaml` (CSP `!Sub`), redeploy `familyledger-core-dev` | ⬜ |
| W0.2 | SPA build + S3 upload + CloudFront invalidation ([Deployment Hub](../../deployment/README.md) step 8) | ⬜ |
| W0.3 | Browser checks 7 (Debt Planner) and 8 (CSP) in [`smoke-tests.md` §3](../../deployment/smoke-tests.md) | ⬜ |

W0 runs before B0 re-creates the dev schema, so Sprint 4 is confirmed on `dev` against its own build.

---

## 4. Workstream R — refactoring before new features

Found by checking the code on `main` (2026-12-10) against ADR-0025 and the Sprint 4 follow-ups.

| # | Finding | Evidence | Proposed work |
| :--- | :--- | :--- | :--- |
| R1 | **D3 date names.** `paid_at` / `opened_at` are `NaiveDate` (`YYYY-MM-DD`) but use the timestamp suffix. | `debt_planner_service/src/dto.rs:83,114,153,189`; `domain::debt::{loan, loan_payment}`; `domain::ledger::RecordLoanPaymentTxParams.paid_at`; `events/mod.rs` + goldens; migrations `000009`, `000010`, `000027`. ≈ 280 hits / 33 files in `backend`, 30 / 13 in `frontend-web`, 98 / 15 in `documentation`. | Rename to `paid_date` / `opened_date`. Layers: `S5-P0-2`. |
| R2 | **Same problem in tables not used yet.** | `recurring_payment_records.paid_at DATE` (`000013`, `000031` index), `goal_contributions.contributed_at DATE` (`000017`). | Rename in place now (`paid_date`, `contributed_date`), before any code reads them. |
| R3 | **D6 units in names.** | `budget_envelopes.alert_threshold SMALLINT -- percentage` (`000015`). | Rename to `alert_threshold_percent` in place. |
| R4 | **D6 boolean prefix on a Sprint 4 field.** | `negative_amortization: bool` in the plan response (shipped before ADR-0025; rollout step 4 lists only `included_in_budget` as a kept name). | `S5-P0-3`. |
| R5 | **Rule 7 `deny_unknown_fields`** only on `debt_planner_service` request DTOs. | `grep deny_unknown_fields` → 1 crate. | Add to request DTOs of `family_service`, `accounts_service`, `ledger_service`, after checking that the SPA sends no extra fields; one `400` test per service. |
| R6 | **D2 Zod pilot** not started. | `frontend-web/package.json` has no `zod`; no `parse:` in `httpResource` calls. | Pilot on `debt-planner` (`S5-P0-12`): schemas next to `models/debt-dto.ts`, `parse` on every debt `httpResource`, record bundle and parse-time numbers. |
| R7 | **`exchange_rates` cannot hold official daily rates.** Unique key is `(base, quote, fetched_at)`; no rate date, no provider. BNM publishes one rate per official date (none on weekends/holidays). | `000018_create_exchange_rates.sql` | Schema change in place (`S5-P0-7`). |
| R8 | **ADR-0023 has no rows** for `fx`, `recurring`, `budget`, `planning`. `module_boundaries.rs` would reject them. | ADR-0023 table (5 modules). | ADR-0023 amendment (`Proposed`) with rows for the contexts this sprint builds (`S5-P0-9`). |
| R9 | **`DomainError` / `DomainEvent` growth.** 76 error variants, 20 event variants, 705-line `api/src/errors.rs`. `S4-P0-17` said "revisit after Sprint 4". | `domain/src/errors.rs`, `events/mod.rs` | `S5-P0-10`. |
| R10 | **Frontend follow-ups.** One tab stop per option in `role="radio"` groups of 4 dialogs; no plural support in i18n. | `accounts/account-form-dialog`, `ledger/transaction-form-dialog`, `family/{invite-member,edit-member-role}-dialog` | Extract the U4 arrow-key behaviour from the debt dialogs into one shared directive and use it everywhere; add `Intl.PluralRules`-based plurals to the i18n layer. ≈ 0.5 d, part of U0. |
| R11 | **Docs list deviations that R1/R5 remove.** | `api-design.md` §1 item 7 | Remove the deviation list after R1 + R5 land. |

R1–R5, R7 and R8 are backend B0; R6 and R10 are frontend U0. Deploy note: R1 changes event payloads (`LoanPaymentRecorded` etc.). Detail-types are unversioned, so B0 re-creates the dev schema and drains the debt/ledger SQS queues and DLQs before deploying; there is no production data yet.

---

## 5. Phase 0 — Decisions (human gate, ≈ 1 d)

| ID | Topic & gap | Options | Recommendation |
| :--- | :--- | :--- | :--- |
| **`S5-P0-1`** | **Capacity.** Roadmap scope ≈ 32 d (34 with stretch) vs 10 d (§2). | **A.** 2 weeks, Tiers 0–1 (≈ 10.25 d). **B.** 3 weeks, Tiers 0–2 (≈ 14.25 d). **C.** 4 weeks, Tiers 0–3 (≈ 20.75 d, ≈ 0.75 d over). In every option the rest moves to Sprint 6 and S6–S7 shift. | ✅ **Decided 2026-12-10: B.** Closes the Debt Planner and ADR-0025 first. Recurring + insurance, Budget and Goals form Sprint 6 (≈ 18 d → 4 weeks); scheduled automation and notifications move to Sprint 7; testing, audit and beta to Sprint 8. |
| **`S5-P0-2`** | **How deep the D3 rename goes.** ADR-0025 names the wire; the same names exist in domain structs, events, DB columns, indexes and specs. | **A.** All layers: wire, domain, events + goldens, DB columns (in place), spec rules (human approves the revised rules). **B.** Wire only, `#[serde(rename)]` at the DTO; internal names stay. | ✅ **Decided 2026-12-10: A.** One name everywhere avoids a mapping that every future reader has to know. In-place edits are still allowed (`IMP-0`); events are internal and unversioned, and queues are drained in B0. |
| **`S5-P0-3`** | **`negative_amortization`** predates rule 8. | **A.** Rename to `has_negative_amortization` together with R1 (same endpoint, one client, one deploy). **B.** Keep and list it next to `included_in_budget` in ADR-0025 rollout step 4. | ✅ **Decided 2026-12-10: A.** It shipped 10 days ago; the cost is a few lines. |
| **`S5-P0-4`** | **ADR-0014 revision — open points not covered by `S4-P0-2/-10/-18`.** (1) Is `current_balance` an input for a linked loan? (2) Can a linked card loan be registered at `0` debt? (3) Do link and unlink use `PUT /loans/{id}` or sub-resources? | **A.** `balance_source = "linked_account"`: `current_balance` not accepted on create/update (`422 LINKED_LOAN_BALANCE_DERIVED`), zero allowed, `POST /loans/{id}/link {account_id}` and `POST /loans/{id}/unlink` (ADR-0025 D7). **B.** Link via `PUT` with `linked_account_id`; `current_balance` ignored when linked. | ✅ **Decided 2026-12-10: A.** Sub-resources keep the lock rules out of the general update path; rejecting the field avoids a silently ignored input. Written as an ADR-0014 revision (`Proposed`) and rules `LN-22..27`. |
| **`S5-P0-5`** | **Stored plans.** What is stored and when. | **A.** `POST /loans/repayment-plan/generate` stores the result (one latest plan per strategy per family, `portfolio_hash` over non-derived inputs, `plan_currency`); `GET /loans/repayment-plan?strategy=` returns it with `is_stale`. History and `?preview=true` stay stretch. **B.** Keep compute-only; add `is_stale` in the UI only. | ✅ **Decided 2026-12-10: A.** Matches `S4-P0-13` A; the table already exists. |
| **`S5-P0-6`** | **Planner chart library.** Debt chunks are 6–10 kB gzip against a ≤ 30 kB budget (`UI-3`); CSP forbids inline styles from libraries that inject `<style>`. | **A.** Hand-written SVG component (balance-over-time lines per strategy + baseline), no dependency. **B.** Chart.js (canvas, ≈ 65 kB gzip). **C.** ECharts / ngx-charts (larger). | ✅ **Decided 2026-12-10: A.** Two or three series of monthly points need no library, and it stays within the budget and CSP. |
| **`S5-P0-7`** | **FX rates storage and lookup (ADR-0015/0016).** | **A.** In-place schema: add `rate_date DATE`, `provider VARCHAR(20)` (`bnm`, `ecb`), unique `(provider, base_currency, quote_currency, rate_date)`; fetcher runs daily (EventBridge Scheduler, moved from Sprint 6 since it is one rule) and is idempotent on that key; reads take the latest `rate_date <= wanted date`. BNM is primary for MDL pairs, ECB (Frankfurter) for EUR crosses; cross rates computed via MDL. **B.** Keep `fetched_at` as the key and take the latest row. | ✅ **Decided 2026-12-10: A.** Official rates are per date; B stores duplicates on every retry and cannot answer "rate on 3 March". |
| **`S5-P0-8`** | **Cross-currency loan payments (`S4-P0-4`).** | **A.** Dual amount like transfers (ADR-0015): the payer enters `amount` (loan currency) and `source_amount` (payer currency); the fetched rate only pre-fills the second field; the `loan_payment` ledger row carries both. **B.** Server converts with the stored rate; the payer enters one amount. | ✅ **Decided 2026-12-10: A.** The bank's real rate differs from BNM's; the ledger must match the bank statement, as it does for transfers. |
| **`S5-P0-9`** | **Module placement (ADR-0023 amendment).** | **A.** New `fx` module (`shared_kernel` only) owning `ExchangeRate`, `ExchangeRateProvider`; `ledger::ExchangeRateReader` stays where it is. Rows for `recurring` / `budget` / `planning` are added in the sprint that builds them. **B.** Add all four rows now. | ✅ **Decided 2026-12-10: A.** Rows are cheap, but a row without code invites guesses about edges that are not decided. |
| **`S5-P0-10`** | **Split `DomainError` / `DomainEvent` per context** (ADR-0023 phases 6–7, deferred by `S4-P0-17`). | **A.** Keep root enums for Sprint 5; re-check when Recurring + Budget start. **B.** Split now (≈ +2 d), before new contexts add variants. | ✅ **Decided 2026-12-10: A** under `S5-P0-1` B (only `fx` and debt variants are added). If C is chosen, **B** becomes worth it. |
| **`S5-P0-11`** | **Manual balance adjustments** (`LoanBalanceAdjusted`). Unlinked loans with capitalized interest drift from the bank's figure. | **A.** Stretch: `POST /loans/{id}/balance-adjustments {new_balance, reason}`, no ledger row. **B.** Must-have. | ✅ **Decided 2026-12-10: A.** Stretch, first in line if time remains. |
| **`S5-P0-12`** | **Zod pilot details (ADR-0025 D2).** | **A.** `zod/mini`; a parse failure becomes the feature's error state with code `INVALID_RESPONSE` and a console error; success criterion: debt chunks stay ≤ 30 kB gzip and parse time per response < 1 ms on the planner. **B.** Full `zod` (simpler API, larger). | ✅ **Decided 2026-12-10: A**, falling back to B if `zod/mini` makes the schemas hard to read. Numbers recorded in the U0 notes either way. |

### Phase 0 deliverables (Gate 1)

- [x] `S5-P0-1` decided by the human 2026-12-10 (B).
- [x] `S5-P0-2` … `S5-P0-12` decided by the human 2026-12-10 (all A, the recommended options).
*Drafted 2026-12-10; **all accepted / approved by the human 2026-12-10**:*

- [x] [ADR-0014 revision 2026-12-10](../../decisions/0014-credit-card-explicit-loan-link.md#revision-2026-12-10--derived-balance-and-linked-payments-sprint-5) accepted: derived balance, link rules, `POST /loans/{id}/link` / `unlink`, linked payments, unlink freeze, schema deltas.
- [x] [ADR-0023 amendment 2026-12-10](../../decisions/0023-domain-crate-bounded-context-modules.md#amendment-2026-12-10--fx-module-for-exchange-rates) accepted: `fx` row. **Reading to confirm:** the HTTP `ExchangeRateProvider` trait stays in `infrastructure` as ADR-0016 requires; `fx` owns the entity, the lookup rule and the storage port (`S5-P0-9` said "owning … `ExchangeRateProvider`").
- [x] [ADR-0016 amendment 2026-12-10](../../decisions/0016-pluggable-exchange-rate-providers.md#amendment-2026-12-10--rate-date-storage-key-and-lookup) accepted: `rate_date` + `provider` key, both providers run, lookup rule, daily schedule, `GET /exchange-rates`.
- [x] `Draft` rules approved *(content approved 2026-12-10; each rule's `Status` flips to `Approved` in the slice commit that adds its tests, so `spec_traceability` stays green)*: [`LN-22..27`, `LN-52..57`](../../../backend/specs/domain/loan-repayment.md) (linking, stored plans, cross-currency payments), [`LD-33`](../../../backend/specs/domain/ledger-immutability.md) (ledger row for linked and cross-currency payments), [`FX-01..07`](../../../backend/specs/domain/exchange-rates.md) (new `FX` prefix registered in `specs/README.md`).
- [x] Open Question in `loan-repayment.md` answered by the human 2026-12-10: `POST /loans` accepts `linked_account_id` (register and link in one step) — new `Draft` rule `LN-57`, ADR-0014 revision change 9, `LN-09` revision item 6.
- [x] Proposed Revisions approved *(applied in place in B0, `LD-31` sentence in B4, together with the code)*: `loan-repayment.md` items 1–7 (renames, `LN-15`, `LN-44`, `LN-45`, `LN-09`, vocabulary) and `ledger-immutability.md` (`LD-28` rename, `LD-31` note).
- [x] Doc sync (`api-design.md`, `database-schema.md`, `ubiquitous-language.md`, `bounded-contexts.md`) — done in B0 with the renames and schema changes, as in Sprint 4 (also `event-storming.md`, `smoke-tests.md`, `aws-deployment-and-teardown.md` §4.4B).

**Gate 1 met 2026-12-10** (decisions locked, ADR changes accepted, rules approved). Phase 1 starts after W0 (Gate 0: Sprint 4 confirmed on `dev`).

---

## 6. Phase 1 — Backend (under `S5-P0-1` B)

| Slice | Work | Rules | Est. |
| :--- | :--- | :--- | ---: |
| **B0** | Prefactoring: R1–R5, R7, R8 (renames in all layers, in-place migrations, `deny_unknown_fields`, `fx` module skeleton + `module_boundaries.rs` row, new errors/events + goldens, migrations for linking and stored plans); dev schema re-created, queues drained. | revised `LN`/`LD` | 2.0 |
| **B1** | Credit-card linking: link/unlink, `FOR UPDATE` race guard, kind lock, `LinkedAccountBalanceReader` (derived balance), linked-payment rules (ledger row into the card), unlink freeze. | `LN-22..27`, `LN-57`, `LD-33` (c) | 2.5 |
| **B2** | Stored plans: `RepaymentPlanRepository`, `portfolio_hash`, `GET … ?strategy=` with `is_stale`. | `LN-52..54` | 1.0 |
| **B3** | FX: `ExchangeRateProvider` (BNM CSV, ECB Frankfurter JSON), `fx` lookup rule, `GET /exchange-rates`, `exchange_rate_fetcher` Lambda, daily schedule, idempotent upsert, DLQ alarm; `ExchangeRateReader` reads by date. | `FX-01..07` | 2.0 |
| **B4** | Cross-currency loan payments: `source_amount`, dual-amount `loan_payment` row, `LoanPaymentRecorded` field addition (golden updated). | `LN-55..56`, `LD-33` | 1.5 |
| **B5** | Wiring & gates: SAM (`services-template.yaml` new Lambda + schedule), runbook, smoke tests, coverage, deploy to `dev`. | — | 1.0 |
| *Stretch* | Manual balance adjustments; plan history / `?preview=true`. | — | 1.25 |

**Gate 2:** `cargo fmt --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (incl. `spec_traceability`, `module_boundaries`, `event_wire_format`), PG16 suite, `sam validate --lint` (3 templates), ARM64 builds, dev deploy + smoke tests, code review.

---

## 7. Phase 2 — Frontend

| Slice | Work | Est. |
| :--- | :--- | ---: |
| **U0** | R1/R4 renames in `debt-planner`; Zod pilot (R6); shared radio-group directive + plurals (R10); record-payment date window recomputed on submit. | 1.5 |
| **U1** | Link picker on the loan form (credit-card loans only), derived-balance display, linked-payment dialog variant. | 0.75 |
| **U2** | Stored plan + "plan is out of date" banner; SVG balance chart (`S5-P0-6`). | 1.0 |
| **U3** | Cross-currency record-payment dialog (second amount, pre-filled from the fetched rate). | 0.5 |
| **U4** | Gates: a11y, EN/RU parity, error-code coverage, chunk budgets, review. | 0.5 |

Every new screen or dialog gets an interactive mock first (as M1–M7 in Sprint 4). **Gate 3:** mocks approved, `pnpm lint`, `pnpm test`, `pnpm build` green, review done.

---

## 8. Risks

| Risk | Mitigation |
| :--- | :--- |
| R1 rename touches ≈ 400 lines in 3 repos and the event wire format. | One coordinated change in B0/U0, goldens updated in the same commit, queues drained, dev schema re-created; no production data exists. |
| BNM / Frankfurter outage or format change. | Provider behind a trait with recorded-fixture tests; lookup falls back to the latest earlier `rate_date`; DLQ + alarm; `422 EXCHANGE_RATE_UNAVAILABLE` still covers a pair that never had a rate. |
| `zod/mini` exceeds the chunk budget. | Measured in U0 before conversion of more than one endpoint; ADR-0025 lets the rollout stop after the pilot. |
| Derived balance read adds latency to `GET /loans`. | Reuses the single-transaction balance read (`R10` of Sprint 3); one batched read per portfolio, not one per loan. |
| Scope pressure from the moved contexts (Recurring, Budget, Goals). | Fixed by `S5-P0-1` = B; the roadmap was updated with the decision (2026-12-10). |

---

## 9. Hand-offs to Sprint 6 (under `S5-P0-1` B)

- Recurring Payments context + loan-bound insurance (`linked_loan_id`, ADR-0010) + `LinkedObligationsReader` → `DebtServiceCost`.
- Monthly Budget + Owner approval (ADR-0013); True Disposable Surplus as default `extra_budget`.
- Savings Goals + contributions.
- Decide then: per-context `DomainError` / `DomainEvent` split (`S5-P0-10`), ledger kind for recurring records and goal contributions (`expense` / `transfer` vs new kinds), and whether the `ledger_events` consumer is generalised for them.

---

## 10. Execution tracker

| Phase / Slice | Status | Notes |
| :--- | :--- | :--- |
| Branches | ✅ Done | `feature/sprint-5` cut from `main` in all three repos (2026-12-10). |
| W0 — Sprint 4 close-out | ⏭️ Skipped (human, 2026-12-11): confirmed through the Sprint 5 deploy from zero, which shipped the CSP fix and the current SPA | §3. Proposed (2026-12-11): skip it and confirm Sprint 4 through the Sprint 5 deploy from zero ([`sprint-5-fresh-deploy.md`](../../deployment/sprint-5-fresh-deploy.md) §0.2), which ships the CSP fix and the current SPA. |
| Phase 0 — Decisions | ✅ Done — Gate 1 met (2026-12-10) | §5. `S5-P0-1` = B, `S5-P0-2` … `-12` = A; roadmap shifted the same day. ADR-0014 revision, ADR-0016 and ADR-0023 amendments **accepted** by the human; rules `LN-22..27`, `LN-52..57`, `LD-33`, `FX-01..07` and the Proposed Revisions **approved** (rules stay `Status: Draft` until their slice adds tests; revisions applied in B0/B4). Open Question answered (`LN-57`). `spec_traceability` green. |
| B0 — Prefactoring | ✅ Done; deployed from zero to `dev` 2026-12-12 (§12) | R1–R5, R7, R8, R11 and U0's rename share. Renames in all layers (backend, SPA `debt-planner`, specs, docs); `deny_unknown_fields` on 11 request DTOs + one `400` test per service; in-place migrations (`exchange_rates` `provider`/`rate_date`, `debt_loan_payments` `source_amount_*`/`destination_account_id`, `debt_repayment_plans` `plan_currency`/`portfolio_hash`, `contributed_date`, `alert_threshold_percent`, `estimated_payoff_date`) + 2 async indexes → **46** migrations / **28** indexes; `domain::fx` skeleton + boundary row. New errors/events and their goldens moved to the slices that first use them (B1/B2/B4), to avoid dead variants. Gates: fmt, clippy, `cargo test --workspace` (548 passed) and `pnpm lint/test/build` green; the 63 PG16 tests (`cargo test --workspace -- --ignored`) green, run by the human on 2026-12-10. Still to do on `dev`: drain queues, re-create schema, deploy backend + SPA together (`aws-deployment-and-teardown.md` §4.4B). |
| B1 — Credit-card linking | ✅ Done; deployed 2026-12-12, smoke tests §2D passed | `LN-22..27`, `LN-57` `Approved` (domain `ln_credit_card_linking.rs`, HTTP `linking_api.rs`, PG16 `ln_23_*` race test); `LN-09` revision applied (covers `PUT` only); `LD-33` (c)/(e) implemented (linked payment's ledger row moves money from the payer into the card), rule stays `Draft` until B4 adds (b)/(d). `POST /loans/{id}/link` and `/unlink` (route policies 13 → 15), `POST /loans` with `linked_account_id`, card locked `FOR UPDATE` on link, `LinkedAccountBalanceReader` (derived balance on reads and plans), `destination_account_id` persisted and in `LoanPaymentResponse`, 9 new error codes. Gates: fmt, clippy, `cargo test --workspace` (562 passed) and `-- --ignored` (64 PG16 tests) green. Doc sync: `api-design.md`, `ubiquitous-language.md`. |
| B2 — Stored plans | ✅ Done; deployed 2026-12-12, smoke tests §2D passed | `LN-52..54` `Approved` (domain `ln_stored_plans.rs`, HTTP `stored_plans_api.rs`, PG16 `ln_54_*` round trip); `LN-44` revision applied (one row per call). `RepaymentPlan` + `PortfolioHash` (`debt::repayment_plan`), `RepaymentPlanRepository` on `DsqlLoanRepository` (whole `PlanResult` in `projection` JSONB), `POST …/generate` stores and returns `plan_id`/`generated_at`/`is_stale`, `GET /loans/repayment-plan?strategy=` (route policies 15 → 16), `404 PLAN_NOT_FOUND`. Fix found on the way: a linked loan with no card debt made plan generation fail `422`; it is now left out of the simulation. Gates: fmt, clippy, `cargo test --workspace` (567 passed) and `-- --ignored` (65 PG16 tests) green. |
| B3 — FX rates | ✅ Done; deployed 2026-12-12, first fetch 40 BNM + 29 ECB rates, second fetch 0 (insert-only), smoke tests §2D passed | `FX-01..07` `Approved` (domain `fx_exchange_rates.rs`; recorded-fixture parsers `fx_providers.rs`; PG16 `exchange_rate_repository_pg.rs`; fetcher `fetcher.rs`; HTTP `exchange_rates_api.rs`); `LN-45` revision applied (today's UTC lookup, `exchange_rates` with `rate_date` in the plan response and stored plan). `domain::fx` (`ExchangeRate`, `lookup_rate`, `ExchangeRateRepository`); `ledger::ExchangeRateReader::find_rate(.., on_date) -> DatedRate`; `infrastructure::exchange_rates` (`BnmProvider`, `FrankfurterProvider`, `reqwest` + rustls, JSON numbers parsed to `Decimal` from text); `DsqlExchangeRateRepository` replaces `DsqlExchangeRateReader`; new Lambda `exchange_rate_fetcher` (daily `ScheduleV2` 16:30 UTC, async retries → DLQ, `FailedRateFetches` EMF + 3 alarms); `GET /exchange-rates` in `ledger_service` (`ViewFamilyWorkspace`). Deploy note: `familyledger_app` now needs `INSERT` on `exchange_rates` (runbook §4.4B, §4.9). Gates: fmt, clippy, `cargo test --workspace` (575 passed) and `-- --ignored` (67 PG16 tests) green; `sam validate --lint` not run locally (no SAM CLI). |
| B4 — Cross-currency loan payments | ✅ Done; deployed 2026-12-12, smoke tests §2D passed | `LN-55..56`, `LD-33` `Approved` (domain `ln_loan_repayment.rs` `ln_55_*`, `ld_ledger_immutability.rs` `ld_33_*` + `ld_31_*` cross-currency reversal; HTTP `loan_payments_api.rs` `ln_56_*`; PG16 `loan_repository_pg.rs` `ln_56_*` round trip); `LN-15` revision (case (c) → `LN-55`), vocabulary revision and `LD-31` follow-on applied. `LoanPayment.source_amount` (request, response, idempotency payload, `debt_loan_payments.source_amount_*`), `LoanPaymentRecorded.source_amount` (`#[serde(default)]`, golden updated; sweep republish carries it), `ledger_events` builds the dual-amount row via `ledger::loan_payment_row_amounts`; 2 new error codes. Finding for the human: the `LD-31` follow-on said "copies"; the code mirrors (as every `Reversal`), the wording now says so. Gates: fmt, clippy, `cargo test --workspace` (580 passed) and `-- --ignored` (68 PG16 tests) green. |
| B5 — Wiring & gates | ✅ Done 2026-12-12: 582 passed / 68 ignored, PG16 68 passed, coverage `debt/repayment/mod.rs` 96.41 % and `fx/mod.rs` 99.25 % (threshold ≥ 95 % confirmed by the human), `sam validate` clean (`W8001` only), 10 ARM64 binaries, D.8 wiring checks passed (scheduler role has `sqs:SendMessage` on the fetch DLQ) | SAM wiring of the new Lambda and schedule landed in B3. New [`sprint-5-gate-2-checklist.md`](../../deployment/sprint-5-gate-2-checklist.md) (W0 decision, gates with expected numbers, coverage, `sam validate`, 10 ARM64 binaries, queue drain + schema re-create, grants with `INSERT` on `exchange_rates`, `core` + `services` + SPA deploy, scheduler-DLQ and async-invoke wiring checks, first fetch, smoke tests, results); [`smoke-tests.md` §2D](../../deployment/smoke-tests.md) (FX rates, card linking + linked payment, stored plan `is_stale`, cross-currency payment + reversal; Bash and PowerShell); Deployment Hub rows for §4.4B and §4.9. Offline gates green on 2026-12-11 (580 / 68). **Human:** `cargo llvm-cov` (proposed new threshold `fx/mod.rs` ≥ 95 %, to confirm), `sam validate --lint`, ARM64 builds, dev deploy, smoke tests — no SAM CLI, `cargo-lambda`, `cargo-llvm-cov` or AWS access on the agent's machine. |
| U0 — Frontend prefactoring | ✅ Done (2026-12-11); committed and pushed | R1/R4 renames landed with B0 (`frontend-web` `fde6c46`). **R6 Zod pilot (`S5-P0-12` A, `zod/mini` 4.6.7):** every `debt-planner` response is a schema in `models/debt-dto.ts` (types are `WireType<typeof Schema>`), wired as `parse` on the 6 debt `httpResource` calls and on every write and "load more" response in `DebtApi`. A mismatch logs to the console and shows `errors.INVALID_RESPONSE` (EN/RU). Wire enums parse tolerantly (`extensibleEnum`), and unknown values render as `common.unknownValue`; a loan in an unknown status is not offered for editing, because `PUT` needs a known status. **Numbers:** see the next paragraph. **R10:** shared `appRadioGroup` directive (one tab stop, arrow keys) on all 6 radio groups (4 dialogs that lacked it + the 2 debt ones, whose own handlers are removed); `Intl.PluralRules` plurals in `I18nService.t` (`one=…\|few=…\|many=…\|other=…`), used for `planner.months`, `loanKinds.usedBy` and EN `pagination.showingCount`. **Date window:** the record-payment `LN-50` window now uses a "now" signal refreshed on Continue (a dialog opened before midnight UTC accepts the new tomorrow). Gates: `pnpm lint`, `pnpm test` (233 passed, 50 files; new specs for the parser, the debt schemas, the directive, plurals, the date window, and page-level `INVALID_RESPONSE` and unknown-value fallbacks), `pnpm build` green. No new screens, so no mock was needed. |
| U1 — Card linking UI | ✅ Done (2026-12-11); committed and pushed (`frontend-web` `c8bda6a`) | **Mocks M8–M11 approved 2026-12-11** (design canvas "Sprint 5 · U1 card linking"): M8 loan page, M9 loan dialog, M10 link / unlink dialogs, M11 linked record-payment. **Loan dialog:** for the system `credit_card` kind, an optional card picker lists active credit cards in the loan currency that no other live loan uses (`linkableCards`, client-side; the server re-checks). With a card chosen, `POST /loans` sends `linked_account_id` and no `current_balance`, the balance shows "Taken from the card" and the button reads "Register and link". On edit a linked loan's kind is locked. **Loan page:** "Linked to …" tag, Link card / Unlink card (managers, active `credit_card` loan), "Card debt" label, suggested payment without an interest split, history "Paid from → into". After unlink, a notice, and the latest payment made while linked shows "Not reversible after unlink" instead of Reverse (`LN-27`). New `LinkCardDialog` (a refused card leaves the list on `409 ACCOUNT_ALREADY_LINKED`) and `UnlinkCardDialog` (kept balance, count of linked payments when the history is fully loaded). **Record payment (linked):** amount only, principal = amount, interest 0.00, "Paid into" the card, the card never offered as payer, an amount above the card debt gives a notice (no overpayment check), confirm shows "Card debt after (expected)" floored at 0.00. Portfolio shows a card tag on linked loans. 9 new error codes (97 in all) with EN/RU messages. **Doc fix:** `api-design.md` *Linked payments* no longer claims `LOAN_OVERPAYMENT` (matches `LN-26` (b) and the code). Gates: `pnpm lint`, `pnpm test` (247 passed, 51 files), `pnpm build` green; `loan-detail` chunk 12.4 kB gzip. |
| U2 — Saved plan + debt chart | ✅ Done (2026-12-11); committed and pushed (`frontend-web` `ad78895`) | **Mock M12 approved 2026-12-11** (same design canvas). The planner opens on the newest saved plan of each strategy (`GET /loans/repayment-plan?strategy=`, two `httpResource`s; `404 PLAN_NOT_FOUND` = no plan yet) and fills the budget from it; Calculate generates and saves both and shows them in place. "This plan is out of date" banner with a Recalculate button (saved budget) when either plan has `is_stale`, or when the two were saved with different budgets. "Calculated … UTC" line with the exchange rates used. **Chart (`S5-P0-6` A):** new `DebtChart` component, hand-written SVG, total debt per month for both strategies (Snowball dashed, both named at their end) and a marker where paying as today ends (the API has no monthly baseline series); crosshair readout on hover and on the keyboard (arrows, Page, Home/End, Escape) with an `aria-live` text; geometry in a pure `debt-chart-geometry.ts`. Colours `--chart-1` / `--chart-5`: the only token pair that passes the dataviz validator's CVD checks (secondary encoding required). DTO: `StoredRepaymentPlanResponse`, `exchange_rates`; `PLAN_NOT_FOUND` added (98 codes). Gates: `pnpm lint`, `pnpm test` (255 passed, 52 files), `pnpm build` green; `repayment-planner` chunk 10.6 kB gzip. |
| U3 — Payment from another currency | ✅ Done (2026-12-11); committed and pushed (`frontend-web` `43f41ff`) | **Mock M13 approved 2026-12-11** (same design canvas). The record-payment dialog offers every account the caller may record from, those in the loan currency first (`optgroup`s); a payer in another currency adds "Taken from <account>, <currency>" (`source_amount`, `LN-55`). It is pre-filled at the official rate for the payment date (`GET /exchange-rates`, one `httpResource` keyed by payer currency, loan currency and date): `amount × rate`, half-even to 2 dp on `bigint` (`convertAtRate`); it follows date and amount until the user types their own, and stays empty with a hint when the rate is missing (`422 EXCHANGE_RATE_UNAVAILABLE`). Confirm shows both amounts and the rate (official, the bank's with the official one beside it, or implied by the two amounts), and that a reversal returns the converted amount; the reverse dialog and the loan history ("Paid from" second line) show `source_amount` (`LN-56`, `LD-31`). Linked-card loans work the same way. DTO: `source_amount` on payments and the request, `ExchangeRateResponse`; codes `CROSS_CURRENCY_SOURCE_AMOUNT_REQUIRED`, `SAME_CURRENCY_SOURCE_AMOUNT_FORBIDDEN`, `INVALID_EXCHANGE_RATE` (101 codes). The record-payment dialog now loads with `@defer` in its own chunk (25.2 kB raw / 6.4 kB gzip), which keeps `loan-detail` under its 60 kB budget (41.7 kB raw / 9.4 kB gzip; it would have been 66.7 kB). Gates: `pnpm lint`, `pnpm test` (261 passed, 52 files), `pnpm build` green, no budget warning. |
| U4 — Frontend gates and review | ✅ Done (2026-12-11); committed and pushed (`frontend-web` `d92adc6`) | No new screen, so no mock. **EN/RU parity:** enforced by the type of `RU_MESSAGES` and `i18n.spec`. **Error codes:** every code in backend `api`/`domain` `errors.rs` is in `API_ERROR_CODES` (101), and each frontend code is produced by the backend (handlers, `auth.rs`). **Chunk budgets** (raw / gzip): `loan-detail` 42.3 / 9.6 kB, `repayment-planner` 38.8 / 10.7 kB, `loans-portfolio` 26.9 / 7.0 kB, `record-payment-dialog` 25.3 / 6.4 kB, all ≤ 60 kB; initial 493.5 kB (warning at 500 kB; `main` 463.9 kB before the sprint, mostly the U0 `zod/mini` pilot). **A11y:** chart title moved to `h2` (no skipped heading level). **Review** (`code-review` skill, two isolated axes over `main...feature/sprint-5`), fixed: (1) Reverse was offered on a payment into a former card after re-linking to another card; the server refuses (`LN-27` compares with the current card), so the lock and the unlink dialog's count now compare with `linked_account_id`; (2) reverse dialog for a linked card at `0.00` debt now says "up to …" (the card may hold a credit, `LN-25`); (3) Calculate waits for both saves (`Promise.allSettled`) before re-reading the saved plans; plus functions over 40 lines split (`buildDebtChart`, record-payment effects, `calculate`), chart end label translated (`planner.chartEndLabel`), two unguarded DOM casts, dead comments/alias, `cursorPageSchema` moved to `shared/utils`, new `link-card-dialog.spec` and `debt-chart.spec`. Gates: `pnpm lint`, `pnpm test` (273 passed, 54 files), `pnpm build` green. **Open, not in U4:** no form field in the app set `aria-invalid` or linked its error (`aria-describedby`); done afterwards as U4a (below); the shared account lookup (`GET /accounts`, also used by `ledger`) had no Zod schema; done afterwards as U4b (below). |
| U4a — Field errors for screen readers (U4 follow-up) | ✅ Done (2026-12-11); committed and pushed (`frontend-web` `d757f27`) | No new screen, so no mock. New `FieldError` directive (`shared/directives/field-error`): it applies itself to every `[formField]` control, and other controls opt in with `appFieldError`. While a `.fl-field-error` for the control is shown, the control gets `aria-invalid="true"` and the message's id is appended to its `aria-describedby`, after any hint; both are removed when the message goes (WCAG 3.3.1, 4.1.2). Messages are found in the control's single-control `.fl-field` block, or by `data-error-for` naming one or more control ids. Messages about two fields mark both: the payment split mismatch marks principal and interest, and "same account" marks both transaction selects; "accounts required" marks only the empty select. Applied to all 11 forms with field errors; all 35 messages are linked (template audit). Rule added to `frontend-angular.md` §5. **Review** (`code-review` skill, two isolated axes), fixed: two messages for one control (the principal's own error and the split mismatch) got the same generated id, so Interest could read the principal's error; generated ids are now unique and repeats dropped. Also: DOM reads and writes split into `earlyRead`/`write` render phases like `RadioGroup`; `data-error-for` matched without building a selector from the id; `missingAccountIds` is a list; the rule names the import duty and the classes' accessibility role. Tests: directive spec (5), plus the payment dialog (source amount, split) and the join page (opt-in control). Gates: `pnpm lint`, `pnpm test` (279 passed, 55 files), `pnpm build` green; initial 493.5 kB. Noted, not changed: `payment-source-amount` always names `payment-fx-hint`, which exists only while a rate hint shows (harmless: a missing id is ignored). |
| U4b — Account lookup schema (U4 follow-up, first ADR-0025 rollout step) | ✅ Done (2026-12-11); committed and pushed (`frontend-web` `3405c57`) | Allowed by the pilot decision above (ADR-0025 step 3). `shared/models/account-lookup.ts` is now a `zod/mini` schema over the lookup fields of `GET /accounts` (`AccountResponse`, other keys stripped); `kind` parses tolerantly (`extensibleEnum(ACCOUNT_KINDS)`, `ACCOUNT_KINDS` added to `shared/models/financial.ts`). `parse: parseListAccountLookupResponse` wired into the three `httpResource` reads: loan detail, loans portfolio, transactions feed. All three treat the lookup as optional, so a response that breaks the contract hides account names and payment actions as a refused lookup does, and logs `[INVALID_RESPONSE]` to the console. An unknown kind only meets equality checks: it is never offered as a card to link (`=== 'credit_card'`) or as a cash destination, and like any non-cash account it may be a cash-withdrawal source, as the backend allows. Review (two axes): schema matches `AccountResponse` (options always `null`, kinds snake_case); fixed the shadowing local `ACCOUNT_KINDS` in the account form (now `ACCOUNT_KIND_ORDER`) and the rule's stale `Schema.parse` wording. If the backend ever omitted a nullable field instead of sending `null`, the lookup would fail on all three pages; the parse would need `z.optional` then. **Bundle:** page chunks unchanged (`transactions-feed` 58.24 → 58.29 kB raw); the feed route now also loads the shared `zod/mini` chunk (19.5 kB raw / 6.6 kB gzip) on its first visit, cached after any debt page. The accounts feature's own `GET /accounts` DTOs (`features/accounts`) are not converted. Rule §6 of `frontend-angular.md` records the rollout state. Tests: new `account-lookup.spec` (3). Gates: `pnpm lint`, `pnpm test` (282 passed, 56 files), `pnpm build` green; initial 493.5 kB. |
| Deploy follow-ups (review of the 2026-12-12 deploy, §12) | ✅ Code done (2026-12-14), `frontend-web` `4e7dead`; SPA upload and browser re-check in the §12 checklist (from `main`) | No new screen, so no mock. **Invite Member dialog** (§12 finding 1): `expires_at` now shows as a localized date and time in a `<time datetime>` element (new `shared/utils/date-time-format` → `formatDateTime(iso, locale)`, `Intl.DateTimeFormat` `dateStyle: medium`, `timeStyle: short`, reader's time zone; follows the locale signal; an invalid value stays as is); the token row wraps and truncates inside its card (`.invite-meta-card` gets a single `minmax(0, 1fr)` column; new `.invite-token-row` / `.invite-token-value` in the component CSS, the full token in `title`; the copy button `shrink-0`). **Review:** Axis A — the token layout moved from inline utilities to the component CSS. Axis B — five fixes: the saved client never keeps `ALLOW_ADMIN_USER_PASSWORD_AUTH` (a run stopped before its revert no longer makes it permanent); the repair blocks stand alone; the verify command is one line for both shells; the repair also restores the callback and logout URLs from the `core` stack parameters; the EN date test ignores the ICU space before `PM`. **Pre-existing finding:** `--font-mono` is never defined (the spartan preset maps it to itself and `styles.css` defines only `--font-sans`), so every `font-mono` in the SPA renders in the normal font; the token uses `var(--font-mono, ui-monospace, monospace)`. Tests: 3 in `date-time-format.spec`, the dialog spec checks the EN and RU expiry. **Smoke tests §1:** the Cognito app-client step now saves and restores the whole client configuration, plus a verify/repair step (§12 bug 4 review). **Runbook:** expected test count 582, `fx/mod.rs` threshold, troubleshooting rows for CORS, the unstyled SPA and the app-client drift. Gates: `pnpm lint` clean, **285 passed (57 files)**, build green, initial **493.50 kB** (unchanged). Not checked in a live browser. |
| Close-out (2026-12-14) | ✅ Done | Tracker, roadmap and decision log updated; `samconfig-services.toml` back to the `<YOUR_DSQL_CLUSTER_ID>` placeholder (the old cluster no longer exists; the runbook no longer says to write the id there); open items moved to §11 "Carried to Sprint 6"; one PR per repository `feature/sprint-5` → `main`. |
| Deploy scripts (2026-12-14) | ✅ Written (documentation `97d6cfe`); first real run is the §12 redeploy from `main` | New [`deployment/scripts/`](../../deployment/scripts/README.md): the same 7 scripts in Bash (3.2+, macOS/Linux) and PowerShell (7.2+): `env` (session variables, stack outputs, cluster lookup), `check-tools`, `gates` (B.1–B.6 with expected counts and the 95 % coverage threshold), `teardown` (C.1–C.6, `dev` only, typed account-id confirmation), `deploy` (D.1–D.10, resumable with `--from` / `-From`; the Cognito callback goes to CloudFront in a second `core` pass), `deploy-spa`, `cognito-client` (verify / repair / delete the smoke-test users). Linked from the Deployment Hub, `sprint-5-fresh-deploy.md`, the main runbook (§3, §4.1B, §5) and `smoke-tests.md`. Checked here: `bash -n` and `zsh -n`, `env.sh` sourced in Bash and Zsh, `check-tools.sh` run, the jq filters on sample data. **Not checked:** no AWS CLI, SAM or PowerShell on the agent's machine, so no run against AWS and no PowerShell parse. The first real run is the human's next deploy. |

**U0 pilot numbers (2026-12-11).**

- **Bundle:** debt routes grow by about **6.6 kB gzip**.
  - The new shared lazy chunk holds `zod/mini`, the schemas and `DebtApi`: 26.3 kB raw, 8.3 kB transfer (9.1 kB with `gzip -9`). It replaces a 1.7 kB chunk.
  - The route chunks are unchanged within ±0.1 kB: `loan-detail` 9.7, `loans-portfolio` 6.8 and `repayment-planner` 6.2 kB gzip.
  - `main` grew 0.5 kB (`InvalidResponseError`, plurals and the new messages).
  - Every debt chunk stays ≤ 30 kB (`UI-3`).
  - ADR-0025 quotes "~2 KB gzip core" for Zod 4. `zod/mini` plus 13 schemas measure higher.
- **Parse time** (medians, Node 26 under Vitest with jsdom, not a browser):
  - 1 loan × 12 months: 0.02 ms;
  - 3 loans × 60 months: 0.19 ms;
  - 4 loans × 120 months: 0.46 ms;
  - worst case, 4 loans × 600 months (`LN-38` cap): **2.3 ms**.
- **Against the `S5-P0-12` criteria:** chunk budget met. Parse time < 1 ms is met for plans up to about 10 years; the 50-year worst case takes about 2.3 ms.
- **Decision (human, 2026-12-11): accepted.** 50-year plans will be rare, and the parse runs once per plan load (time grows about 1 µs per loan-month entry). The parse criterion is now **< 1 ms for a typical plan, < 5 ms at the `LN-38` cap**. The pilot passes, so the rollout to the other features that ADR-0025 step 3 allows is unblocked; it is not yet scheduled.

---

## 11. Sprint 5 close-out (2026-12-11)

**State.** All code is done, committed and pushed on `feature/sprint-5`: backend B0–B4 (`bbc8043`), B5 wiring; frontend U0–U4b (`3405c57`). *(2026-12-14: deployed from zero on 2026-12-12 (§12); the sprint closed with the results below, and the remaining checks run on `main`.)*

**Release runbook:** [`deployment/sprint-5-fresh-deploy.md`](../../deployment/sprint-5-fresh-deploy.md). It sets up a new workstation, runs the gates, deletes the `dev` environment (all `familyledger-*` stacks, the Aurora DSQL cluster and the Lambda log groups) and deploys it again from zero, then runs the API smoke tests (`smoke-tests.md` §2, §2C, §2D) and browser checks 1–9 (check 9, the Sprint 5 UI, added today). It replaces the in-place upgrade path of [`sprint-5-gate-2-checklist.md`](../../deployment/sprint-5-gate-2-checklist.md) §6 for this release; the checklist stays the source for the gate commands and expected numbers.

**Human items, in the order they come up**

| # | Item | Where | Result (2026-12-14) |
| :--- | :--- | :--- | :--- |
| 1 | W0: confirm "skip, confirmed through the deploy from zero" | runbook §0.2, tracker row W0 | ✅ Confirmed (§12 Part 0) |
| 2 | Confirm the `fx/mod.rs` line-coverage threshold (≥ 95 % proposed) after measuring it | runbook B.3, checklist §3 | ✅ ≥ 95 % confirmed; measured 99.25 % |
| 3 | Run the release runbook (workstation, AWS) | runbook A–E | ✅ A–D and E API passed 2026-12-12; browser checks 4–9 move to the redeploy from `main` (§12 checklist) |
| 4 | Scheduler role of `familyledger-exchange-rate-fetch-dev`: does it have `sqs:SendMessage` on the fetch DLQ? If not, a Sprint 6 fix (explicit scheduler role in `services-template.yaml`) | runbook D.8 | ✅ Yes (SAM generates it); no fix needed |
| 5 | `LD-31` wording: the approved spec said the reversal "copies" the source amount; the code mirrors it like every `Reversal`, and the B4 change adjusted the sentence. Confirm the wording | `backend/specs/domain/ledger-immutability.md` (`LD-31`, revision note 2026-12-11) | ⏳ Open — carried to Sprint 6 Phase 0 if not confirmed at the merge |
| 6 | Record results in §10 (B0–B5 → ✅), attach the coverage report, open the three PRs `feature/sprint-5` → `main` | runbook F | ✅ §10 updated; coverage in B5 row and the backend PR |

**Carried to Sprint 6** (besides §9):
- the ADR-0025 rollout to the other features (`accounts`, `ledger`, `family` DTOs; the shared account lookup is done, U4b);
- about 7 kB left under the 500 kB initial-bundle warning;
- §12 finding 2: invited new user on `/join` — decide on Google OIDC in `dev` and/or guiding unregistered invitees to Sign Up (a UI change needs a mock first);
- `--font-mono` is never defined in the SPA (the spartan preset maps it to itself and `styles.css` defines only `--font-sans`); the invite token falls back to `ui-monospace` locally, an app-wide token is the fix;
- `LD-31` wording (item 5) if still open;
- findings from the §12 checklist run on `main`.

`samconfig-services.toml` (a real `DsqlClusterIdentifier`) was fixed at close-out instead of carried.

---

## 12. Deploy From Zero Progress & Open Findings (2026-12-11 – 2026-12-12)

Paused mid-Part E (browser checks 1–3 done; checks 4–9 + cleanup + Part F remaining).

### Completed (`sprint-5-fresh-deploy.md` Parts 0–D + Part E API)
- **Part 0 decisions (human):** delete & recreate DSQL cluster; CloudFront Cognito callback URLs (D.2 + D.9); skip W0 (confirmed through Sprint 5 fresh deploy); `fx/mod.rs` ≥ 95% line-coverage threshold confirmed.
- **Part B gates:**
  - **B.1:** `cargo fmt --all --check` clean; `clippy` 0 warnings; **582 passed, 0 failed, 68 ignored** (after adding `fx/mod.rs` tests below).
  - **B.2:** PostgreSQL 16 Docker suites: **68 passed, 0 failed**.
  - **B.3:** `debt/repayment/mod.rs` **96.41%**; `fx/mod.rs` **99.25%** (initially 79.70% → raised by adding unit tests in `backend/domain/tests/fx_exchange_rates.rs`); saved to `backend/target/llvm-cov-domain-summary.txt`.
  - **B.4:** `pnpm lint` clean; **282 passed (56 files)**; production build **493.50 kB** initial (0 budget warnings).
  - **B.5:** `data-stream-template.yaml` and `services-template.yaml` valid; `template.yaml` warning `W8001` only (unused `IsDev` condition).
  - **B.6:** all 8 ARM64 Lambda packages (10 binaries) built.
- **Part C teardown:** deleted old `services`, `data`, emptied SPA bucket + deleted `core`, deleted old DSQL cluster and all 8 `/aws/lambda/familyledger-*` log groups; verified zero remaining resources.
- **Part D fresh deploy (`dev`, `us-east-1`):**
  - New Aurora DSQL cluster created and `ACTIVE`; `core`, `data`, `services` deployed; `migrate_runner` applied **46 / 46** migrations (16 categories, 11 loan kinds); `familyledger_app` role + grants applied; `core` updated to CloudFront callback URLs; SPA uploaded + CloudFront invalidated.
  - **D.8 wiring checks:** all 4 schedules `ENABLED`, `EventInvokeConfig` retries=2 + DLQ destination, 3 alarms `OK`, 3 event source mappings `Enabled`. **Scheduler role open item resolved:** SAM auto-generated both `lambda:InvokeFunction` and `sqs:SendMessage` on `familyledger-exchange-rate-fetch-dlq-dev` (no explicit role fix needed).
  - **D.8 FX fetch:** first run `{"bnm_inserted":40,"ecb_inserted":29}`, second run `{"bnm_inserted":0,"ecb_inserted":0}`.
- **Part E API smoke tests (`smoke-tests.md` §1, §2, §2C, §2D):** all passed (`0` `ERROR` logs across all 8 Lambdas, `0` messages in all 4 DLQs, `reconciliation_sweep` returned `pending_count: 0, stale_count: 0, failed_payment_ids: []`). Cognito test users `smoke-alice@example.com` and `smoke-bob@example.com` remain active until browser checks finish.

### Deploy Bugs Found & Fixed (live in `dev`; committed and pushed on `feature/sprint-5` 2026-12-12: backend `51cd014`, frontend-web `737db2d`, documentation `c0f3954`)
1. **`backend/domain/tests/fx_exchange_rates.rs`:** added tests for `RateProvider::as_str`/`try_from_str`, `ExchangeRate` getters, `pair_label`, and same-currency `lookup_rate` (`fx/mod.rs` coverage 79.70% → 99.25%).
2. **`frontend-web/angular.json`:** disabled `optimization.styles.inlineCritical` and `optimization.fonts` in production config — Angular's Beasties emitted `<link media="print">` + an inline `<script>` blocked by CloudFront's strict CSP (`script-src 'self'`), leaving the SPA unstyled.
3. **`backend/infrastructure/sam/services-template.yaml`:** changed `CorsConfiguration.AllowOrigins` from top-level `Fn::If` to a YAML list using `!Ref AWS::NoValue` for `http://localhost:4200` — SAM's `HttpApi` transformer was overwriting `x-amazon-apigateway-cors` with the `Fn::If` array, causing API Gateway to drop CORS (`CorsConfiguration: null`) and return `404` on `OPTIONS` preflights.
4. **`documentation/deployment/smoke-tests.md` §1:** added `--supported-identity-providers COGNITO` to `update-user-pool-client` (omitting it cleared `SupportedIdentityProviders` to `null` and broke Hosted UI with `/error`).
   - **Review finding (2026-12-14):** the same call still reset every other setting it was not given — `PreventUserExistenceErrors` fell back to `LEGACY` (sign-in tells which emails have an account), the Google provider would be dropped when configured, and the callback URLs were forced to CloudFront. §1 Option B now saves the client's whole configuration, changes only `ExplicitAuthFlows`, and restores the saved file; a new "Verify the client after the revert" step checks and repairs it. **The `dev` client likely has `PreventUserExistenceErrors: LEGACY` now** — a `core` redeploy without template changes does not repair it; run the verify/repair step.
5. **Review (2026-12-14) of `angular.json`:** `optimization.fonts: false` has no effect (the SPA loads no web fonts); `styles.inlineCritical: false` is the actual fix. Kept as is.

### New UI/UX Findings from Browser Checks 1–3 (to address next session)
1. **Invite Member dialog layout & date format (`frontend-web/src/app/features/family/components/invite-member-dialog/`):** in Russian (`Копировать токен`), the token value + copy button overflows the left card and overlaps the adjacent `Действует до` (`expires_at`) card; `expires_at` also renders as raw ISO-8601 (`2026-12-19T18:24:03.626558903Z`) instead of a localized formatted date.
2. **Invited new-user sign-up / Google login UX:** an unregistered invitee who opened the `/join` link tried signing in with Google credentials and couldn't log in (Google OIDC IdP is not configured in `dev`, and the Hosted UI lands on Sign In without guiding unregistered invitees to Sign Up or enabling Google OIDC). Decide whether to configure Google OIDC in `dev` and/or improve the `/join` → Sign Up onboarding UX.

### Verification on `main` (human, other workstation, after the merge)

The sprint is closed (§10, §11); this run confirms `main` on `dev`. Findings go to Sprint 6 as fixes on its branch.

1. Pull `main` in all three repositories. Redeploy: `deployment/scripts/{bash,powershell}/deploy` from the needed step (`--from services` / `-From services` if only code changed since 2026-12-12; the whole run if `dev` was torn down), or the runbook by hand. This is also the scripts' first real run: report any script error.
2. Upload the SPA (`deploy-spa`): it carries the Invite Member dialog fix (`4e7dead`).
3. Browser checks **4–9** (`smoke-tests.md` §3), and the Invite Member dialog in RU and EN (token row inside its card, localized expiry date).
4. Delete the test users and verify the Cognito client: `cognito-client delete-test-users`, then `cognito-client verify` (and `repair` if it reports drift; `PreventUserExistenceErrors` is likely `LEGACY` after the 2026-12-12 smoke step).

*Earlier items of this checklist:* the Invite Member fix is done (§10 "Deploy follow-ups"); finding 2 and Part F are handled in §11.
