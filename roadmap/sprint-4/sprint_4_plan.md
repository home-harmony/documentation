# FamilyLedger — Sprint 4 Execution Plan (Debt Planner: Loans, Loan Payments & Payoff Engine)

- **Status**: ✅ **Phase 1 Backend Implemented (2026-12-09)** — all Phase 0 decisions `S4-P0-1` – `S4-P0-18` decided by the human ([`sprint_4_decisions.md`](./sprint_4_decisions.md)); ADR-0023 and ADR-0007/0008/0009 revisions `Accepted`; doc sync and all shipped Sprint 4 specs (`VO-19..23`, `FM-33..34`, `LD-28..32`, `LN-01..21`, `LN-28..48`) `Approved`; Slices `B0`–`B4`, `B6`–`B9` implemented and verified offline (`B9` adds `2` async sweep indexes → `44` migrations / `26` async indexes). Pending workstation/AWS Gate 2 items before Phase 2 Frontend.
- **Branch**: `feature/sprint-4` (across `documentation/`, `backend/`, `frontend-web/`), already cut from `main` after the Sprint 3 and domain-refactor merges
- **Target Duration**: **4 weeks** (Weeks 8–11) + ≈ 2.5 d accepted overrun — decided in `S4-P0-1`; S5–S7 shift by one week in [`sprint-roadmap.md`](../sprint-roadmap.md)
- **Rev. 2 changes**: Sprint 3 and the `domain` refactor are merged, so Workstream 0 shrank from ≈ 6.25 d to ≈ 1.5 d. Every domain path uses the bounded-context layout (`domain::debt`, ADR-0023). Added `S4-P0-16` (Debt module & import rules) and `S4-P0-17` (errors/events stay at the crate root).
- **Rev. 3 changes** (review of rev. 2): capacity re-computed; cut line made consistent; standalone loan-payment reversal gets its own ledger event; linked credit-card payment rules (`S4-P0-18`); link race fixed (`FOR UPDATE`); ID facts corrected; lost-event reconciliation sweep; reversal restores `next_payment_date`; `S4-P0-6` reuses the existing debt-access check; plan staleness ignores derived card balances; chart library left open.
- **Rev. 4 changes**: Tier 2 cut applied (`S4-P0-1` option i). **Credit-card linking (B5, `S4-P0-2`/`-10`/`-18`) moves to Sprint 5**; the repayment plan is **computed on demand, not stored** (`S4-P0-13` B for Sprint 4); U3 shows **tables only**. Migrations drop from 10 to 6.
- **Rev. 5 changes**: Phase 0 decided (2026-12-04). Every row takes its recommended option **except `S4-P0-15` = B**: the Sprint 4 columns are written into the original `create_debt_loan_payments.sql` and the dev schema is re-created, so **no new migration files** (count stays 42 after Dec 7 baseline consolidation). `S4-P0-2`, `-10`, `-18` (Sprint 5) decided as A. ADR-0023 accepted with the `debt` row.
- **Rev. 6 changes** (2026-12-08 pre-implementation review after Dec 7–8 commits):
  1. **Generic `Money<S>` (`S4-P0-8`, `VO-23`)**: After Dec 7 removed standalone `Money`, B0 unifies `PositiveMoney` and `SignedMoney` into one generic `Money<S>` (`AnySign` / `NonNegative` / `Positive`) in `shared_kernel::money` with aliases `SignedMoney`, `NonNegativeMoney`, `PositiveMoney` and `DomainError::NegativeAmount` (`422 NEGATIVE_AMOUNT`), giving compile-time `>= 0` safety for `current_balance`, payment portions, `extra_budget`, and payoff projections without separate-struct duplication.
  2. **Ledgerization event payloads & `U0` link (`S4-P0-3`, `S4-P0-5`, `U0`)**: `LoanPaymentRecorded` adds `loan_name: LoanName` so `ledger_events` populates `Transaction.description` (converting to `TransactionDescription` at the consumer boundary so `ledger` never imports `debt`); `LoanPaymentLedgerized` omits `loan_id` (`{ family_id, payment_id, transaction_id, occurred_at }`); `LoanPaymentReversalLedgerized` includes `family_id` + `payment_id` for PK updates in `debt_events`; frontend `U0` links `loan_payment` rows to `/workspace/loans` gated on `canViewLoans()`.
  3. **Migrations, UUID v4/v7 contract & RBAC sync (`f1f4ca5`, `6f8e271`, `e4c9257`)**: Baseline migration count updated `47 → 42` (`ALTER TABLE` banned by `migration_invariants.rs`); `000010_create_debt_loan_payments.sql` adds `family_members` composite FKs for `recorded_by`/`reversed_by`; `000027_idx_loan_payments.sql` updated in place to `(family_id, loan_id, paid_at, id)`; seeded `LoanKindId`s validated for RFC 9562 v4 + variant; `DEBT_ROUTE_POLICIES` (`api::auth`), `ManageLoans = 1 << 11`, `ledger::authorize_account_recording(FamilyActor, &AccountAccess)`, and explicit UUID-version `400` / Debt `404`/`410`/`422` error codes pinned; `W0.1–W0.3` marked committed.
- **Governing ADRs**:
  - [`ADR-0023`](../../decisions/0023-domain-crate-bounded-context-modules.md) — Domain crate as bounded-context modules (`Accepted` 2026-12-04, incl. the `debt` row and `debt/repayment` sub-rule)
  - [`ADR-0007`](../../decisions/0007-loan-kind-dictionary.md) — Loan Kind dictionary (system + family rows)
  - [`ADR-0008`](../../decisions/0008-loan-payment-child-entity.md) — `LoanPayment` child entity, split invariant
  - [`ADR-0009`](../../decisions/0009-event-driven-loan-payment-ledger.md) — Event-driven loan payment ledgerization
  - [`ADR-0014`](../../decisions/0014-credit-card-explicit-loan-link.md) — Credit card ↔ loan explicit link (**implementation in Sprint 5**)
  - [`ADR-0002`](../../decisions/0002-keyset-pagination.md), [`ADR-0005`](../../decisions/0005-decimal-precision-money.md), [`ADR-0006`](../../decisions/0006-account-balance-snapshot.md) (watermarked revision), [`ADR-0011`](../../decisions/0011-multi-family-membership.md), [`ADR-0012`](../../decisions/0012-immutable-ledger-transactions.md), [`ADR-0015`](../../decisions/0015-multi-currency-live-exchange-rates.md), [`ADR-0017`](../../decisions/0017-cdc-and-event-publishing-strategies.md), [`ADR-0019`](../../decisions/0019-declarative-test-specifications.md), [`ADR-0020`](../../decisions/0020-atomic-aggregate-update-port.md), [`ADR-0022`](../../decisions/0022-frontend-web-structure-and-styling.md)

---

## 1. Where we are (review of Sprints 1–3)

| Sprint | Roadmap scope | Actual state (2026-12-04) |
| :--- | :--- | :--- |
| **S1** | AWS infra, DSQL schema (34 migrations), EventBridge bus, Rust workspace, `migrate_runner` | ✅ Done. All 18 tables exist, **including the four `debt_*` tables** (`debt_loan_kinds`, `debt_loans`, `debt_loan_payments`, `debt_repayment_plans`). `debt_loan_payments` already has `remaining_balance`, `linked_transaction_id` and `idempotency_key` with `UNIQUE (family_id, idempotency_key)`. |
| **S2** | Identity & Family, multi-family `X-Family-Id`, RBAC, 3-stack SAM, Angular SPA | ✅ Done and merged to `main`. `Permission::ViewLoans` and `Role::assert_debt_access` / `can_access_debt_features` already exist; the SPA already shows a permission-gated "Debt Planner" placeholder (`AppShell.showDebtPlaceholder`). |
| **S3** | Payment Accounts, snapshots, immutable ledger, FX transfers, keyset pagination, EventBridge publishing | ✅ Implementation merged to `main` (PR #1). Dev deploy + two test carry-overs remain (see below). |
| **Refactor** | `domain` crate re-organized into `shared_kernel` / `family` / `accounts` / `ledger` modules (ADR-0023) | ✅ Merged to `main` (PR #2 in `backend/` and `documentation/`). No wire or API change; 403 tests passed before and after. |

### Domain layout Sprint 4 builds on (after the refactor)

```text
domain/src/
├── shared_kernel/   ids (LoanKindId, LoanId = v4; LoanPaymentId, PlanId = v7 — all already exist, strict RFC 9562 version check),
│                    money (B0: generic Money<S> with markers AnySign / NonNegative / Positive and aliases
│                    SignedMoney / NonNegativeMoney / PositiveMoney; currently PositiveMoney + SignedMoney),
│                    CurrencyCode, HexColor, YearMonth, authz (Role, GuestPermission, FamilyMemberCapability, FamilyActor),
│                    ports (EventPublisher, Updated)
├── family/          Family, FamilyMember, ports
├── accounts/        PaymentAccount, AccountBalanceSnapshot, LedgerMovement (producer-owned), ports
├── ledger/          Transaction, Category, ports (AccountAccessReader, ExchangeRateReader, FamilyCurrencyReader)
├── errors.rs        DomainError   (crate root, shared — ADR-0023)
└── events/          DomainEvent   (crate root, shared, Serialize + Deserialize; wire format pinned by
                     tests/event_wire_format.rs; detail-type = PascalCase variant name, unversioned)
```

Sprint 4 adds a **`debt`** module (`S4-P0-16`). `domain/tests/module_boundaries.rs` fails CI on any import outside the dependency table, so the Debt code cannot grow sideways into other contexts.

Facts the plan relies on (checked in code):

- Account balances are kind-agnostic (`accounts/account_balance_snapshot.rs::apply_movement`): `source` = outflow, `destination` = inflow. A `loan_payment` row reduces the payer account's balance with no ledger change.
- Card spending makes a `CreditCard` balance negative; `opening_balance` is `SignedMoney` (relevant for the Sprint 5 derived balance).
- `TransactionReversed` has non-optional `corrected_transaction_id` / `corrected_occurred_at` — it describes an **amend pair** only.

### Sprint 3 — what is done

- **Backend B0–B6**: `accounts_service`, `ledger_service`, 24 HTTP routes, **42 migrations / 24 async indexes** (after Dec 7 consolidation of 5 `ALTER TABLE` files into `CREATE TABLE` + PK UUID v4/v7 `CHECK` constraints), `VO`/`AU`/`AC-01..22`/`LD-01..27` specs, direct EventBridge publishing, `snapshot_worker` (the first event consumer: EventBridge → SQS + DLQ → Lambda), and `FamilyActor` / `GuestPermission` / `FamilyMemberCapability` RBAC (`e4c9257`).
- **Option C (capabilities)**: `LD-21`, `LD-25..27` implemented (fix-plan `R3` included). `LD-27` already blocks amend/delete of `LoanPayment` ledger rows with `422 CANNOT_MUTATE_LOAN_PAYMENT` — "loan payments change only through the Debt context", which Sprint 4 must now provide.
- **Frontend U0–U5**: shipped in `frontend-web` (`7450556`, `dfb082f`, `26e916e`, follow-ups). `shared/services/accounts-lookup.ts` already exists for cross-feature account pickers.

### Sprint 3 — what is still open (carry-over into Sprint 4)

> The original gaps G1 (spec gate), G2 (fix plan `R1`–`R10`, `snapshot_worker`), G4 (docs) and G5 (merge) are **closed**. Offline gates on `main` after the refactor: `cargo fmt --check`, `cargo clippy --workspace --all-targets -D warnings`, `cargo test --workspace` = 403 passed / 0 failed / 42 ignored. The 42 ignored tests are the Docker PG16 suite, all in `infrastructure/tests`; a full run passed 40 of 42. C1 fails identically on the pre-refactor baseline (`c11af7c`); C2 was not re-run there but reads migration files the refactor did not touch.

| # | Gap | Evidence | Status / Why it matters for Sprint 4 |
| :--- | :--- | :--- | :--- |
| C1 | ~~**PG16 failure: amend reversal/corrected timestamps differ.**~~ | Closed (`3c069c7`) | ✅ **Resolved.** Test expectation was fixed to match `LD-19` (Reversal carries original's `occurred_at`; Corrected carries client's `occurred_at`). |
| C2 | ~~**PG16 failure: stale migration count.**~~ | Closed (`3c069c7`, `f1f4ca5`) | ✅ **Resolved.** Both `migration_invariants.rs` and `migrations_pg.rs` enforce `EXPECTED_MIGRATION_COUNT = 42` (and ban `ALTER TABLE` on the fresh baseline). Sprint 4 edits `000010_create_debt_loan_payments.sql` and `000027_idx_loan_payments.sql` in place (`S4-P0-15` B), so **42** stays the count. |
| C3 | **Workstation/AWS gates not confirmed:** `sam validate --lint` (3 templates), ARM64 builds (6 Lambdas), dev deploy + [`smoke-tests.md`](../../deployment/smoke-tests.md). | `sprint_3_plan.md` Phase 1 DoD | 🔄 **Open (`W0.4`).** Pairs naturally with `B0`'s dev schema recreation since Dec 7 added PK UUID version `CHECK`s and folded baseline migrations. |

---

## 2. Sprint 4 goal & execution structure

Deliver the **Debt Planner** bounded context end-to-end (backend + web UI) for **unlinked loans**:

- **Loan registry** with system + family **loan kinds** (ADR-0007).
- **Loan payments** as a child entity with the `principal + interest == amount` invariant (ADR-0008), ledgerized asynchronously as `loan_payment` ledger rows (ADR-0009), with a reconciliation sweep for lost events.
- **Payoff engine**: Avalanche / Snowball month-by-month simulation with rollover of freed payments and a minimum-only baseline, `DebtServiceCost` hook for Sprint 5 insurance, ≥ 95 % line coverage on the engine; plans are **computed on demand**.
- **Angular `features/debt/`** slice: portfolio, loan detail & payments, loan kinds, repayment planner (tables).
- **Stretch (§8):** reversing a wrong payment (`S4-P0-5`, B6 + its UI). Until it ships, a wrong loan payment cannot be corrected (accepted risk, §7).
- **Sprint 5 (Tier 2 cut, §8):** credit-card linking with a derived balance (ADR-0014, `S4-P0-2`/`-10`/`-18`), stored plans with `is_stale`, the planner chart.

```mermaid
flowchart TD
    W0["Workstream 0: Sprint 3 carry-over\n(C1 amend test, C2 migration count,\nconsumer harness, C3 workstation gates + dev deploy)"]
    G00{"Gate 0: PG16 suite green,\nS3 deployed to dev"}
    P0["Phase 0: decisions S4-P0-2..18,\nADR revisions + ADR-0023 acceptance,\nLN/LD specs as Draft"]
    G0{"Gate 1: decisions locked,\nADR revisions Accepted"}
    P1["Phase 1: Backend B0..B9 (B5 cut, B6 stretch)"]
    G1{"Gate 2: clippy + test + PG16 +\nspec_traceability + coverage ≥95% +\nsam validate + ARM64 + review"}
    P2["Phase 2: Frontend U0..U4"]
    G2{"Gate 3: mocks approved +\npnpm lint/test/build + review"}
    W0 --> G00
    P0 --> G0
    G00 --> P1
    G0 --> P1
    P1 --> G1 --> P2 --> G2
```

Workstream 0 (code) and Phase 0 (paper work) run **in parallel**; Phase 1 starts only when both Gate 0 and Gate 1 are passed.

---

## 3. Workstream 0 — Sprint 3 carry-over (blocking, ≈ 1.5 d)

The fix-plan work (`R1`–`R10`), the spec gate, `snapshot_worker`, the merges and the domain refactor are done. What remains:

| Step | Work | Status |
| :--- | :--- | :--- |
| W0.1 | **C2**: align `EXPECTED_MIGRATION_COUNT` (`42` after `f1f4ca5`) and index list in `migrations_pg.rs` and `migration_invariants.rs`. | ✅ Done (`3c069c7`, `f1f4ca5`) |
| W0.2 | **C1**: fix amend test timestamp assertion to match `LD-19` (`Reversal.occurred_at == original.occurred_at`, `Corrected.occurred_at == input.occurred_at`). | ✅ Done (`3c069c7`) |
| W0.3 | **Consumer harness extraction**: `infrastructure::events::consumer` (`EventHandler`, `consume_batch`, `parse_domain_event`, `batch_response`); `snapshot_worker` reuses helpers. | ✅ Done (`3c069c7`) |
| W0.4 | **C3**: `cargo sqlx prepare --check`, `sam validate --lint` (3 templates), `cargo lambda build --release --arm64`, dev schema recreation + deploy, run `smoke-tests.md` (can run together with `B0` schema reset). | 🔄 Open (0.4 d, workstation/AWS) |

**Gate 0 exit**: on `feature/sprint-4`, `cargo fmt --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (incl. `spec_traceability`, `module_boundaries`, `event_wire_format`) and the full PG16 suite (`cargo test -p infrastructure -- --ignored --test-threads=1`) are green; dev stack deployed and smoke-tested.

---

## 4. Phase 0 — Decisions (human gate, ≈ 1.5 d)

Each row names the gap in today's docs/ADRs, the options, and the decision. Items marked **ADR rev.** need a `Proposed` revision note on that ADR, accepted by the human, like ADR-0006/0012/0015 in Sprint 3. Rows marked **Sprint 5** describe work the Tier 2 cut deferred; they are decided now but do not block Gate 1.

> **Decided 2026-12-04 & 2026-12-08 by the human** ([`sprint_4_decisions.md`](./sprint_4_decisions.md)): every row takes its recommended option (`➡️` = `✅`), **except `S4-P0-15` = B**; Sprint 5 rows `S4-P0-2`, `-10`, `-18` decided as A; Dec 8 pre-implementation review locked generic `Money<S>` (`S4-P0-8`), exact ledgerization event fields (`S4-P0-3`, `S4-P0-5`), and `U0-A` (`loan_name` in ledger `description` + `/workspace/loans` link gated on `canViewLoans`).

| ID | Topic & gap | Options | Decision |
| :--- | :--- | :--- | :--- |
| **`S4-P0-1`** | **Capacity.** Full scope ≈ 28 dev-days (Phase 0 1.5, Workstream 0 1.5, backend 18, frontend 7) vs **20 working days** in 4 weeks for one developer. | **A.** 3 weeks + cut line (needs ≥ 2 developers). **B.** 4 weeks + cut line; S5–S7 shift by one week. **C.** 3 weeks, full scope; S5–S7 shift by ≈ 2 weeks. Gap closure under B: (i) Tier 2 cut + accept overrun, (ii) 5 weeks, (iii) second developer. | ✅ **Decided 2026-12-04: B + (i).** Tier 1 + Tier 2 cuts (§8) → **≈ 22.5 d must-have** (Phase 0 1.5, W0 1.5, backend 14, frontend 5.5); **≈ 2.5 d overrun accepted**. Re-check at the end of week 2; if behind, B6 stays out and U4 shrinks to the gates. |
| **`S4-P0-2`** | **Sprint 5.** **Linked credit-card loan balance (ADR-0014). ADR rev.** ADR-0014 keeps `debt_loans.balance_value` in sync by a consumer doing `balance += amount` on `TransactionRecorded`, ignoring `reversal`. That design (1) double-counts on SQS at-least-once redelivery, (2) ignores `TransactionDeleted` and amendments, (3) ignores refunds/transfers *into* the card, (4) puts every card swipe on one hot `debt_loans` row (OCC), (5) is order-sensitive — the Sprint 3 `R1`/`R2` counter-drift class. | **A. Derive** the linked loan balance from the card account's ledger-derived balance at read time: `loan.current_balance = max(0, −card.current_balance)`, via a cross-context read port reusing the Sprint 3 single-transaction balance read (`R10`). No sync consumer, no `CreditCardSpendingUpdatedLoanBalance` event. **B.** Keep the counter and harden it. | ✅ **A**. `balance_value` on a linked loan is written only at link/unlink time. Payment behaviour: `S4-P0-18`. |
| **`S4-P0-3`** | **Shape of the ledger row for a loan payment (ADR-0009). ADR rev.** ADR-0009 only says `kind='loan_payment'`, `source_account_id`, `amount`. Unspecified: destination, currency, business date, description, which events the ledger emits. | **A.** `loan_payment` row: `source_account_id` = payer account (required), `amount` = full payment (`PositiveMoney`), `destination_account_id` = `None` in Sprint 4 (the linked card from Sprint 5); `category_id = None`; `description` = the loan's name (`LoanPaymentRecorded` carries `loan_name: LoanName`, converted to `TransactionDescription` at the `ledger_events` boundary so `domain::ledger` never imports `domain::debt` — `U0-A`, decided 2026-12-08); `idempotency_key = payment_id`; `occurred_at = paid_at 12:00:00Z` (same calendar date for UTC−12…UTC+11); `recorded_by` = the member who recorded the payment (carried in the event). Ledger emits **`TransactionRecorded`** (so `snapshot_worker` rebuilds) **and** `LoanPaymentLedgerized { family_id, payment_id, transaction_id, occurred_at }` (**no `loan_id`** — rebuildable on replay directly from the persisted `Transaction`). `POST /transactions` with `kind = loan_payment` stays `422` (`INVARIANT_VIOLATION`, already implemented). `LoanPaymentRecorded` already carries `destination_account_id` (always `None` for now) so the wire format does not change in Sprint 5. **B.** Model a CC payment as a `Transfer`. | ✅ **A** *(aligned 2026-12-08)*. |
| **`S4-P0-4`** | **Cross-currency loan payments** (e.g. EUR loan paid from an MDL account — common in Moldova). Ledger dual-amount rules (ADR-0015) are keyed to a *destination account*; a non-linked loan has none. Rates arrive in Sprint 5. | **A.** Sprint 4: payer account currency **must equal** loan currency (`422 CURRENCY_MISMATCH`); cross-currency loan payments in Sprint 5 with the FX fetcher. **B.** Add `source_amount` now and store a dual-amount `loan_payment` row. | ✅ **A**. Sprint 5 backlog item (§9). Workaround: transfer MDL→EUR account first (already supported), then pay from EUR. |
| **`S4-P0-5`** | **Correcting a wrong loan payment.** `LD-27` blocks ledger amend/delete of `loan_payment` rows; nothing in ADR-0008/0009 or the API lets the Debt context undo one. The existing `TransactionReversed` event requires a corrected row, so it cannot describe a standalone reversal. | **A.** `POST /loans/{id}/payments/{payment_id}/reverse` — only the **latest** non-reversed payment (keeps the `remaining_balance` chain valid). Debt side: `balance += principal_portion`; restore `next_payment_date` from the stored `prev_next_payment_date`; reopen `PaidOff → Active`; set `reversed_at`/`reversed_by`; emit `LoanPaymentReversed`. Ledger consumer: new constructor `Transaction::reverse_loan_payment_at` writes a `Reversal` row (`amendment_of_id` = the `loan_payment` row, key from `derive_reversal_idempotency_key`, **no corrected row**) and emits a **new** `LoanPaymentReversalLedgerized` event (payload: `family_id`, `payment_id`, `reversal_transaction_id`, `amendment_of_id`, source/destination account, `amount`, `original_occurred_at`, `reversed_by`, `occurred_at` — `payment_id` lets `debt_events` update `debt_loan_payments` by primary key `(family_id, id)`, decided 2026-12-08); `snapshot_worker`'s rule adds this detail-type; `debt_events` stores `reversal_transaction_id`. `TransactionReversed` stays unchanged. If the original is not ledgerized yet, the consumer acks without action and the sweep republishes later (`S4-P0-12`). **B.** Allow reversing any payment and recompute the chain. **C.** No correction in Sprint 4. | ✅ **A**, scheduled as **stretch** (§8). Without it a wrong payment is permanent until B6 ships. |
| **`S4-P0-6`** | **Authorization.** `GuestPermission::ViewLoans` and `Role::assert_debt_access` (`authz.rs`) already cover *reading* debt data; ADR-0007 says "Owner or Member" for kinds; nothing says who writes loans or records payments. | **A.** No new `GuestPermission`. Read (`/loans*`, `/loan-kinds`, plan) **reuses `ViewLoans` / `assert_debt_access`** (Owner/Member by default, Guest if granted `ViewLoans`, Child denied). Add only **`FamilyMemberCapability::ManageLoans = 1 << 11`** (`FamilyMemberCapability::all() -> [Self; 12]`, Owner/Member) to `role_grants_capability` for loan/kind CRUD (`POST/PUT/DELETE /loans*`, `/loan-kinds*`) and declare **`DEBT_ROUTE_POLICIES`** in `api::auth`. Computing a plan is a read. Recording/reversing a payment (`POST /loans/{id}/payments`, `/reverse`) requires `ViewLoans` + ledger rights on the payer account via `ledger::authorize_account_recording(actor: FamilyActor, account: &AccountAccess)`: `RecordAnyTransaction`, or `RecordOwnTransactions` + owns the account (`LD-21` semantics — allowing `Guest([ViewLoans, RecordAnyTransaction])` or `Guest([ViewLoans, RecordOwnTransactions])` on own account to pay loans without loan CRUD rights). **B.** Add a 9th `ManageLoans` `GuestPermission` grantable to Guests. | ✅ **A** *(aligned 2026-12-09 for `LN-20` Option 1)* (two-way door; a permission can be added later without migration since permissions are JSON). |
| **`S4-P0-7`** | **Loan kind seeding & management (ADR-0007). ADR rev.** ADR-0007 says seed rows "in the schema migration", but `migration_invariants.rs` bans DML in `.sql` files. `UNIQUE (family_id, code)` does not dedupe `NULL` family rows. API lists only `GET`/`POST`. | **A.** Idempotent Rust seeder in `migrate_runner` with **deterministic RFC 9562 v4 UUIDs** (`Uuid::from_u128` constants carrying version nibble `4` and variant nibble `8..b`, checked via `LoanKindId::try_from_uuid` to satisfy `CONSTRAINT debt_loan_kinds_id_uuid_v4`, same pattern as `SYSTEM_CATEGORIES` in `infrastructure/src/db/seed.rs`). Add `PUT`/`DELETE /loan-kinds/{id}` for family kinds (soft delete; historical loans keep their FK); system kinds read-only (`409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`). Family kind `code` is server-generated (`custom_` + 12 random hex chars), not user input. From Sprint 5, only the system `credit_card` kind may be linked to an account. | ✅ **A**. |
| **`S4-P0-8`** | **Loan money model & VOs. ADR rev. (ADR-0008 sample code).** ADR-0008 sample uses `Uuid::new_v4()` for payments, plain `Money`, and `Utc::now()` inside the aggregate; Dec 7 removed standalone `Money`. `annual_interest_rate NUMERIC(8,6)` stored as a percent caps APR at 99.999999 %, too low for payday loans (ADR-0007 motivation). | **A.** IDs already exist in `shared_kernel::ids` with strict RFC 9562 version checks (`6f8e271`): `LoanKindId`, `LoanId` = **UUID v4** (`400 INVALID_LOAN_KIND_ID` / `INVALID_LOAN_ID` on malformed or non-v4 path IDs); `LoanPaymentId` = **UUID v7** (`400 INVALID_LOAN_PAYMENT_ID` / `INVALID_CURSOR` on non-v7 IDs); stored plans (Sprint 5) reuse **`PlanId`** (v7) — no new ID types. **Generic `Money<S>` (`VO-23`, decided 2026-12-08):** unify `PositiveMoney` and `SignedMoney` into one `Money<S>` in `shared_kernel::money` with sealed markers `AnySign` (`SignedMoney`), `NonNegative` (`NonNegativeMoney`, `>= 0`, `DomainError::NegativeAmount` → `422 NEGATIVE_AMOUNT`), and `Positive` (`PositiveMoney`, `> 0`, `DomainError::NonPositiveAmount` → `422 NON_POSITIVE_AMOUNT`). `principal`, initial `current_balance` at registration, and `monthly_payment`: `PositiveMoney` (`current_balance > principal` allowed for capitalized interest/penalties); stored/post-payment `current_balance`: `NonNegativeMoney`; all three **same currency** (`422 CURRENCY_MISMATCH`). Payment: `amount: PositiveMoney`, portions & `remaining_balance`: `NonNegativeMoney`, `principal + interest == amount` (`422 INVALID_PAYMENT_SPLIT`, existing `DomainError::InvalidPaymentSplit`), `principal_portion ≤ current_balance` (`422 LOAN_OVERPAYMENT`). `extra_budget` and payoff engine balances/interest/payments: `NonNegativeMoney`. `AnnualInterestRate` stored as a **fraction** (`0.2499`; max `9.999999` = 999.9999 %, fits `NUMERIC(8,6)`), sent on the wire as a percent string `annual_interest_rate_percent: "24.99"`, converted with `Decimal` only (`422 INVALID_INTEREST_RATE`). Clock injected (`record_payment_at(…, now)`). VOs: `LoanName` (`422 INVALID_LOAN_NAME`), `LenderName` (`422 INVALID_LENDER_NAME`, optional), `LoanKindName` (`422 INVALID_LOAN_KIND_NAME`), all `1..=200`. | ✅ **A** *(generic `Money<S>` decided 2026-12-08; initial balance `PositiveMoney` decided 2026-12-09)*. |
| **`S4-P0-9`** | **Loan lifecycle & editable fields.** Not specified anywhere. | **A.** Immutable after create: `principal`, currency, `opened_at`. Editable (`PUT`): `name`, `lender`, `loan_kind_id`, rate, `monthly_payment`, `next_payment_date`, `expected_payoff_date`, `status`. `status` transitions via `PUT`: `Active ↔ Paused` only; `PaidOff` is set only by a payment and left only by a reversal (`409 INVALID_STATUS_TRANSITION` otherwise). `linked_account_id` is **not accepted in Sprint 4** (`400` unknown field; Sprint 5 adds linking with a kind lock while linked). `debt_loans.payment_due_day` (`1..=31`) anchors month-end advancement (`31 Jan → 28 Feb → 31 Mar → 30 Apr`) and updates only when `next_payment_date` changes on `PUT`. `record_payment_at` stores the current `next_payment_date` as `prev_next_payment_date`, then advances month-by-month using `min(payment_due_day, last_day_of(month))` while `next_payment_date <= paid_at`. Payments on a `Paused` or deleted loan → `409 LOAN_NOT_ACTIVE` / `410 LOAN_DELETED`. `PUT`/`DELETE` emit 0 events (as accounts). **Manual balance correction** (`POST /loans/{id}/balance-adjustments`, `LoanBalanceAdjusted`) is **stretch** (§8). | ✅ **A** *(aligned 2026-12-09 with `payment_due_day`)*. |
| **`S4-P0-10`** | **Sprint 5.** **Linking rules (ADR-0014).** | **A.** Link requires: account active, `kind == CreditCard`, same currency as the loan, loan kind = system `credit_card`, and the account not linked to another non-deleted loan (`409 ACCOUNT_ALREADY_LINKED`). The check runs in the write transaction after **`SELECT … FOR UPDATE` on the card's `payment_accounts` row**, so two concurrent links on the same card conflict under OCC (`FOR KEY SHARE` would not serialize them). `loan_kind_id` locked while linked (`422 LINKED_LOAN_KIND_LOCKED`). Unlink freezes `balance_value` at the current derived value. Deleting the card account does not delete the loan. | ✅ **A**. |
| **`S4-P0-11`** | **Payoff engine semantics.** The glossary defines the strategies but not the simulation. | **A.** Monthly simulation in the plan currency: `interest_m = round_half_even(balance × rate / 12, 2)`; every active loan gets its minimum (`DebtServiceCost`, capped at `balance + interest`); the **snowflake pool** = `extra_budget` + payments freed by paid-off loans goes to the target loan; target order — Avalanche: rate desc, balance asc, `loan_id`; Snowball: balance asc, rate desc, `loan_id` (deterministic). **Baseline** = minimum-only run with no extra budget and no rollover; `interest_saved = baseline_interest − strategy_interest`. Guardrails: a loan whose minimum ≤ its monthly interest and gets no extra → `negative_amortization: true` in the result; horizon cap **600 months** (`422 PLAN_HORIZON_EXCEEDED` only if nothing pays off at all; otherwise report unpaid loans). `Paused` loans excluded. `DebtServiceCost(loan) = monthly_payment + Σ linked obligations` through a port that returns `0` until Sprint 5 (`LinkedObligationsReader`). `extra_budget` is user input (True Disposable Surplus needs Sprint 5 budgets). | ✅ **A**. |
| **`S4-P0-12`** | **Event consumer architecture for Debt.** `snapshot_worker` is the only consumer today (own crate). `DomainEvent` already derives `Deserialize`; detail-types are unversioned PascalCase names (`DomainEvent::detail_type`, pinned by a unit test). Direct publish after commit (ADR-0017, no outbox) means an event can be lost if the Lambda dies between commit and publish. | **A.** Same pattern as `snapshot_worker`: EventBridge rule (`detail-type` filter) → **Standard SQS + DLQ** (visibility timeout 60 s, `maxReceiveCount` 5) → Lambda with `ReportBatchItemFailures`, on the W0.3 harness. New detail-types follow the **existing unversioned convention**. Consumers live as a **second `[[bin]]` in the owning service crate** (`ledger_service/src/bin/ledger_events.rs`, `debt_planner_service/src/bin/debt_events.rs`); one CloudWatch alarm per DLQ. Handlers idempotent by construction (ledger: `UNIQUE (family_id, idempotency_key)`; debt: `UPDATE … SET linked_transaction_id = $1 WHERE id = $2 AND linked_transaction_id IS NULL`). A message whose precondition is not met yet (reversal before the original is ledgerized) is **acked without action**. **Reconciliation sweep** (`debt_events` bin, EventBridge Scheduler every 15 min): republishes `LoanPaymentRecorded` for payments with `linked_transaction_id IS NULL` older than 10 min, and `LoanPaymentReversed` for payments with `reversed_at IS NOT NULL AND reversal_transaction_id IS NULL` older than 10 min; metric + alarm when anything is older than 1 h. *Clarified 2026-12-04 (spec drafting):* a duplicate `LoanPaymentRecorded` writes no second row but **re-sends `LoanPaymentLedgerized`** with the existing `transaction_id`; otherwise a payment whose first `LoanPaymentLedgerized` publish was lost would stay pending forever (`LD-29`). **B.** Separate crates per consumer; **C.** Transactional outbox (ADR-0017 revision). | ✅ **A**. Debt service validates the payer account **synchronously** (`ledger::AccountAccessReader`, `S4-P0-16`) before accepting a payment, so the async ledger step almost never fails; a failure lands in the DLQ with an alarm, a lost event is caught by the sweep, and the payment shows "pending ledger" in the UI meanwhile. |
| **`S4-P0-13`** | **Plan persistence & staleness.** `debt_repayment_plans` has no way to tell whether a stored plan matches today's loans; generation needs a user-chosen `extra_budget`. | **A.** Store plans with a `portfolio_hash` and serve `is_stale`. **B.** Compute on demand, no storage. | ✅ **Decided via `S4-P0-1` (i): B for Sprint 4.** `POST /loans/repayment-plan/generate {strategy, extra_budget}` computes and returns **one** strategy plus the **baseline** summary; nothing is stored, `debt_repayment_plans` stays unused. The UI calls it once per strategy. Static Axum routes win over `/loans/{id}` — pin it with a handler test. **A** (storage, `portfolio_hash` excluding derived card balances, `GET … ?strategy=` with `is_stale`) moves to Sprint 5. |
| **`S4-P0-14`** | **Multi-currency portfolios.** `exchange_rates` stays empty until Sprint 5. | **A.** Plan currency = family `home_currency`; `extra_budget` must be in it; loans in other currencies are converted with the latest stored rate (`ledger::ExchangeRateReader`); any missing pair → `422 EXCHANGE_RATE_UNAVAILABLE` listing the pairs. Single-currency families work today; multi-currency families get the `422` until Sprint 5. **B.** One plan per currency group. | ✅ **A**. |
| **`S4-P0-15`** | **Schema deltas & migration style.** Missing columns: who paid from which account, reversal markers, reversal restore data; keyset index on `debt_loan_payments`. | **A.** **6** additive 1-DDL-per-file migrations (`ALTER TABLE … ADD COLUMN`) on `debt_loan_payments`: `source_account_id`, `recorded_by`, `prev_next_payment_date`, `reversed_at`, `reversed_by`, `reversal_transaction_id`. **B.** Edit the original `create_debt_*` / `idx_*` files directly (matches `f1f4ca5` fresh-baseline rule in `migration_invariants.rs` banning `ALTER TABLE`) — needs a dev schema re-creation. | ✅ **Decided 2026-12-04: B** — re-creating the schema is safe now (no production data). The six columns go into `20260616000010_create_debt_loan_payments.sql`: `source_account_id UUID NOT NULL` (+ `FOREIGN KEY (family_id, source_account_id) REFERENCES payment_accounts(family_id, id)`), `recorded_by UUID NOT NULL` (+ `FOREIGN KEY (family_id, recorded_by) REFERENCES family_members(family_id, id)`), `prev_next_payment_date DATE NOT NULL`, `reversed_at TIMESTAMPTZ`, `reversed_by UUID` (+ `FOREIGN KEY (family_id, reversed_by) REFERENCES family_members(family_id, id)`), `reversal_transaction_id UUID` (+ `FOREIGN KEY (family_id, reversal_transaction_id) REFERENCES ledger_transactions(family_id, id)`). `20260616000027_idx_loan_payments.sql` is updated in place to `(family_id, loan_id, paid_at, id)` for tenant-qualified keyset pagination (`ADR-0002`). `NOT NULL` is possible because the table is created fresh (DSQL has no `ALTER COLUMN … SET NOT NULL`). **No new migration files; the count stays 42.** **Semantic change without DDL:** `debt_loans.annual_interest_rate` stores a **fraction**, not a percent (`S4-P0-8`). B0 re-creates the dev schema with the documented procedure ([`aws-deployment-and-teardown.md` §4.4](../../deployment/aws-deployment-and-teardown.md#44-upgrading-an-existing-sprint-23-environment-to-sprint-4): drop the tables and `_sqlx_migrations`, re-run `migrate_runner`, re-apply grants); `database-schema.md` and the deployment note updated in the same commit. Until production data exists, the Sprint 5 debt deltas (`portfolio_hash`, `plan_currency`) follow the same in-place rule. |
| **`S4-P0-16`** | **Debt module placement and import rules (ADR-0023). ADR rev.** ADR-0023 already lists a future `debt` row (`shared_kernel`, `accounts`, `ledger`), but `module_boundaries.rs` knows only four contexts, and Debt needs several things that today sit in `ledger::ports`: `AccountAccessReader`, `ExchangeRateReader`, `FamilyCurrencyReader`. | **A.** New module `domain/src/debt/` (`loan_kind.rs`, `loan.rs` with the `LoanPayment` child, `ports.rs`, `value_objects/`, `repayment/` for the engine). Debt **reuses** `ledger::{AccountAccessReader, ExchangeRateReader, FamilyCurrencyReader}` and `accounts::AccountKind` (edge `debt → ledger` is already in the ADR table). `ledger` never imports `debt`: `Transaction::record_loan_payment_at` / `reverse_loan_payment_at` take `LoanPaymentId` (a `shared_kernel` id) and ledger/kernel values (`Option<TransactionDescription>` for the loan name); the Debt events live in the root `DomainEvent`. Sprint 4 debt-owned ports: `LoanKindRepository`, `LoanRepository`, `LinkedObligationsReader` (consumer-owned in `debt::ports`); Sprint 5 adds `RepaymentPlanRepository`, `LinkedAccountBalanceReader`. The ledger-rights check `authorize_account_recording(actor: FamilyActor, account: &AccountAccess)` from `LD-12`/`LD-21` is re-exported as a **public `domain::ledger` function** and called by debt, not copied. `debt/repayment/**` may import only `shared_kernel`; `module_boundaries.rs` gets a sub-module rule for it. **B.** Debt owns its own `PayerAccountReader`/FX/currency ports (no `debt → ledger` edge; second DSQL implementation of the same read). | ✅ **A** — smaller, the edge is already decided, and no duplicated SQL. Choose **B** only if the Debt context is to be extracted into its own crate soon. |
| **`S4-P0-17`** | **`DomainError` / `DomainEvent` stay at the crate root** (ADR-0023 phases 6–7 were left optional). Sprint 4 adds ≈ 8 error variants and 7 event variants. | **A.** Keep the root enums; add Debt variants in the existing `// ── Debt & Loans` block of `errors.rs` and a matching block in `events/mod.rs`; extend the golden JSON in `event_wire_format.rs` and the `detail_type` test for **every** new variant in B0. Existing variants and their goldens do not change. **B.** Do phases 6–7 (per-context errors/events) before B0: ≈ +2 d. **C.** Per-context enums for Debt only. | ✅ **A**. Revisit phases 6–7 as a separate refactor after Sprint 4. |
| **`S4-P0-18`** | **Sprint 5.** **Payments on a linked credit-card loan.** With `S4-P0-2 A` the balance is derived, so the unlinked payment rules do not apply as written, and the whole `amount` lands on the card. | **A.** A linked-loan payment is a card repayment: `principal_portion = amount`, `interest_portion = 0`; no overpayment check (the derived balance floors at 0); `remaining_balance = max(0, derived_balance_before − amount)` for history only; no write to `balance_value`, no automatic `PaidOff`; reversal writes no balance. **B.** Keep the split and store interest separately (double-counts card charges). | ✅ **A**. |

### Phase 0 deliverables (Gate 1)

- [x] `S4-P0-1` decided (B + Tier 2 cut, overrun accepted).
- [x] `S4-P0-2` – `S4-P0-18` decided by the human 2026-12-04 (all recommended options, `S4-P0-15` = B; `S4-P0-13` via `S4-P0-1`; Sprint 5 rows `-2`, `-10`, `-18` included).
- [x] **ADR-0023 accepted** by the human 2026-12-04 (option A) with the `debt` row, the `debt/repayment` sub-rule and the `S4-P0-16` import rule written into it. B0 only mirrors that table in code.
- [x] Revision notes (written and **accepted by the human** on 2026-12-04 & 2026-12-08) on ADR-0007 (seeder, kind management, `ManageLoans`), ADR-0008 (ID strategy, VO types, generic `Money<S>`, clock, overpayment), ADR-0009 (row shape, standalone reversal + new event, `loan_name` & `payment_id` event fields, consumer pattern, reconciliation sweep). The ADR-0014 revision (derived balance, linked payments) is written with the Sprint 5 plan.
- [x] Doc sync done 2026-12-04 and refreshed 2026-12-08/09 (`ubiquitous-language.md`, `bounded-contexts.md`, `event-storming.md`, `api-design.md` §2.5, `database-schema.md`).
- [x] Sprint 4 `Draft` spec rules cite the new module paths (`domain::debt::…`, `domain::ledger::…`, `domain::shared_kernel::…`). *(Older `Approved` rules in `specs/domain/*.md` keep their historical paths until a separate human-approved refresh; not a Sprint 4 blocker.)*
- [x] `backend/specs/domain/loan-repayment.md` created; `LN` prefix moved from *Planned* to active in `specs/README.md`; all shipped rules (`VO-19..23`, `FM-33..34`, `LD-28..32`, `LN-01..21`, `LN-28..48`) approved slice-by-slice in Phase 1 (`Open Questions: None`).

| Rule range | Topic | Format | Slice |
| :--- | :--- | :--- | :--- |
| `VO-19..23` | `LoanName`, `LenderName`, `LoanKindName`, `AnnualInterestRate` (percent ↔ fraction, bounds), generic `Money<S>` (`NonNegativeMoney` `>= 0` + sign widening/narrowing) | `P` | B0 |
| `FM-33..34` | `FamilyMemberCapability::ManageLoans` policy across Owner/Member/Child/Guest; read access reuses `ViewLoans` / `assert_debt_access` | `T` | B0 |
| `LN-01..05` | Loan kinds: seed visibility, family scoping, system read-only, soft delete, credit-card kind | `T` | B1 |
| `LN-06..12` | Loan registry: currency consistency, immutable fields, status transitions, `linked_account_id` rejected, delete | `T` | B2 |
| `LN-13..20`, `LN-46..47` | `record_payment_at`: split invariant, overpayment, currency, payoff, `next_payment_date` advance + `prev_next_payment_date`, payer-account rules; `suggested_split`; idempotent replay (2b) | `T` | B3 |
| `LD-28..30`, `LN-21`, `LN-48` | Ledger: `loan_payment` row built only from `LoanPaymentRecorded`, idempotent replay **re-sends `LoanPaymentLedgerized`**, `POST /transactions` rejects `loan_payment`; reconciliation sweep republishes pending payments; link handler sets `linked_transaction_id` once | `T` | B4 |
| `LN-22..27` | *Reserved — Sprint 5:* credit-card link rules, link race, derived balance, unlink freeze, linked-payment split, no auto-`PaidOff` | `T` | B5 (cut) |
| `LN-28..31`, `LD-31..32` | Payment reversal (latest only, balance + `next_payment_date` restore, reopen) and standalone ledger `Reversal` + `LoanPaymentReversalLedgerized` | `T` | B6 (stretch) |
| `LN-32..43` | Engine: ordering, rollover, interest rounding, baseline, horizon, negative amortization; properties (balances never negative, `Σ principal paid == starting balance` for paid-off loans, plan deterministic, Avalanche total interest ≤ Snowball on same inputs *with rounding tolerance*) | `T` + `P` | B7 |
| `LN-44..45` | On-demand plan endpoint (strategy + baseline, nothing stored), FX conversion / `EXCHANGE_RATE_UNAVAILABLE` | `T` | B8 |

---

## 5. Phase 1 — Backend (`debt_planner_service` + consumers)

### Target architecture

```mermaid
flowchart LR
    APIGW["API Gateway\n(Cognito JWT + X-Family-Id)"]
    Debt["debt_planner_service (NEW)\n/loan-kinds*, /loans*, /loans/repayment-plan/generate"]
    Ledger["ledger_service"]
    Acc["accounts_service"]
    DSQL[("Aurora DSQL")]
    Bus["EventBridge bus"]
    Sched["EventBridge Scheduler\n(every 15 min)"]
    QL["SQS ledger-events + DLQ"]
    QD["SQS debt-events + DLQ"]
    QS["SQS snapshot-events + DLQ (Sprint 3)"]
    LE["ledger_events (NEW bin)"]
    DE["debt_events (NEW bin)\n+ reconciliation sweep"]
    SW["snapshot_worker"]

    APIGW --> Debt & Ledger & Acc
    Debt --> DSQL
    Debt -- "read port: payer account access" --> DSQL
    Debt -->|"LoanRegistered, LoanKindCreated,\nLoanPaymentRecorded, LoanPaymentReversed, LoanPaidOff"| Bus
    Bus -->|"LoanPaymentRecorded / LoanPaymentReversed"| QL --> LE
    LE -->|"INSERT loan_payment / standalone Reversal"| DSQL
    LE -->|"TransactionRecorded, LoanPaymentLedgerized,\nLoanPaymentReversalLedgerized"| Bus
    Bus -->|"LoanPaymentLedgerized,\nLoanPaymentReversalLedgerized"| QD --> DE
    DE -->|"SET linked_transaction_id /\nreversal_transaction_id"| DSQL
    Sched --> DE
    DE -->|"republish pending\nLoanPaymentRecorded / Reversed"| Bus
    Bus -->|"Transaction*,\nLoanPaymentReversalLedgerized"| QS --> SW
```

(The reversal arrows apply only if the B6 stretch ships.)

### Slices

Per-slice rhythm (unchanged from Sprint 3): human approves that slice's `Draft` rules → blind 1:1 tests → domain → `Dsql*` + PG16 Layer 2a → Axum `oneshot()` Layer 2b (7-actor RBAC matrix, `SpyPublisher`) → docs sync → 2-axis code review.

| Slice | Deliverables | Endpoints / artifacts | Tests | Est. | Blocked by |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **B0** | **Prefactoring.** Approve `VO-19..23`, `FM-33..34`. **Unify money into generic `Money<S>`** (`domain/src/shared_kernel/money.rs` replacing separate `positive_money.rs`/`signed_money.rs`: sealed markers `AnySign`/`NonNegative`/`Positive`, aliases `SignedMoney`/`NonNegativeMoney`/`PositiveMoney`, `DomainError::NegativeAmount` → `422 NEGATIVE_AMOUNT`; existing `VO-13..14` tests stay green). **Scaffold `domain/src/debt/`** (`mod.rs` with flat re-exports, `value_objects/`, `ports.rs`), register in `lib.rs` and mirror ADR-0023 in `module_boundaries.rs` (`debt` row + `debt/repayment` sub-rule). Debt VOs (`S4-P0-8`; existing IDs, strict RFC 9562 version checks); `FamilyMemberCapability::ManageLoans = 1 << 11` (`all() -> [Self; 12]`) in `shared_kernel/authz.rs` + `DEBT_ROUTE_POLICIES` in `api/src/auth.rs`; re-export `domain::ledger::authorize_account_recording(FamilyActor, &AccountAccess)`; Debt `DomainEvent` variants (`LoanRegistered`, `LoanKindCreated`, `LoanPaymentRecorded{…, loan_name, recorded_by, source_account_id, destination_account_id, paid_at}`, `LoanPaymentLedgerized` *(no `loan_id`)*, `LoanPaidOff`, `LoanPaymentReversed`, `LoanPaymentReversalLedgerized{family_id, payment_id, …}`) with unversioned detail-types, **golden JSON + `detail_type` test entry for each** (`S4-P0-17`); `DomainError` variants + **exhaustive** RFC 9457 mapping (no `_ =>`, explicit `LOAN_KIND_NOT_FOUND`, `LOAN_NOT_FOUND`, `LOAN_PAYMENT_NOT_FOUND`, `LOAN_KIND_DELETED`, `INVALID_LOAN_NAME`, `INVALID_LENDER_NAME`, `INVALID_LOAN_KIND_NAME`, `INVALID_INTEREST_RATE`, `NEGATIVE_AMOUNT`); Sprint 4 ports in `debt::ports`; six columns + 4 composite FKs written into `000010_create_debt_loan_payments.sql` and `(family_id, loan_id, paid_at, id)` into `000027_idx_loan_payments.sql` in place (`S4-P0-15` B; **count stays 42**) + **dev schema re-created**; loan-kind seeder in `infrastructure/src/db/seed.rs` (run by `migrate_runner`) with deterministic RFC 9562 v4 UUIDs (`LoanKindId::try_from_uuid`). | `domain/src/shared_kernel/{money.rs,authz.rs}`, `domain/src/debt/**`, `domain/src/{events,errors}`, `domain/tests/module_boundaries.rs`, `api/src/{auth.rs,errors.rs}`, `infrastructure/src/db/seed.rs`, `backend/migrations/202606160000{10,27}_*.sql` | `vo_value_objects`, `fm_family_rbac`, `module_boundaries`, `event_wire_format`, `migration_invariants`, `migrations_pg` (42 migrations, new columns + FKs + index), seeder PG16 idempotency + v4 check | 2 d | Gate 0, Gate 1 |
| **B1** | **Loan kinds.** Approve `LN-01..05`. `LoanKind` entity (`debt/loan_kind.rs`), `DsqlLoanKindRepository` in `infrastructure/src/repositories/` (system ∪ family, `BEGIN READ ONLY`), scaffold `lambdas/debt_planner_service` (Axum, `AuthClaims`, `DEBT_ROUTE_POLICIES`, `400 INVALID_LOAN_KIND_ID` on malformed/non-v4 path IDs). | `GET/POST /loan-kinds`, `PUT/DELETE /loan-kinds/{id}` | `ln_loan_repayment` L1; PG16 repo; L2b RBAC matrix, `400 INVALID_LOAN_KIND_ID`, `409 CANNOT_MODIFY_SYSTEM_LOAN_KIND`, `410 LOAN_KIND_DELETED` | 1 d | B0 |
| **B2** | **Loan registry.** Approve `LN-06..12`. `Loan` aggregate in `debt/loan.rs` (create/update/soft-delete, status transitions), `DsqlLoanRepository` (ADR-0020 atomic update port, `FOR UPDATE` + `OCCRetryConfig`), `LoanRegistered`. Response DTO includes `balance_source: "manual"` (`"linked_account"` arrives in Sprint 5), kind name (join), `annual_interest_rate_percent`; `400 INVALID_LOAN_ID` on malformed/non-v4 path IDs. | `POST/GET /loans`, `GET/PUT/DELETE /loans/{id}` | L1 aggregate; PG16 OCC concurrent update; L2b `400/403/404/409/410/422` (incl. v7-as-v4 rejection) | 2 d | B1 |
| **B3** | **Loan payments (debt side).** Approve `LN-13..20`, `LN-46..47`. `Loan::record_payment_at` → `LoanPayment` child (ADR-0008; emits `LoanPaymentRecorded` carrying `loan_name`), payoff → `LoanPaidOff`, `next_payment_date` advance anchored to `payment_due_day` with `prev_next_payment_date`, `suggested_split(amount)` pure fn (interest = `round_half_even(balance × rate/12, 2)`, rest principal). Auth enforces `ViewLoans` + `ledger::authorize_account_recording(claims.actor(), &payer)` (`S4-P0-6`, allowing trusted Guests with `ViewLoans` + ledger rights). Payer account validated synchronously via `ledger::AccountAccessReader` (`S4-P0-16`). Keyset pagination (`ADR-0002`) on `(paid_at, id)` (`PageCursor` encodes `paid_at` at `00:00:00Z`; cursor `id` validated via `LoanPaymentId::try_from_uuid` → `400 INVALID_CURSOR` on non-v7). Idempotency `(family_id, idempotency_key)` replay `201→200` / `409 IDEMPOTENCY_CONFLICT`. Payment response has `ledger_status: "pending" \| "ledgerized"`. | `POST /loans/{id}/payments`, `GET /loans/{id}/payments` (keyset, ADR-0002), `suggested_next_payment` on `GET /loans/{id}` | L1 split/overpayment/payoff; PG16 concurrent payments on one loan (one `201`, one OCC retry, balance exact); L2b replay + cursor version check + RBAC | 2 d | B2 |
| **B4** | **Ledgerization choreography + sweep (ADR-0009).** Approve `LD-28..30`, `LN-21`, `LN-48`. `Transaction::record_loan_payment_at` in `ledger/transaction.rs` (only constructor for `LoanPayment`; **no `debt` import**; accepts `description: Option<TransactionDescription>`), `ledger_events` bin (`LoanPaymentRecorded` → convert `loan_name` to `TransactionDescription`, insert row with `idempotency_key = payment_id` → publish `TransactionRecorded` + `LoanPaymentLedgerized` *(re-sending `LoanPaymentLedgerized` on duplicate replay)*), `debt_events` bin (`LoanPaymentLedgerized` → set `linked_transaction_id`; scheduled reconciliation sweep), both on the W0.3 harness. L2b spec test for `LD-30` (`POST /transactions` rejecting `loan_payment` with `422`). SAM: 2 rules, 2 queues + DLQs, 1 schedule, alarms (2 DLQs + stale-pending metric). | 2 Lambda bins (3 functions incl. sweep handler in `debt_events`), `services-template.yaml` | PG16 end-to-end: payment → ledger row (with loan name in `description`) → link; duplicate delivery ×3 → 1 row, 1 link; **lost publish** (payment committed, no event) → sweep republishes → exactly 1 row; account balance (Sprint 3 read) reflects the payment | 3 d | B3 |
| ~~**B5**~~ | **Cut → Sprint 5 (Tier 2).** Credit-card linking + linked payments (`S4-P0-2`, `-10`, `-18`; `LN-22..27`). | — | — | ~~2 d~~ | — |
| **B6** *(stretch)* | **Payment reversal.** Approve `LN-28..31`, `LD-31..32`. `Loan::reverse_latest_payment_at` (`debt/loan.rs`), `LoanPaymentReversed`; `Transaction::reverse_loan_payment_at` (standalone `Reversal`, no corrected row) in `ledger_events` + `LoanPaymentReversalLedgerized`; `debt_events` sets `reversal_transaction_id`; `snapshot_worker` rule adds the new detail-type; sweep covers pending reversals. | `POST /loans/{id}/payments/{payment_id}/reverse` | L1 latest-only, reopen `PaidOff`, `next_payment_date` restore; PG16 reverse-before-ledgerized (ack, sweep republishes, then success); L2b `409 PAYMENT_NOT_LATEST`, `409 PAYMENT_ALREADY_REVERSED` | 1.5 d | B4 |
| **B7** | **Payoff engine (pure domain).** Approve `LN-32..43`. `RepaymentPlanCalculator` in `domain/src/debt/repayment/` (`simulate`, `Strategy`, `MonthlyProjection`, `LoanPayoffSummary`, `PlanSummary`), baseline run, guardrails, `DebtServiceCost` input. No I/O; imports only `shared_kernel` (enforced by the `module_boundaries.rs` sub-rule). | `domain/src/debt/repayment/*` | Table tests with hand-computed fixtures (2–3 loans, known payoff months); `proptest` properties; **`cargo llvm-cov -p domain` ≥ 95 % lines on `debt/repayment`** | 2.5 d | B0 |
| **B8** | **Plan API (compute-only).** Approve `LN-44..45`. `POST /loans/repayment-plan/generate {strategy, extra_budget}` → load active loans → FX conversion (`S4-P0-14`) → compute strategy + baseline → return; nothing stored. | 1 endpoint | L2b route-precedence test (`/loans/repayment-plan/generate` vs `/loans/{id}`), result changes after a payment, `EXCHANGE_RATE_UNAVAILABLE`, RBAC (read) | 0.5 d | B2, B7 |
| **B9** | **Wiring & gates.** Workspace member, `FamilyLedgerDebtPlannerServiceFunction` (+ 2 consumer functions + schedule) in `services-template.yaml`, `.sqlx` refresh, ARM64 builds, `sam validate --lint`, dev deploy + new smoke tests (register loan → pay → see ledger row → plan), docs sync (`api-design`, `database-schema`, deployment hub incl. DLQ/sweep runbook, SAM README), 2-axis code review. | SAM, `.sqlx/`, docs | All Gate 2 commands | 1 d | B4, B8 (and B6 if it is in scope) |

**Backend must-have ≈ 14 dev-days** (B0 2 + B1 1 + B2 2 + B3 2 + B4 3 + B7 2.5 + B8 0.5 + B9 1); B6 stretch 1.5 d; B5 (2 d) and plan persistence (0.5 d) moved to Sprint 5.

### Phase 1 Definition of Done (Gate 2)

- [x] All Sprint 4 `VO`/`FM`/`LN`/`LD` rules **of the slices in scope** `Approved` with 1:1 blind tests; rules of cut or reserved slices stay `Draft` or unwritten; `spec_traceability` green.
- [x] `module_boundaries` green with the `debt` row and `debt/repayment` sub-rule (no `ledger → debt`, no sideways imports); `event_wire_format` has a golden for every new `DomainEvent` variant and the existing goldens are unchanged.
- [ ] `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, PG16 suite (`cargo test -p infrastructure -- --ignored --test-threads=1` + `ledger_events_pg` + `debt_events_pg`) green *(clippy & offline tests green; Docker PG16 suites pending workstation)*.
- [ ] Engine coverage ≥ 95 % (`cargo llvm-cov`), report attached to the PR *(pending workstation with `cargo-llvm-cov`)*.
- [x] Consumers proven idempotent under duplicate delivery and lost publish (PG16 tests authored + offline tests green); each DLQ and the stale-pending metric have an alarm.
- [ ] `sam validate --lint`, ARM64 builds for all Lambdas, dev deploy + smoke tests pass *(pending workstation with SAM CLI & `cargo-lambda`)*.
- [x] Docs synced; 2-axis code review done.

---

## 6. Phase 2 — Frontend (`frontend-web/features/debt/`)

Same rules as Sprint 3: **UI mock approval gate** before each screen, zero JS float math on money **and rates** (percent strings formatted, never multiplied in JS), EN/RU parity, every new `error.code` localized, `features/debt` never imports `features/accounts` or `features/ledger` (use `shared/services/accounts-lookup.ts`).

| Slice | Deliverables | Tests | Est. | Blocked by |
| :--- | :--- | :--- | :--- | :--- |
| **U0** | Lazy `/workspace/loans` child route; `AppShell` placeholder → live link (`canViewLoans`); `WorkspaceStore` selector `canManageLoans` (Owner/Member); `NonNegativeMoneyDto` in `shared/models/financial.ts` + Debt DTOs; Sprint 4 error codes EN/RU (incl. `NEGATIVE_AMOUNT`, `INVALID_LOAN_KIND_ID`, `INVALID_LOAN_ID`, `INVALID_LOAN_PAYMENT_ID`, and all Debt `404`/`409`/`410`/`422` codes); shared `PercentDisplay`; ledger feed shows `loan_payment` rows with a "Loan payment" badge (and the loan name in `description`) linking to **`/workspace/loans` when `workspaceStore.canViewLoans()` is `true`** and rendering as a plain non-link badge when `false` (`U0-A`, no feature import). | RBAC selectors (4 roles + Guest `view_loans` vs `view_all_transactions`-only), ESLint boundary, i18n parity | 1 d | Gate 2 (B9) |
| **U1** | **Loans portfolio** (`/workspace/loans`): cards/table by kind, balance via `MoneyDisplay`, rate, next payment date, status, totals per currency. **Register/Edit/Delete dialogs** (kind combobox incl. custom kinds, immutable fields on edit; no card-link picker until Sprint 5). Help text: revolving credit-card debt is entered as a fixed-balance loan until Sprint 5. **Loan kinds dialog** (system read-only + family CRUD). | 4-role visibility, immutable fields, `409`/`410`/`422` mapping | 1.5 d | U0 |
| **U2** | **Loan detail** (`/workspace/loans/:id`): metadata, payments history (keyset), "pending ledger" badge, **Record payment** dialog (pre-filled suggested split, `principal + interest == amount` validated with decimal strings, payer account picker, idempotency key per attempt, confirm step showing split + payer). *Stretch with B6:* **Reverse latest payment** confirm dialog. | split validation without floats, idempotency key reuse on retry, `409/410/422` (reverse-on-latest-only test with B6) | 1.75 d | U1 |
| **U3** | **Repayment planner** (`/workspace/loans/plan`, route declared before `:id`): strategy toggle, extra-budget input, compute (one call per strategy), side-by-side summary tables (baseline vs Avalanche vs Snowball: payoff date, total interest, interest saved), per-loan payoff order table, monthly balance table, negative-amortization warning, `EXCHANGE_RATE_UNAVAILABLE` message. No chart (Sprint 5). | tables from server strings, error states, route order | 1 d | U2 |
| **U4** | Hardening to the Gate 3 level: bundle budgets, CSP, basic a11y checks, 2-axis code review. | `pnpm lint && pnpm test && pnpm build` | 0.25 d | U3 |

**Frontend must-have ≈ 5.5 dev-days** (U0 1 + U1 1.5 + U2 1.75 + U3 1 + U4 0.25); reverse dialog ≈ 0.25 d is stretch with B6.

### Phase 2 Definition of Done (Gate 3)

- [ ] Every new screen/dialog approved via interactive mock first.
- [ ] Zero float arithmetic on money or rates; amounts from backend decimal strings only.
- [ ] EN/RU 100 % key parity and 100 % coverage of the Sprint 4 `error.code`s that are in scope.
- [ ] `pnpm lint`, `pnpm test`, `pnpm build` (production budgets) green; code review done.

---

## 7. Risks & mitigations

| Risk | Mitigation |
| :--- | :--- |
| Capacity: ≈ 22.5 d must-have vs 20 d; ≈ 2.5 d overrun accepted (`S4-P0-1`). | Re-check at the end of week 2; if behind, B6 stays out and U4 stays at the gate level. Any further slip is reported, not absorbed silently. |
| Sprint 3 carry-over (C1–C3) eats Sprint 4. | Workstream 0 is ≈ 1.5 d and time-boxed; C1 diagnosis capped at 0.5 d, then reported. |
| Wrong loan payment cannot be corrected while B6 is stretch. | Accepted risk; the Record payment dialog has a confirm step showing the split and payer account. B6 is the first Sprint 5 item if cut. |
| Credit-card debt goes stale until Sprint 5: an unlinked loan's balance moves only with payments, and manual adjustments are stretch. | U1 help text; the plan treats such a loan as a fixed balance. B5 is a Sprint 5 must-have. |
| Debt context grows sideways into `ledger`/`accounts` internals, or `ledger` starts importing `debt`. | `module_boundaries.rs` with the `debt` row and `debt/repayment` sub-rule fails CI (`S4-P0-16`). |
| Shared `DomainError`/`DomainEvent` grow and break the wire format by accident. | Goldens per new variant in B0; existing goldens must not change; per-context split deferred (`S4-P0-17`). |
| First Debt consumers: duplicates, preconditions not met, poison messages. | Idempotent writes by unique keys; not-ready messages acked and picked up by the sweep; DLQ + alarm; PG16 duplicate tests (B4, B6). |
| Event lost between commit and publish (no outbox, ADR-0017). | Reconciliation sweep every 15 min + stale-pending alarm (`S4-P0-12`); PG16 lost-publish test. |
| Loan payment accepted but ledger step fails (account deleted in between). | Synchronous payer validation in B3; DLQ alarm; "pending ledger" visible in UI; runbook entry in deployment hub. |
| OCC contention on one loan row (two members paying at once). | `FOR UPDATE` + `OCCRetryConfig`; PG16 concurrency test in B3. |
| Engine edge cases (negative amortization, rounding, 50-year horizons). | Hand-computed fixtures + property tests + ≥ 95 % coverage; deterministic tie-breaks. |
| `spec_traceability` broken by early approvals (happened in Sprint 3). | Rules stay `Draft` until their slice starts (cut slices stay `Draft` or unwritten); gate runs on every commit. |
| Cross-currency loan payments wanted now. | Explicit Sprint 5 backlog item (`S4-P0-4`); transfer-then-pay workaround documented in UI help text. |

---

## 8. Cut line (applied: `S4-P0-1` = B + option i)

**Tier 1 — decided** (≈ 2 d saved):

| Must (Sprint 4) | Stretch → Sprint 5 |
| :--- | :--- |
| B0–B4, B7, B8, B9; U0–U3; U4 to the Gate 3 level | B6 payment reversal + U2 reverse dialog (wrong payments stay uncorrectable meanwhile, §7) |
| Single-currency plans + baseline | Manual balance adjustments (`LoanBalanceAdjusted`) |
| | Plan history list, `?preview=true` |
| | U4 a11y polish beyond the gates |

**Tier 2 — decided 2026-12-04** (≈ 3.5 d saved):

| Cut → Sprint 5 | Saves | Consequence |
| :--- | :--- | :--- |
| B5 credit-card linking + linked payments + U1 link picker (`S4-P0-2`, `-10`, `-18`) | ≈ 2.5 d | Credit-card debt is entered as an unlinked loan with a fixed balance until Sprint 5. |
| Plan persistence + `is_stale` (`S4-P0-13` A) | ≈ 0.5 d | The plan is computed on every request; nothing to go stale. |
| U3 chart | ≈ 0.5 d | Tables only; no visual timeline. |

---

## 9. Sprint 5 hand-offs created by this plan

- **Must:** B5 credit-card linking with derived balance and linked payments (ADR-0014 revision, `S4-P0-2`/`-10`/`-18`, rules `LN-22..27`, migration `idx_loans_linked_account`).
- B6 payment reversal + its UI, if it does not make Sprint 4 (`LN-28..31`, `LD-31..32`).
- Stored plans with `portfolio_hash` / `is_stale` (`S4-P0-13` A, migrations `portfolio_hash`, `plan_currency`, `idx_repayment_plans_family`), plan history, `?preview=true`, planner chart (library choice).
- Manual balance adjustments (`LoanBalanceAdjusted`).
- Cross-currency loan payments (`S4-P0-4`).
- `LinkedObligationsReader` real implementation from `recurring_payments.linked_loan_id` (ADR-0010) → `DebtServiceCost` includes insurance.
- True Disposable Surplus as a default `extra_budget` once budgets exist (ADR-0013).
- `LoanPaidOff` → notification consumer (Sprint 6).

---

## 10. Execution tracker

| Phase / Slice | Status | Notes |
| :--- | :--- | :--- |
| Sprint 3 merge + domain refactor | ✅ Done | Both merged to `main`; `feature/sprint-4` cut in all 3 repos (2026-12-04). |
| Workstream 0 — carry-over `W0.1–W0.4` | 🔄 W0.1–W0.3 committed (`3c069c7`, `f1f4ca5`); W0.4 dev DSQL recreated | **W0.1** count **42** + all 24 indexes enforced in `migration_invariants.rs` & `migrations_pg.rs` (`ALTER TABLE` banned). **W0.2 (C1)**: fixed test assertion to match `LD-19`. **W0.3**: `infrastructure::events::consumer` (`EventHandler`, `consume_batch`, parse/response helpers); `snapshot_worker` reuses helpers. Dev DSQL schema recreated with `42` migrations and `11` seeded loan kinds. |
| Phase 0 — Decisions | ✅ Done (rev. 6, 2026-12-08) | All `S4-P0-*` + Dec 8 review alignments (`Money<S>`, ledgerization event payloads, `U0-A`) decided by the human. ADR-0023 and ADR-0007/0008/0009 Dec 4 & Dec 8 revisions `Accepted`. Glossary, architecture docs, and `Draft` rules (`LD-28..32`, `LN-01..48`) synced. |
| **B0 — Debt Planner Prefactoring** | ✅ Done (2026-12-08) | Generic `Money<S>`, `domain::debt` skeleton + `module_boundaries.rs`, `ManageLoans`, `DEBT_ROUTE_POLICIES`, errors/events/goldens, migrations `000010`/`000027`, system loan kind seeder (`11` v4 kinds), `VO-19..23` & `FM-33..34` `Approved` with 1:1 tests, dev Aurora DSQL recreated (`42` migrations). |
| **B1 — Loan Kinds** | ✅ Done (2026-12-08) | `LN-01..05` `Approved` with 1:1 coverage (`ln_01_*`–`ln_05_*`); `domain::debt::LoanKind` + `LoanKindRepository`, `DsqlLoanKindRepository` + PG16 suite, `debt_planner_service` (`/loan-kinds`, `/loan-kinds/{id}`). |
| **B2 — Loan Registry** | ✅ Done (2026-12-09) | `LN-06..12` `Approved` with 1:1 traceability (`ln_06_*`–`ln_12_*`); `domain::debt::Loan` (`PositiveMoney` initial balance, `payment_due_day` anchored `1..=31`), `DsqlLoanRepository` + PG16 suite, `debt_planner_service` (`/loans`, `/loans/{id}`) + 7-actor RBAC Axum tests (`PaidOff` immutable via `PUT`, `linked_account_id` rejected `400`, `balance_source: "manual"`). Dev Aurora DSQL schema reset deferred to another workstation. |
| **B3 — Loan Payments (debt side)** | ✅ Done (2026-12-09) | `LN-13..20`, `LN-46..47` `Approved` with 1:1 traceability (`ln_13_*`–`ln_20_*`, `ln_46_*`, `ln_47_*`); `domain::debt::LoanPayment` + `Loan::record_payment_at` / `suggested_split`, `DsqlLoanRepository` OCC payments + keyset pagination, `POST/GET /loans/{id}/payments` (`ViewLoans` + `authorize_account_recording` incl. Guest helpers), `GET /loans/{id}` `suggested_next_payment`, PG16 concurrency + Layer 2b Axum tests. |
| **B4 — Ledgerization Choreography** | ✅ Done (2026-12-09) | `LD-28..30`, `LN-21`, `LN-48` `Approved` with 1:1 traceability (`ld_28_*`–`ld_30_*`, `ln_21_*`, `ln_48_*`); `Transaction::record_loan_payment_at`, `LoanRepository::{link_payment_transaction, find_pending_ledgerization}`, `ledger_events` & `debt_events` Lambda binaries + 15-min reconciliation sweep & EMF stale-pending alarm, SAM wiring (`services-template.yaml`), Layer 1 + offline + PG16 E2E choreography tests. |
| **B7 — Payoff Engine (pure domain)** | ✅ Done (2026-12-09) | `LN-32..43` `Approved` with 1:1 traceability (`ln_32_*`–`ln_43_*`, incl. `proptest` properties); `domain::debt::repayment` (`RepaymentPlanCalculator::simulate`, `Strategy`, `compute_monthly_interest`), Avalanche/Snowball (fixed start order), rollover, baseline, 600-mo cap, `negative_amortization`; `module_boundaries.rs` green (`debt::repayment` imports `shared_kernel`/`errors` only). `cargo-llvm-cov` check deferred to workstation/CI. |
| **B8 — Plan API (compute-only)** | ✅ Done (2026-12-09) | `LN-44..45` `Approved` with 1:1 traceability (`ln_44_*`–`ln_45_*`); `POST /loans/repayment-plan/generate` wired before `/loans/{id}`, `AppState` extended with `ExchangeRateReader` + `LinkedObligationsReader` (`ZeroLinkedObligationsReader`), `ApiError.missing_pairs` extension field for `422 EXCHANGE_RATE_UNAVAILABLE`, `api-design.md` synced, 7-actor RBAC + FX + validation integration tests (`repayment_plan_api`). |
| **B6 — Payment Reversal** | ✅ Done (2026-12-09) | `LN-28..31`, `LD-31..32` `Approved` with 1:1 traceability; `Loan::reverse_latest_payment_at`, `LoanPayment::mark_reversed`/`to_reversed_event`, `Transaction::reverse_loan_payment_at` (standalone `Reversal`), `DsqlLoanRepository::reverse_payment` + `DsqlTransactionRepository::reverse_loan_payment`, `POST /loans/{id}/payments/{payment_id}/reverse`, `ledger_events`/`debt_events`/`snapshot_worker` + SAM EventBridge rules (`LoanPaymentReversed`, `LoanPaymentReversalLedgerized`), Layer 1 + Layer 2a + Layer 2b tests. |
| **B9 — Wiring & Gates** | 🔄 In progress (2026-12-09) | `FamilyLedgerDebtPlannerServiceFunction` (13 HTTP routes) wired in `services-template.yaml`; post-review fixes applied (loan-rename replay, EMF sweep metric ordering, plan FX/4-dp precision, high-APR negative-amortization saturation, `debt_loans_same_currency` CHECK + 2 async sweep indexes bringing migrations to **44 / 26 indexes**); `sam/README.md`, `backend/README.md`, `api-design.md`, `database-schema.md`, `deployment/README.md`, `aws-deployment-and-teardown.md` (§4.8 DLQ/sweep runbook), and `smoke-tests.md` (§2C) synced; `SQLX_OFFLINE=true` gates green. Pending workstation/AWS: Docker PG16 suites, `cargo llvm-cov`, `sam validate --lint`, ARM64 builds, dev deploy + §2C smoke tests. |
| Phase 2 — Frontend `U0`–`U4` | ⏳ Not started | Blocked by Gate 2. |
