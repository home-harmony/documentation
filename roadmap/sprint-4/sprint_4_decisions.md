# Sprint 4 — Phase 0 Decision Sheet (for approval)

- **Status**: ✅ **Decided by the human 2026-12-04 (updated 2026-12-08 after Dec 7–8 pre-implementation review; implementation-time decisions of 2026-12-09 recorded separately on [`sprint_4_implementation_decisions.md`](./sprint_4_implementation_decisions.md), see below)**
- **Answer (2026-12-04)**: "approve all recommended except P0-15: refactor all migrations because re-creating database schema is safe now. ADR-0023: accept option A. Sprint 5 decisions also approved."
  - Every row in §2 takes its ➡️ option, **except `P0-15` = B** (Sprint 4 columns written into the original `create_debt_loan_payments.sql`, dev schema re-created, no new migration files — total baseline count is **42** after Dec 7 `f1f4ca5`) *(superseded → 44 migrations / 26 async indexes after B9, in-place edits allowed pre-production, [`IMP-0`](./sprint_4_implementation_decisions.md))*.
  - ADR-0023 accepted (§3). Sprint 5 rows `P0-2`, `-10`, `-18` = A (§5).
  - ADR-0007/0008/0009 revision notes (§4) accepted by the human 2026-12-04 ("Accept all three").
- **Pre-implementation review alignments (2026-12-08)**: `"1: generic Money<S>, 2A: recommended, 2B: U0-A"`
  - **1 (`P0-8`)**: Unify monetary VOs into one generic `Money<S>` (`AnySign` / `NonNegative` / `Positive`) in `shared_kernel::money` with aliases `SignedMoney`, `NonNegativeMoney`, `PositiveMoney` (`422 NEGATIVE_AMOUNT` for `< 0` on `NonNegativeMoney`).
  - **2A (`P0-3`, `P0-5`)**: Omit `loan_id` from `LoanPaymentLedgerized` (`{ family_id, payment_id, transaction_id, occurred_at }`), and include `family_id` + `payment_id` on `LoanPaymentReversalLedgerized` so `debt_events` updates by `(family_id, id)`.
  - **2B (`P0-3`, `U0`)**: **`U0-A`** — carry `loan_name: LoanName` on `LoanPaymentRecorded` so `ledger_events` populates `Transaction.description` with the loan name, and link `loan_payment` rows in the Ledger feed to `/workspace/loans` when `workspaceStore.canViewLoans()` is `true` (plain badge otherwise).
- **Implementation-time decisions (2026-12-09)**: behaviours chosen during Slices B2–B9 (initial balance `> 0`, balance above principal, explicit `payment_due_day`, instalment/extra payment purpose, payment rights, `PaidOff` edits, `paid_at` range, ledger failure state, plan without payoff, …) were ratified separately on [`sprint_4_implementation_decisions.md`](./sprint_4_implementation_decisions.md) (`IMP-0`–`IMP-16`, "approve all recommended"). Where they differ from a row below (`P0-8` "`current_balance` ≥ 0", `P0-9` date advance), that sheet wins.
- **Source**: [`sprint_4_plan.md`](./sprint_4_plan.md) rev. 4, §4. This sheet only summarises; the plan row is the full text of each option.
- **Already decided**: `S4-P0-1` (4 weeks + Tier 1/Tier 2 cuts, ≈ 2.5 d overrun) and `S4-P0-13` (plan computed on demand in Sprint 4).
- **What Gate 1 needs from you**: 13 decisions (§2) *(corrected 2026-12-09 from "12": the overview table has 13 rows)*, ADR-0023 acceptance (§3), then acceptance of the ADR revision notes written from your answers (§4).

---

## 1. How to answer

Reply in one line. Examples:

- `approve all recommended` — every row in §2 takes its ➡️ option and ADR-0023 is accepted.
- `approve all recommended except P0-5: C, P0-16: B` — overrides per row.
- `approve all recommended; ADR-0023 later` — decisions locked, ADR acceptance held back.

I then record each answer in the plan (`✅ Decided 2026-12-04: …`), write the ADR revision notes as `Proposed`, and draft the `LN`/`LD`/`VO`/`FM` rules as `Draft`. Nothing is set to `Accepted` or `Approved` by me.

**Door type** — *one-way*: hard to undo once code ships (persisted data, event wire format, applied migrations). *Two-way*: can be changed later without data migration.

---

## 2. Decisions

### Overview

| ID | Question | ➡️ Recommended | Door | Needed by |
| :--- | :--- | :--- | :--- | :--- |
| `P0-3` | What ledger row does a loan payment produce? | **A** — `loan_payment` row, payer = source, no destination yet; ledger emits `TransactionRecorded` + `LoanPaymentLedgerized` | One-way (event + rows) | B0 |
| `P0-4` | Can a loan be paid from an account in another currency? | **A** — no, `422 CURRENCY_MISMATCH` until Sprint 5 | Two-way | B3 |
| `P0-5` | How is a wrong payment corrected? | **A** — reverse the latest payment only (stretch B6; *shipped in Sprint 4*) | One-way (events, columns) | B0 |
| `P0-6` | Who may manage loans and record payments? | **A** — reuse debt-read check; add only `FamilyMemberCapability::ManageLoans` | Two-way | B0 |
| `P0-7` | How are system loan kinds seeded and managed? | **A** — Rust seeder with fixed UUIDs; `PUT`/`DELETE` for family kinds | One-way (seed IDs) | B0 |
| `P0-8` | Money types, IDs, interest-rate storage | **A** — existing IDs; rate stored as fraction, sent as percent string | One-way (rate semantics, API) | B0 |
| `P0-9` | Which loan fields are editable; status rules | **A** — principal/currency/opened_at immutable; `Active ↔ Paused` by `PUT` | Two-way | B2 |
| `P0-11` | How does the payoff engine simulate? | **A** — monthly simulation, snowflake rollover, baseline, 600-month cap | Two-way (nothing stored) | B7 |
| `P0-12` | How are Debt events consumed; what if one is lost? | **A** — EventBridge → SQS + DLQ → bin in service crate; 15-min sweep | Two-way-ish (infra) | B4 |
| `P0-14` | Plans for families with loans in several currencies | **A** — convert to home currency; `422` if a rate is missing | Two-way | B8 |
| `P0-15` | Schema changes and migration style | ~~**A** — 6 additive 1-DDL migrations~~ → **✅ B decided**: edit `create_debt_loan_payments.sql` in place, re-create dev schema | One-way (applied migrations) | B0 |
| `P0-16` | Where the Debt code lives and what it may import | **A** — `domain/src/debt/`, reuses ledger read ports; engine imports kernel only | Two-way (refactor) | B0 |
| `P0-17` | Per-context or shared error/event enums? | **A** — keep shared root enums; goldens per new variant | Two-way | B0 |

Eight of thirteen are needed by B0 *(corrected 2026-12-09 from "Nine of twelve")*, so all are asked together. `P0-11` and `P0-14` could wait until week 2–3 if you want more time on the engine.

### Details

#### `P0-3` — Ledger row for a loan payment *(ADR-0009 revision)*

- **Gap**: ADR-0009 names only `kind`, `source_account_id`, `amount`. Destination, date, idempotency and emitted events are unspecified.
- **A ➡️**: payer account is the source; full amount; no destination in Sprint 4 (the linked card in Sprint 5); `idempotency_key = payment_id`; `occurred_at = paid_at 12:00Z`; ledger emits `TransactionRecorded` (so balances/snapshots update with no new code) and `LoanPaymentLedgerized`. `POST /transactions` keeps rejecting `loan_payment`. The event already carries `destination_account_id` so Sprint 5 does not change the wire format.
- **B**: model the payment as a `Transfer` — would need a destination account that unlinked loans do not have.
- **If you approve A**: account balances drop by the payment the moment it is ledgerized; the loan itself is not an account.

#### `P0-4` — Cross-currency loan payments

- **A ➡️**: payer account currency must equal loan currency. Workaround in the UI help text: transfer MDL→EUR first, then pay.
- **B**: add a dual-amount `loan_payment` now — needs FX rates, which arrive in Sprint 5.
- **Cost of A**: users with EUR loans and only MDL accounts must do two steps until Sprint 5.

#### `P0-5` — Correcting a wrong payment *(ADR-0009 revision; implementation is stretch B6)*

- **A ➡️**: `POST …/payments/{id}/reverse`, **latest non-reversed payment only**. Debt restores balance, `next_payment_date` and `Active` status; ledger writes a standalone `Reversal` row and a **new** `LoanPaymentReversalLedgerized` event (`TransactionReversed` is untouched — it describes amend pairs only).
- **B**: reverse any payment and recompute the whole `remaining_balance` chain — more work, more edge cases.
- **C**: no correction at all in Sprint 4 or its design.
- **Why decide now**: B0 adds the reversal event variants and the `reversed_*` columns even if B6 itself slips. Choosing **C** removes 2 events and 4 columns from B0 and leaves wrong payments permanent until the design is done. *(Precisely: the events `LoanPaymentReversed` and `LoanPaymentReversalLedgerized`; the columns `reversed_at`, `reversed_by`, `reversal_transaction_id` (reversal markers) and `prev_next_payment_date` (reversal restore data, read only by a reversal). `source_account_id` and `recorded_by` stay.)*

#### `P0-6` — Authorization

- **A ➡️**: reading reuses `Role::assert_debt_access` / `FamilyMemberCapability::ViewLoans` (Owner/Member; Guest with `ViewLoans`; Child denied). Writing loans/kinds needs new `FamilyMemberCapability::ManageLoans` (Owner/Member). Recording/reversing a payment also needs ledger rights on the payer account (`LD-21` rules via `ledger::authorize_account_recording`). Computing a plan is a read.
- **B**: a new grantable `ManageLoans` permission so a Guest could manage loans.
- **Note**: permissions are JSON, so B can be added later without a migration.

#### `P0-7` — Loan kind seeding and management *(ADR-0007 revision)*

- **Gap**: ADR-0007 says "seed in the migration", but migrations may not contain DML; the unique key does not dedupe system rows; the API has no edit/delete.
- **A ➡️**: idempotent Rust seeder in `migrate_runner` with fixed `Uuid::from_u128` IDs (same as system categories); `PUT`/`DELETE` for family kinds (soft delete); system kinds read-only (`409`); family kind `code` generated by the server.
- **One-way part**: the seeded UUIDs become permanent references from loans.

#### `P0-8` — Money model and value objects *(ADR-0008 revision)*

- **A ➡️**:
  - IDs as they already exist: `LoanKindId`/`LoanId` UUID v4, `LoanPaymentId` v7; no new ID types.
  - `principal`, `monthly_payment` positive; `current_balance` ≥ 0; same currency.
  - Payment split `principal + interest == amount`; principal ≤ balance (`422 LOAN_OVERPAYMENT`).
  - **Interest rate stored as a fraction** (`0.2499`), up to 999.9999 % in the existing `NUMERIC(8,6)` column; API uses a percent string `"24.99"`. Today's percent storage caps APR below 100 %, too low for payday loans.
  - Clock injected, no `Utc::now()` in the aggregate.
- **One-way part**: the rate semantics and the percent-string API field. No loan rows exist yet, so changing it now costs nothing.

#### `P0-9` — Loan lifecycle and editable fields

- **A ➡️**: `principal`, currency, `opened_at` immutable. `PUT` may change name, lender, kind, rate, monthly payment, dates and status `Active ↔ Paused`. `PaidOff` comes only from a payment and leaves only by reversal. `linked_account_id` rejected until Sprint 5. Payments on a paused/deleted loan → `409`/`410`. Manual balance correction is stretch.
- **Consequence**: a mistyped principal is fixed by deleting and re-creating the loan, which is painless only before any payment is recorded.

#### `P0-11` — Payoff engine semantics

- **A ➡️**: monthly simulation in the plan currency; interest rounded half-even to cents; every loan gets its minimum; the **snowflake pool** (`extra_budget` + payments freed by paid-off loans) goes to the target loan. Avalanche = highest rate first; Snowball = smallest balance first; deterministic tie-breaks. Baseline = minimums only → `interest_saved`. Flags negative amortization; 600-month cap; paused loans excluded. `extra_budget` is typed by the user (budgets arrive in Sprint 5).
- **Note**: nothing is stored, so the rules can be tuned later without migration.

#### `P0-12` — Event consumers and lost events *(ADR-0009 revision)*

- **A ➡️**: same pattern as `snapshot_worker`: EventBridge rule → SQS + DLQ (60 s visibility *(superseded by [`IMP-11`](./sprint_4_implementation_decisions.md): 180 s / 360 s)*, 5 receives) → Lambda. Consumers are a second binary in the owning service crate (`ledger_events`, `debt_events`). Handlers idempotent by unique keys. A **sweep every 15 min** republishes payments not ledgerized after 10 min; alarm after 1 h. UI shows "pending ledger" meanwhile.
- **B**: one crate per consumer — more boilerplate, no gain at this size.
- **C**: transactional outbox — closes the lost-event gap fully but needs an ADR-0017 revision; larger than Sprint 4 can carry.

#### `P0-14` — Multi-currency plans

- **A ➡️**: plan currency = family home currency; other loans converted at the latest stored rate; any missing rate → `422 EXCHANGE_RATE_UNAVAILABLE` listing the pairs. Because rates arrive in Sprint 5, **families with loans in two currencies get the error until then**.
- **B**: one plan per currency group — works today, but the strategies cannot compare across groups.

#### `P0-15` — Schema changes

- **A ➡️**: 6 additive migrations on `debt_loan_payments`: `source_account_id`, `recorded_by`, `prev_next_payment_date`, `reversed_at`, `reversed_by`, `reversal_transaction_id`. Rate column changes meaning only (fraction).
- **B**: edit the original `create_debt_*` files — needs a dev database reset.
- **If `P0-5` = C**: drop to 3 migrations (the `reversed_*` ones go). *(Corrected 2026-12-09: **2** migrations — `prev_next_payment_date` is reversal restore data and goes too, the same 4 columns as in `P0-5`; only `source_account_id` and `recorded_by` remain. Moot since `P0-5` = A and `P0-15` = B.)*

#### `P0-16` — Debt module placement *(ADR-0023 amendment)*

- **A ➡️**: new `domain/src/debt/`; reuses `ledger::{AccountAccessReader, ExchangeRateReader, FamilyCurrencyReader}` (edge `debt → ledger` already in ADR-0023); `ledger` never imports `debt`; the `LD-21` rights check becomes a public ledger function; `debt/repayment/**` may import only `shared_kernel` *(as implemented: plus the crate-root `errors` module, ADR-0023 amendment 2026-12-09)*, enforced in `module_boundaries.rs`.
- **B**: Debt owns copies of those ports — no `debt → ledger` edge, but duplicated SQL. Only worth it if Debt will become its own crate soon.

#### `P0-17` — Shared error and event enums

- **A ➡️**: keep `DomainError`/`DomainEvent` at the crate root; add a Debt block to each; golden JSON + `detail_type` test for every new event; existing goldens unchanged.
- **B**: split into per-context enums first (ADR-0023 phases 6–7), ≈ +2 d the plan cannot absorb.
- **C**: per-context enums for Debt only — two styles side by side.

---

## 3. ADR-0023 acceptance

> ✅ **Accepted by the human 2026-12-04 (option A)**; the amendments below are written into the ADR.

[`ADR-0023`](../../decisions/0023-domain-crate-bounded-context-modules.md) was still **`Proposed`**, although the refactor is merged and Sprint 4 is its first real use. It already lists `future debt → shared_kernel, accounts, ledger`.

If you accept it together with `P0-16 A`, I first amend it (still as `Proposed`) to:

- turn the `future debt` row into a real `debt` row;
- add the `debt/repayment → shared_kernel only` sub-rule;
- state that `ledger` never imports `debt`.

You then set it to `Accepted` yourself. B0 only mirrors that table in `module_boundaries.rs`.

---

## 4. ADR revision notes that follow from your answers

Written 2026-12-04 as `Proposed` revision sections at the end of each ADR (as ADR-0006/0012/0015 in Sprint 3). **Accepted by the human 2026-12-04.** ADR-0009's note also flags two clauses the Sprint 5 ADR-0014 revision will supersede.

| ADR | Current status | Revision content | From |
| :--- | :--- | :--- | :--- |
| ADR-0007 Loan kinds | Accepted | Seeder instead of migration DML, family kind edit/delete, server-generated code | `P0-7` |
| ADR-0008 LoanPayment | Accepted | ID strategy, VO types, injected clock, overpayment rule, rate as fraction | `P0-8`, `P0-9` |
| ADR-0009 Ledgerization | Accepted | Row shape, standalone reversal + new event, consumer pattern, reconciliation sweep | `P0-3`, `P0-5`, `P0-12` |
| ADR-0014 Card link | Accepted | *Not in Sprint 4* — derived balance and linked payments, written with the Sprint 5 plan | `P0-2`, `-10`, `-18` |

---

## 5. Optional now: Sprint 5 decisions

These do not block Gate 1. Deciding them now only saves a step when Sprint 5 is planned.

| ID | Question | ➡️ Recommended |
| :--- | :--- | :--- |
| `P0-2` | How does a card-linked loan get its balance? | **A** — derive it from the card's ledger balance at read time; no sync counter |
| `P0-10` | Rules for linking a card to a loan | **A** — active `CreditCard` account, same currency, system `credit_card` kind, one loan per card, `FOR UPDATE` on the card row |
| `P0-18` | How is a payment on a linked loan split? | **A** — all principal, no interest, no auto-`PaidOff` |

Reply `… ; Sprint 5 rows: approve` to lock them too, or leave them for the Sprint 5 plan.
