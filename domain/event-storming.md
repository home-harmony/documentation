# Event Storming & Domain Events Catalog — FamilyLedger

## 1. Domain Event Flow (Direct EventBridge Publishing — ADR-0017)

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Lambda as Rust Service Lambda
    participant DSQL as Aurora DSQL
    participant EB as EventBridge
    participant Downstream as Downstream Consumers (Snapshot / Budget / Notification)

    User->>Lambda: HTTP POST /transactions (Expense $50)
    Lambda->>DSQL: INSERT INTO ledger_transactions (OCC Tx)
    DSQL-->>Lambda: Commit Success (SQLSTATE 00000)
    Lambda->>EB: PutEvents: TransactionRecorded
    Lambda-->>User: 201 Created

    par Async Fanout
        EB->>Downstream: Budget Lambda: evaluate envelope alert threshold
        EB->>Downstream: Notification Lambda: deliver alert if threshold exceeded (> 80%)
        EB->>Downstream: snapshot_worker: rebuild account snapshots (if the month is snapshotted)
    end
```

---

## 2. Domain Events Catalog

| Domain Event | Originating Context | Trigger Condition | Downstream Consumers & Side-Effects |
| :--- | :--- | :--- | :--- |
| `FamilyCreated` | Identity & Family | User creates workspace | Workspace audit log *(system default `ledger_categories` use shared global `family_id IS NULL` rows seeded idempotently by `migrate_runner`)* |
| `MemberInvited` | Identity & Family | Owner creates invite token | Delivers invite link / audit log |
| `MemberJoined` | Identity & Family | Workspace created (`Owner`) or invite accepted | Refreshes family member cache |
| `MemberRoleChanged` | Identity & Family | Owner modifies role/permissions | Updates active authorization cache |
| `MemberRemoved` | Identity & Family | Member soft-deleted | Revokes active sessions |
| `AccountRegistered` | Payment Cards & Accounts | New account added (`POST /accounts`) | Carries `{ family_id, account_id, owner_member_id, kind, currency, occurred_at }`; initializes account tracking *(account metadata updates/deletes emit 0 events)* |
| `AccountBalanceSnapshotted` | Payment Cards & Accounts | Month-end close, event-driven `SnapshotRebuild`, or nightly sweep (`snapshot_worker`) | Carries `{ family_id, account_id, snapshot_id (persisted id), year_month, closing_balance, as_of, occurred_at }` after idempotent upsert in `account_balance_snapshots`; one event per upserted month |
| `TransactionRecorded` | Ledger Core | `Income`/`Expense`/`Transfer`/`CashWithdrawal` recorded or amended (`Corrected` entry); `loan_payment` row written by `ledger_events` *(Sprint 4, implemented)* | Carries `{ family_id, transaction_id, recorded_by, kind, amount, destination_amount, source_account_id, destination_account_id, category_id, amendment_of_id, occurred_at }`; triggers budget threshold checks and a `SnapshotRebuild` from `year_month(occurred_at)` when that month is already snapshotted (`0` events on idempotent replay) |
| `TransactionReversed` | Ledger Core | `POST /transactions/{id}/amend` | Carries `{ family_id, reversal_transaction_id, corrected_transaction_id, amendment_of_id, original_kind, category_id, source_account_id, destination_account_id, amount, destination_amount, original_occurred_at, corrected_occurred_at, reversed_by, occurred_at }` (`occurred_at` = Reversal business date = `original_occurred_at`) alongside `TransactionRecorded` for the corrected entry; `snapshot_worker` rebuilds touched accounts from `min(year_month(original_occurred_at), year_month(corrected_occurred_at))` |
| `TransactionDeleted` | Ledger Core | `DELETE /transactions/{id}` soft-delete (first time only) | Carries `{ family_id, transaction_id, kind, amount, destination_amount, category_id, source_account_id, destination_account_id, original_occurred_at, deleted_by, occurred_at }` (`occurred_at` = deletion time); reverses downstream budget projections in month `original_occurred_at`; `snapshot_worker` rebuilds from that month |
| ~~`RecurringPaymentRegistered`~~ | Recurring Payments | *Not built.* Sprint 6 has no create / update / delete events for recurring payments (spec Q11) | Committed obligations are read on demand (`monthly_share`) |
| `RecurringPaymentRecorded` | Recurring Payments | `POST /recurring/{id}/records` committed (`next_due_date` advanced one period) *(Sprint 6 B1, implemented)* | Carries `{ family_id, recurring_payment_id, recurring_payment_name, record_id, payment_account_id, category_id, actual_amount, paid_date, recorded_by, occurred_at }` (`recurring_payment_name` = the item name at record time, the ledger row's description). `ledger_events` writes the `expense` row (`LD-34`); republished by the `recurring_events` sweep while pending |
| `RecurringPaymentLedgerized` | Ledger Core | `ledger_events` wrote the `expense` row of a record *(Sprint 6 B1, implemented)* | Carries `{ family_id, recurring_payment_id, record_id, transaction_id, occurred_at }`; same `transaction_id` on every replay (`LD-36`). `recurring_events` stores `linked_transaction_id` (`RC-33`) |
| `RecurringPaymentRecordReversed` | Recurring Payments | `POST /recurring/{id}/records/{record_id}/reverse` on the latest non-reversed record (`next_due_date` restored) *(Sprint 6 B1, implemented)* | Carries `{ family_id, recurring_payment_id, record_id, reversed_by, occurred_at }`. `ledger_events` writes the standalone `Reversal` (`LD-37`); not acknowledged while the original row is missing (`LD-39`) |
| `RecurringPaymentReversalLedgerized` | Ledger Core | `ledger_events` wrote the `Reversal` of a record's row *(Sprint 6 B1, implemented)* | Carries `{ family_id, recurring_payment_id, record_id, reversal_transaction_id, amendment_of_id, source_account_id, destination_account_id, amount, original_occurred_at, reversed_by, occurred_at }` (the `LoanPaymentReversalLedgerized` field set; no `TransactionReversed`). `recurring_events` stores `reversal_transaction_id` |
| ~~`RecurringPaymentMissed`~~ | Recurring Payments | *Not built (Sprint 7).* Due date passed +1 day | Push notification reminder |
| `LoanRegistered` | Debt Planner | New loan added (`POST /loans`) *(Sprint 4, implemented)* | No consumer in Sprint 4 (plans are computed on demand). Loan `PUT`/`DELETE` emit 0 events |
| `LoanKindCreated` | Debt Planner | Family creates custom kind *(Sprint 4, implemented)* | No consumer in Sprint 4. Kind rename/delete emit 0 events |
| `LoanPaymentRecorded` | Debt Planner | `POST /loans/{id}/payments` committed (balance reduced, payoff checked) *(Sprint 4, implemented)* | Carries `{ family_id, loan_id, loan_name, payment_id, source_account_id, destination_account_id, amount, principal_portion, interest_portion, remaining_balance, paid_date, recorded_by, occurred_at }` (`destination_account_id` always `None` until Sprint 5; the payment's `purpose` is not in the event). `ledger_events` inserts the `loan_payment` ledger row (`idempotency_key = derive_loan_payment_idempotency_key(family_id, payment_id)`, `description` = `loan_name`); republished by the reconciliation sweep while the payment is not ledgerized. On a duplicate delivery no second row is written, but `TransactionRecorded` and `LoanPaymentLedgerized` are re-sent, rebuilt from the stored row, so a lost first publish is repaired (`LD-29`, `Approved`; ADR-0009 amendment 2026-12-09) |
| `LoanPaymentLedgerized` | Ledger Core | `ledger_events` wrote the `loan_payment` row *(Sprint 4, implemented)* | Carries `{ family_id, payment_id, transaction_id, occurred_at }` *(no `loan_id` — rebuildable on replay directly from the persisted `Transaction`)*; emitted together with `TransactionRecorded` (which drives `snapshot_worker`). `debt_events` sets `debt_loan_payments.linked_transaction_id` |
| `LoanPaymentReversed` | Debt Planner | `POST /loans/{id}/payments/{payment_id}/reverse` on the latest non-reversed payment *(Sprint 4, implemented in B6)* | Balance, `next_payment_date`, `payment_due_day` and `Active` status already restored in the Debt write. `ledger_events` writes a standalone `Reversal` row (`amendment_of_id` = the `loan_payment` row, no corrected row). If the original is not ledgerized yet, the message is acked without action and the sweep republishes it later |
| `LoanPaymentReversalLedgerized` | Ledger Core | `ledger_events` wrote the standalone `Reversal` row *(Sprint 4, implemented in B6)* | Carries `{ family_id, payment_id, reversal_transaction_id, amendment_of_id, source_account_id, destination_account_id, amount, original_occurred_at, reversed_by, occurred_at }`. `snapshot_worker` rebuilds the payer account; `debt_events` sets `debt_loan_payments.reversal_transaction_id` by `(family_id, payment_id)`. `TransactionReversed` is not used (it describes amend pairs only) |
| ~~`CreditCardSpendingUpdatedLoanBalance`~~ | Debt Planner | *Superseded (`S4-P0-2`, Sprint 5)* | Not built. A linked credit-card loan's balance is derived at read time from the card's ledger balance; no sync event or consumer |
| `LoanPaidOff` | Debt Planner | A payment brings the loan balance to 0 *(Sprint 4, implemented)* | No consumer in Sprint 4; Sprint 7 notifies the Owner to review linked insurance. The payoff engine rolls freed payments over at compute time |
| `BudgetDraftCreated` | Budget & Limits | `POST /budget/{year}/{month}` creates a new draft *(Sprint 6 B3, implemented; Sprint 7 adds 1st-of-month scheduler trigger)* | Carries `{ family_id, budget_id, year_month, created_by, occurred_at }` (`BG-06`); `0` events on idempotent replay (`BG-04`) |
| `BudgetApproved` | Budget & Limits | `POST /budget/{year}/{month}/approve` by Owner *(Sprint 6 B3, implemented)* | Carries `{ family_id, budget_id, year_month, approved_by, occurred_at }` (`BG-28`); transitions status to `Active` and locks envelope limits |
| ~~`BudgetAlertTriggered`~~ | Budget & Limits | *Not built (Sprint 7).* Spending exceeds alert threshold (e.g. 80%) | Delivers push notification warning |
| ~~`GoalCreated`~~ | Future Planning | *Not built in Sprint 6 (Q5).* Goal create/update/cancel/delete emit 0 events | — |
| `GoalContributionRecorded` | Future Planning | `POST /goals/{id}/contributions` (`201`; 0 events on `200` replay) *(Sprint 6 B5, implemented)* | Carries `{ family_id, goal_id, goal_name, contribution_id, source_account_id, destination_account_id, amount, contributed_date, recorded_by, occurred_at }`. When both account ids are set, `ledger_events` inserts a same-currency `transfer` `SourcedTransaction` (`description = goal_name`, `LD-40`); otherwise bookkeeping-only (`LD-42`, acked with no ledger row) |
| `GoalContributionLedgerized` | Ledger Core | `ledger_events` wrote the `transfer` row of a contribution *(Sprint 6 B5, implemented)* | Carries `{ family_id, goal_id, contribution_id, transaction_id, occurred_at }`; same `transaction_id` on every replay (`LD-43`). `planning_events` stores `linked_transaction_id` (`SG-35`) |
| `GoalContributionReversed` | Future Planning | `POST /goals/{id}/contributions/{contribution_id}/reverse` on the latest non-reversed contribution *(Sprint 6 B5, implemented)* | Carries `{ family_id, goal_id, contribution_id, source_account_id, destination_account_id, reversed_by, occurred_at }`. When both account ids are set, `ledger_events` writes the standalone `Reversal` (`LD-44`); not acknowledged while the `transfer` row is missing (`LD-46` (c)) |
| `GoalContributionReversalLedgerized` | Ledger Core | `ledger_events` wrote the `Reversal` of a contribution's `transfer` row *(Sprint 6 B5, implemented)* | Carries `{ family_id, goal_id, contribution_id, reversal_transaction_id, amendment_of_id, source_account_id, destination_account_id, amount, original_occurred_at, reversed_by, occurred_at }`. `snapshot_worker` rebuilds both accounts; `planning_events` stores `reversal_transaction_id` (`SG-35`) |
| `ExchangeRatesRefreshed` | Infrastructure | Daily Scheduler fetch | Upserts latest rates in `exchange_rates`; triggers recalculation of home-currency totals |

---

## 3. EventBridge Delivery & Idempotency Rules

1. **At-Least-Once Delivery**: EventBridge delivers events with at-least-once semantics.
2. **Idempotent Consumers**: All downstream consumers must handle duplicate event delivery safely using unique entity `idempotency_key` constraints or deterministic deduplication keys (`event_id` / `payment_id` / `transaction_id`).
3. **Soft-Delete Payload Preservation**: Business entities MUST be soft-deleted (`deleted_at TIMESTAMPTZ`) rather than physically erased so downstream consumers and audit trails always retain full historical context.
4. ~~**Loan Payment Filtering**~~: *Superseded (`S4-P0-2`, Sprint 5).* There is no credit-card loan balance sync consumer; a linked loan's balance is derived at read time, so no `TransactionRecorded` filtering is needed.
5. **Snapshot Worker Ordering**: `snapshot_worker` consumes ledger events via Standard SQS + DLQ (5s batching window, partial batch failures). Because each rebuild recomputes from the full ledger, duplicate or out-of-order delivery is harmless; lost events are repaired by the nightly sweep (ADR-0006).
6. **Debt Consumers** *(Sprint 4, implemented — ADR-0009)*: Same pattern as `snapshot_worker`: EventBridge rule (`detail-type` filter) → Standard SQS + DLQ (visibility timeout = 6 × function timeout: `ledger-events` 180 s, `debt-events` 360 s — `IMP-11`; `maxReceiveCount` 5) → Lambda with `ReportBatchItemFailures`, one CloudWatch alarm per DLQ. Handlers are idempotent by unique keys (ledger: `UNIQUE (family_id, idempotency_key)`; debt: `UPDATE … WHERE … IS NULL`). A message whose precondition is not met yet is acked without action and picked up by the sweep. Detail-types are the unversioned PascalCase variant names.

### 3.1 Debt Consumers & Reconciliation Sweep *(Sprint 4, implemented)*

| Rule (detail-type) | Queue | Consumer | Action |
| :--- | :--- | :--- | :--- |
| `LoanPaymentRecorded` | `ledger-events` + DLQ | `ledger_service` bin `ledger_events` | `Transaction::record_loan_payment_at` → insert `loan_payment` row (`idempotency_key` derived from `(family_id, payment_id)`, `description` = `loan_name`, `occurred_at = paid_date 12:00:00Z`) → publish `TransactionRecorded` + `LoanPaymentLedgerized` |
| `LoanPaymentReversed` | `ledger-events` + DLQ | `ledger_service` bin `ledger_events` | `Transaction::reverse_loan_payment_at` → insert standalone `Reversal` row (key from `derive_reversal_idempotency_key`) → publish `LoanPaymentReversalLedgerized` (with `payment_id`); ack without action if the original is not ledgerized yet |
| `LoanPaymentLedgerized` | `debt-events` + DLQ | `debt_planner_service` bin `debt_events` | `SET linked_transaction_id = $1 WHERE family_id = $2 AND id = $3 AND linked_transaction_id IS NULL` |
| `LoanPaymentReversalLedgerized` | `debt-events` + DLQ | `debt_planner_service` bin `debt_events` | `SET reversal_transaction_id = $1 WHERE family_id = $2 AND id = $3 AND reversal_transaction_id IS NULL` |
| `LoanPaymentReversalLedgerized` | `snapshot-events` + DLQ (Sprint 3) | `snapshot_worker` | Rebuild the payer account's snapshots |
| EventBridge Scheduler, every 15 min | — | `debt_planner_service` bin `debt_events` (sweep handler) | Republish `LoanPaymentRecorded` for payments with `linked_transaction_id IS NULL` older than 10 min, and `LoanPaymentReversed` for payments with `reversed_at IS NOT NULL AND reversal_transaction_id IS NULL AND linked_transaction_id IS NOT NULL` older than 10 min. Candidates are taken `last_republished_at ASC NULLS FIRST`; each republish increments `ledger_attempts`, and after 8 attempts the payment gets `ledger_failed_at` (`ledger_status: "failed"`, `FailedLoanPaymentLedgerizations` metric) and is no longer republished (`IMP-12`, `LN-51`). Metric + alarm when anything is pending for more than 1 h |

### 3.2 Recurring Consumers & Reconciliation Sweep *(Sprint 6 B1, implemented)*

The loan-payment pattern of §3.1, generalised to recurring payment records (ledger rows carry `source = recurring_record`, `LD-48`):

| Rule (detail-type) | Queue | Consumer | Action |
| :--- | :--- | :--- | :--- |
| `RecurringPaymentRecorded` | `ledger-events` + DLQ | `ledger_service` bin `ledger_events` | `Transaction::record_recurring_expense_at` → insert `expense` row (key `derive_recurring_record_idempotency_key(family_id, record_id)`, `description` = `recurring_payment_name`, `occurred_at = paid_date 12:00:00Z`) → publish `TransactionRecorded` + `RecurringPaymentLedgerized`. A deleted account or category, or a currency mismatch, is not acknowledged (DLQ; the record ends `failed`) |
| `RecurringPaymentRecordReversed` | `ledger-events` + DLQ | `ledger_service` bin `ledger_events` | `Transaction::reverse_recurring_expense_at` → insert standalone `Reversal` (key `derive_recurring_record_reversal_idempotency_key`) → publish `RecurringPaymentReversalLedgerized`. **Not acknowledged** while the original row is missing (retried; the sweep republishes `RecurringPaymentRecorded` first) |
| `RecurringPaymentLedgerized` | `recurring-events` + DLQ | `recurring_service` bin `recurring_events` | `SET linked_transaction_id` on the record where it is still NULL |
| `RecurringPaymentReversalLedgerized` | `recurring-events` + DLQ | `recurring_service` bin `recurring_events` | `SET reversal_transaction_id` on the record where it is still NULL |
| EventBridge Scheduler, every 15 min | — | `recurring_service` bin `recurring_events` (sweep handler) | Republish `RecurringPaymentRecorded` / `RecurringPaymentRecordReversed` for records still pending after 10 min, oldest republish first; after 8 attempts the record gets `ledger_failed_at` (`ledger_status: "failed"`) and is no longer republished (`RC-34`). Metrics in `FamilyLedger/Recurring` |

### 3.3 Goal Contribution Consumers & Reconciliation Sweep *(Sprint 6 B5, implemented)*

Same choreography pattern as §3.1–§3.2 (`source = goal_contribution`, `LD-48`), restricted to contributions expecting a ledger row (`source_account_id IS NOT NULL AND destination_account_id IS NOT NULL`, `SG-17`, `SG-36`):

| Rule (detail-type) | Queue | Consumer | Action |
| :--- | :--- | :--- | :--- |
| `GoalContributionRecorded` | `ledger-events` + DLQ | `ledger_service` bin `ledger_events` | When both accounts are set: `Transaction::record_goal_contribution_at` -> insert `transfer` row (`description = goal_name`, `occurred_at = contributed_date 12:00:00Z`) -> publish `TransactionRecorded` + `GoalContributionLedgerized`. Otherwise bookkeeping-only: ack with 0 rows (`LD-42`) |
| `GoalContributionReversed` | `ledger-events` + DLQ | `ledger_service` bin `ledger_events` | When both accounts are set: `Transaction::reverse_goal_contribution_at` -> insert standalone `Reversal` -> publish `GoalContributionReversalLedgerized` (**not acknowledged** if original `transfer` row missing, `LD-46` (c)). Bookkeeping-only: ack (`LD-46` (a)-(b)) |
| `GoalContributionLedgerized` | `planning-events` + DLQ | `planning_service` bin `planning_events` | `SET linked_transaction_id` where NULL and reset sweep bookkeeping (`SG-35`) |
| `GoalContributionReversalLedgerized` | `planning-events` + DLQ | `planning_service` bin `planning_events` | `SET reversal_transaction_id` where NULL and reset sweep bookkeeping (`SG-35`) |
| `GoalContributionReversalLedgerized` | `snapshot-events` + DLQ | `snapshot_worker` | Rebuild source and destination account snapshots |
| EventBridge Scheduler, every 15 min | — | `planning_service` bin `planning_events` (sweep handler) | Republish `GoalContributionRecorded` / `GoalContributionReversed` for ledger-expected contributions pending >= 10 min; mark `ledger_failed_at` after 8 attempts; emit EMF metrics in `FamilyLedger/Planning` (`SG-36`). Bookkeeping-only contributions never match |

---

## 4. Event Flow: Loan Payment → Ledger Choreography *(Sprint 4, implemented — ADR-0009)*

```mermaid
sequenceDiagram
    autonumber
    actor Member as Owner / Member
    participant DebtSvc as debt_planner_service
    participant DSQL as Aurora DSQL
    participant EB as EventBridge
    participant LedgerEv as ledger_events (ledger_service)
    participant DebtEv as debt_events (debt_planner_service)

    Member->>DebtSvc: POST /loans/{id}/payments (with idempotency_key)
    DebtSvc->>DSQL: Check payer account (AccountAccessReader + ledger rights, same currency)
    DebtSvc->>DSQL: INSERT debt_loan_payments (source_account_id, recorded_by, prev_next_payment_date)
    DebtSvc->>DSQL: UPDATE debt_loans SET balance_value -= principal_portion, next_payment_date, status
    DSQL-->>DebtSvc: Commit Success (00000)
    DebtSvc-->>Member: 201 Created (ledger_status = "pending")
    DebtSvc->>EB: Publish LoanPaymentRecorded (+ LoanPaidOff if balance = 0)

    EB->>LedgerEv: SQS ledger-events: LoanPaymentRecorded
    LedgerEv->>DSQL: INSERT ledger_transactions (kind='loan_payment', idempotency_key derived from payment_id)
    DSQL-->>LedgerEv: Commit Success
    LedgerEv->>EB: Publish TransactionRecorded + LoanPaymentLedgerized { payment_id, transaction_id }

    EB->>DebtEv: SQS debt-events: LoanPaymentLedgerized
    DebtEv->>DSQL: UPDATE debt_loan_payments SET linked_transaction_id WHERE linked_transaction_id IS NULL

    Note over DebtEv: Every 15 min: republish LoanPaymentRecorded / LoanPaymentReversed<br/>still pending after 10 min; alarm if pending > 1 h
```

### 4.1 Recurring Payment Record → Ledger *(Sprint 6 B1, implemented)*

```mermaid
sequenceDiagram
    autonumber
    actor Member as Owner / Member
    participant RecSvc as recurring_service
    participant DSQL as Aurora DSQL
    participant EB as EventBridge
    participant LedgerEv as ledger_events (ledger_service)
    participant RecEv as recurring_events (recurring_service)

    Member->>RecSvc: POST /recurring/{id}/records (with idempotency_key)
    RecSvc->>DSQL: Check item, account (ledger rights), category, paid_date
    RecSvc->>DSQL: INSERT recurring_payment_records (prev_next_due_date); UPDATE next_due_date
    RecSvc-->>Member: 201 Created (ledger_status = "pending")
    RecSvc->>EB: Publish RecurringPaymentRecorded

    EB->>LedgerEv: SQS ledger-events: RecurringPaymentRecorded
    LedgerEv->>DSQL: INSERT ledger_transactions (kind='expense', source_type='recurring_record')
    LedgerEv->>EB: Publish TransactionRecorded + RecurringPaymentLedgerized { record_id, transaction_id }

    EB->>RecEv: SQS recurring-events: RecurringPaymentLedgerized
    RecEv->>DSQL: UPDATE recurring_payment_records SET linked_transaction_id WHERE linked_transaction_id IS NULL

    Note over RecEv: Reverse follows the same path with RecurringPaymentRecordReversed →<br/>Reversal row → RecurringPaymentReversalLedgerized → reversal_transaction_id.<br/>Every 15 min: republish pending events; failed after 8 attempts
```

### 4.2 Goal Contribution -> Ledger Choreography *(Sprint 6 B5, implemented)*

```mermaid
sequenceDiagram
    autonumber
    actor Member as Owner / Member / Child
    participant PlanSvc as planning_service
    participant DSQL as Aurora DSQL
    participant EB as EventBridge
    participant LedgerEv as ledger_events (ledger_service)
    participant PlanEv as planning_events (planning_service)

    Member->>PlanSvc: POST /goals/{id}/contributions (with idempotency_key)
    PlanSvc->>DSQL: Check auth, goal active, dates, accounts (same currency, src != dst)
    PlanSvc->>DSQL: INSERT goal_contributions (destination_account_id = goal.linked_account_id); UPDATE status
    PlanSvc-->>Member: 201 Created (ledger_status = "pending" | "not_applicable")
    PlanSvc->>EB: Publish GoalContributionRecorded

    EB->>LedgerEv: SQS ledger-events: GoalContributionRecorded (both accounts set)
    LedgerEv->>DSQL: INSERT ledger_transactions (kind='transfer', source_type='goal_contribution')
    LedgerEv->>EB: Publish TransactionRecorded + GoalContributionLedgerized { contribution_id, transaction_id }

    EB->>PlanEv: SQS planning-events: GoalContributionLedgerized
    PlanEv->>DSQL: UPDATE goal_contributions SET linked_transaction_id WHERE linked_transaction_id IS NULL

    Note over PlanEv: Reverse follows the same path with GoalContributionReversed -> Reversal row -><br/>GoalContributionReversalLedgerized -> reversal_transaction_id. Sweep every 15 min (>= 10 min, max 8 attempts)
```
