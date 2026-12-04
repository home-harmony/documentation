# FamilyLedger — Sprint 4 Execution Plan (Debt Planner: Loans, Loan Payments, Credit Card Linking & Payoff Engine)

- **Status**: 📝 **Draft — awaiting human review of Phase 0 decisions (`S4-P0-1` – `S4-P0-15`)**
- **Branch**: `feat/sprint-4` (across `documentation/`, `backend/`, `frontend-web/`), cut from `main` **after** Sprint 3 is closed (Workstream 0)
- **Target Duration**: 3 weeks per [`sprint-roadmap.md`](../sprint-roadmap.md) — see `S4-P0-1` for the capacity problem
- **Governing ADRs**:
  - [`ADR-0007`](../../decisions/0007-loan-kind-dictionary.md) — Loan Kind dictionary (system + family rows)
  - [`ADR-0008`](../../decisions/0008-loan-payment-child-entity.md) — `LoanPayment` child entity, split invariant
  - [`ADR-0009`](../../decisions/0009-event-driven-loan-payment-ledger.md) — Event-driven loan payment ledgerization
  - [`ADR-0014`](../../decisions/0014-credit-card-explicit-loan-link.md) — Credit card ↔ loan explicit link
  - [`ADR-0005`](../../decisions/0005-decimal-precision-money.md), [`ADR-0006`](../../decisions/0006-account-balance-snapshot.md) (watermarked revision), [`ADR-0011`](../../decisions/0011-multi-family-membership.md), [`ADR-0012`](../../decisions/0012-immutable-ledger-transactions.md), [`ADR-0015`](../../decisions/0015-multi-currency-live-exchange-rates.md), [`ADR-0017`](../../decisions/0017-cdc-and-event-publishing-strategies.md), [`ADR-0019`](../../decisions/0019-declarative-test-specifications.md), [`ADR-0020`](../../decisions/0020-atomic-aggregate-update-port.md), [`ADR-0022`](../../decisions/0022-frontend-web-structure-and-styling.md)

---

## 1. Where we are (review of Sprints 1–3)

| Sprint | Roadmap scope | Actual state (2026-12-03) |
| :--- | :--- | :--- |
| **S1** | AWS infra, DSQL schema (34 migrations), EventBridge bus, Rust workspace, `migrate_runner` | ✅ Done. All 18 tables exist, **including the four `debt_*` tables** Sprint 4 needs (`debt_loan_kinds`, `debt_loans`, `debt_loan_payments`, `debt_repayment_plans`) and their indexes. |
| **S2** | Identity & Family, multi-family `X-Family-Id`, RBAC, 3-stack SAM, Angular SPA | ✅ Done and merged to `main`. `Permission::ViewLoans` already exists; the SPA already shows a permission-gated "Debt Planner" placeholder (`AppShell.showDebtPlaceholder`). |
| **S3** | Payment Accounts, snapshots, immutable ledger, FX transfers, keyset pagination, EventBridge publishing | 🟡 **Not closed.** See below. |

### Sprint 3 — what is done

- **Backend B0–B6**: `accounts_service`, `ledger_service`, 24 HTTP routes, 43 migrations / 20 async indexes, `VO`/`AU`/`AC-01..14`/`LD-01..18` specs, direct EventBridge publishing (no consumers yet).
- **Option C (capabilities)**: `LD-21`, `LD-25..27` implemented (fix-plan `R3` included). `LD-27` already blocks amend/delete of `LoanPayment` ledger rows with `422 CANNOT_MUTATE_LOAN_PAYMENT` — "loan payments change only through the Debt context", which Sprint 4 must now provide.
- **Frontend U0–U5**: shipped in `frontend-web` (`7450556`, `dfb082f`, `26e916e`, follow-ups). `shared/services/accounts-lookup.ts` already exists for cross-feature account pickers.

### Sprint 3 — what is still open (blocks Sprint 4)

> **Update 2026-12-04:** G1, G2 and G4 are closed on `feat/sprint-3`. Spec gate green, `R1`–`R10` implemented, `snapshot_worker` + SQS/DLQ/schedules in `services-template.yaml`, 47 migrations / 24 indexes, 397 tests passing, docs synced. G3 (workstation gates + dev deploy, with a one-time schema recreate per runbook §4.4) and G5 (merge) remain.

| # | Gap | Evidence | Why it blocks Sprint 4 |
| :--- | :--- | :--- | :--- |
| G1 | **Backend CI gate is red.** `AC-15..21` and `LD-19..20, LD-22..24` are `Approved` with no tests; tests still cite `Deprecated` `AC-13`/`AC-14`. | `cargo test -p domain --test spec_traceability` → 1 failed (14 violations), run 2026-12-03 | Every Sprint 4 slice gate starts with `cargo test --workspace`. |
| G2 | **Fix plan `R1`, `R2`, `R4`–`R10` not implemented** (watermarked snapshots, single-transaction balance read, richer events, `snapshot_worker`, error-mapping exhaustiveness). | No `as_of` column in migrations; `_ =>` arms still in `api/src/errors.rs:129,165`; events in `domain/src/events/mod.rs` lack `R5` fields | Sprint 4 adds the **first event consumers** and a new writer of ledger rows (loan payments). Building them on the old event payloads and the old balance formula repeats the R1/R2 bug class. `snapshot_worker` (EventBridge → SQS → Lambda) is the template both Sprint 4 consumers reuse. |
| G3 | Workstation gates never run: Layer 2a PG16 suite (40 tests), `sam validate --lint`, ARM64 builds, dev deploy + smoke tests. | `sprint_3_plan.md` Phase 1 DoD last box unchecked | Sprint 4 adds ~2 Lambdas, 2 queues and EventBridge rules on top of an unverified stack. |
| G4 | Docs out of date: roadmap does not mark S3 done; `sprint_3_plan.md` tracker says Phase 2 "Not Started" although U0–U5 shipped. | `sprint-roadmap.md`, `sprint_3_plan.md` §5 | Planning hygiene. |
| G5 | `feat/sprint-3` not merged to `main` in any of the three repos. | `git branch` in each repo | Sprint 4 branch base. |

---

## 2. Sprint 4 goal & execution structure

Deliver the **Debt Planner** bounded context end-to-end (backend + web UI):

- **Loan registry** with system + family **loan kinds** (ADR-0007).
- **Loan payments** as a child entity with the `principal + interest == amount` invariant (ADR-0008), ledgerized asynchronously as `loan_payment` ledger rows (ADR-0009), plus a way to **reverse** a wrong payment (the ledger refuses, `LD-27`).
- **Credit-card loans** explicitly linked to a `CreditCard` account (ADR-0014), whose balance always matches the card.
- **Payoff engine**: Avalanche / Snowball month-by-month simulation with rollover of freed payments, `DebtServiceCost` hook for Sprint 5 insurance, ≥ 95 % line coverage on the engine.
- **Angular `features/debt/`** slice: portfolio, loan detail & payments, loan kinds, repayment planner.

```mermaid
flowchart TD
    W0["Workstream 0: Close Sprint 3\n(fix plan R1–R10, spec gate green,\nsnapshot_worker, workstation gates, merge)"]
    G00{"Gate 0: main green,\nS3 deployed to dev"}
    P0["Phase 0: Sprint 4 decisions S4-P0-1..15\nADR revisions, LN/LD specs as Draft"]
    G0{"Gate 1: decisions locked,\nADR revisions Accepted"}
    P1["Phase 1: Backend B0..B9"]
    G1{"Gate 2: clippy + test + PG16 +\nspec_traceability + coverage ≥95% +\nsam validate + ARM64 + review"}
    P2["Phase 2: Frontend U0..U4"]
    G2{"Gate 3: mocks approved +\npnpm lint/test/build + review"}
    W0 --> G00 --> P0 --> G0 --> P1 --> G1 --> P2 --> G2
```

Phase 0 is paper work and can run **in parallel** with Workstream 0 (different repos/files), but no Sprint 4 code starts before Gate 0.

---

## 3. Workstream 0 — Close Sprint 3 (blocking)

Follow [`sprint_3_phase1_review_fix_plan.md`](../sprint-3/sprint_3_phase1_review_fix_plan.md) §10 unchanged; it is already approved (D1–D7). Sprint 4 only adds the exit criteria.

| Step | Work | Est. |
| :--- | :--- | :--- |
| W0.1 | Fix-plan steps 1–2: blind tests for `AC-15..21`, `LD-19..20`, `LD-22..24`; retire `AC-13`/`AC-14` tests → **spec gate green**. `R8` (exhaustive error mapping, no `_ =>`). | 0.75 d |
| W0.2 | Fix-plan steps 3–5: `R1`, `R2`, `R4`, `R6`, `R10` (watermarked snapshots, single-tx balance read, forward rebuild), `R5` (event payloads), `R7`. | 2.5 d |
| W0.3 | Fix-plan step 6: `snapshot_worker` (EventBridge rule → Standard SQS + DLQ → Lambda, `ReportBatchItemFailures`, nightly sweep, month-end close). **Extract the SQS batch-consumer harness into `infrastructure::events::consumer`** so Sprint 4 consumers reuse it (see `S4-P0-12`). | 1 d |
| W0.4 | Fix-plan steps 7–8: PG16 suite incl. T12–T16, data check, code review. | 1.25 d |
| W0.5 | Workstation/AWS gates: `cargo sqlx prepare`, `sam validate --lint` (3 templates), `cargo lambda build --release --arm64` (6 Lambdas incl. `snapshot_worker`), deploy to dev, run [`smoke-tests.md`](../../deployment/smoke-tests.md). | 0.5 d |
| W0.6 | Docs: mark S3 ✅ in `sprint-roadmap.md`, fix the `sprint_3_plan.md` tracker (Phase 2 done), merge `feat/sprint-3` → `main` in all three repos, cut `feat/sprint-4`. | 0.25 d |

**Gate 0 exit**: `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (incl. `spec_traceability`) and the PG16 suite green on `main`; dev stack deployed and smoke-tested; fix-plan §13 DoD all checked.

---

## 4. Phase 0 — Decisions (human gate)

Each row names the gap in today's docs/ADRs, the options, and the recommended default (`➡️`). Items marked **ADR rev.** need a `Proposed` revision note on that ADR, accepted by the human, like ADR-0006/0012/0015 in Sprint 3.

| ID | Topic & gap | Options | Recommended (`➡️`) |
| :--- | :--- | :--- | :--- |
| **`S4-P0-1`** | **Capacity.** Workstream 0 ≈ 6.25 d. Sprint 4 backend ≈ 15 d, frontend ≈ 7 d (§5, §6). Total ≈ 28 dev-days vs. a 3-week sprint. | **A.** Keep 3 weeks, apply the cut line in §8 (stretch items move to Sprint 5). **B.** Extend Sprint 4 to 4 weeks and shift S5–S7 by one week. **C.** Treat Workstream 0 as "Sprint 3.5" (1 week) and keep Sprint 4 at 3 weeks with full scope. | ➡️ **C** — it is honest about the slip (S3 was never closed) and keeps Sprint 4 scope coherent. Fall back to **A** if the beta date is fixed. |
| **`S4-P0-2`** | **Linked credit-card loan balance (ADR-0014). ADR rev.** ADR-0014 keeps `debt_loans.balance_value` in sync by a consumer doing `balance += amount` on `TransactionRecorded`, ignoring `reversal`. That design (1) double-counts on SQS at-least-once redelivery, (2) ignores `TransactionDeleted` and amendments (the `Reversal` is ignored but the `Corrected` row is added → drift), (3) ignores refunds/transfers *into* the card, (4) puts every card swipe on one hot `debt_loans` row (OCC), (5) is order-sensitive. This is the same counter-drift class as Sprint 3 `R1`/`R2`. | **A. Derive** the linked loan balance from the card account's ledger-derived balance at read time: `loan.current_balance = max(0, −card.current_balance)`, via a cross-context read port that reuses the Sprint 3 single-transaction balance read (`R10`). No sync consumer, no `CreditCardSpendingUpdatedLoanBalance` event. **B.** Keep the counter and harden it (processed-event table, handle delete/reversal/inbound legs). | ➡️ **A**. Exact, idempotent, order-independent, zero OCC hot row, and consistent with the watermarked-snapshot model. `balance_value` on a linked loan is written only at link/unlink time (frozen value after unlink). Revolving linked loans never auto-transition to `PaidOff`. |
| **`S4-P0-3`** | **Shape of the ledger row for a loan payment (ADR-0009). ADR rev.** ADR-0009 only says `kind='loan_payment'`, `source_account_id`, `amount`. Unspecified: destination, currency, business date, which events the ledger emits. | **A.** `loan_payment` row: `source_account_id` = payer account (required, non-credit-card or a different card), `amount` = full payment (`PositiveMoney`), `destination_account_id` = the linked card for a linked CC loan, otherwise `None`; `category_id = None`; `idempotency_key = payment_id`; `occurred_at = paid_at 12:00:00Z` (stays on the same calendar date for UTC−12…UTC+11); `recorded_by` = the member who recorded the payment (carried in the event). Ledger emits **`TransactionRecorded`** (so `snapshot_worker` rebuilds) **and** `LoanPaymentLedgerized`. `POST /transactions` with `kind = loan_payment` stays `422`. **B.** Model a CC payment as a `Transfer` instead of `loan_payment`. | ➡️ **A**. With `S4-P0-2 A`, paying the card raises the card balance and the linked loan balance drops by itself — no double accounting. |
| **`S4-P0-4`** | **Cross-currency loan payments** (e.g. EUR loan paid from an MDL account — common in Moldova). Ledger dual-amount rules (ADR-0015) are keyed to a *destination account*; a non-linked loan has none. Rates arrive in Sprint 5. | **A.** Sprint 4: payer account currency **must equal** loan currency (`422 CURRENCY_MISMATCH`); cross-currency loan payments in Sprint 5 with the FX fetcher. **B.** Add `source_amount` now and store a dual-amount `loan_payment` row. | ➡️ **A**. Add to Sprint 5 backlog explicitly. Workaround: transfer MDL→EUR account first (already supported), then pay from EUR. |
| **`S4-P0-5`** | **Correcting a wrong loan payment.** `LD-27` blocks ledger amend/delete of `loan_payment` rows; nothing in ADR-0008/0009 or the API lets the Debt context undo one. | **A.** `POST /loans/{id}/payments/{payment_id}/reverse` — only the **latest** non-reversed payment (keeps the `remaining_balance` chain valid). Restores `balance += principal_portion`, reopens `PaidOff → Active`, sets `reversed_at`/`reversed_by`, emits `LoanPaymentReversed`. Ledger consumer writes a `Reversal` (`amendment_of_id` = the `loan_payment` row, deterministic key via `derive_reversal_idempotency_key`) and emits `TransactionReversed`. If the original is not ledgerized yet, the consumer fails the message and SQS retries until it is. **B.** Allow reversing any payment and recompute the chain. **C.** No correction in Sprint 4. | ➡️ **A**. Small, and without it a typo is permanent. |
| **`S4-P0-6`** | **Authorization.** Only `Permission::ViewLoans` exists; ADR-0007 says "Owner or Member" for kinds; nothing says who records payments. | **A.** No new permission. Read (`/loans*`, `/loan-kinds`, plan) = `ViewLoans` (Owner/Member by default, Guest if granted, Child denied). Write (loans, kinds, plan generate) = `Owner`/`Member` only. Recording/reversing a payment additionally requires ledger rights on the payer account: `RecordAnyTransaction`, or `RecordOwnTransactions` + owns the account (`LD-21` semantics). New `DomainAction::{AccessLoans, ManageLoans}` in `action_policy`. **B.** Add a 9th `ManageLoans` permission grantable to Guests. | ➡️ **A** (two-way door; `ManageLoans` can be added later without migration since permissions are JSON). |
| **`S4-P0-7`** | **Loan kind seeding & management (ADR-0007). ADR rev.** ADR-0007 says seed rows "in the schema migration", but `migration_invariants.rs` bans DML in `.sql` files. `UNIQUE (family_id, code)` does not dedupe `NULL` family rows. API lists only `GET`/`POST`. | **A.** Idempotent Rust seeder in `migrate_runner` with **deterministic UUIDs** (same pattern as system categories, `P0-4` of Sprint 3). Add `PUT`/`DELETE /loan-kinds/{id}` for family kinds (soft delete; historical loans keep their FK); system kinds read-only (`409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`). Family kind `code` is server-generated (`custom_<uuid-v7 hex prefix>`), not user input. Only system `credit_card` kind may be linked to an account. | ➡️ **A**. |
| **`S4-P0-8`** | **Loan money model & VOs. ADR rev. (ADR-0008 sample code).** ADR-0008 sample uses `Uuid::new_v4()`, plain `Money`, and `Utc::now()` inside the aggregate. `annual_interest_rate NUMERIC(8,6)` stored as a percent caps APR at 99.999999 %, too low for payday loans (ADR-0007 motivation). | **A.** IDs `LoanId`/`LoanKindId`/`LoanPaymentId`/`RepaymentPlanId` = UUID v7, minted in Rust. `principal`, `monthly_payment`: `PositiveMoney`; `current_balance`: `Money` (≥ 0); all three **same currency** (`422 CURRENCY_MISMATCH`). Payment: `amount: PositiveMoney`, portions `Money` (≥ 0), `principal + interest == amount` (`422 INVALID_PAYMENT_SPLIT`), `principal_portion ≤ current_balance` (`422 LOAN_OVERPAYMENT`). `AnnualInterestRate` stored as a **fraction** (`0.2499`; max `9.999999` = 999.9999 %), sent on the wire as a percent string `annual_interest_rate_percent: "24.99"`, converted with `Decimal` only. Clock injected (`record_payment_at(…, now)`), matching Sprint 3 style. VOs: `LoanName` (1..=200), `LenderName` (1..=200, optional), `LoanKindName` (1..=200). | ➡️ **A**. |
| **`S4-P0-9`** | **Loan lifecycle & editable fields.** Not specified anywhere. | **A.** Immutable after create: `principal`, currency, `opened_at`. Editable (`PUT`): `name`, `lender`, `loan_kind_id`, rate, `monthly_payment`, `next_payment_date`, `expected_payoff_date`, `linked_account_id`, `status ∈ {Active, Paused}` (`PaidOff` is set only by payments). `record_payment` advances `next_payment_date` by one month while it is `≤ paid_at`. Payments on a `Paused` or deleted loan → `409 LOAN_NOT_ACTIVE` / `410 LOAN_DELETED`. `PUT`/`DELETE` emit 0 events (as accounts). **Manual balance correction** for unlinked loans (`POST /loans/{id}/balance-adjustments`, `LoanBalanceAdjusted`) is **stretch** (§8). | ➡️ **A**. |
| **`S4-P0-10`** | **Linking rules (ADR-0014).** | **A.** Link requires: account active, `kind == CreditCard`, same currency as the loan, loan kind = system `credit_card`, and the account not linked to another non-deleted loan (`409 ACCOUNT_ALREADY_LINKED`, checked under OCC with `FOR KEY SHARE` on the account, like `DsqlAccountAccessReader`). Unlink freezes `balance_value` at the current derived value. Deleting the card account does not delete the loan; the derived balance stays readable. | ➡️ **A**. |
| **`S4-P0-11`** | **Payoff engine semantics.** The glossary defines the strategies but not the simulation. | **A.** Monthly simulation in the plan currency: `interest_m = round_half_even(balance × rate / 12, 2)`; every active loan gets its minimum (`DebtServiceCost`, capped at `balance + interest`); the **snowflake pool** = `extra_budget` + payments freed by paid-off loans goes to the target loan; target order — Avalanche: rate desc, balance asc, `loan_id`; Snowball: balance asc, rate desc, `loan_id` (deterministic). Baseline = minimum-only run, `interest_saved = baseline_interest − strategy_interest`. Guardrails: a loan whose minimum ≤ its monthly interest and gets no extra → `negative_amortization: true` in the result; horizon cap **600 months** (`422 PLAN_HORIZON_EXCEEDED` only if nothing pays off at all; otherwise report unpaid loans). `Paused` loans excluded. `DebtServiceCost(loan) = monthly_payment + Σ linked obligations` through a port that returns `0` until Sprint 5 (`LinkedObligationsReader`). `extra_budget` is user input (True Disposable Surplus needs Sprint 5 budgets). | ➡️ **A**. |
| **`S4-P0-12`** | **Event consumer architecture.** No consumer exists yet; `DomainEvent` is only `Serialize`. | **A.** Pattern from `snapshot_worker`: EventBridge rule (`detail-type` filter) → **Standard SQS + DLQ** (maxReceiveCount 5) → Lambda with `ReportBatchItemFailures`. `DomainEvent: Deserialize`, `detail-type` carries a version suffix (`LoanPaymentRecorded.v1`). Consumers live as a **second `[[bin]]` in the owning service crate** (`ledger_service/src/bin/ledger_events.rs`, `debt_planner_service/src/bin/debt_events.rs`) so each context owns its consumers; one CloudWatch alarm per DLQ. All handlers idempotent by construction (ledger: `UNIQUE (family_id, idempotency_key)`; debt: `UPDATE … SET linked_transaction_id = $1 WHERE id = $2 AND linked_transaction_id IS NULL`). **B.** Separate crates per consumer (like `snapshot_worker`). | ➡️ **A**. Debt service validates the payer account **synchronously** (`AccountAccessReader`) before accepting a payment, so the async ledger step almost never fails; a failure lands in the DLQ with an alarm and the payment shows "pending ledger" in the UI. |
| **`S4-P0-13`** | **Plan persistence & staleness.** `debt_repayment_plans` has no way to tell whether a stored plan matches today's loans; event-storming says `LoanRegistered` regenerates the plan, but generation needs a user-chosen `extra_budget`. | **A.** No auto-regeneration. `POST /loans/repayment-plan/generate` computes, stores and returns; `GET /loans/repayment-plan?strategy=` returns the latest stored plan plus `is_stale`, computed by comparing a stored **`portfolio_hash`** (SHA-256 over sorted `(loan_id, balance, rate, monthly_payment, status)`) with the current one. **B.** Compute on every `GET`, no storage. | ➡️ **A** (keeps the documented API; the pure engine is cheap, so a `?preview=true` live compute is trivial to add). Rename to `/debt/repayment-plan` is *not* needed: static Axum routes win over `/loans/{id}` — pin it with a handler test. |
| **`S4-P0-14`** | **Multi-currency portfolios.** `exchange_rates` stays empty until Sprint 5. | **A.** Plan currency = family `home_currency`; `extra_budget` must be in it; loans in other currencies are converted with the latest stored rate (`ExchangeRateReader`); any missing pair → `422 EXCHANGE_RATE_UNAVAILABLE` listing the pairs. Single-currency families work today. **B.** One plan per currency group. | ➡️ **A**. |
| **`S4-P0-15`** | **Schema deltas & migration style.** Missing columns: who paid from which account, reversal markers, plan staleness, plan lookup index. | **A.** Additive 1-DDL-per-file migrations (dev already has data from S3 deploys): `debt_loan_payments` + `source_account_id UUID`, + `recorded_by UUID`, + `reversed_at TIMESTAMPTZ`, + `reversed_by UUID`; `debt_repayment_plans` + `portfolio_hash CHAR(64)`, + `plan_currency CHAR(3)`; `CREATE INDEX ASYNC idx_repayment_plans_family ON debt_repayment_plans (family_id, strategy, generated_at)`; `CREATE INDEX ASYNC idx_loans_linked_account ON debt_loans (family_id, linked_account_id)`. Update `migration_invariants.rs` counts and `database-schema.md` in the same commit. **B.** Edit the original `create_debt_*` files directly (fix-plan precedent) — needs a dev DB reset. | ➡️ **A**. |

### Phase 0 deliverables (Gate 1)

- [ ] `S4-P0-1` – `S4-P0-15` decided with the human.
- [ ] `Proposed` revision notes on ADR-0007 (seeder, kind management), ADR-0008 (UUID v7, VO types, clock, overpayment), ADR-0009 (row shape, reversal flow, consumer pattern), **ADR-0014 (derived balance replaces the sync consumer)** — accepted by the human.
- [ ] `ubiquitous-language.md` (`LinkedCreditCard` wording, `LoanPaymentReversal`, `SnowflakePool`, `NegativeAmortization`), `bounded-contexts.md` §4, `event-storming.md` (drop `CreditCardSpendingUpdatedLoanBalance`; add `LoanPaymentReversed`, consumer table), `api-design.md` §2.5 (full request/response/error tables), `database-schema.md` synced.
- [ ] `backend/specs/domain/loan-repayment.md` created; `LN` prefix moved from *Planned* to active in `specs/README.md`; all rules below drafted as **`Status: Draft`**, approved **slice by slice** in Phase 1 (keeps `spec_traceability` green — the Sprint 3 trap from G1).

| Rule range | Topic | Format | Slice |
| :--- | :--- | :--- | :--- |
| `VO-19..22` | `LoanName`, `LenderName`, `LoanKindName`, `AnnualInterestRate` (percent ↔ fraction, bounds) | `P` | B0 |
| `FM-33..34` | `AccessLoans` / `ManageLoans` action policy across Owner/Member/Child/Guest | `T` | B0 |
| `LN-01..05` | Loan kinds: seed visibility, family scoping, system read-only, soft delete, credit-card kind | `T` | B1 |
| `LN-06..12` | Loan registry: currency consistency, immutable fields, status transitions, delete | `T` | B2 |
| `LN-13..20` | `record_payment`: split invariant, overpayment, currency, payoff, `next_payment_date`, payer-account rules | `T` | B3 |
| `LD-28..30` | Ledger: `loan_payment` row built only from `LoanPaymentRecorded`, idempotent replay, `POST /transactions` rejects `loan_payment` | `T` | B4 |
| `LN-21..24` | Credit-card link rules, derived balance formula, unlink freeze | `T` | B5 |
| `LN-25..28`, `LD-31` | Payment reversal (latest only, balance restore, reopen) and ledger `Reversal` of a `loan_payment` | `T` | B6 |
| `LN-29..40` | Engine: ordering, rollover, interest rounding, horizon, negative amortization; properties (balances never negative, `Σ principal paid == starting balance` for paid-off loans, plan deterministic, Avalanche total interest ≤ Snowball on same inputs *with rounding tolerance*) | `T` + `P` | B7 |
| `LN-41..43` | Plan persistence, `is_stale`, FX conversion / `EXCHANGE_RATE_UNAVAILABLE` | `T` | B8 |

---

## 5. Phase 1 — Backend (`debt_planner_service` + consumers)

### Target architecture

```mermaid
flowchart LR
    APIGW["API Gateway\n(Cognito JWT + X-Family-Id)"]
    Debt["debt_planner_service (NEW)\n/loan-kinds*, /loans*, /loans/repayment-plan*"]
    Ledger["ledger_service"]
    Acc["accounts_service"]
    DSQL[("Aurora DSQL")]
    Bus["EventBridge bus"]
    QL["SQS ledger-events + DLQ"]
    QD["SQS debt-events + DLQ"]
    QS["SQS snapshot-events + DLQ (Workstream 0)"]
    LE["ledger_events (NEW bin)"]
    DE["debt_events (NEW bin)"]
    SW["snapshot_worker"]

    APIGW --> Debt & Ledger & Acc
    Debt --> DSQL
    Debt -- "read port: payer account access,\nlinked card derived balance" --> DSQL
    Debt -->|"LoanRegistered, LoanKindCreated,\nLoanPaymentRecorded, LoanPaymentReversed, LoanPaidOff"| Bus
    Bus -->|"LoanPaymentRecorded / LoanPaymentReversed"| QL --> LE
    LE -->|"INSERT loan_payment / Reversal"| DSQL
    LE -->|"TransactionRecorded / TransactionReversed,\nLoanPaymentLedgerized"| Bus
    Bus -->|"LoanPaymentLedgerized"| QD --> DE
    DE -->|"SET linked_transaction_id"| DSQL
    Bus -->|"Transaction*"| QS --> SW
```

### Slices

Per-slice rhythm (unchanged from Sprint 3): human approves that slice's `Draft` rules → blind 1:1 tests → domain → `Dsql*` + PG16 Layer 2a → Axum `oneshot()` Layer 2b (7-actor RBAC matrix, `SpyPublisher`) → docs sync → 2-axis code review.

| Slice | Deliverables | Endpoints / artifacts | Tests | Est. | Blocked by |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **B0** | **Prefactoring.** Approve `VO-19..22`, `FM-33..34`. VOs + IDs (`S4-P0-8`); `DomainAction::{AccessLoans, ManageLoans}`; Sprint 4 `DomainEvent` variants (`LoanRegistered`, `LoanKindCreated`, `LoanPaymentRecorded{…, recorded_by, source_account_id, destination_account_id, paid_at}`, `LoanPaymentReversed`, `LoanPaymentLedgerized`, `LoanPaidOff`) + `Deserialize` + versioned `detail-type`; `DomainError` variants + **exhaustive** RFC 9457 mapping; ports (`LoanKindRepository`, `LoanRepository`, `RepaymentPlanRepository`, `LinkedAccountBalanceReader`, `LinkedObligationsReader`); migrations (`S4-P0-15`) + `migration_invariants` counts; loan-kind seeder in `migrate_runner` with deterministic UUIDs. | `domain/src/**`, `api/src/errors.rs`, `infrastructure/src/seed.rs`, `backend/migrations/*` | `vo_value_objects`, `fm_family_rbac`, `migration_invariants`, seeder PG16 idempotency (run twice → same rows) | 1.5 d | Gate 1 |
| **B1** | **Loan kinds.** Approve `LN-01..05`. `LoanKind` entity, `DsqlLoanKindRepository` (system ∪ family, `BEGIN READ ONLY`), scaffold `lambdas/debt_planner_service` (Axum, `AuthClaims`, same layout as `ledger_service`). | `GET/POST /loan-kinds`, `PUT/DELETE /loan-kinds/{id}` | `ln_loan_repayment` L1; PG16 repo; L2b RBAC matrix, `409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`, `410` | 1 d | B0 |
| **B2** | **Loan registry (unlinked loans).** Approve `LN-06..12`. `Loan` aggregate (create/update/soft-delete), `DsqlLoanRepository` (ADR-0020 atomic update port, OCC `FOR UPDATE`), `LoanRegistered`. Response DTO includes `balance_source: "manual"`, kind name (join), `annual_interest_rate_percent`. | `POST/GET /loans`, `GET/PUT/DELETE /loans/{id}` | L1 aggregate; PG16 OCC concurrent update; L2b `400/403/404/409/410/422` | 2 d | B1 |
| **B3** | **Loan payments (debt side).** Approve `LN-13..20`. `Loan::record_payment_at` → `LoanPayment` child (ADR-0008), payoff → `LoanPaidOff`, `next_payment_date` advance, `suggested_split(amount)` pure fn (interest = `balance × rate/12` rounded, rest principal). Payer account validated synchronously via `AccountAccessReader` (active, currency, ownership for `RecordOwnTransactions`). Idempotency `(family_id, idempotency_key)` replay `201→200` / `409 IDEMPOTENCY_CONFLICT` (same contract as ledger). Payment response has `ledger_status: "pending" \| "ledgerized"`. | `POST /loans/{id}/payments`, `GET /loans/{id}/payments` (keyset, `ADR-0002`), `suggested_next_payment` on `GET /loans/{id}` | L1 split/overpayment/payoff; PG16 concurrent payments on one loan (one `201`, one OCC retry, balance exact); L2b replay + RBAC | 2 d | B2 |
| **B4** | **Ledgerization choreography (ADR-0009).** Approve `LD-28..30`. `Transaction::record_loan_payment_at` (only constructor for `LoanPayment`), `ledger_events` bin (`LoanPaymentRecorded` → insert row with `idempotency_key = payment_id` → publish `TransactionRecorded` + `LoanPaymentLedgerized`), `debt_events` bin (`LoanPaymentLedgerized` → set `linked_transaction_id`), shared consumer harness, SAM: 2 rules, 2 queues + DLQs, alarms. | 2 Lambda bins, `services-template.yaml` | PG16 end-to-end: payment → ledger row → link; duplicate delivery ×3 → 1 row, 1 link; out-of-order `Ledgerized` before payment row visible → retry then success; account balance (Sprint 3 read) reflects the payment | 2.5 d | B3, Gate 0 (`snapshot_worker` harness) |
| **B5** | **Credit-card linking (ADR-0014 rev.).** Approve `LN-21..24`. Link/unlink in `PUT /loans/{id}` and `POST /loans`; `DsqlLinkedAccountBalanceReader` reusing the single-transaction balance read; linked payments set `destination_account_id = card`; responses expose `balance_source: "linked_account"` and `linked_account_id`. | `POST/PUT /loans`, `GET /loans*` | L1 link rules; PG16: card expense → loan balance up; card refund → down; amend/delete card expense → exact; loan payment to card → down; unlink freeze | 1.5 d | B4 |
| **B6** | **Payment reversal.** Approve `LN-25..28`, `LD-31`. `Loan::reverse_latest_payment_at`, `LoanPaymentReversed`; `ledger_events` handles it with a `Reversal` row (`amendment_of_id` = loan_payment row) + `TransactionReversed`; retry if original not ledgerized yet. | `POST /loans/{id}/payments/{payment_id}/reverse` | L1 latest-only, reopen `PaidOff`; PG16 reverse-before-ledgerized race; L2b `409 PAYMENT_NOT_LATEST`, `409 PAYMENT_ALREADY_REVERSED` | 1.5 d | B4 |
| **B7** | **Payoff engine (pure domain).** Approve `LN-29..40`. `RepaymentPlanCalculator` in `domain/src/services/repayment/` (`simulate`, `Strategy`, `MonthlyProjection`, `LoanPayoffSummary`, `PlanSummary`), baseline run, guardrails, `DebtServiceCost` input. No I/O. | `domain/src/services/repayment/*` | Table tests with hand-computed fixtures (2–3 loans, known payoff months); `proptest` properties; **`cargo llvm-cov -p domain` ≥ 95 % lines on `services/repayment`** | 2.5 d | B0 (parallel with B1–B6) |
| **B8** | **Plan API.** Approve `LN-41..43`. `POST /loans/repayment-plan/generate {strategy, extra_budget}` → compute (linked loans use derived balance, FX conversion `S4-P0-14`) → store with `portfolio_hash` → return; `GET /loans/repayment-plan?strategy=` latest + `is_stale`. | 2 endpoints | L2b route-precedence test (`/loans/repayment-plan` vs `/loans/{id}`), stale after payment, `EXCHANGE_RATE_UNAVAILABLE` | 1 d | B5, B7 |
| **B9** | **Wiring & gates.** Workspace member, `FamilyLedgerDebtPlannerServiceFunction` (+ 2 consumer functions) in `services-template.yaml`, `.sqlx` refresh, ARM64 builds, `sam validate --lint`, dev deploy + new smoke tests (register loan → pay → see ledger row → plan), docs sync (`api-design`, `database-schema`, deployment hub, SAM README), 2-axis code review. | SAM, `.sqlx/`, docs | All Gate 2 commands | 1 d | B6, B8 |

**Backend total ≈ 16.5 dev-days** (B7 can run in parallel with B1–B6).

### Phase 1 Definition of Done (Gate 2)

- [ ] All Sprint 4 `VO`/`FM`/`LN`/`LD` rules `Approved` with 1:1 blind tests; `spec_traceability` green.
- [ ] `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, PG16 suite (`cargo test -p infrastructure -- --ignored --test-threads=1`) green.
- [ ] Engine coverage ≥ 95 % (`cargo llvm-cov`), report attached to the PR.
- [ ] Consumers proven idempotent under duplicate and out-of-order delivery (PG16 tests) and each DLQ has an alarm.
- [ ] `sam validate --lint`, ARM64 builds for all Lambdas, dev deploy + smoke tests pass.
- [ ] Docs synced; 2-axis code review done.

---

## 6. Phase 2 — Frontend (`frontend-web/features/debt/`)

Same rules as Sprint 3: **UI mock approval gate** before each screen, zero JS float math on money **and rates** (percent strings formatted, never multiplied in JS), EN/RU parity, every new `error.code` localized, `features/debt` never imports `features/accounts` or `features/ledger` (use `shared/services/accounts-lookup.ts`).

| Slice | Deliverables | Tests | Est. | Blocked by |
| :--- | :--- | :--- | :--- | :--- |
| **U0** | Lazy `/workspace/loans` child route; `AppShell` placeholder → live link (`canViewLoans`); `WorkspaceStore` selector `canManageLoans` (Owner/Member); DTOs; Sprint 4 error codes EN/RU; shared `PercentDisplay`; ledger feed shows `loan_payment` rows with a "Loan payment" label and a route-string link to `/workspace/loans/:id` (no feature import). | RBAC selectors (4 roles + Guest `view_loans`), ESLint boundary, i18n parity | 1 d | Gate 2 (B9) |
| **U1** | **Loans portfolio** (`/workspace/loans`): cards/table by kind, balance via `MoneyDisplay`, rate, next payment date, status, linked-card badge, totals per currency. **Register/Edit/Delete dialogs** (kind combobox incl. custom kinds, credit-card link picker filtered to unlinked same-currency cards, immutable fields on edit). **Loan kinds dialog** (system read-only + family CRUD). | 4-role visibility, immutable fields, `409 ACCOUNT_ALREADY_LINKED`, `422` mapping | 2 d | U0 |
| **U2** | **Loan detail** (`/workspace/loans/:id`): metadata, balance source, payments history (keyset), "pending ledger" badge, **Record payment** dialog (pre-filled suggested split, `principal + interest == amount` validated with decimal strings, payer account picker, idempotency key per attempt), **Reverse latest payment** confirm dialog. | split validation without floats, idempotency key reuse on retry, reverse only on latest row, `409/410/422` | 2 d | U1 |
| **U3** | **Repayment planner** (`/workspace/loans/plan`): strategy toggle, extra-budget input, generate, side-by-side summary (minimum-only vs Avalanche vs Snowball: payoff date, total interest, interest saved), stacked-balance chart over months (`@tanstack/angular-charts`, lazy chunk), per-loan payoff order table, `is_stale` banner, negative-amortization warning, `EXCHANGE_RATE_UNAVAILABLE` message. | chart/table from server strings, stale banner, error states | 1.5 d | U2 |
| **U4** | Hardening: bundle budgets, CSP, a11y pass, 2-axis code review. | `pnpm lint && pnpm test && pnpm build` | 0.5 d | U3 |

**Frontend total ≈ 7 dev-days.**

### Phase 2 Definition of Done (Gate 3)

- [ ] Every new screen/dialog approved via interactive mock first.
- [ ] Zero float arithmetic on money or rates; amounts from backend decimal strings only.
- [ ] EN/RU 100 % key parity and 100 % Sprint 4 `error.code` coverage.
- [ ] `pnpm lint`, `pnpm test`, `pnpm build` (production budgets) green; code review done.

---

## 7. Risks & mitigations

| Risk | Mitigation |
| :--- | :--- |
| Sprint 3 carry-over eats Sprint 4 (G1–G5). | Workstream 0 is an explicit, time-boxed gate (`S4-P0-1`); no Sprint 4 code before Gate 0. |
| Linked-card balance drift (ADR-0014 counter design). | `S4-P0-2 A`: derive, don't count. PG16 tests cover amend/delete/refund on the card. |
| First async consumers: duplicates, reordering, poison messages. | Idempotent writes by unique keys, retry-until-ready for ordering, DLQ + alarm, PG16 duplicate/out-of-order tests (B4, B6). |
| Loan payment accepted but ledger step fails (account deleted in between). | Synchronous payer validation in B3; DLQ alarm; "pending ledger" visible in UI; runbook entry in deployment hub. |
| OCC contention on one loan row (two members paying at once). | `retry_on_occ` + `FOR UPDATE`; PG16 concurrency test in B3. Linked cards have no hot row (`S4-P0-2`). |
| Engine edge cases (negative amortization, rounding, 50-year horizons). | Hand-computed fixtures + property tests + ≥ 95 % coverage; deterministic tie-breaks. |
| `spec_traceability` broken by early approvals (happened in Sprint 3, G1). | Rules stay `Draft` until their slice starts; gate runs on every commit. |
| Cross-currency loan payments wanted now. | Explicit Sprint 5 backlog item (`S4-P0-4`); transfer-then-pay workaround documented in UI help text. |

---

## 8. Cut line (if `S4-P0-1` = A)

| Must (Sprint 4) | Stretch → Sprint 5 |
| :--- | :--- |
| B0–B5, B7, B8, B9; U0–U3 | B6 payment reversal *(only if users accept that a wrong payment needs an Owner-side workaround)* |
| Linked-card derived balance | Manual balance adjustments (`LoanBalanceAdjusted`) |
| Single-currency plans | Plan history list, `?preview=true` live compute |
| | U4 a11y polish beyond the gates |

---

## 9. Sprint 5 hand-offs created by this plan

- Cross-currency loan payments (`S4-P0-4`).
- `LinkedObligationsReader` real implementation from `recurring_payments.linked_loan_id` (ADR-0010) → `DebtServiceCost` includes insurance.
- True Disposable Surplus as a default `extra_budget` once budgets exist (ADR-0013).
- `LoanPaidOff` → notification consumer (Sprint 6).

---

## 10. Execution tracker

| Phase / Slice | Status | Notes |
| :--- | :--- | :--- |
| Workstream 0 — Close Sprint 3 | ⏳ Not started | Spec gate red as of 2026-12-03 (14 violations). |
| Phase 0 — Decisions `S4-P0-1..15` | 📝 Drafted | Awaiting human review. |
| Phase 1 — Backend `B0`–`B9` | ⏳ Not started | Blocked by Gate 0 and Gate 1. |
| Phase 2 — Frontend `U0`–`U4` | ⏳ Not started | Blocked by Gate 2. |
