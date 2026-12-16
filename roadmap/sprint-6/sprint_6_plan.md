# FamilyLedger — Sprint 6 Execution Plan (Recurring Payments, Monthly Budget, Savings Goals)

- **Status**: ✅ **Phase 0 done (Gate 1 passed 2026-12-14); B0 waits for Gate 0 (W0).** `S6-P0-1` … `-15` decided by the human 2026-12-14 (all A, the recommended options). ADR-0010, -0013, -0023 amendments accepted by the human 2026-12-14. All open questions in the specs answered and all `Draft` rules approved as written by the human 2026-12-14. `LD-31` wording confirmed and doc-sync plan written 2026-12-14: all Phase 0 deliverables done (§5). ✅ **Gate 1 passed 2026-12-14** (doc-sync plan accepted by the human); B0 waits only for Gate 0 (W0).
- **Target Duration**: **4 weeks** (Weeks 15–18), as set by `S5-P0-1` = B; `S6-P0-1` confirms or changes the scope that fits.
- **Branch**: `feature/sprint-6` (across `documentation/`, `backend/`, `frontend-web/`), cut from `main` on 2026-12-14 after the Sprint 5 merges (backend `02b2028`, frontend-web `89be986`, documentation `6b57061`).
- **Roadmap scope** ([`sprint-roadmap.md`](../sprint-roadmap.md)): Recurring Payments with loan-bound insurance and `LinkedObligationsReader` → `DebtServiceCost`; Monthly Budget with Owner approval and True Disposable Surplus as the planner's default `extra_budget`; Savings Goals with contributions.
- **Governing ADRs**:
  - [`ADR-0010`](../../decisions/0010-insurance-linked-recurring-payment.md) — insurance as a `RecurringPayment` with `linked_loan_id`; `DebtServiceCost`; TDS (`Accepted`; open: lookup vs projection, `S6-P0-5`)
  - [`ADR-0013`](../../decisions/0013-budget-owner-approval-flow.md) — budget `draft` → `active`, Owner approval (`Accepted`; open: draft creation before the Sprint 7 scheduler, `S6-P0-7`)
  - [`ADR-0023`](../../decisions/0023-domain-crate-bounded-context-modules.md) — module table: rows for `recurring`, `budget`, `planning` are added in this sprint (amendment 2026-12-10)
  - [`ADR-0025`](../../decisions/0025-api-contract-and-typescript-dto-conventions.md) — API contract and DTO conventions (all new endpoints follow it from the first line)
  - [`ADR-0009`](../../decisions/0009-event-driven-loan-payment-ledger.md), [`ADR-0012`](../../decisions/0012-immutable-ledger-transactions.md), [`ADR-0015`](../../decisions/0015-multi-currency-live-exchange-rates.md), [`ADR-0017`](../../decisions/0017-cdc-and-event-publishing-strategies.md) — ledgerization pattern, immutable ledger, multi-currency, event publishing

---

## 1. Where we are (after Sprint 5)

| Area | State (2026-12-14) |
| :--- | :--- |
| **Sprint 5** | ✅ Closed and merged to `main` in all three repos (2026-12-14). Deployed from zero to `dev` 2026-12-12. |
| **Sprint 5 verification on `main`** | 🔄 Human, other workstation: redeploy from `main`, browser checks 4–9, Invite Member re-check, test-user cleanup and Cognito client verify ([`sprint_5_plan.md` §12](../sprint-5/sprint_5_plan.md)). Findings become fixes on `feature/sprint-6` (W0). |
| **Backend** | Lambdas `family`, `accounts`, `ledger`, `debt_planner` services, `exchange_rate_fetcher`, `snapshot_worker`, `migrate_runner`, `cognito_pre_signup` + consumer bins `ledger_events`, `debt_events`. 46 migrations / 28 async indexes. Domain modules `shared_kernel`, `family`, `accounts`, `ledger`, `debt`, `fx`. `DomainError` 83 variants, `DomainEvent` 17. |
| **Code for Sprint 6 contexts** | None, apart from typed IDs (`RecurringPaymentId`, `BudgetId`, `BudgetEnvelopeId`, `GoalId`, `GoalContributionId` in `shared_kernel/ids.rs`) and TODO comments for their events (`events/mod.rs:202-211`). `LinkedObligationsReader` exists with a stub that returns 0 (`debt/ports.rs:334-380`), called once per loan in `debt_planner_service/src/handlers/plans.rs`. |
| **Schema for Sprint 6** | All six tables exist since Sprint 1 (`recurring_payments`, `recurring_payment_records`, `budget_monthly_budgets`, `budget_envelopes`, `planning_savings_goals`, `goal_contributions`) and follow ADR-0025 names since the Sprint 5 renames. In-place edits stay allowed until the first production data (`IMP-0`). |
| **Specs** | `BG` is registered as planned (`api/budget-approval.md`), but the file does not exist. There is no prefix yet for recurring payments or goals. |
| **Frontend** | Features `family`, `accounts`, `ledger`, `debt-planner`. The shell lists "Monthly Budget (S5)" as a non-link "Upcoming Modules" item. Zod response validation on `debt-planner` only. Initial bundle 493.5 kB (warning at 500 kB). |
| **Auth** | Roles Owner, Member, Child, Guest. `ViewBudget` exists (Owner, Member; Guest by grant). No capability yet for managing recurring payments or goals, or for contributing to goals. No route policies for the new routes. |

### Sprint 5 hand-offs ([`sprint_5_plan.md` §9 and §11](../sprint-5/sprint_5_plan.md#11-sprint-5-close-out-2026-12-11))

- **Scope (§9):** Recurring Payments + loan-bound insurance + `LinkedObligationsReader`; Monthly Budget + Owner approval; TDS as default `extra_budget`; Savings Goals + contributions.
- **Decide (§9):** per-context `DomainError` / `DomainEvent` split (`S5-P0-10`), ledger kind for recurring records and goal contributions, whether `ledger_events` is generalised for them.
- **Carried (§11):** ADR-0025 rollout to `accounts`, `ledger`, `family` DTOs; ≈ 7 kB under the initial-bundle warning; `/join` sign-up and Google OIDC decision; app-wide `--font-mono`; `LD-31` wording; findings from the Sprint 5 verification on `main`.
- **Stretch left from Sprint 5:** manual loan balance adjustments, plan history / `?preview=true`.

---

## 2. Capacity and scope

One developer with agent support, in dev-days (d). Sprint 5 delivered its ≈ 14 d plan in 3 weeks; 4 weeks give ≈ 20 d.

| Tier | Work | Backend | Frontend | Σ |
| :--- | :--- | ---: | ---: | ---: |
| **0** | Phase 0 decisions, ADR amendments, `Draft` specs (`BG`, `RC`, `SG`) | — | — | 1.0 |
| **0** | W0: fixes from the Sprint 5 verification on `main` (budget, size unknown) | 0.5 | 0.5 | 1.0 |
| **1** | Prefactoring (§4): error/event split if chosen, batch `LinkedObligationsReader`, schema edits, ADR-0023 rows, route policies, `--font-mono` | 2.5 | 0.5 | 3.0 |
| **1** | Recurring Payments: registry, records → ledger, insurance link, `DebtServiceCost` (B1, B2 / U1) | 4.0 | 2.0 | 6.0 |
| **2** | Monthly Budget: draft, envelopes, approve, spent, TDS + planner default (B3, B4 / U2) | 4.0 | 2.5 | 6.5 |
| **3** | Savings Goals: goals, contributions, pace (B5 / U3) | 2.5 | 2.0 | 4.5 |
| **—** | Wiring & gates (B6, U4): SAM, runbook, smoke tests, review | 1.0 | 0.5 | 1.5 |
| Carry | ADR-0025 rollout to `accounts` / `ledger` / `family` (Zod schemas, DTO checks) | 0.5 | 1.5 | 2.0 |
| Stretch | Manual loan balance adjustments; plan history / `?preview=true` | 1.25 | 0.5 | 1.75 |

- Tiers 0–1 + Recurring ≈ **11.0 d** · + Budget ≈ **17.5 d** · + Goals + wiring ≈ **23.5 d** · + carry ≈ **25.5 d**.
- All three contexts do not fit in 4 weeks with the prefactoring and the error/event split. `S6-P0-1` chooses the cut.

---

## 3. Workstream 0 — Sprint 5 verification on `main` (human, parallel)

| Step | Work | Status |
| :--- | :--- | :--- |
| W0.1 | Redeploy from `main` with `deployment/scripts` (their first real run); report script errors | ⬜ |
| W0.2 | SPA upload; browser checks 4–9; Invite Member dialog in RU and EN | ⬜ |
| W0.3 | Delete smoke-test users; `cognito-client verify` (and `repair` on drift) | ⬜ |
| W0.4 | Fix what W0.1–W0.3 find, on `feature/sprint-6`, before B0 changes the schema | ⬜ |

Gate 0 is W0.1–W0.3 reported. B0 re-creates the `dev` schema, so W0 runs first or the human accepts losing the Sprint 5 test data.

✅ **2026-12-14: the human accepted losing the `dev` test data; B0 starts before W0.** W0 still runs (on `main`, other workstation); its fixes (W0.4) land on `feature/sprint-6` after B0.

---

## 4. Workstream R — prefactoring before new contexts

Found by reading the code and docs on `main` (2026-12-14).

| # | Finding | Evidence | Proposed work |
| :--- | :--- | :--- | :--- |
| R1 | **Root `DomainError` / `DomainEvent` keep growing.** 83 error variants, 17 events; three contexts would add ≈ 30 errors and ≈ 8 events. Deferred twice (`S4-P0-17`, `S5-P0-10`, "re-check when Recurring + Budget start"). | `domain/src/errors.rs:36`, `events/mod.rs` | `S6-P0-4`. |
| R2 | **`LinkedObligationsReader` is called once per loan** (N+1) and returns 0. | `debt/ports.rs:334-341`; `plans.rs:205-227`, `:319-347` | Replace with one batch call per family (`obligations_by_loan(family_id) -> map`), real implementation in B2. |
| R3 | **ADR-0023 has no rows** for `recurring`, `budget`, `planning`; `module_boundaries.rs` would reject them. | ADR-0023 :29-36, :74 | ADR-0023 amendment (`Proposed`) with the three rows and their allowed edges (`budget` reads `recurring` and `debt` through ports). |
| R4 | **Schema and domain docs disagree.** | Goal status: doc `OnTrack/Behind/Achieved/Paused`, DB `in_progress/achieved/cancelled`; doc `target_date` required, DB nullable; no columns for `target_monthly_contribution`, contribution `note`, envelope kind (committed / discretionary); ADR-0010 index has `deleted_at IS NULL`, migration `000030` does not; `frequency_config` has no shape. | In-place edits decided by `S6-P0-6`, `S6-P0-8`, `S6-P0-11`; then sync `bounded-contexts.md` and `database-schema.md`. |
| R5 | **No capabilities or route policies** for the new routes. | `api/src/auth.rs` policy tables (:127, 188, 234, 301); `authz.rs` | `S6-P0-12`; new policy tables in B0 so every route has a policy from the start. |
| R6 | **Stale text.** | `loan-repayment.md:32` ("returns 0 in Sprint 4"); `sprint-roadmap.md:32` (`Role::Other`, now Guest); shell "Monthly Budget (S5)" | Fix with the slices that change them. |
| R7 | **`--font-mono` is never defined.** The spartan preset maps it to itself; `styles.css` defines only `--font-sans`. | `frontend-web/src/styles.css` | Define the token once (U0). |
| R8 | **`planner.extra_budget` is required.** TDS cannot become a default while the field is mandatory. | `debt_planner_service/src/dto.rs:233-238`, `plans.rs:75-77` | `S6-P0-10`. |

R1–R5 are backend B0; R7 is frontend U0; R8 lands in B4.

### B0 schema edits (in place, `IMP-0`; from the Phase 0 rules and their review, 2026-12-14)

| Table | Change |
| :--- | :--- |
| `recurring_payments` | `payment_account_id` `NOT NULL` (recording needs an account; `RC`); index `idx_recurring_linked_loan` gains `AND deleted_at IS NULL` (ADR-0010 amendment item 7) |
| `recurring_payment_records` | + `payment_account_id`, `category_id` (snapshot), `recorded_by`, `prev_next_due_date`, `reversed_at`, `reversed_by`, `reversal_transaction_id`, and the sweep columns of `debt_loan_payments` (`ledger_attempts`, `last_republished_at`, `ledger_failed_at`) |
| `budget_monthly_budgets` | + `created_by` |
| `budget_envelopes` | + `kind` (`committed` / `discretionary`, `CHECK`) |
| `goal_contributions` | + `source_account_id`, `destination_account_id` (snapshot of the goal's account), `recorded_by`, `note VARCHAR(200)`, `reversed_at`, `reversed_by`, `reversal_transaction_id`, sweep columns |
| `ledger_transactions` | + `source_type` (`recurring_record` / `goal_contribution`), `source_id`; `CHECK` both NULL or both set (`LD-48`, decided 2026-12-14) |
| `debt_repayment_plans` | + `extra_budget_source` (`request` / `budget_active` / `budget_draft`, `CHECK`; `LN-63`, LN Q3 decided 2026-12-14) |

The reconciliation sweep of loan payments (`LN-51`) is generalised to recurring records and goal contributions that expect a ledger row (part of `S6-P0-3` A: the same pattern as loan payments).

---

## 5. Phase 0 — Decisions (human gate, ≈ 1 d)

| ID | Topic & gap | Options | Recommendation |
| :--- | :--- | :--- | :--- |
| **`S6-P0-1`** | **Capacity.** All three contexts + prefactoring + wiring ≈ 23.5 d (25.5 d with the ADR-0025 carry) vs ≈ 20 d (§2). | **A.** 4 weeks: Recurring + Budget + Goals backend, Recurring + Budget UI; Goals UI (and the ADR-0025 carry) cut to Sprint 7 (≈ 21.5 d: ≈ 1.5 d over, absorbed if W0 needs less than its 1 d). **B.** 5 weeks: everything except stretch (≈ 25.5 d); S7–S8 shift one week. **C.** 4 weeks: Recurring + Budget only, with wiring (≈ 19 d); Goals move to Sprint 7, which grows to 3 weeks. | ✅ **Decided 2026-12-14: A.** Budget needs Recurring (committed envelopes) and Debt (minimum payments), so those two go together; Goals stand alone and their backend is small, while their UI is the cheapest thing to move. |
| **`S6-P0-2`** | **Hosting.** `system-overview.md:81-83` plans three Lambdas. | **A.** Three services: `recurring_service`, `budget_service`, `planning_service`. **B.** One `household_service` for all three. **C.** Routes added to existing services (`ledger_service`). | ✅ **Decided 2026-12-14: A.** Matches the architecture doc and the one-context-per-service pattern of Sprints 2–5; each service is small, and route ownership stays clear. |
| **`S6-P0-3`** | **How a recurring payment record and a goal contribution reach the ledger** (open since Sprint 5 §9). | **A.** Event-driven like loan payments (ADR-0009): `RecurringPaymentRecorded` → `ledger_events` creates an `expense` row (account, category, amount) and returns `RecurringPaymentLedgerized`; a goal contribution with `linked_account_id` creates a `transfer` row into the goal's account; `ledger_events` is generalised for both. **B.** Link an existing ledger transaction: the user records the expense in the ledger and marks the recurring payment paid with `linked_transaction_id`; no new ledger code. **C.** New ledger kinds `recurring_payment`, `goal_contribution`. | ✅ **Decided 2026-12-14: A.** One pattern for every "money moved because of another context" case; reversal and idempotency already exist for loan payments and can be reused. **B** stays as an extra option on the same endpoint ("already in the ledger") if the UI needs it. |
| **`S6-P0-4`** | **Split `DomainError` / `DomainEvent` per context** (ADR-0023 phases 6–7; `S5-P0-10` said re-check now). | **A.** Split in B0 before the new contexts (≈ +1.5 d): one error enum and one event enum per module, wrapped by the root enums; wire format unchanged (goldens prove it). **B.** Keep root enums; new contexts add variants there. | ✅ **Decided 2026-12-14: A.** Doing it after three more contexts costs more, and the event goldens make the move safe. |
| **`S6-P0-5`** | **`DebtServiceCost` lookup** (ADR-0010 :74 open). Currency of a linked insurance is not covered. | **A.** Cross-context read port: `LinkedObligationsReader` implemented in `infrastructure` with one SQL query per family on `recurring_payments` (active, not deleted, `kind = insurance`, `linked_loan_id` set), prorated to monthly; a linked insurance must be in the loan's currency (`422` on link otherwise). **B.** Event projection: `RecurringPayment*` events maintain an obligations table that the planner reads. | ✅ **Decided 2026-12-14: A.** Same database, read-only, no extra events or consumer; it keeps saved plans' `is_stale` correct immediately (the portfolio hash already includes `DebtServiceCost`). Same-currency mirrors the card-link rule. |
| **`S6-P0-6`** | **Schedules.** `frequency_config` has no shape; `Irregular` is undefined (`ubiquitous-language.md:76-81`). | **A.** `Monthly` / `Quarterly` / `Annual` with `{ "due_day": 1–28 \| "last", "anchor_month": 1–12 }` (anchor only for quarterly / annual); `Irregular` has no schedule, no `next_due_date`, and counts 0 in TDS (budgeted by hand). Recording a payment advances `next_due_date` by one period. **B.** Free-form `frequency_config` (cron-like). | ✅ **Decided 2026-12-14: A.** Covers utilities, rent, subscriptions and insurance; a validated shape keeps proration simple. `RecurringPaymentMissed` and reminders stay in Sprint 7 (scheduler, notifications). |
| **`S6-P0-7`** | **Budget draft creation before the Sprint 7 scheduler.** ADR-0013 seeds drafts only from the scheduler. | **A.** `POST /budget/{y}/{m}` (Owner, idempotent per month) creates the draft through the same domain service the Sprint 7 scheduler will call: committed envelopes from active recurring payments (monthly share) and loan minimum payments, discretionary envelopes copied from the previous month. **B.** Pull the 1st-of-month scheduler into Sprint 6. | ✅ **Decided 2026-12-14: A.** No dead time until Sprint 7, and the scheduler later becomes one call. ADR-0013 amendment (`Proposed`). |
| **`S6-P0-8`** | **Budget model gaps.** No envelope kind; totals have no columns; multi-currency envelopes postponed in the 2026-08-28 design review (I). | **A.** In-place column `budget_envelopes.kind` (`committed` / `discretionary`); totals computed on read; all envelopes in the family's home currency; `spent` = the month's ledger expenses in the envelope's category, each converted at its transaction date's rate (`fx` lookup); `PUT …/envelopes` replaces the whole set in `draft` (adds and removes); no reopen after approval. **B.** Per-currency envelopes, no conversion. | ✅ **Decided 2026-12-14: A.** One currency per budget is what the Owner approves; conversion reuses `fx`. Reopen can come later as its own decision. |
| **`S6-P0-9`** | **Spending before approval** (ADR-0013 :76). | **A.** Tracked against the draft, as ADR-0013 says, with its "Pending Owner Approval" banner. **B.** Not tracked until approved. | ✅ **Decided 2026-12-14: A.** Follows the accepted ADR. |
| **`S6-P0-10`** | **TDS and the planner default.** The monthly-surplus average-income path was postponed (design review H). | **A.** TDS from the current month's budget (`active`, else `draft`): income − unlinked recurring (monthly) − discretionary limits − Σ `DebtServiceCost`; `extra_budget` becomes optional and defaults to `max(0, TDS)`; the response says which source it used; no budget → `extra_budget` stays required (`422`). `GET /analytics/monthly-surplus` stays out. **B.** TDS from a 3-month ledger average (`/analytics/monthly-surplus`). | ✅ **Decided 2026-12-14: A.** Uses numbers the Owner approved; the analytics endpoint needs income classification that does not exist yet. |
| **`S6-P0-11`** | **Goals model.** DB and domain doc disagree (R4). | **A.** Stored status `in_progress` / `achieved` / `cancelled` (DB); `on_track` / `behind` computed on read from `target_date` and pace, `target_monthly_contribution` computed, not stored; `target_date` optional (no pace without it); add `goal_contributions.note` in place; contributions in the goal's currency; `achieved` set automatically when `current_saved ≥ target`. **B.** Store `OnTrack/Behind/Paused` as the doc says. | ✅ **Decided 2026-12-14: A.** Stored states should not change by themselves over time; pace is derived. |
| **`S6-P0-12`** | **Permissions.** | **A.** View recurring, budget, goals: Owner, Member; Guest by grant (`ViewBudget` covers budget; new `ViewRecurring`, `ViewGoals`). Manage recurring and goals, record payments: Owner, Member (new `ManageRecurring`, `ManageGoals`). Create draft, edit envelopes, approve: Owner (ADR-0013). Child: view goals and contribute from own accounts (`ContributeToGoal`), nothing else. **B.** Owner-only writes everywhere. | ✅ **Decided 2026-12-14: A.** Mirrors the Debt Planner split (managers write, Owner governs the budget) and gives children the one feature built for them. Spec rows in `FM`. |
| **`S6-P0-13`** | **Spec prefixes.** `BG` is registered; recurring and goals have none. | **A.** `BG` (budget, as registered, layer `api`), new `RC` (recurring payments, `domain`), `SG` (savings goals, `domain`); drafted in Phase 0 as `Draft`, approved by the human, flipped per slice with their tests. | ✅ **Decided 2026-12-14: A.** Same practice as `LN` and `FX`. |
| **`S6-P0-14`** | **Carry-overs.** | **A.** In: `--font-mono` (U0), `LD-31` wording (confirm now), W0 fixes. Out to Sprint 7: ADR-0025 rollout to `accounts` / `ledger` / `family` (unless `S6-P0-1` = B), `/join` and Google OIDC (needs its own mock and a Cognito change). **B.** Include the ADR-0025 rollout now. | ✅ **Decided 2026-12-14: A.** New features follow ADR-0025 anyway; the rollout only touches old screens. |
| **`S6-P0-15`** | **Insurance after `LoanPaidOff`** (ADR-0010 :60-63). | **A.** Sprint 6 shows linked insurance on the loan page and on payoff the loan page asks "review linked insurance"; the push notification stays in Sprint 7. **B.** Auto-deactivate linked insurance on payoff. | ✅ **Decided 2026-12-14: A.** ADR-0010 says the Owner decides; auto-deactivation would cancel a payment the family may still owe. |

### Phase 0 deliverables (Gate 1)

- [x] `S6-P0-1` … `S6-P0-15` decided by the human 2026-12-14 (all A).
- [x] `LD-31` wording ✅ **confirmed by the human 2026-12-14** (the reversal mirrors the original row, as the code does; `S6-P0-14`; from [`sprint_5_plan.md` §11](../sprint-5/sprint_5_plan.md#11-sprint-5-close-out-2026-12-11) item 5).
- [x] **Ledger source marker** — ✅ **Decided 2026-12-14: A.** Rows the ledger creates from a recurring record or a goal contribution carry `source_type` / `source_id` and refuse direct amend / delete (`422 CANNOT_MUTATE_SOURCED_TRANSACTION`), as `loan_payment` rows refuse with `CANNOT_MUTATE_LOAN_PAYMENT`; corrections go through the source's reverse (`LD-48`–`LD-50`, `Draft`).
- [x] ADR amendments drafted as `Proposed` and ✅ **accepted by the human 2026-12-14**: [ADR-0023](../../decisions/0023-domain-crate-bounded-context-modules.md#amendment-2026-12-14--recurring-budget-planning-modules-errors-and-events-per-context) (rows `recurring`, `budget`, `planning`; errors and events per context; `SurplusReader`, `LoanLinkReader`), [ADR-0013](../../decisions/0013-budget-owner-approval-flow.md#amendment-2026-12-14--manual-draft-envelope-kinds-home-currency-tds) (manual draft, seeding, envelope kind, replace-all edits, home currency, TDS), [ADR-0010](../../decisions/0010-insurance-linked-recurring-payment.md#amendment-2026-12-14--lookup-port-currency-schedules-payoff-review) (lookup port, same currency, schedule shape, monthly share, insurance is not principal, payoff review).
- [x] `Draft` rules written 2026-12-14 and ✅ **approved as written by the human 2026-12-14** (144 rules and the 5 Proposed Revisions; each rule turns `Approved` in the slice that adds its tests, since `spec_traceability` requires a test for every `Approved` rule; the "Decided by the human" notes move out of `## Open Questions` when the first rule of a file turns `Approved`): [`RC-01..`](../../../backend/specs/domain/recurring-payments.md), [`BG-01..`](../../../backend/specs/api/budget-approval.md), [`SG-01..`](../../../backend/specs/domain/savings-goals.md), [`FM-35..43`](../../../backend/specs/domain/family-rbac.md), [`LD-34..`](../../../backend/specs/domain/ledger-immutability.md), [`LN-58..`](../../../backend/specs/domain/loan-repayment.md) and the Proposed Revisions in `loan-repayment.md` and `family-rbac.md`. Each file lists its open questions; they are answered (or accepted as drafted) before approval.
- [x] Doc sync planned and ✅ **accepted by the human 2026-12-14** (table below): `bounded-contexts.md`, `database-schema.md`, `api-design.md` (DTOs, error codes), `ubiquitous-language.md`, `event-storming.md`, plus `system-overview.md`.

### Doc sync plan

The shared docs still describe the pre-Sprint 6 design. Each update lands in the slice that builds the change, in the same commit as the code; docs never run ahead of it. B0 changes the structure (modules, schema, capabilities); B1–B5 change the behaviour.

| Doc | What is out of date | Change to | Slice | Rules |
| :--- | :--- | :--- | :--- | :--- |
| [`bounded-contexts.md`](../../domain/bounded-contexts.md) code mapping | Only `family`, `accounts`, `ledger`, `debt`; "other contexts not yet implemented" | Rows `recurring`, `budget`, `planning` with their allowed imports; errors and events per context; ports `SurplusReader`, `LinkedObligationsReader`, `LoanLinkReader` | B0 | ADR-0023 amendment |
| `bounded-contexts.md` §1 Permissions | 8 Guest flags; no Sprint 6 capabilities | 10 flags (`ViewRecurring`, `ViewGoals`); `ManageRecurring`, `ManageBudget`, `ManageGoals`, `ContributeToGoal`; role sets | B0 | `FM-35..43`, FM revisions 1–2 |
| `bounded-contexts.md` §5 Recurring | `payment_account_id: Option`; `DebtServiceCost` adds amounts | Required account, `notes`, `category_id`; monthly share (quarterly /3, annual /12, irregular 0); records and their reversal | B1 (`DebtServiceCost`: B2) | `RC-*`, `LN-58` |
| `bounded-contexts.md` §6 Budget | Scheduler-created draft; envelopes locked forever; `total_committed` stored | Manual idempotent draft, seeding by category name, envelope `kind`, replace-all `PUT`, home currency, `spent` read from the ledger, TDS; scheduler moved to Sprint 7 | B3 (`spent`, TDS: B4) | `BG-*`, ADR-0013 amendment |
| `bounded-contexts.md` §7 Planning | Status `OnTrack/Behind/Achieved/Paused`; `target_date` required | `GoalStatus` (`in_progress/achieved/cancelled`, stored) and `GoalPace` (computed); optional `target_date`; contributions with source account, note, reversal | B5 | `SG-*` |
| [`database-schema.md`](../../architecture/database-schema.md) §1.4–1.6, indexes | Tables as in §4 "B0 schema edits" before the edits | The B0 schema edits, exactly as migrated (incl. `debt_repayment_plans.extra_budget_source`, `ledger_transactions.source_type` / `source_id`); index `idx_recurring_linked_loan` with `deleted_at IS NULL`; table and index counts | B0 | `LD-48`, `LN-63` |
| [`api-design.md`](../../architecture/api-design.md) §1 (auth and ledger rules) | No sourced rows | `422 CANNOT_MUTATE_SOURCED_TRANSACTION` beside `CANNOT_MUTATE_LOAN_PAYMENT` | B1 | `LD-49` |
| `api-design.md` §2.5 Debt | `extra_budget` required; no insurance fields | `extra_budget` optional (TDS default, `null` = absent), `extra_budget_source`, per-loan `debt_service_cost`, `linked_insurance_count`, `422 EXTRA_BUDGET_REQUIRED` with `missing_pairs` | B2 (TDS default: B4) | `LN-59..66` |
| `api-design.md` §2.6 Recurring | Six-route sketch, no wire contracts | Route list with `include_inactive`, records list, record reverse; wire-contract table (`monthly_share`, `notes`), auth (`ManageRecurring` / `ViewRecurring`), error codes | B1, B2 | `RC-*` |
| `api-design.md` §2.7 Budget | No create route; discretionary-only `PUT` | `POST /budget/{y}/{m}` (draft), `GET`, `PUT …/envelopes`, `POST …/approve`, all `200` with the full body; `true_disposable_surplus`, `surplus_missing_pairs`, `spent_incomplete`; `INVALID_YEAR_MONTH` | B3, B4 | `BG-*` |
| `api-design.md` §2.8 Goals | No contributions list or reverse | Contributions list and reverse; pace and progress fields; error codes (`INVALID_GOAL_NAME`, `GOAL_NOT_ACTIVE`, …) | B5 | `SG-*` |
| [`ubiquitous-language.md`](../../domain/ubiquitous-language.md) glossary | 8 Guest flags; `BudgetDraft` auto-created; no goal terms | 10 flags; manual draft; add `MonthlyShare`, `EnvelopeKind`, `GoalPace`, `SourcedTransaction` | B0 (flags), B1, B3, B5 | as above |
| `ubiquitous-language.md` §2.1–2.4 formulas | TDS subtracts all recurring; `DebtServiceCost` adds full amounts; payoff rolls `DebtServiceCost` over; insurance as minimum | TDS (`BG-14`: unlinked shares, discretionary limit, `DebtServiceCost`, read-day rate, `null` on a missing rate); `DebtServiceCost` = `monthly_payment` + Σ monthly shares; the engine's minimum and rollover use `monthly_payment` (LN revision 3) | B2, B4 | `LN-58..63`, `BG-14`, `BG-36` |
| `ubiquitous-language.md` §3 invariant 7 | "Envelope limits read-only once active" | Keep; add that only the Owner may approve and edit committed limits in a draft (`BG-39`) | B3 | `BG-39` |
| [`event-storming.md`](../../domain/event-storming.md) §2 catalog, §4 | `RecurringPaymentRegistered`, `RecurringPaymentMissed`, `GoalCreated`, `BudgetAlertTriggered` listed as if built; no ledgerized or reversal events | Payloads of `RecurringPaymentRecorded` (+ `recurring_payment_name`), `RecurringPaymentRecordReversed`, `GoalContributionRecorded` (+ `goal_name`), `GoalContributionReversed`, the four `…Ledgerized` events, `BudgetDraftCreated`, `BudgetApproved`; the rest marked "not built (Sprint 7)"; choreography diagram for records and contributions like §4; sweep covers them | B1, B3, B5 | `LD-34..47`, `RC-33..34`, `SG-35..36` |
| [`system-overview.md`](../../architecture/system-overview.md) | Services triggered by `LoanPaidOff`, `TransactionRecorded` and the 1st-of-month scheduler | Triggers as built: API Gateway plus consumer bins `recurring_events`, `planning_events`; scheduler and alerts marked Sprint 7 | B6 | — |

---

## 6. Phase 1 — Backend (under `S6-P0-1` A)

| Slice | Work | Rules | Est. |
| :--- | :--- | :--- | ---: |
| **B0** | Prefactoring: R1 (if chosen), R2 port shape, R3 module rows + `module_boundaries.rs`, R4 in-place migrations, R5 capabilities + route-policy tables, three service skeletons in SAM; dev schema re-created, queues drained. | revised `FM`, `LN` | 2.5 |
| **B1** | Recurring registry: CRUD, schedule validation, `next_due_date`, records (`POST /recurring/{id}/records`) → `RecurringPaymentRecorded` → `ledger_events` `expense` row → `RecurringPaymentLedgerized` → new consumer bin `recurring_events` stores the ledger id (as `debt_events` does for loan payments); idempotency; reversal; sweep generalised. | `RC-*`, `LD` | 2.5 |
| **B2** | Insurance link: `linked_loan_id` rules (same family, same currency, live loan), `GET /recurring?linked_loan_id=`, real `LinkedObligationsReader` (batch), plans see `DebtServiceCost`. | `RC-*`, `LN` | 1.5 |
| **B3** | Budget: `POST /budget/{y}/{m}` draft seeding, `GET`, `PUT …/envelopes` (draft only, `409` when active), `POST …/approve` (Owner), `BudgetDraftCreated`, `BudgetApproved`. | `BG-*` | 2.5 |
| **B4** | Spent and TDS: per-envelope `spent` from the ledger (converted by date), TDS read, planner `extra_budget` optional with TDS default. | `BG-*`, `LN` | 1.5 |
| **B5** | Goals: CRUD, contributions (ledger `transfer` when the contribution has a source and the goal has an account; new consumer bin `planning_events` stores the ledger id), computed pace and status, auto-`achieved`. | `SG-*`, `LD` | 2.5 |
| **B6** | Wiring & gates: SAM (3 services, routes, policies), runbook + `deployment/scripts` updates, smoke tests §2E, coverage, deploy to `dev`. | — | 1.0 |
| *Stretch* | Manual loan balance adjustments; plan history / `?preview=true`. | — | 1.25 |

**Gate 2:** `cargo fmt --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (incl. `spec_traceability`, `module_boundaries`, `event_wire_format`), PG16 suite, `sam validate --lint` (3 templates), ARM64 builds, dev deploy + smoke tests, code review.

---

## 7. Phase 2 — Frontend

| Slice | Work | Est. |
| :--- | :--- | ---: |
| **U0** | `--font-mono` token; shell navigation for the new features (replaces "Monthly Budget (S5)"); Zod schemas for every new feature from the start. | 0.5 |
| **U1** | Recurring: list, create/edit dialog (schedule), record payment, insurance link on the loan page, "review linked insurance" after payoff. | 2.0 |
| **U2** | Budget: month view with committed and discretionary envelopes, spent bars, draft editing and approve (Owner), "Pending Owner Approval" banner; planner pre-fills the budget from TDS. | 2.5 |
| **U3** | Goals: list with pace, create/edit, contribute (Child too). *First to cut under `S6-P0-1` A.* | 2.0 |
| **U4** | Gates: a11y, EN/RU parity, error-code coverage, chunk budgets (new features are lazy routes; initial bundle must stay under 500 kB), review. | 0.5 |

Every new screen or dialog gets an interactive mock approved first. **Gate 3:** mocks approved, `pnpm lint`, `pnpm test`, `pnpm build` green, review done.

---

## 8. Risks

| Risk | Mitigation |
| :--- | :--- |
| Scope (§2): 23.5 d of work for ≈ 20 d; even option A is ≈ 1.5 d over. | `S6-P0-1`; Goals UI is the named cut, Goals backend (B5) the next one; Budget is not started before Recurring B1 is green. |
| Generalising `ledger_events` breaks loan-payment ledgerization. | Existing loan-payment tests and goldens stay green before any new event is added; new events get their own goldens. |
| Error/event split (`S6-P0-4`) changes wire format by accident. | `event_wire_format` goldens and the 101-code `API_ERROR_CODES` check in the SPA catch any change. |
| Budget `spent` across currencies is slow (a rate lookup per transaction). | One query per month and category with rates fetched once per date set; measure in B4. |
| Initial bundle has ≈ 7 kB left. | New features are lazy routes; shell changes only add links; U4 checks the number. |
| B0 re-creates the `dev` schema while W0 still runs. | Gate 0 first (§3). |

---

## 9. Hand-offs to Sprint 7 (expected)

- 1st-of-month scheduler calling the B3 draft service; `RecurringPaymentMissed`; bill reminders and budget threshold alerts (> 80 %); insurance review notification on `LoanPaidOff`.
- Under `S6-P0-14` A: ADR-0025 rollout to `accounts` / `ledger` / `family`; `/join` sign-up and Google OIDC.
- Under `S6-P0-1` A: Goals UI if cut.
- `GET /analytics/monthly-surplus` (needs income classification).

---

## 10. Execution tracker

| Phase / Slice | Status | Notes |
| :--- | :--- | :--- |
| Branches | ✅ Done | `feature/sprint-6` cut from `main` in all three repos (2026-12-14). |
| W0 — Sprint 5 verification on `main` | ⬜ Pending (human) | §3. |
| Phase 0 — Decisions | ✅ Decisions taken 2026-12-14 (all A). ADR-0010, -0013, -0023 amendments accepted 2026-12-14; `RC`, `BG`, `SG` specs and `FM`/`LD`/`LN` rows drafted (`Draft`), cross-checked by an isolated review and fixed (insurance is not principal; no unreachable ledger rows; reversal event carries accounts; sweep generalised; module boundaries; one error code per check). Ledger source marker decided 2026-12-14 (A; `LD-48`–`LD-50`). Open questions in `RC`, `BG`, `SG`, `FM`, `LD`, `LN` answered by the human 2026-12-14 (all as recommended; recorded in each spec). All rules approved as written by the human 2026-12-14 (status flips per slice with tests). `LD-31` wording confirmed 2026-12-14. Doc-sync plan accepted 2026-12-14 (§5). ✅ Gate 1 passed. | §5. |
| B0 — Prefactoring | ✅ Done 2026-12-14 (Gate 0 waived by the human; committed `26edd09` backend, `a66a252` documentation): R2 port shape (`obligations_by_loan`, one call per family) + `SurplusReader` / `LoanLinkReader` shapes; R3 modules `recurring` / `budget` / `planning` + `module_boundaries.rs` rows; R4 in-place migrations (PG16 suite green); R5 capabilities (`FM-35..43` Approved with tests) + recurring / budget / goals route-policy tables; three service skeletons (501 behind the real policies) in SAM, plus the missing debt `link` / `unlink` / `GET /loans/repayment-plan` events; B0 doc sync; `S6-P0-4` A error / event split (convention line in `specs/README.md` accepted by the human 2026-12-14): `FamilyError` / `AccountsError` / `LedgerError` / `DebtError` / `FxError` and `FamilyEvent` / `AccountsEvent` / `LedgerEvent` / `DebtEvent` wrapped by the root enums, `RepaymentError` for `debt::repayment`, wire format unchanged (event goldens, API code table). | Clippy and workspace tests green. |
| B1 — Recurring registry, records → ledger | ✅ Done 2026-12-14 (backend `2d7088a`): `domain::recurring` aggregate, schedule, records, events and errors; ledger recurring rows and the source marker (`SourcedTransaction`, `CANNOT_MUTATE_SOURCED_TRANSACTION`); `DsqlRecurringPaymentRepository` + `DsqlLoanLinkReader`; `ledger_events` handles `RecurringPaymentRecorded` / `RecurringPaymentRecordReversed` (generic `reverse_by_idempotency_key` port); `recurring_service` HTTP routes; `recurring_events` consumer + 15-min sweep (`MAX_LEDGER_ATTEMPTS = 8`); SAM queues, rules, schedule, alarms; async index `20261214000001`; doc sync. `RC-01..16`, `RC-22..34`, `LD-34..39`, `LD-48..50` Approved with tests. | Insurance link tests and `DebtServiceCost` in B2. Re-create the `dev` schema before deploying. |
| B2 — Insurance link & `DebtServiceCost` | ✅ Done 2026-12-15: `DsqlLinkedObligationsReader` (`obligations_by_loan` + `linked_insurance_counts`, 1 read-only query per family) wired in `debt_planner_service`; `PlanLoanInput` / `LoanPayoffSummary` report `debt_service_cost` without applying insurance to principal (`LN-59`, `LN-61`); `LoanResponse.linked_insurance_count` (`LN-66`); `RC-17..21`, `LN-58..62`, `LN-66` Approved with Layer 1, 2a (PG16), and 2b tests; Proposed Revisions 1–3 applied; doc sync (`bounded-contexts.md`, `ubiquitous-language.md`, `api-design.md`). | Next: B3 (Monthly Budget). |
| B3 — Monthly Budget (draft, envelopes, approve) | ✅ Done 2026-12-15: `domain::budget` (`MonthlyBudget`, `BudgetEnvelope`, `seed_draft`, `BudgetError`, `BudgetEvent`, `BudgetRepository`); `DsqlBudgetRepository` (OCC + `BEGIN READ ONLY`, PG16 verified); `budget_service` HTTP routes (`POST/GET /budget/{y}/{m}`, `PUT …/envelopes`, `POST …/approve` behind `BUDGET_ROUTE_POLICIES`); `BudgetDraftCreated` / `BudgetApproved` wire goldens; `BG-01..06`, `BG-08`, `BG-16..35`, `BG-37..38` Approved with tests; doc sync (`bounded-contexts.md`, `api-design.md`, `ubiquitous-language.md`, `event-storming.md`). | Next: B4 (Spent, TDS & planner default). |
| B4 — Spent, TDS & planner default | ✅ Done 2026-12-15: `YearMonth` UTC month bounds; `domain::budget::evaluation` (`compute_true_disposable_surplus`, `evaluate_budget`, `MonthlySpendingReader`, `BudgetLoanReader`); `DebtError::ExtraBudgetRequired` & `ExtraBudgetSource` (`extra_budget_source` column in `debt_repayment_plans`); `DsqlMonthlySpendingReader`, `DsqlBudgetLoanReader`, `DsqlSurplusReader`; `budget_service` evaluates full `spent`, `loan_payments`, `alert_reached`, and TDS on all 4 routes with deduplicated FX lookups; `debt_planner_service` treats `extra_budget` as optional/`null` falling back to `max(0, TDS)` of current UTC month (`LN-63..65`); `BG-07`, `BG-09..15`, `BG-36`, `BG-39` and `LN-63..65` Approved with tests; doc sync (`bounded-contexts.md`, `api-design.md`, `ubiquitous-language.md`). | Next: B5 (Savings Goals). |
| B5 — Savings Goals | ✅ Done 2026-12-15: `domain::planning` (`SavingsGoal`, `GoalContribution`, `GoalProgress`, `GoalPace`, VOs, `PlanningError`, `PlanningEvent`, `SavingsGoalRepository`); `domain::ledger` (`GoalContributionLedgerized`, `GoalContributionReversalLedgerized`, `record_goal_contribution_at`, `reverse_goal_contribution_at`, idempotency keys); migration `20261215000001_idx_goal_contributions_pending_ledger.sql` (48 migrations, 30 async indexes); `DsqlSavingsGoalRepository`; `ledger_service` (`LD-42`, `LD-43`, `LD-46`, `LD-47`); `snapshot_worker` reversal ledgerized targets; `planning_service` HTTP `/goals*` routes behind `GOALS_ROUTE_POLICIES`; `planning_events` SQS consumer & 15-min sweep (`FamilyLedger/Planning`) + SAM resources; `SG-01..36` & `LD-40..47` Approved with Layer 1, 2b, and 2a tests; 4 event wire goldens (27 total); doc sync (`bounded-contexts.md`, `api-design.md`, `ubiquitous-language.md`, `event-storming.md`, `database-schema.md`). | Next: B6 (Wiring & gates). |
| B6 — Wiring & Gate 2 | 🔄 Local Gate 2 done 2026-12-16; awaiting live `dev` deploy & smoke tests §2E: SAM `services-template.yaml` (61 HTTP routes, 13 Lambdas, 6 schedules, 14 alarms, `FamilyLedgerWorkerRole` / `FamilyLedgerFxFetcherRole`), runbook §4.4C, `smoke-tests.md` §2E, Bash/PowerShell `env`/`gates`/`deploy` synced (`EXPECTED_MIGRATIONS=48`, `EXPECTED_TESTS_PASSED=772`, `EXPECTED_TESTS_IGNORED=91`, `EXPECTED_PG_PASSED=91`), [`sprint-6-gate-2-checklist.md`](../../deployment/sprint-6-gate-2-checklist.md) created, `planning_events_pg.rs` `ledger_attempts` `i16` decode fix. Gates: `fmt`/`clippy` 0 warnings; workspace `772 passed, 0 failed, 91 ignored` (`spec_traceability`, `module_boundaries`, `event_wire_format` green); PG16 `91 passed, 0 failed` across 5 suites (48 migrations / 30 async indexes); `domain` coverage `debt/repayment/mod.rs` `96.01%`, `fx/mod.rs` `99.25%` (`target/llvm-cov-domain-summary.txt`); `sam validate --lint` 3/3 valid; 11 ARM64 Lambda packages → 15 `bootstrap` binaries built; 2-axis code review passed. | Remaining: run [`sprint-6-gate-2-checklist.md`](../../deployment/sprint-6-gate-2-checklist.md) §§6–11 against live AWS `dev` and decide W0. |
| U0–U4 | ✅ Done 2026-12-16 (all U0–U4 slices complete): Interactive mocks M14–M20 approved; `--font-mono`, Sprint 6 RBAC (`view_recurring`, `view_goals`, `ManageRecurring`, `ManageBudget`, `ManageGoals`, `ContributeToGoal`), `API_ERROR_CODES` with lazy-loaded RU dictionary and CLDR plurals; shared cross-context Zod lookups (`category-lookup`, `loan-lookup`, `recurring-lookup`); U1 `/workspace/recurring` list/dialogs/history + `LoanDetail` linked insurance & paid-off review (`S6-P0-15`); U2 `/workspace/budget` month switcher, draft seeding/edit/approval, Pending Owner Approval banner, missing-FX warnings + `RepaymentPlanner` Monthly Budget TDS default (`budget_active`/`budget_draft`/`request`), `EXTRA_BUDGET_REQUIRED` handling, and `debt_service_cost` column; U3 `/workspace/goals` portfolio grid, status filter (`appRadioGroup`), KPI cards, hex accent border, create/edit/cancel/delete goal dialogs (`GoalFormDialog`, `DeleteGoalDialog`), contribution recording with `idempotency_key` retry reuse (`RecordContributionDialog`), cursor-paginated contribution history, `SG-32` Child contribution & `SG-33` Child source-account-scoped reversal, and unprivileged-`Guest` `/accounts` fetch gating. Gates: `pnpm lint` 0 errors; `pnpm test` `76` files / `371` tests passed; `pnpm build` 0 warnings (`Initial total` `444.34 kB`, `loan-detail` `46.73 kB`, `repayment-planner` `42.82 kB`, `monthly-budget` `33.47 kB`, `recurring-list` `26.92 kB`, `goals-list` `26.56 kB`, `messages-ru` lazy chunk `102.89 kB`); 2-axis code review (Axis A & Axis B) passed with all Important/Minor findings resolved. | Live deploy + Gate 2 §2E smoke tests remain manual on AWS `dev`. |
