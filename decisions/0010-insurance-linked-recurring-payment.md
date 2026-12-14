# 0010. Loan-Bound Insurance Modelled as a Linked RecurringPayment

* **Status**: Accepted; [amendment 2026-12-14](#amendment-2026-12-14--lookup-port-currency-schedules-payoff-review) accepted by the human 2026-12-14
* **Date**: 2026-08-26
* **Deciders**: Dmitri Astafiev

## Context and Problem Statement

Many major personal loans (mortgages, auto financing, home equity loans) legally mandate insurance policies:
* **Mortgages**: Homeowners insurance, private mortgage insurance (PMI), title insurance, and property hazard escrow.
* **Auto Loans**: Comprehensive and collision insurance.
* **Personal Loans**: Payment protection insurance (PPI) or life insurance tie-ins.

These insurance premiums represent fixed, non-negotiable monthly obligations tied directly to loan existence. If they are omitted from debt calculations, the **True Disposable Surplus** is significantly overstated, leading the automated Avalanche and Snowball repayment engines to generate unrealistically aggressive repayment timelines.

## Decision Drivers

* **Ubiquitous Language & Domain Accuracy** — recurring bills (like insurance) naturally belong in the `Recurring Payments` bounded context, while loan liability tracking belongs in `Debt Planner`.
* **Accurate True Disposable Surplus** — calculation of disposable surplus must aggregate both direct loan minimums and mandatory loan-bound insurance.
* **Payoff Lifecycle Automation** — when a loan reaches zero balance (`LoanPaidOff`), users should be prompted to review or cancel policies like PMI.

## Considered Options

1. **Inline Insurance Fields on `Loan` Aggregate** — add `insurance_monthly: Option<Money>` directly to `Loan` and table `debt_loans`. (Rejected: mixes recurring billing logic into loan management and creates duplicate concepts for insurance policies).
2. **Linked `RecurringPayment` Entity (Approach B)** — keep insurance in the `Recurring Payments` context as a `RecurringPayment` with `kind = 'insurance'`, but add a `linked_loan_id: Option<LoanId>` foreign reference. (Chosen).

## Decision Outcome

Chosen option: **Option 2 — Linked `RecurringPayment` Entity**.

### Domain & Schema Changes

Add `linked_loan_id: Option<LoanId>` to `RecurringPayment` and table `recurring_payments`:

```sql
-- Modified recurring_payments table
ALTER TABLE recurring_payments ADD COLUMN linked_loan_id UUID;
CREATE INDEX ASYNC idx_recurring_linked_loan ON recurring_payments (linked_loan_id) 
  WHERE deleted_at IS NULL AND linked_loan_id IS NOT NULL;
```

### Formula Integration: `DebtServiceCost`

The True Disposable Surplus calculation uses the composite `DebtServiceCost`:

$$\text{DebtServiceCost}(\text{loan}) = \text{loan.monthly\_payment} + \sum_{\text{linked}} \text{RecurringPayment.amount}$$

```
True Disposable Surplus =
    Average Monthly Income
  − Total Monthly Recurring Obligations (unlinked bills & subscriptions)
  − Total Discretionary Budget Ceiling   (living expense limits)
  − Sum of All DebtServiceCosts          (loan minimums + linked insurance)
  ──────────────────────────────────────────────────────────────────────────
  = Extra Monthly Budget Available for Debt Acceleration
```

### Payoff Notification Flow

When `LoanPaidOff` is emitted by the `debt_planner_service`:
1. `notification_service` receives `LoanPaidOff`.
2. It queries active recurring payments where `linked_loan_id == event.loan_id`.
3. It sends a push notification to the Family Owner: *"Loan [Mortgage] is paid off! Review linked insurance [PMI] to cancel unnecessary premiums."*

### Positive Consequences

* Clean separation of concerns: insurance scheduling, frequency rules, and payments remain in `Recurring Payments`.
* Complete surplus accuracy without domain pollution.
* Clear workflow for insurance policy cancellations on loan payoff.

### Negative Consequences / Trade-offs

* Creating a loan with insurance requires creating two records in the UI (a loan plus a linked recurring payment).
* The debt planner query must perform a cross-context lookup or event-driven projection to determine total `DebtServiceCost`.

## Compliance & Invariants

* `recurring_payments` **must** retain `linked_loan_id UUID` as a nullable field.
* The `debt_planner_service` calculation for `DebtServiceCost` **must** aggregate linked insurance payments.
* On `LoanPaidOff`, the `notification_service` **must** check for linked insurance and deliver appropriate guidance to the family.

---

## Amendment 2026-12-14 — Lookup port, currency, schedules, payoff review

* **Status**: Accepted (drafted and accepted by the human 2026-12-14)
* **Decided input**: [`sprint_6_plan.md`](../roadmap/sprint-6/sprint_6_plan.md) `S6-P0-5` A, `S6-P0-6` A, `S6-P0-10` A, `S6-P0-15` A (decided by the human 2026-12-14).
* **Rules**: `RC-*` in [`recurring-payments.md`](../../backend/specs/domain/recurring-payments.md), `LN-58..` in [`loan-repayment.md`](../../backend/specs/domain/loan-repayment.md) (`Draft`).

### Why

The trade-off above leaves open how the planner finds linked insurance ("cross-context lookup or event-driven projection"). The decision also does not say what happens when the insurance is in another currency than the loan, how a quarterly or annual premium enters a monthly figure, or where TDS takes its income from.

### Changes

1. **Lookup, not projection** — `debt::ports::LinkedObligationsReader` becomes `obligations_by_loan(family_id) → map LoanId → monthly amount`, one query per family. Its `infrastructure` implementation reads active, non-deleted `recurring_payments` with `kind = 'insurance'` and a `linked_loan_id`, and sums their monthly shares per loan. No extra events or tables. Because the plan's portfolio hash already includes `DebtServiceCost`, editing a linked insurance makes a saved plan stale at once.
2. **Same currency** — a linked insurance must be in the loan's currency (`422 CURRENCY_MISMATCH` when linking or changing the amount's currency), as a linked card must be ([ADR-0014](0014-credit-card-explicit-loan-link.md) revision). Only `kind = 'insurance'` may be linked (`422 INSURANCE_LINK_NOT_ALLOWED`), and only to a loan of the same family that is not deleted (`410 LOAN_DELETED`) and not paid off (`409 LOAN_NOT_ACTIVE`); a paused loan may be linked.
3. **Schedules** — `frequency` is `monthly`, `quarterly`, `annual` or `irregular`. `frequency_config` is `{ "due_day": 1–28 | "last", "anchor_month": 1–12 }`: `anchor_month` is required for `quarterly` and `annual` and forbidden for `monthly`; `irregular` has no `frequency_config` and no `next_due_date`. Recording a payment moves `next_due_date` one period forward (`"last"` = the month's last day); reversing the latest record restores the previous date.
4. **Monthly share** — `DebtServiceCost(loan) = loan.monthly_payment + Σ monthly share of its linked insurance`, where the monthly share is the amount for `monthly`, `amount / 3` for `quarterly`, `amount / 12` for `annual` (half-even, 2 decimal places, per item before summing) and `0` for `irregular`. This replaces `Σ RecurringPayment.amount` in the formula above.
5. **Insurance is not principal** — `DebtServiceCost` is the monthly cash a loan costs. It is used in TDS and in the saved plan's portfolio hash, and reported per loan in the plan; the payoff simulation still reduces the balance by `monthly_payment` only, so linked insurance never shortens a payoff date.
6. **Income for TDS** — "Average Monthly Income" in the formula above is, from Sprint 6, the `total_income_expected` of the current month's budget ([ADR-0013](0013-budget-owner-approval-flow.md) amendment 2026-12-14). An average over past months (`GET /analytics/monthly-surplus`) needs income classification and stays later work.
7. **Index** — the migration of `idx_recurring_linked_loan` gains the `deleted_at IS NULL` condition shown above (in place, `IMP-0`).
8. **Payoff review in Sprint 6** — until `notification_service` exists (Sprint 7), the loan response carries `linked_insurance_count`, and the SPA's loan page asks the Owner to review linked insurance once the loan is paid off. Linked insurance is never deactivated automatically: the family may still owe it.

### Compliance & Invariants (in addition to the list above)

* A linked insurance and its loan have the same currency.
* `DebtServiceCost` uses monthly shares, never raw quarterly or annual amounts.
