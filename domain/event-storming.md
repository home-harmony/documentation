# Event Storming & Domain Events Catalog — FamilyLedger

## 1. Domain Event Flow (Direct EventBridge Publishing — ADR-0017)

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Lambda as Rust Service Lambda
    participant DSQL as Aurora DSQL
    participant EB as EventBridge
    participant Downstream as Downstream Consumers (Budget / Notification / Plan)

    User->>Lambda: HTTP POST /transactions (Expense $50)
    Lambda->>DSQL: INSERT INTO ledger_transactions (OCC Tx)
    DSQL-->>Lambda: Commit Success (SQLSTATE 00000)
    Lambda->>EB: PutEvents: TransactionRecorded
    Lambda-->>User: 201 Created

    par Async Fanout
        EB->>Downstream: Budget Lambda: evaluate envelope alert threshold
        EB->>Downstream: Notification Lambda: deliver alert if threshold exceeded (> 80%)
        EB->>Downstream: Debt Planner Lambda: sync linked credit card loan balance (if applicable)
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
| `TransactionRecorded` | Ledger Core | `Income`/`Expense`/`Transfer`/`CashWithdrawal` recorded or amended (`Corrected` entry) | Carries `{ family_id, transaction_id, recorded_by, kind, amount, destination_amount, source_account_id, destination_account_id, category_id, amendment_of_id, occurred_at }`; triggers budget threshold checks, linked credit card loan sync, and a `SnapshotRebuild` from `year_month(occurred_at)` when that month is already snapshotted (`0` events on idempotent replay) |
| `TransactionReversed` | Ledger Core | `POST /transactions/{id}/amend` | Carries `{ family_id, reversal_transaction_id, corrected_transaction_id, amendment_of_id, original_kind, category_id, source_account_id, destination_account_id, amount, destination_amount, original_occurred_at, corrected_occurred_at, reversed_by, occurred_at }` (`occurred_at` = Reversal business date = `original_occurred_at`) alongside `TransactionRecorded` for the corrected entry; `snapshot_worker` rebuilds touched accounts from `min(year_month(original_occurred_at), year_month(corrected_occurred_at))` |
| `TransactionDeleted` | Ledger Core | `DELETE /transactions/{id}` soft-delete (first time only) | Carries `{ family_id, transaction_id, kind, amount, destination_amount, category_id, source_account_id, destination_account_id, original_occurred_at, deleted_by, occurred_at }` (`occurred_at` = deletion time); reverses downstream budget/loan projections in month `original_occurred_at`; `snapshot_worker` rebuilds from that month |
| `RecurringPaymentRegistered` | Recurring Payments | New bill/subscription added | Recalculates total committed obligations; pre-seeds draft budget envelopes |
| `RecurringPaymentRecorded` | Recurring Payments | Bill paid | Advances `next_due_date` by frequency; links to ledger transaction |
| `RecurringPaymentMissed` | Recurring Payments | Due date passed +1 day | Triggers push notification reminder |
| `LoanRegistered` | Debt Planner | New loan added | Automatically triggers `RepaymentPlanCalculator` projection |
| `LoanKindCreated` | Debt Planner | Family creates custom kind | Refreshes loan kind selection cache |
| `LoanPaymentRecorded` | Debt Planner | Loan payment made | Reduces loan balance; checks payoff; emits to EventBridge for ledgerization |
| `LoanPaymentLedgerized` | Ledger Core | `LoanPaymentRecorded` consumed | Inserts `loan_payment` ledger transaction; updates `debt_loan_payments.linked_transaction_id` |
| `CreditCardSpendingUpdatedLoanBalance` | Debt Planner | `TransactionRecorded` on linked credit card | Increments `debt_loans.balance_value` for linked credit cards (`kind != 'loan_payment'`) |
| `LoanPaidOff` | Debt Planner | Loan balance reaches 0 | Regenerates plan, rolls freed payment to next debt; notifies Owner to review linked insurance |
| `BudgetDraftCreated` | Budget & Limits | 1st of month Scheduler | Creates `MonthlyBudget` in `Draft` status; delivers push notification to Owner |
| `BudgetApproved` | Budget & Limits | Owner approves draft budget | Transitions status to `Active`; locks envelope limits |
| `BudgetAlertTriggered` | Budget & Limits | Spending exceeds alert threshold (e.g. 80%) | Delivers push notification warning |
| `GoalCreated` | Future Planning | New savings goal registered | Calculates required monthly contribution timeline |
| `GoalContributionRecorded` | Future Planning | Deposit recorded against goal | Recomputes `current_saved` and `OnTrack`/`Behind` status |
| `ExchangeRatesRefreshed` | Infrastructure | Daily Scheduler fetch | Upserts latest rates in `exchange_rates`; triggers recalculation of home-currency totals |

---

## 3. EventBridge Delivery & Idempotency Rules

1. **At-Least-Once Delivery**: EventBridge delivers events with at-least-once semantics.
2. **Idempotent Consumers**: All downstream consumers must handle duplicate event delivery safely using unique entity `idempotency_key` constraints or deterministic deduplication keys (`event_id` / `payment_id` / `transaction_id`).
3. **Soft-Delete Payload Preservation**: Business entities MUST be soft-deleted (`deleted_at TIMESTAMPTZ`) rather than physically erased so downstream consumers and audit trails always retain full historical context.
4. **Loan Payment Filtering**: Event handlers syncing credit card loan balances must ignore `TransactionRecorded` events where `kind IN ('loan_payment', 'reversal')` to prevent double-decrementing or looping balance updates.
5. **Snapshot Worker Ordering**: `snapshot_worker` consumes ledger events via Standard SQS + DLQ (5s batching window, partial batch failures). Because each rebuild recomputes from the full ledger, duplicate or out-of-order delivery is harmless; lost events are repaired by the nightly sweep (ADR-0006).

---

## 4. Event Flow: Loan Payment → Ledger Choreography

```mermaid
sequenceDiagram
    autonumber
    actor Owner
    participant DebtSvc as debt_planner_service
    participant DSQL as Aurora DSQL
    participant EB as EventBridge
    participant LedgerSvc as ledger_service

    Owner->>DebtSvc: POST /loans/{id}/payments (with idempotency_key)
    DebtSvc->>DSQL: INSERT debt_loan_payments
    DebtSvc->>DSQL: UPDATE debt_loans SET balance_value -= principal_portion
    DSQL-->>DebtSvc: Commit Success (00000)
    DebtSvc-->>Owner: 201 Created (Payment recorded)
    DebtSvc->>EB: Publish LoanPaymentRecorded { payment_id, loan_id, amount, source_account_id }

    EB->>LedgerSvc: Consume LoanPaymentRecorded
    LedgerSvc->>DSQL: INSERT ledger_transactions (kind='loan_payment', idempotency_key=payment_id)
    DSQL-->>LedgerSvc: Commit Success
    LedgerSvc->>EB: Publish LoanPaymentLedgerized { payment_id, transaction_id }

    EB->>DebtSvc: Consume LoanPaymentLedgerized
    DebtSvc->>DSQL: UPDATE debt_loan_payments SET linked_transaction_id = transaction_id
```
