# 0008. LoanPayment as Explicit Child Entity of the Loan Aggregate

* **Status**: Accepted (revised 2026-12-04 — typed IDs, VOs, rate as fraction, lifecycle, latest-only reversal; originally Accepted 2026-08-26; amended 2026-12-08 and 2026-12-09) — see [Revision 2026-12-04](#revision-2026-12-04--sprint-4-phase-0), [Amendment 2026-12-08](#amendment-2026-12-08--pre-implementation-alignment), [Amendment 2026-12-09](#amendment-2026-12-09--implementation-time-decisions)
* **Date**: 2026-08-26 (revised 2026-12-04; amended 2026-12-08 and 2026-12-09)
* **Deciders**: Dmitri Astafiev
* **Related**: [ADR-0023](0023-domain-crate-bounded-context-modules.md), [`sprint_4_plan.md`](../roadmap/sprint-4/sprint_4_plan.md) (`S4-P0-5`, `S4-P0-8`, `S4-P0-9`, `S4-P0-15`, `S4-P0-18`), [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md)

## Context and Problem Statement

In the initial domain documentation, `payments: Vec<LoanPayment>` was referenced inside the `Loan` aggregate root, but `LoanPayment` was never explicitly specified as a domain entity or given a defined struct. Meanwhile, the `debt_loan_payments` persistence table was given its own UUID primary key, an `idempotency_key`, and separate `principal_portion` and `interest_portion` monetary columns. 

Without an explicit `LoanPayment` entity in the domain model, critical business invariants cannot be enforced within domain boundaries:
1. The mathematical invariant `principal_portion + interest_portion == amount` would have to be checked in an ad-hoc manner in handlers or SQL triggers.
2. The remaining balance projection after a payment cannot be validated consistently.
3. Event deduplication and linkage to ledger transactions (`linked_transaction_id`) lack a clear entity lifecycle.

## Decision Drivers

* **Domain Invariant Enforcement** — financial calculations such as payment split must be guaranteed by domain constructors and methods, never relying solely on database constraints.
* **DDD Aggregate Integrity** — all mutations to loan state (balance reduction, payoff transitions) must be mediated by the `Loan` aggregate root through child entity interactions.
* **Auditability & Traceability** — each payment record must maintain its own unique identity and correlation with downstream ledger movements.

## Considered Options

1. **Anonymous struct / raw tuple inside `Vec`** — rejected because it prevents domain-level method attachment, validation, and serialization consistency.
2. **Value Object representation** — rejected because loan payments have independent lifecycle identities (UUID PKs), are referenced across bounded contexts, and must be deduplicated via unique idempotency keys.
3. **Explicit Child Entity within `Loan` Aggregate Root** — chosen.

## Decision Outcome

Chosen option: **Option 3 — Explicit Child Entity within `Loan` Aggregate Root**. `LoanPayment` is formalized as an entity whose lifecycle is managed strictly through methods on the `Loan` aggregate root.

### Domain Model Definition

```rust
// backend/domain/src/entities/loan_payment.rs
use chrono::{DateTime, NaiveDate, Utc};
use uuid::Uuid;
use crate::value_objects::Money;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LoanPayment {
    pub id: Uuid,
    pub loan_id: Uuid,
    pub family_id: Uuid,
    pub paid_at: NaiveDate,
    pub amount: Money,
    pub principal_portion: Money,
    pub interest_portion: Money,
    pub remaining_balance: Money,
    pub linked_transaction_id: Option<Uuid>,
    pub idempotency_key: Uuid,
    pub created_at: DateTime<Utc>,
}
```

### Invariant Enforcement on `Loan` Aggregate

Payments must only be created via the `Loan::record_payment(...)` method:

```rust
impl Loan {
    pub fn record_payment(
        &mut self,
        source_account_id: AccountId,
        paid_at: NaiveDate,
        amount: Money,
        principal_portion: Money,
        interest_portion: Money,
        idempotency_key: Uuid,
    ) -> Result<(LoanPayment, Vec<DomainEvent>), DomainError> {
        // Enforce split invariant: principal + interest must equal total amount
        let calculated_total = principal_portion.add(&interest_portion)?;
        if calculated_total != amount {
            return Err(DomainError::InvalidPaymentSplit {
                principal: principal_portion.to_string(),
                interest: interest_portion.to_string(),
                total: amount.to_string(),
            });
        }

        // Currencies must match loan balance currency
        if amount.currency() != self.current_balance.currency() {
            return Err(DomainError::CurrencyMismatch {
                expected: self.current_balance.currency().to_string(),
                actual: amount.currency().to_string(),
            });
        }

        // Compute new balance
        let new_balance = self.current_balance.sub(&principal_portion)?;
        self.current_balance = new_balance.clone();

        let payment_id = Uuid::new_v4();
        let payment = LoanPayment {
            id: payment_id,
            loan_id: self.id,
            family_id: self.family_id,
            paid_at,
            amount,
            principal_portion,
            interest_portion,
            remaining_balance: new_balance.clone(),
            linked_transaction_id: None,
            idempotency_key,
            created_at: Utc::now(),
        };

        self.payments.push(payment.clone());

        // Check payoff transition
        let mut events = vec![DomainEvent::LoanPaymentRecorded {
            family_id: self.family_id,
            loan_id: self.id,
            payment_id,
            source_account_id,
            amount: payment.amount.clone(),
            principal_portion: payment.principal_portion.clone(),
            interest_portion: payment.interest_portion.clone(),
            remaining_balance: new_balance.clone(),
            occurred_at: Utc::now(),
        }];

        if self.current_balance.is_zero() {
            self.status = LoanStatus::PaidOff;
            events.push(DomainEvent::LoanPaidOff {
                family_id: self.family_id,
                loan_id: self.id,
                occurred_at: Utc::now(),
            });
        }

        Ok((payment, events))
    }
}
```

### Positive Consequences

* Mathematical invariants are strictly protected inside domain code with dedicated unit tests.
* The `Loan` aggregate maintains absolute consistency over its total remaining balance and status transitions (`Active` -> `PaidOff`).
* Clear correlation points exist for cross-context ledger integration (`linked_transaction_id`).

### Negative Consequences / Trade-offs

* Loading the `Loan` aggregate for repayment recording requires loading or projecting payment state.
* Adds a new entity file and error variants (`DomainError::InvalidPaymentSplit`) to the domain crate.

## Compliance & Invariants

* `LoanPayment` instances must never be constructed directly outside of `Loan::record_payment`.
* `principal_portion + interest_portion == amount` is non-negotiable and must be verified before emitting `LoanPaymentRecorded`.
* The `debt_loan_payments` table row must strictly map to the `LoanPayment` entity structure.

---

## Revision 2026-12-04 — Sprint 4 Phase 0

*Accepted by the human on 2026-12-04.*

**Revision context.** The sample code above predates the project's typed-ID, value-object and clock conventions and the ADR-0023 module layout. It uses raw `Uuid::new_v4()` for payments, plain `Money` for every amount, `Utc::now()` inside the aggregate, and has no overpayment check, no lifecycle rules and no way to undo a payment. Separately, `debt_loans.annual_interest_rate NUMERIC(8,6)` read as a percent caps APR at 99.999999 %, too low for the payday loans that motivated ADR-0007. Decisions `S4-P0-5`, `-8`, `-9`, `-15` (B) and `-18`, taken by the human on 2026-12-04, resolve this. The decision itself (`LoanPayment` as a child entity of `Loan`) is unchanged; the sample code above is illustrative only and is superseded by the rules below.

### Changes

1. **Location.** `Loan` and its `LoanPayment` child live in `domain/src/debt/loan.rs` ([ADR-0023](0023-domain-crate-bounded-context-modules.md)), not `entities/loan_payment.rs`.
2. **Typed IDs** (already in `shared_kernel::ids`): `LoanId` (UUID v4), `LoanPaymentId` (UUID v7, keyset-paginated), `FamilyId`, `AccountId`, `MemberId`. No raw `Uuid` in domain signatures.
3. **Money types.** `Loan.principal`, `Loan.monthly_payment`: `PositiveMoney`; `Loan.current_balance`: `Money` (≥ 0); all three in the loan's currency. `LoanPayment.amount`: `PositiveMoney`; `principal_portion`, `interest_portion`, `remaining_balance`: `Money` (≥ 0).
4. **Interest rate.** `AnnualInterestRate` VO stored as a **fraction** (`0.2499` = 24.99 %), range `0 ..= 9.999999`, which fits the existing `NUMERIC(8,6)` column. The API carries it as a percent string `annual_interest_rate_percent: "24.99"`; conversion uses `Decimal` only.
5. **Injected clock.** `Loan::record_payment_at(…, now)` takes the time; the aggregate never calls `Utc::now()`.
6. **Payment invariants**, checked in this order before any state change:
   - loan not deleted (`410 LOAN_DELETED`) and `Active` (`409 LOAN_NOT_ACTIVE`);
   - payer account currency = loan currency (`422 CURRENCY_MISMATCH`; cross-currency payments are a Sprint 5 item, `S4-P0-4`);
   - `principal_portion + interest_portion == amount` (`422 INVALID_PAYMENT_SPLIT`, existing `DomainError::InvalidPaymentSplit`);
   - `principal_portion ≤ current_balance` (`422 LOAN_OVERPAYMENT`).
7. **Payment effects.** `current_balance -= principal_portion`; `prev_next_payment_date` stores the current `next_payment_date`, which then advances one month at a time while it is `≤ paid_at`; balance `0` → status `PaidOff` + `LoanPaidOff`. *(Date-advance rule superseded 2026-12-09 by [`IMP-4`](../roadmap/sprint-4/sprint_4_implementation_decisions.md) (payment `purpose`) and [`IMP-3`](../roadmap/sprint-4/sprint_4_implementation_decisions.md) (explicit `payment_due_day`) — see amendment 2026-12-09 items 3–4.)*
8. **New `LoanPayment` fields** (written into `create_debt_loan_payments.sql` in place, `S4-P0-15` B): `source_account_id` (payer, required), `recorded_by` (member, required), `prev_next_payment_date` (required), `reversed_at`, `reversed_by`, `reversal_transaction_id` (optional).
9. **`LoanPaymentRecorded`** carries `recorded_by`, `source_account_id`, `destination_account_id` (always `None` until Sprint 5) and `paid_at` in addition to the original fields.
10. **Loan lifecycle** (`S4-P0-9`). Immutable after create: `principal`, currency, `opened_at`. Editable: name, lender, kind, rate, monthly payment, next / expected payoff dates, status. Status changes by edit only `Active ↔ Paused`; `PaidOff` is entered only by a payment and left only by a reversal (`409 INVALID_STATUS_TRANSITION`).
11. **Reversal** (`S4-P0-5`; implementation is Sprint 4 stretch *(implemented in Sprint 4 B6, 2026-12-09)*). `Loan::reverse_latest_payment_at` undoes **only the latest non-reversed payment**, so every earlier `remaining_balance` stays valid: `current_balance += principal_portion`, `next_payment_date = prev_next_payment_date`, `PaidOff → Active`, set `reversed_at` / `reversed_by`, emit `LoanPaymentReversed`. Otherwise `409 PAYMENT_NOT_LATEST` / `409 PAYMENT_ALREADY_REVERSED`.
12. **Linked credit-card loans** (`S4-P0-18`, Sprint 5; detail in the ADR-0014 revision): a payment is `principal_portion = amount`, `interest_portion = 0`, no overpayment check, no automatic `PaidOff`.

### Superseded clauses

| Original text | Replaced by |
| :--- | :--- |
| Sample struct and `record_payment` method | Changes 1–9 |
| Compliance "`LoanPayment` instances must never be constructed directly outside of `Loan::record_payment`" | … outside `Loan::record_payment_at`; a payment is reversed only through `Loan::reverse_latest_payment_at` |
| Positive consequence "status transitions (`Active` -> `PaidOff`)" | Change 10 and 11 (full lifecycle) |

---

## Amendment 2026-12-08 — Pre-Implementation Alignment

* **Status**: Accepted (by the human on 2026-12-08; see [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md))

1. **Generic `Money<S>` (`S4-P0-8`)**: After standalone `Money` was removed on 2026-12-07, Change 3's monetary types unify into a single generic `Money<S>` in `domain::shared_kernel::money` with sealed compile-time markers `AnySign` (`SignedMoney`), `NonNegative` (`NonNegativeMoney`, `>= 0`, `DomainError::NegativeAmount` → `422 NEGATIVE_AMOUNT`), and `Positive` (`PositiveMoney`, `> 0`). `Loan.principal`, `Loan.monthly_payment`, and `LoanPayment.amount` remain `PositiveMoney`; `Loan.current_balance`, `LoanPayment.{principal_portion, interest_portion, remaining_balance}`, `extra_budget`, and payoff projections use `NonNegativeMoney`. *(Clarified 2026-12-09 against the B7/B8 code: balances, interest, payments and totals in the payoff projections are `NonNegativeMoney`, but two derived values are `SignedMoney` by design: the per-month `LoanMonthEntry.principal` (= payment − interest, negative when the payment is below the month's interest, i.e. negative amortization, `LN-39`) and `PlanResult.interest_saved` (= baseline − strategy total interest, `LN-37`, a plain difference whose sign the type does not presume). Both appear with the same types in `RepaymentPlanResponse`.)*
2. **`LoanPaymentRecorded` carries `loan_name`** (`U0-A`): Change 9 adds `loan_name: LoanName` to `LoanPaymentRecorded` so `ledger_events` populates the ledger row's `description` for the Transactions feed without coupling `ledger` to `debt`.
3. **Composite `family_members` FKs & keyset index** (`S4-P0-15` B): `20260616000010_create_debt_loan_payments.sql` adds composite `FOREIGN KEY (family_id, recorded_by)` and `FOREIGN KEY (family_id, reversed_by)` referencing `family_members(family_id, id)`, and `20260616000027_idx_loan_payments.sql` indexes `(family_id, loan_id, paid_at, id)` (baseline migration count remains `42`). *Superseded count: `44` migrations / `26` async indexes after B9 (two sweep indexes); `20260616000009_create_debt_loans.sql` was also edited in place (`payment_due_day`, `debt_loans_same_currency`) — see the 2026-12-09 amendment.*

---

## Amendment 2026-12-09 — Implementation-Time Decisions

* **Status**: Accepted (by the human on 2026-12-09) — see [`sprint_4_implementation_decisions.md`](../roadmap/sprint-4/sprint_4_implementation_decisions.md)
* **Spec rules**: `LN-05`–`LN-08`, `LN-16`, `LN-18`, `LN-28`, `LN-47` revised and `LN-49`, `LN-50` added in [`loan-repayment.md`](../../backend/specs/domain/loan-repayment.md) (approved 2026-12-09)

1. **Initial balance (`IMP-1` A, refines Change 3 / amendment 2026-12-08 item 1).** At registration `current_balance` is `PositiveMoney` (`422 NON_POSITIVE_AMOUNT` for `0.00`); afterwards it is `NonNegativeMoney`. Only a payment brings it to `0.00` (`PaidOff`). Closed-loan history and zero-balance revolving credit are out of scope (Sprint 5 card linking revisits the latter).
2. **Balance above principal (`IMP-2` A).** `current_balance > principal` is accepted at registration (capitalized interest, penalties, restructuring). The backend never compares the two; the web UI asks for confirmation.
3. **Due day of month (`IMP-3` B, refines Change 7).** `Loan.payment_due_day` (`1..=31`) is the bank's contract day: optional input on create/update, derived from `next_payment_date.day()` when omitted, validated as `next_payment_date.day() == min(payment_due_day, last_day_of(month))` (`422 INVALID_PAYMENT_DUE_DAY`), always returned. `LoanPayment.prev_payment_due_day` is stored and a reversal restores it together with `next_payment_date`.
4. **Which due date a payment covers (`IMP-4` D, replaces Change 7's "advances one month at a time while it is `≤ paid_at`").** The schedule is set by the bank; `paid_at` never moves it. Each payment carries `purpose: installment | extra`. An `installment` covers exactly one scheduled due date (`next_payment_date` advances one period on `payment_due_day`); an `extra` payment never moves it. A missed instalment therefore stays visible (`next_payment_date` in the past = overdue).
5. **`PaidOff` loans are editable (`IMP-6` B, refines Change 10).** `PUT` with `status` staying `PaidOff` is accepted and updates the editable fields; `PaidOff` is still left only by a reversal.
6. **`paid_at` range (`IMP-7` B, adds to Change 6).** `opened_at ≤ paid_at ≤ today + 1 day` and `paid_at ≥` the latest non-reversed payment's `paid_at`, else `422 INVALID_PAYMENT_DATE`. Recording order and date order therefore coincide.
7. **"Latest" payment (`IMP-8` A, clarifies Change 11).** The payment recorded last (`created_at`, then `id`) — the order in which the `remaining_balance` chain was built.
8. **Clock (`IMP-14` A, enforces Change 5).** The `Utc::now()` convenience wrappers are removed from `Loan`; handlers pass `now`.
9. **Deleted loan kind (`IMP-16` A, refines ADR-0007 revision).** A loan keeps a soft-deleted kind and stays fully editable; the kind is re-validated only when `loan_kind_id` changes.
10. **Reversal payer check (review fix, refines Change 11).** `reverse_latest_payment_at` requires the payer account it is given to be the payment's `source_account_id`.
11. **Schema (in place, [`IMP-0`](../roadmap/sprint-4/sprint_4_implementation_decisions.md)).** `debt_loan_payments` gains `purpose`, `prev_payment_due_day`, `ledger_attempts`, `last_republished_at`, `ledger_failed_at` (the last three: ADR-0009 amendment 2026-12-09) inside `20260616000010_create_debt_loan_payments.sql`; the dev schema is re-created. While the application has no production data, `CREATE` migrations are edited in place; from the first production deploy they are append-only.
