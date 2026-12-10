# 0009. Event-Driven Loan Payment Ledgerization via EventBridge

* **Status**: Accepted (revised 2026-12-04 — ledger row shape, consumer pattern, reconciliation sweep, standalone reversal; originally Accepted 2026-08-26; amended 2026-12-08 and 2026-12-09) — see [Revision 2026-12-04](#revision-2026-12-04--sprint-4-phase-0), [Amendment 2026-12-08](#amendment-2026-12-08--pre-implementation-alignment), [Amendment 2026-12-09](#amendment-2026-12-09--implementation-time-decisions)
* **Date**: 2026-08-26 (revised 2026-12-04; amended 2026-12-08 and 2026-12-09)
* **Deciders**: Dmitri Astafiev
* **Related**: [ADR-0017](0017-cdc-and-event-publishing-strategies.md), [ADR-0014](0014-credit-card-explicit-loan-link.md), [`sprint_4_plan.md`](../roadmap/sprint-4/sprint_4_plan.md) (`S4-P0-2`, `-3`, `-4`, `-5`, `-12`), [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md)

## Context and Problem Statement

When a loan payment is recorded, two primary domain operations must occur across distinct bounded contexts:
1. **Debt Planner Context**: Record the payment in `debt_loan_payments` (with principal/interest split) and reduce the `debt_loans` balance.
2. **Ledger Core Context**: Insert a financial movement record into `ledger_transactions` (with kind `loan_payment`), deducting money from the corresponding `PaymentAccount` (source account) and updating budget envelope spent amounts.

These two operations belong to separate aggregate roots (`Loan` and `Transaction`), which are implemented in separate microservices (`debt_planner_service` and `ledger_service`) running as distinct AWS Lambda functions. 

Direct synchronous cross-table writes in Aurora DSQL create high Optimistic Concurrency Control (OCC) conflict risks across service boundaries, violate bounded context independence, and couple microservice deployments.

## Decision Drivers

* **Bounded Context Isolation** — `debt_planner_service` must not directly manipulate `ledger_transactions` or bypass the Ledger Core domain logic.
* **OCC Optimization & Fault Isolation** — failures or retries in ledger recording must not roll back or block loan payment registration.
* **Eventual Consistency & Idempotency** — at-least-once message delivery from AWS EventBridge must not cause duplicate payments or corrupted ledger balances.

## Considered Options

1. **Synchronous Cross-Service Write (or Two-Phase Commit)** — `debt_planner_service` writes to both `debt_loan_payments` and `ledger_transactions` in a single distributed transaction. (Rejected: tightly couples databases, high OCC contention, breaks bounded context separation).
2. **Event-Driven Choreography via AWS EventBridge** — `debt_planner_service` records the loan payment locally and emits `LoanPaymentRecorded`. `ledger_service` consumes the event, creates the immutable ledger entry, and emits `LoanPaymentLedgerized` to confirm linkage. (Chosen).

## Decision Outcome

Chosen option: **Option 2 — Event-Driven Choreography via AWS EventBridge**.

### End-to-End Event Flow

```
[ Client / User ]
       │  POST /loans/{id}/payments (with idempotency_key)
       ▼
┌──────────────────────────────────────────────────────────┐
│ debt_planner_service (Lambda)                            │
│  1. INSERT debt_loan_payments                            │
│  2. UPDATE debt_loans SET balance_value -= principal     │
│  3. Publish to EventBridge: LoanPaymentRecorded          │
└──────────────────────────────┬───────────────────────────┘
                               │
                               ▼ EventBridge Bus
┌──────────────────────────────────────────────────────────┐
│ ledger_service (Lambda Consumer)                         │
│  1. Deduplicate event by event.payment_id                │
│  2. INSERT ledger_transactions                           │
│     (kind='loan_payment', idempotency_key=payment_id,    │
│      source_account_id=..., amount=...)                  │
│  3. Publish to EventBridge: LoanPaymentLedgerized        │
└──────────────────────────────┬───────────────────────────┘
                               │
                               ▼ EventBridge Bus
┌──────────────────────────────────────────────────────────┐
│ debt_planner_service (Consumer)                          │
│  1. UPDATE debt_loan_payments                            │
│     SET linked_transaction_id = event.transaction_id     │
│     WHERE id = event.payment_id                          │
└──────────────────────────────────────────────────────────┘
```

### Event Filter Rule for Credit Card Linked Loans

Because `TransactionRecorded` domain events are published to EventBridge when ledger entries are created to update linked credit card loans (see ADR-0014), the event handler **must ignore** transactions where `kind IN ('loan_payment', 'reversal')`. This prevents a loan payment from erroneously re-increasing or re-decrementing the loan balance.

### Positive Consequences

* Clean architectural decoupling: `debt_planner_service` and `ledger_service` remain fully independent Lambdas.
* Resilience against temporary database unavailability or cold-start spikes in downstream services.
* Full idempotency guaranteed by using `payment_id` as the transaction's `idempotency_key`.

### Negative Consequences / Trade-offs

* Eventual consistency: the ledger transaction appears milliseconds after the loan payment response returns 201 Created.
* Cross-service traceability requires tracking `linked_transaction_id` asynchronously.

## Compliance & Invariants

* `debt_planner_service` **must never** execute SQL queries against `ledger_transactions`.
* `ledger_service` **must** handle `LoanPaymentRecorded` events and ensure idempotent transaction creation using `payment_id`.
* Linked credit card balance synchronization **must** ignore `ledger_transactions` with `kind IN ('loan_payment', 'reversal')`.

---

## Revision 2026-12-04 — Sprint 4 Phase 0

*Accepted by the human on 2026-12-04.*

**Revision context.** The flow above names the events but leaves open what the ledger row looks like, how consumers run, what happens when an event is lost or arrives early, and how a wrong payment is undone. Since this ADR, Sprint 3 shipped the first consumer (`snapshot_worker`, EventBridge → SQS + DLQ → Lambda) and direct publishing after commit without an outbox ([ADR-0017](0017-cdc-and-event-publishing-strategies.md)), which can lose an event if the Lambda dies between commit and publish. Ledger rule `LD-27` already blocks amending or deleting `loan_payment` rows, and the existing `TransactionReversed` event describes only an amend pair. Decisions `S4-P0-3`, `-4`, `-5`, `-12` (A), taken by the human on 2026-12-04, resolve this. The choreography itself (option 2) is unchanged.

### Changes

1. **Ledger row for a loan payment** (`S4-P0-3`). Built only by `Transaction::record_loan_payment_at` from `LoanPaymentRecorded`:
   - `kind = loan_payment`; `source_account_id` = payer account (required); `amount` = full payment (`PositiveMoney`);
   - `destination_account_id = None` in Sprint 4 (the linked card from Sprint 5); `category_id = None`;
   - `idempotency_key = payment_id`; `occurred_at = paid_at` at `12:00:00Z` (same calendar date for UTC−12 … UTC+11); `recorded_by` from the event.
   - The ledger then emits **`TransactionRecorded`** (so `snapshot_worker` updates balances with no new code) **and** `LoanPaymentLedgerized`.
   - `POST /transactions` with `kind = loan_payment` stays `422`; `ledger` never imports `debt` (ADR-0023).
2. **Same currency only** (`S4-P0-4`). The payer account currency must equal the loan currency (`422 CURRENCY_MISMATCH`); cross-currency loan payments arrive in Sprint 5 with exchange rates.
3. **Synchronous payer check.** Before accepting a payment, `debt_planner_service` checks the payer account through the `ledger::AccountAccessReader` port and the public ledger-rights function (`LD-21`): active, same currency, and either `RecordAnyTransaction` or `RecordOwnTransactions` + own account. The async ledger step therefore almost never fails on business rules.
4. **Consumer pattern** (`S4-P0-12`). EventBridge rule (`detail-type` filter) → **Standard SQS + DLQ** (visibility timeout 60 s *(superseded 2026-12-09 by [`IMP-11`](../roadmap/sprint-4/sprint_4_implementation_decisions.md): 180 s / 360 s, amendment item 6)*, `maxReceiveCount` 5) → Lambda with `ReportBatchItemFailures`, on the shared consumer harness extracted from `snapshot_worker`. Consumers are a second `[[bin]]` in the owning service crate: `ledger_events` (in `ledger_service`), `debt_events` (in `debt_planner_service`). One CloudWatch alarm per DLQ. Detail-types are the unversioned PascalCase variant names.
5. **Idempotency by construction.** Ledger: `UNIQUE (family_id, idempotency_key)`. Debt: `UPDATE debt_loan_payments SET linked_transaction_id = $1 WHERE id = $2 AND linked_transaction_id IS NULL`. A message whose precondition is not met yet (e.g. a reversal before the original is ledgerized) is **acknowledged without action** and picked up again by the sweep.
6. **Reconciliation sweep.** `debt_events` also runs on an EventBridge Scheduler rule every 15 minutes and republishes `LoanPaymentRecorded` for payments still without `linked_transaction_id` after 10 minutes, and `LoanPaymentReversed` for reversals still without `reversal_transaction_id` after 10 minutes. A metric and alarm fire when anything is pending for more than 1 hour. The UI shows the payment as "pending ledger" meanwhile.
7. **Standalone reversal** (`S4-P0-5`; implementation is Sprint 4 stretch *(implemented in Sprint 4 B6, 2026-12-09)*). `LoanPaymentReversed` → `ledger_events` → `Transaction::reverse_loan_payment_at` writes a `Reversal` row with `amendment_of_id` = the `loan_payment` row and **no corrected row**, keyed by `derive_reversal_idempotency_key`, and emits a **new** `LoanPaymentReversalLedgerized` event (`reversal_transaction_id`, `amendment_of_id`, source/destination account, `amount`, `original_occurred_at`, `reversed_by`, `occurred_at`). `snapshot_worker` subscribes to it; `debt_events` stores `reversal_transaction_id`. `TransactionReversed` is unchanged and still describes amend pairs only.

### Pending supersession (Sprint 5, ADR-0014 revision)

`S4-P0-2` (A, decided 2026-12-04) replaces the event-synced linked-card balance with a balance **derived at read time** from the card account's ledger balance. When the ADR-0014 revision is written with the Sprint 5 plan, it supersedes here:

- the section *Event Filter Rule for Credit Card Linked Loans* and the last compliance bullet (there is no sync consumer to filter);
- the compliance bullet "`debt_planner_service` **must never** execute SQL queries against `ledger_transactions`": the derived balance reads the card balance through the Sprint 3 balance read port. That bullet will be narrowed to "never writes, and reads only through the accounts balance port".

Nothing in Sprint 4 conflicts with the current compliance bullets: the payer check reads accounts and membership, not `ledger_transactions`.

---

## Amendment 2026-12-08 — Pre-Implementation Alignment

* **Status**: Accepted (by the human on 2026-12-08; see [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md))

1. **Ledger row `description` & `LoanPaymentLedgerized` payload** (`S4-P0-3`, `U0-A`): `LoanPaymentRecorded` carries `loan_name: LoanName`; `ledger_events` converts it to `TransactionDescription` at the consumer boundary (preserving `ADR-0023` zero `ledger → debt` imports) and passes it to `Transaction::record_loan_payment_at`. `LoanPaymentLedgerized` carries `{ family_id, payment_id, transaction_id, occurred_at }` (no `loan_id`), so duplicate/sweep replays rebuild it directly from the persisted `Transaction`.
2. **`LoanPaymentReversalLedgerized` carries `payment_id`** (`S4-P0-5`): Change 7 includes both `family_id: FamilyId` and `payment_id: LoanPaymentId` on `LoanPaymentReversalLedgerized` so `debt_events` updates `debt_loan_payments.reversal_transaction_id` by primary key `(family_id, id)`.
3. **Payer rights helper** (`e4c9257`): Change 3 uses `domain::ledger::authorize_account_recording(actor: FamilyActor, account: &AccountAccess)`.

---

## Amendment 2026-12-09 — Implementation-Time Decisions

* **Status**: Accepted (by the human on 2026-12-09) — see [`sprint_4_implementation_decisions.md`](../roadmap/sprint-4/sprint_4_implementation_decisions.md)
* **Spec rules**: `LN-21`, `LN-51` ([`loan-repayment.md`](../../backend/specs/domain/loan-repayment.md)), `LD-28`, `LD-29`, `LD-31` ([`ledger-immutability.md`](../../backend/specs/domain/ledger-immutability.md)), approved 2026-12-09

1. **Who may record and reverse (`IMP-5` A, confirms the 2026-12-04 rights rule).** `ViewLoans` plus ledger rights on the payer account (`authorize_account_recording`): Owner/Member on any account; a Guest with `view_loans` + `record_any_transaction` on any account, with `view_loans` + `record_own_transactions` on own accounts; Child never (no `ViewLoans`). Authorization runs before loan and account state checks. A reversal is authorized against the original payment's source account.
2. **Ledger idempotency key (review fix, replaces Change 2's `idempotency_key = payment_id`).** The `loan_payment` row's key is `derive_loan_payment_idempotency_key(family_id, payment_id)` (SHA-256 with its own domain separator → UUID v8), so no client-chosen `POST /transactions` key can occupy it.
3. **Replay re-sends both events (review fix, refines Change 5).** A duplicate `LoanPaymentRecorded` re-publishes `TransactionRecorded` **and** `LoanPaymentLedgerized`, rebuilt from the stored row, so a lost snapshot trigger is repaired by the sweep as well.
4. **Bounded sweep and failure state (`IMP-12` C, refines Change 6).** Each republish increments `debt_loan_payments.ledger_attempts` and sets `last_republished_at`; candidates are taken `last_republished_at ASC NULLS FIRST` (no head-of-line blocking). After `8` attempts the payment gets `ledger_failed_at`, is no longer republished, is counted in the `FailedLoanPaymentLedgerizations` metric (alarm), and shows `ledger_status: "failed"`. Completing a step (link or reversal link) resets the counter and clears the failure. The runbook ([`aws-deployment-and-teardown.md` §4.8](../deployment/aws-deployment-and-teardown.md)) describes the fix (restore the account and reset the counter, or reverse the payment). A payment reversed before it was ledgerized is **not** short-cut to "no ledger needed": that would race with a `LoanPaymentRecorded` already in flight.
5. **Loan name on republish (`IMP-13` A).** The sweep rebuilds `LoanPaymentRecorded` with the loan's current name; the ledger replay check ignores `description` for loan payments.
6. **Queue settings (`IMP-11` A, replaces "visibility timeout 60 s" in Change 4).** Visibility timeout = 6 × the consumer's function timeout (`ledger_events` 180 s, `debt_events` 360 s), per AWS guidance; `maxReceiveCount` stays 5.
7. **Sweep conditions (clarifies Change 6).** Pending reversals are republished only when `reversed_at IS NOT NULL AND reversal_transaction_id IS NULL AND linked_transaction_id IS NOT NULL`; the link update is tenant-qualified (`WHERE family_id = $1 AND id = $2 AND linked_transaction_id IS NULL`).
