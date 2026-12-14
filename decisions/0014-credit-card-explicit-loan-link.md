# 0014. Credit Card PaymentAccount Explicitly Linked to Loan for Debt Planning

* **Status**: Accepted (2026-08-26; **revised 2026-12-10**, accepted by the human — see [Revision 2026-12-10](#revision-2026-12-10--derived-balance-and-linked-payments-sprint-5), which replaces the event-driven balance sync below with a derived balance)
* **Date**: 2026-08-26
* **Deciders**: Dmitri Astafiev

## Context and Problem Statement

A credit card serves a dual role in household finance:
1. **Spending Instrument (`PaymentAccount`)**: Used for daily point-of-sale and online transactions across categories.
2. **Revolving Liability (`Loan`)**: Carries an unpaid balance with an associated Annual Percentage Rate (APR) and monthly minimum payment that must be eliminated via debt acceleration strategies (Avalanche or Snowball).

Some families pay off their credit cards in full every single month (using them strictly as payment instruments with zero interest incurred), whereas other families carry a revolving balance that needs structured debt payoff planning.

Automatically treating every `CreditCard` account as a loan would pollute the debt planner with non-interest-bearing transactional accounts. Conversely, requiring users to manually manage two disconnected balance numbers (one for the card, one for the loan) leads to severe balance drift.

## Decision Drivers

* **Single Source of Truth for Balances** — card spending recorded via ledger transactions must automatically update the outstanding debt balance without manual double-entry.
* **User Intent & Clarity** — families must explicitly declare whether a credit card carries revolving debt that requires structured payoff planning.
* **Bounded Context Decoupling** — preserve separation between `Payment Cards & Accounts` and `Debt Planner` while supporting asynchronous synchronization.

## Considered Options

1. **Disconnected Manual Entries** — user creates a `PaymentAccount` and a separate unlinked `Loan`. (Rejected: balances drift immediately upon new purchases or payments).
2. **Implicit Auto-Linking for All Cards** — every credit card account automatically surfaces as a loan. (Rejected: confuses users who pay full balances monthly and do not have revolving debt).
3. **Explicit Linkage with Event-Driven Balance Sync (Option C)** — user creates a `Loan` with `loan_kind_id` (`credit_card`) and explicitly populates `linked_account_id` referencing the corresponding `PaymentAccount`. Spending on the card publishes `TransactionRecorded` to EventBridge, which synchronizes the loan balance asynchronously (ADR-0017). (Chosen).

## Decision Outcome

Chosen option: **Option 3 — Explicit Linkage with Event-Driven Balance Sync**.

### Architecture and Data Flow

```
[ Family Member ]
       │ Records purchase on Credit Card
       ▼
┌──────────────────────────────────────────────────────────┐
│ ledger_service                                           │
│  1. INSERT ledger_transactions                           │
│     (kind='expense', source_account_id=card_account_id)  │
│  2. Publish TransactionRecorded to EventBridge           │
└──────────────────────────────┬───────────────────────────┘
                               │
                               ▼ EventBridge (Direct Publish, ADR-0017)
┌──────────────────────────────────────────────────────────┐
│ debt_planner_service                                     │
│  1. Filters TransactionRecorded:                         │
│     kind NOT IN ('loan_payment', 'reversal')             │
│  2. UPDATE debt_loans                                    │
│     SET balance_value = balance_value + event.amount     │
│     WHERE linked_account_id = event.source_account_id    │
└──────────────────────────────────────────────────────────┘
```

### Repayment Flow Integration

When a debt repayment is made toward the credit card:
1. User records payment via `POST /loans/{id}/payments`.
2. `debt_planner_service` records `LoanPayment` and reduces `debt_loans.balance_value` by `principal_portion`.
3. Event `LoanPaymentRecorded` triggers `ledger_service` to insert a `loan_payment` transaction into the ledger (see ADR-0009).
4. `ledger_service` / `debt_planner_service` **filters out** transactions of `kind IN ('loan_payment', 'reversal')` to prevent double-decrementing or looping the balance update.

### Positive Consequences

* Balances remain 100% consistent across spending tracking and debt payoff planning.
* Full flexibility: full-pay cardholders do not link their accounts; revolving debt holders link their cards and benefit from Avalanche/Snowball calculations.
* Leverages existing `linked_account_id UUID` column on `debt_loans` with `$0.00` idle EventBridge cost.

### Negative Consequences / Trade-offs

* Asynchronous balance propagation means the debt planner reflects new card charges shortly after commit (eventual consistency).

## Compliance & Invariants

*Superseded by the [Revision 2026-12-10](#revision-2026-12-10--derived-balance-and-linked-payments-sprint-5) compliance list; kept for history:*

* ~~Linking a `Loan` to a `PaymentAccount` **requires** that the account `kind == 'credit_card'` and that account and loan currencies match.~~
* ~~Credit card loan balance synchronization **must filter out** `ledger_transactions` with `kind IN ('loan_payment', 'reversal')`.~~

---

## Revision 2026-12-10 — Derived Balance and Linked Payments (Sprint 5)

* **Status**: Accepted (by the human on 2026-12-10)
* **Decided inputs**: [`sprint_4_plan.md`](../roadmap/sprint-4/sprint_4_plan.md) `S4-P0-2`, `S4-P0-10`, `S4-P0-18` (A, decided 2026-12-04); [`sprint_5_plan.md`](../roadmap/sprint-5/sprint_5_plan.md) `S5-P0-4` (A, decided 2026-12-10)
* **Rules**: `LN-22..27` in [`loan-repayment.md`](../../backend/specs/domain/loan-repayment.md) (`Draft`), `LD-33` in [`ledger-immutability.md`](../../backend/specs/domain/ledger-immutability.md) (`Draft`)

### Why the original data flow is replaced

The consumer above keeps `debt_loans.balance_value` in sync with `balance += amount` on every `TransactionRecorded`. Under at-least-once SQS delivery it double-counts on redelivery; it ignores `TransactionDeleted`, amendments, refunds and transfers *into* the card; it puts every card swipe on one hot `debt_loans` row (OCC conflicts); and its result depends on event order. These are the counter-drift problems Sprint 3 removed from account balances (`R1`/`R2`, ADR-0006 revision).

### Changes

1. **Derived balance (replaces the sync consumer).** A linked loan reads its balance at request time from the card account's ledger-derived balance: `current_balance = max(0, −card.current_balance)`. A new consumer-owned port `debt::ports::LinkedAccountBalanceReader` returns the balances of the linked accounts in one read (the Sprint 3 single-transaction balance read). There is **no** sync consumer and **no** `CreditCardSpendingUpdatedLoanBalance` event. `debt_loans.balance_value` of a linked loan is written only when it is unlinked (change 5). `LoanResponse.balance_source` is `"linked_account"` for a linked loan and `"manual"` otherwise.
2. **Link rules.** A loan can be linked to an account only if: the loan is not deleted; its kind is the **system `credit_card` kind**; the account is active, of kind `CreditCard`, in the loan's currency; and the account is not linked to another non-deleted loan. The last check runs inside the write transaction after `SELECT … FOR UPDATE` on the card's `payment_accounts` row, so two concurrent links of the same card conflict under OCC. Caller needs `ManageLoans`. Linking emits no event (like `PUT`).
3. **API (ADR-0025 D7).** `POST /loans/{id}/link { "account_id": … }` and `POST /loans/{id}/unlink` (no body) for existing loans; `POST /loans` with `linked_account_id` for a new loan (change 9). `PUT /loans/{id}` keeps rejecting `linked_account_id` (`400`, unknown field). While linked: changing `loan_kind_id` → `422 LINKED_LOAN_KIND_LOCKED`; sending `current_balance` → `422 LINKED_LOAN_BALANCE_DERIVED`. A linked loan's balance may be `0.00`.
4. **Linked payments.** A payment on a linked loan is a card repayment: `principal_portion = amount`, `interest_portion = 0` (any other split → `422 INVALID_PAYMENT_SPLIT`); no overpayment check, because the derived balance floors at `0`; `remaining_balance = max(0, derived_balance_before − amount)`, kept for history only; no write to `balance_value`; never an automatic `PaidOff`. The payer account must not be the linked card (`422 PAYER_IS_LINKED_ACCOUNT`). `LoanPaymentRecorded.destination_account_id = Some(card)`, so the ledger's `loan_payment` row moves money **into** the card and the next balance read shows the lower debt (`LD-33`). Until that row is ledgerized the derived balance does not yet include the payment; the UI already shows such payments as "pending ledger". Reversing a linked payment writes no balance either; the ledger `Reversal` restores the card balance.
5. **Unlink.** Unlink freezes `balance_value` at the derived value at that moment and sets `linked_account_id = NULL`; from then on the loan behaves like any manual loan. A payment recorded while linked cannot be reversed after unlink (`409 LINKED_PAYMENT_NOT_REVERSIBLE`), because its reversal would add principal to a balance the payment never reduced.
6. **Deleting the card account** does not delete or unlink the loan; the derived balance still comes from the card's ledger history. New payments on that loan fail with `422 ACCOUNT_DELETED` (the destination is checked synchronously, like the payer account).
7. **Schema (in place, `IMP-0`).** `debt_loan_payments.destination_account_id UUID` (+ `FOREIGN KEY (family_id, destination_account_id) REFERENCES payment_accounts(family_id, id)`), and the async index `idx_loans_linked_account` on `debt_loans (family_id, linked_account_id)` for the "already linked" check.
8. **Plans.** Plans read the derived balance like any other balance. A linked loan's balance is excluded from `portfolio_hash` (`S4-P0-13`, `LN-53`), so card spending does not mark a stored plan stale.
9. **Registering a card loan with no debt yet** (answered by the human 2026-12-10, `LN-57`): `POST /loans` accepts an optional `linked_account_id`. With it, the loan is registered and linked in one transaction under the same link rules (change 2); `current_balance` must be absent (`422 LINKED_LOAN_BALANCE_DERIVED`) and the balance is derived from the start, so `0.00` is possible. `principal` (credit limit or original debt) and `monthly_payment` stay required. `PUT /loans/{id}` keeps rejecting `linked_account_id`.

### Compliance & Invariants (in force; replaces the two struck-out bullets above)

* Linking requires the system `credit_card` loan kind, an active `CreditCard` account in the loan's currency, and no other non-deleted loan linked to that account; checked under `FOR UPDATE` on the account row.
* A linked loan's balance is never stored or incremented; it is derived from the card account's ledger balance at read time.
* A linked loan's payments have `interest_portion = 0` and move money into the card (`destination_account_id`).
