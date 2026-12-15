# Ubiquitous Language & Core Formulas — FamilyLedger

This document defines the official domain vocabulary, business rules, and calculation formulas used across all services, databases, and UI components.

---

## 1. Domain Glossary

| Term | Bounded Context | Definition |
| :--- | :--- | :--- |
| **Family Workspace** | Identity & Family | The primary multi-tenant boundary. All entities and queries belong to a specific `family_id`. |
| **HomeDisplayCurrency** | Identity & Family | The currency specified in `family.home_currency`. All aggregated views (net worth, surplus, budget totals) are converted to this currency using live exchange rates. Individual accounts may use any currency. |
| **GuestPermission** | Identity & Family | One of the 10 discrete capability flags that can be granted to `Guest` members by the Owner at invite time (e.g., `ViewLoans`, `RecordOwnTransactions`; Sprint 6 adds `ViewRecurring` and `ViewGoals`). Persisted as JSONB in `permissions` (`family_members.permissions`, `invite_tokens.permissions`). |
| **FamilyMemberCapability** | Identity & Family | An atomic authorization right held by a `FamilyMember` in a `Family Workspace` — covering both the 10 `GuestPermission` flags and role-locked capabilities (`ViewFamilyWorkspace`, `ManageFamily`, `ManageAnyAccount`, `ManageLoans`, `ManageRecurring`, `ManageBudget`, `ManageGoals`, and `ContributeToGoal`). |
| **FamilyActor** | Identity & Family | An immutable verified-caller value object `(member_id, role, capabilities)` representing an active member acting within a `Family Workspace`, with Invariant 10 enforced once at construction. |
| **Guest** | Identity & Family | A family workspace participant (such as an extended relative, nanny, or financial advisor) whose capabilities are governed strictly by custom `GuestPermission` flags assigned by the Owner, independent of their optional personal `Relationship` label. |
| **PaymentAccount** | Payment Cards & Accounts | Any monetary store held by a family member: Credit Card, Debit Card, Cash Envelope, or Bank Account. |
| **OpeningBalance** | Payment Cards & Accounts | The immutable initial signed balance recorded once when registering an existing real-world `PaymentAccount`, prior to any recorded ledger movements. |
| **SignedMoney** | Shared Kernel / Accounts | Type alias `Money<AnySign>` *(unified generic `Money<S>` in Sprint 4 B0)*: a currency-tagged exact decimal value that may be negative, zero, or positive, representing derived account balances, closing balance snapshots, and foreign-exchange spreads. |
| **AccountBalanceSnapshot** | Payment Cards & Accounts | A cached projection of an account's closing `SignedMoney` balance at the end of a calendar month, folding in `OpeningBalance` and every ledger movement dated through month-end **as the ledger stood at its `SnapshotWatermark`**. Not a period close: later backdated writes are allowed and trigger a `SnapshotRebuild` (ADR-0006). |
| **SnapshotWatermark (`as_of`)** | Payment Cards & Accounts | The timestamp up to which a snapshot has absorbed ledger writes: it includes exactly the rows with `created_at <= as_of` that were not soft-deleted by `as_of`. Set to `now − WATERMARK_LAG` (6 min) so every row it covers has committed. The balance read adds the rows written or deleted after `as_of`, so `current_balance` is exact even when the snapshot is behind. |
| **SnapshotRebuild** | Payment Cards & Accounts | Recomputing an account's snapshots from a given month forward from the full ledger (never by applying deltas) under one new `SnapshotWatermark`. Idempotent; triggered by ledger events, the nightly sweep, or the month-end close. |
| **Category** | Ledger Core | A classification label for financial movements (`Income`, `Expense`, or `Transfer`). Includes read-only global system defaults shared across all workspaces and custom family-defined categories. |
| **PositiveMoney** | Shared Kernel / Ledger | Type alias `Money<Positive>` *(unified generic `Money<S>` in Sprint 4 B0)*: a strictly positive (`> 0`) currency-tagged exact decimal value required on every recorded financial movement leg, credit limit, loan principal, monthly payment, and loan payment total so zero-value noise and division-by-zero conversion rates are impossible. |
| **NonNegativeMoney** | Shared Kernel / Debt Planner | Type alias `Money<NonNegative>` *(Sprint 4 B0)*: a zero-or-positive (`>= 0`) currency-tagged exact decimal value used for `Loan.current_balance`, `LoanPayment` principal/interest portions and `remaining_balance`, `extra_budget`, and payoff engine projections where `0.00` is domain-valid but negative amounts are illegal. |
| **Transaction** | Ledger Core | An immutable, append-only record of financial movement (`Income`, `Expense`, `Transfer`, `CashWithdrawal`, `LoanPayment`, `Reversal`). |
| **TransactionAmendment** | Ledger Core | A correction operation creating two linked entries pointing to the superseded original via `amendment_of_id`: an active `Reversal` entry dated on the original's `occurred_at` (inverting account direction and dual-currency legs so original + reversal net to zero within the original month) and a new corrected `Transaction` dated on the client-supplied `occurred_at` (any month). The original entry remains non-deleted and is hidden from standard feeds unless audit history is requested. `Reversal` and `LoanPayment` entries cannot be amended or soft-deleted through the ledger; loan payments change only through the Debt & Loans context. |
| **CrossCurrencyTransfer** | Ledger Core | A `Transfer` or `CashWithdrawal` where source account currency differs from destination account currency, recording both the deducted source `PositiveMoney` and received destination `PositiveMoney` along with the implied conversion rate. |
| **FXSpread** | Ledger Core | The implicit cost of a `CrossCurrencyTransfer`, computed as source amount converted to home currency minus destination amount converted to home currency. |
| **Committed Obligation** | Recurring Payments | A non-negotiable regular payment (utility bill, rent, subscription, insurance) occurring on a schedule. |
| **RecurringPaymentRecord** | Recurring Payments | *(Sprint 6 B1.)* One actual payment of a `RecurringPayment`: any positive `actual_amount` in the item currency, a `paid_date` between the item's creation date and tomorrow (UTC), and the item's account and category. Recording advances the item's `next_due_date` by one period from the stored date; only the latest non-reversed record can be reversed, which restores the due date. Ledgerized asynchronously as an `expense` row, "pending ledger" until then (`RC-22..RC-34`). |
| **MonthlyShare** | Recurring Payments | *(Sprint 6 B1.)* What one recurring payment costs per month: `amount` (monthly), `amount / 3` (quarterly), `amount / 12` (annual), `0` (irregular), rounded half-even to 2 places per item (§2.3, `RC-09`). Shown as `monthly_share` on every item. |
| **SourcedTransaction** | Ledger Core | *(Sprint 6 B1.)* A ledger row written from another context's record — a `RecurringPaymentRecord` or a `GoalContribution` — and marked with that `source`. It cannot be amended or deleted on `/transactions` (`CANNOT_MUTATE_SOURCED_TRANSACTION`); it changes only through its source's reverse, which writes a plain `Reversal` row (`LD-48..LD-50`). |
| **LoanBoundInsurance** | Recurring Payments | A `RecurringPayment` of kind `insurance` with a `linked_loan_id` set. Represents mandatory insurance costs tied to a specific loan (e.g., PMI or homeowner's insurance). |
| **Discretionary Spending** | Budget & Limits | Flexible living expenses (groceries, dining, entertainment) bounded by monthly category envelope limits. |
| **BudgetDraft** | Budget & Limits | *(Sprint 6 B3.)* A `MonthlyBudget` in `Draft` status, created idempotently by the Owner via `POST /budget/{year}/{month}` (or the Sprint 7 1st-of-month scheduler) by seeding committed envelopes from active scheduled recurring payments and copying discretionary envelopes and expected income from the previous month (`BG-01..06`, `BG-33..35`, ADR-0013). The Owner reviews and adjusts envelope limits before approving. |
| **EnvelopeKind** | Budget & Limits | *(Sprint 6 B3.)* Classification of a `BudgetEnvelope`: `committed` (seeded from active scheduled recurring payments) or `discretionary` (copied from the previous month or added by the Owner). The Owner may change an envelope's kind and limits while the budget is `Draft` (`BG-39`). |
| **True Disposable Surplus** | Debt Planner | The real disposable monthly savings available for debt acceleration after accounting for committed bills, loan debt service costs, and living expenses. |
| **Loan** | Debt Planner | Aggregate root for one debt owed by the family. `principal`, currency and `opened_date` are immutable after creation; `current_balance` (≥ 0), `principal` and `monthly_payment` share the loan's currency. Status `Active ↔ Paused` by edit; `PaidOff` is entered only by a payment and left only by a `LoanPaymentReversal` (ADR-0008). |
| **LoanKind** | Debt Planner | A categorization label for a loan. System-standard kinds (mortgage, car loan, student loan, etc.) apply to all families, are read-only and are seeded by the Rust seeder in `migrate_runner` with fixed UUIDs. Families may also create, rename and soft-delete custom kinds in their own language; their `code` is server-generated (ADR-0007). |
| **AnnualInterestRate** | Debt Planner | A loan's yearly interest rate, stored as a **fraction** (`0.2499` = 24.99 %, range `0 ..= 9.999999`) and sent on the wire as a percent string (`annual_interest_rate_percent: "24.99"`). Converted with `Decimal` only, never floats (ADR-0008). |
| **LoanPayment** | Debt Planner | A child entity of `Loan` recording a single payment from a payer account, with its principal/interest split. Enforces `principal_portion + interest_portion == amount` and `principal_portion ≤ current_balance`; `amount` and the portions are in the loan currency. A payer account in another currency also states `source_amount`, what left it in its own currency (**cross-currency loan payment**, Sprint 5); the loan still moves in its own currency only. Ledgerized asynchronously as a `loan_payment` ledger row; "pending ledger" until then (ADR-0009). |
| **LoanPaymentReversal** | Debt Planner | Undoing a wrong `LoanPayment`. Only the **latest** non-reversed payment of a loan can be reversed: the balance gets the principal back, `next_payment_date` is restored, a `PaidOff` loan reopens, and the ledger writes a standalone `Reversal` row (no corrected row) (ADR-0008, ADR-0009). |
| **DebtServiceCost** | Debt Planner | The true total monthly cash obligation of servicing a loan: `monthly_payment + Σ monthly_share(active non-deleted linked insurance)` (`RC-21`, `LN-58..62`, ADR-0010). Used in the True Disposable Surplus formula (`BG-14`), `PortfolioHash` staleness (`LN-62`), and reported per loan on repayment plans (`LN-59`, `LN-61`), but never applied to the loan balance in the payoff engine (which uses `monthly_payment`). |
| **LinkedCreditCard** | Debt Planner | *(Sprint 5 B1.)* A `PaymentAccount(CreditCard)` explicitly linked to a `Loan` of the system `credit_card` kind via `linked_account_id` (`POST /loans/{id}/link`, or `POST /loans` with `linked_account_id`). A card links to at most one non-deleted loan. While linked, the loan's `balance_source` is `linked_account` and its balance is **derived at read time** from the card's ledger balance (`max(0, −card.current_balance)`, read through `LinkedAccountBalanceReader`); there is no event-synced counter. The kind is locked and the balance is not an input. A payment on a linked loan (**linked payment**) is principal-only and goes into the card (`destination_account_id`); it never pays the loan off. **Unlink** freezes the derived balance as the manual balance; linked payments can then no longer be reversed (ADR-0014 revision 2026-12-10, `LN-22..27`, `LN-57`). |
| **Avalanche Strategy** | Debt Planner | Debt payoff method that sends the `SnowflakePool` to the loan with the highest `AnnualInterestRate` first (ties: lower balance, then `loan_id`), minimizing total interest paid. |
| **Snowball Strategy** | Debt Planner | Debt payoff method that sends the `SnowflakePool` to the loan with the lowest `current_balance` first (ties: higher rate, then `loan_id`), for psychological momentum. |
| **SnowflakePool** | Debt Planner | The money available each simulated month beyond the minimums: `extra_budget` + the minimum payments freed by loans already paid off. It all goes to the strategy's current target loan. |
| **Baseline** | Debt Planner | The minimum-only payoff run: every loan pays its minimum, no `extra_budget`, no rollover. `interest_saved = baseline_interest − strategy_interest`. |
| **NegativeAmortization** | Debt Planner | A loan whose minimum payment is ≤ its monthly interest, so its balance never falls without extra money. The payoff engine flags it (`has_negative_amortization: true`) when it gets no extra in the plan. |
| **RepaymentPlan** | Debt Planner | The output of the payoff engine for one strategy plus the baseline summary. Since Sprint 5 B2 every generation is **stored** with a **PortfolioHash** of its inputs; reading a strategy returns the newest stored plan. |
| **PortfolioHash** | Debt Planner | SHA-256 fingerprint of a plan's non-derived inputs: strategy, extra budget, plan currency, and each non-deleted loan's currency, stored balance (unlinked loans only), rate, `DebtServiceCost` and status (`LN-53`). |
| **Stale plan** | Debt Planner | A stored plan whose PortfolioHash differs from the current portfolio's (`is_stale`, `LN-54`): the family's loans changed in a way the plan did not see. A linked card's spending, an FX rate change or a rename never makes a plan stale. |
| **GoalContribution** | Future Planning | A child entity of `SavingsGoal` recording a single deposit (`amount > 0` in goal currency) toward the goal (`SG-11..23`). The goal's `current_saved` is the sum of its non-reversed contributions. Only the latest non-reversed contribution may be reversed (`SG-20`). When both `source_account_id` and `destination_account_id` (`goal.linked_account_id`) are set, it is asynchronously ledgerized as a same-currency `transfer` `SourcedTransaction` (`LD-40..47`, `SG-35`, `SG-36`); otherwise it is bookkeeping-only (`ledger_status: "not_applicable"`). |
| **GoalPace** | Future Planning | *(Sprint 6 B5.)* Derived read-time savings pace (`OnTrack`, `Behind`, `NoTargetDate`, `Achieved`, or `null` when `Cancelled`; `SG-26`, `SG-27`). For an `InProgress` goal with a `target_date`, `OnTrack` holds iff `current_saved >= target_amount * min(elapsed_days, total_days) / total_days` compared exactly without rounding (`elapsed_days = today - created_at.date_naive()`). |
| **ExchangeRate** | FX (`domain::fx`) | An official daily rate `1 quote_currency = rate base_currency` on a `rate_date`, from a `RateProvider` (`bnm`: MDL rates from the National Bank of Moldova; `ecb`: EUR rates via Frankfurter). `rate > 0`, at most 8 decimal places (`FX-01`). Stored once per `(provider, base_currency, quote_currency, rate_date)`, insert-only (`FX-05`); fetched daily by `exchange_rate_fetcher` (`FX-06`). |
| **Rate lookup** | FX (`domain::fx::lookup_rate`) | The rate for `(base, quote, on_date)` (`FX-04`): the stored row with the latest `rate_date <= on_date` (`bnm` before `ecb` on the same date); else the inverse row as `1 / rate`; else a cross rate through MDL from `bnm` rows (`rate(MDL←quote) / rate(MDL←base)`, dated by the older leg). Derived rates are rounded half-even to 8 dp and flagged `is_derived`. Pair label in errors: `"{quote}/{base}"`. Read by `GET /exchange-rates`, plan generation (today UTC, `LN-45`) and the FX spread (`LD-10`). |

---

## 2. Core Business Formulas

### 2.1 True Disposable Surplus Formula

All foreign-currency obligations are normalized to `HomeDisplayCurrency` using the `ExchangeRate` from the `FX-04` lookup for the evaluation day (`read_day`, `BG-14`). When any required rate is unavailable, TDS is `null` and the missing pairs are reported in `surplus_missing_pairs` (`BG-36`):

```
True Disposable Surplus =
    MonthlyBudget.total_income_expected           (in HomeDisplayCurrency)
  − Σ MonthlyShare(active, unlinked, scheduled RecurringPayments)
  − Total Discretionary Budget Ceiling            (SUM discretionary envelope limits)
  − Σ DebtServiceCost(Active | Paused Loans)      (monthly_payment + linked insurance monthly shares)
  ────────────────────────────────────────────────────────────────────────────────────
  = Signed Monthly Surplus (Planner default extra_budget = max(0, TDS), LN-63..65)
```

### 2.2 Loan Debt Service Cost

$$\text{DebtServiceCost}(\text{loan}) = \text{loan.monthly\_payment} + \sum_{\text{active linked insurance}} \text{MonthlyShare}(\text{insurance})$$

Each linked insurance's `MonthlyShare` is rounded half-even to 2 decimal places per item before summing (`RC-21`, `LN-58`). Linked insurance is cash out, not principal, so the payoff engine reduces loan balances using `monthly_payment` only (`LN-59`, `LN-61`).

### 2.3 Recurring Payment Proration Formula (`MonthlyShare`)
To calculate `MonthlyCommittedAmount`, each recurring payment contributes its **monthly share** (`RC-09`):
- **Monthly**: $\text{Amount}$
- **Quarterly**: $\frac{\text{Amount}}{3}$
- **Annual**: $\frac{\text{Amount}}{12}$
- **Irregular**: $0$ (no schedule, nothing committed per month)

Each share is rounded half-even to 2 decimal places **per item**, in the item's currency, before any sum (ADR-0005); e.g. annual `0.30 EUR` → `0.02 EUR`.

### 2.4 Loan Payoff & Payment Rollover
Each simulated month, interest is `round_half_even(balance × rate / 12, 2)`, every active loan gets its minimum (`monthly_payment`, capped at `balance + interest`), and the `SnowflakePool` goes to the target loan. `Paused` loans are excluded; the horizon is capped at 600 months.

When Loan $L_1$ is paid off ($Balance = 0$):
$$\text{Freed Payment} = \text{Minimum Payment}(L_1) = L_1.\text{monthly\_payment}$$
$$\text{New Extra Budget for } L_2 = \text{Previous Extra Budget} + \text{Freed Payment}$$

*(Linked insurance is not auto-deactivated on payoff and is not rolled over into principal payments — the Owner decides whether to cancel or keep it, `S6-P0-15`.)*

---

## 3. Strict Domain Invariants

1. **Float-Free Money**: All money calculations must use exact fixed-point decimal arithmetic via `rust_decimal::Decimal`. Never use floating-point types (`f32`, `f64`).
2. **Currency Consistency**: Arithmetic operations between two `Money<S>` values require matching `CurrencyCode`. Cross-currency math must explicitly convert via `ExchangeRate`.
3. **Transfer & CashWithdrawal Invariant**: A `Transfer` or `CashWithdrawal` transaction must have both `source_account_id` and `destination_account_id` present and distinct; a `CashWithdrawal` additionally requires a non-cash source account and a `Cash` destination account.
4. **Cross-Currency Dual-Amount Invariant**: Every transaction leg requires `PositiveMoney` (`> 0`). When source and destination account currencies differ on a `Transfer` or `CashWithdrawal`, `destination_amount` must be populated in the destination account's currency (and must be absent when currencies match). A `LoanPayment` row follows the same rule (Sprint 5, `LD-33`): its `amount` is always what left the payer account, and a cross-currency payment carries the loan amount as `destination_amount`.
5. **LoanPayment Split Invariant**: For every `LoanPayment`, `principal_portion + interest_portion == amount`, and (for unlinked loans) `principal_portion ≤ current_balance` of the loan before the payment.
6. **Ledger Immutability Invariant**: No `UPDATE` or hard-`DELETE` of financial fields on `ledger_transactions`. Corrections use `TransactionAmendment` (`Reversal` + new corrected entry with `original.deleted_at = NULL`); `deleted_at` is set only by explicit transaction soft-deletion, at most once.
7. **Budget Approval Invariant**: `BudgetEnvelope` limits are read-only once `MonthlyBudget.status == 'active'`. Only `Role::Owner` (`ManageBudget`) can create a draft, edit envelopes (including committed limits and kinds, `BG-39`), or approve a draft budget.
8. **Soft-Delete Invariant**: Entity state changes must never physically erase business records (`deleted_at TIMESTAMPTZ NULL`).
9. **Exchange Rate Staleness Rule**: All currency conversions use the rate lookup (`FX-04`) for the day of the conversion, i.e. the latest official `rate_date` on or before it. Responses carry the `rate_date` used (`GET /exchange-rates`, repayment plans), so the UI can show a warning banner when it is more than 48 hours old.
10. **Permission Scope Invariant**: `GuestPermission` flags are only configurable for `Role::Guest` members. `Owner`, `Member`, and `Child` roles have fixed, non-configurable `FamilyMemberCapability` sets (enforced once when constructing `FamilyActor`).
11. **Watermarked Snapshot Invariant (SNAP-W)**: Every `AccountBalanceSnapshot` equals `opening_balance + Σ legs of rows dated through its month-end that are visible at its `as_of``. `current_balance = snapshot + rows after month-end + backdated rows created after `as_of` − folded-in rows deleted after `as_of`` (ADR-0006).
