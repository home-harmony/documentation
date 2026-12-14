# 0013. Monthly Budget Requires Owner Review and Approval Before Activation

* **Status**: Accepted; [amendment 2026-12-14](#amendment-2026-12-14--manual-draft-envelope-kinds-home-currency-tds) accepted by the human 2026-12-14
* **Date**: 2026-08-26
* **Deciders**: Dmitri Astafiev

## Context and Problem Statement

Each month, a family's budget must account for known committed obligations (rent, utilities, insurance, subscriptions, and debt minimums) alongside discretionary spending limits (groceries, dining, entertainment). 

If a monthly budget is activated automatically without human review:
1. Changes in household circumstances (e.g., canceled subscriptions, anticipated bonuses, or seasonal utility spikes) are not reflected before spending tracking begins.
2. Family members may spend against incorrect envelope limits.
3. Household financial governance is weakened if the family head/owner cannot calibrate limits prior to locking them in.

## Decision Drivers

* **Household Financial Governance** — the family Owner must have explicit oversight and approval over household spending allocations.
* **Predictable Envelope Locking** — envelope spending limits should remain stable and locked once the month's plan is finalized to prevent accidental mid-month tampering.
* **Proactive Review Triggers** — automated scheduled reminders ensure the review process happens predictably before or on the 1st of each month.

## Considered Options

1. **Automatic Immediate Activation** — budget is created on the 1st and instantly becomes `active`. (Rejected: gives no opportunity for review).
2. **Draft -> Owner Review & Approval -> Active Lifecycle** — budget is pre-seeded in `draft` status, allowing Owner corrections; once approved, limits transition to `active` and lock. (Chosen).

## Decision Outcome

Chosen option: **Option 2 — Draft -> Owner Review & Approval -> Active Lifecycle**.

### Lifecycle States (`BudgetStatus`)

```
 ┌───────────────────────────────────────────────────────────┐
 │ 1st of Month (EventBridge Scheduler)                      │
 │ Auto-create MonthlyBudget from active RecurringPayments   │
 └─────────────────────────────┬─────────────────────────────┘
                               ▼
                        ┌─────────────┐
                        │    Draft    │ ◄── Owner can adjust envelope limits
                        └──────┬──────┘
                               │ POST /budget/{y}/{m}/approve (Owner only)
                               ▼
                        ┌─────────────┐
                        │   Active    │ ◄── Limits locked; read-only archive for past months
                        └─────────────┘
```

### Schema Support in `budget_monthly_budgets`

```sql
-- Schema alignment in budget_monthly_budgets (see database-schema.md)
status      VARCHAR(20) NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','active')),
approved_at TIMESTAMPTZ,
approved_by UUID REFERENCES family_members(id)
```

### Operational Workflow

1. **Auto-Seeding (`BudgetDraftCreated`)**: On the 1st of each month at 00:05 UTC, `EventBridge Scheduler` triggers `budget_service`. The service:
   * Gathers all active `recurring_payments` and loan minimums.
   * Generates a new `MonthlyBudget` in `draft` status with pre-seeded `committed` envelopes and previous month's `discretionary` envelopes.
   * Emits `BudgetDraftCreated` to EventBridge.
2. **Owner Notification**: `notification_service` delivers a push notification to the Family Owner: *"Your monthly budget draft is ready for review."*
3. **Review & Corrections**: The Owner inspects `GET /budget/{year}/{month}` and updates discretionary limits via `PUT /budget/{year}/{month}/envelopes` while status is `draft`.
4. **Approval (`BudgetApproved`)**: The Owner executes `POST /budget/{year}/{month}/approve`. The budget transitions to `active`, and envelope limits are locked.

### Positive Consequences

* Prevents unintentional or unvetted spending plans from governing the household.
* Gives clear visibility into recurring obligation changes month-over-month.
* Transparent audit record of who approved the budget and when.

### Negative Consequences / Trade-offs

* If the Owner delays approval, spending during early days of the month is tracked against a draft budget (UI displays a "Pending Owner Approval" banner).

## Compliance & Invariants

* `PUT /budget/{year}/{month}/envelopes` **must reject modifications** with `409 Conflict` if the budget `status == 'active'`.
* Only members with `Role::Owner` **may call** `POST /budget/{year}/{month}/approve`.
* Non-Owner members have read-only access to draft budgets.

---

## Amendment 2026-12-14 — Manual draft, envelope kinds, home currency, TDS

* **Status**: Accepted (drafted and accepted by the human 2026-12-14)
* **Decided input**: [`sprint_6_plan.md`](../roadmap/sprint-6/sprint_6_plan.md) `S6-P0-7` A, `S6-P0-8` A, `S6-P0-9` A, `S6-P0-10` A, `S6-P0-12` A (decided by the human 2026-12-14).
* **Rules**: `BG-*` in [`budget-approval.md`](../../backend/specs/api/budget-approval.md) (`Draft`).

### Why

The decision above seeds drafts only from the 1st-of-month scheduler, which ships in Sprint 7, while the budget itself ships in Sprint 6. The schema also has no envelope kind, no rule for adding or removing envelopes, no currency rule for envelopes (postponed in the 2026-08-28 design review, item I), and the formula that turns an approved budget into the planner's default `extra_budget` is not written down.

### Changes

1. **Manual draft** — `POST /budget/{year}/{month}` (Owner, `ManageBudget`) creates the month's draft through the domain service `seed_draft`. It is idempotent: if the month already has a budget, it returns that budget (`200`) without changes. The Sprint 7 scheduler calls the same service, so both paths seed the same way.
2. **Seeding** — committed envelopes: one per category of active, scheduled recurring payments (their monthly shares summed, converted to the home currency at the seeding day's rate). Loan minimums are not an envelope, because loan-payment ledger rows have no category: the budget shows a computed `loan_payments` line (Σ active loans' `monthly_payment`, converted), recomputed on every read. Discretionary envelopes and `total_income_expected` are copied from the previous month's budget when there is one; otherwise the draft has no discretionary envelopes and income `0`.
3. **Envelope kind** — new column `budget_envelopes.kind` (`committed` / `discretionary`), in place (`IMP-0`).
4. **Editing** — `PUT /budget/{year}/{month}/envelopes` replaces the whole envelope set and `total_income_expected` while the budget is a draft (envelopes may be added and removed); one envelope per category. When active: `409 BUDGET_ALREADY_ACTIVE`, as above. There is no reopen of an active budget.
5. **One currency** — every envelope limit and every total is in the family's home currency. `spent` sums the month's non-reversed `expense` rows in the envelope's category; a row in another currency is converted at the rate of its own date (the `fx` lookup rule, `FX-04`). A missing rate does not fail the read: the envelope reports `spent_incomplete` and the missing pairs.
6. **Totals are computed on read** — `total_committed` (committed envelopes + `loan_payments`), `total_discretionary_limit`, `total_spent`. No total columns are added.
7. **Spending before approval** — tracked against the draft, with the "Pending Owner Approval" banner (unchanged from the trade-off above, now a rule).
8. **True Disposable Surplus** — `TDS = total_income_expected − Σ monthly shares of active, unlinked recurring payments − total_discretionary_limit − Σ DebtServiceCost` (all in home currency; linked insurance is inside `DebtServiceCost`, not in the unlinked sum, so it is counted once). TDS may be negative. Amounts in other currencies (recurring shares, `loan_payments`, `DebtServiceCost`) are converted at the read day's rate. Paused loans count in `loan_payments` and `DebtServiceCost`. The planner uses `max(0, TDS)` of the current UTC month's budget (`active`, else `draft`) when `extra_budget` is omitted ([ADR-0010](0010-insurance-linked-recurring-payment.md) amendment 2026-12-14, `LN-*`).
9. **Permissions** — reading a budget needs `ViewBudget` (Owner, Member; Guest by grant; Child denied). Creating the draft, editing envelopes and approving need `ManageBudget` (Owner only).

### Compliance & Invariants (in addition to the list above)

* A family has at most one budget per month (`UNIQUE (family_id, year_month)`), whichever path created it.
* Envelope limits and totals are in the family's home currency.
* An active budget never returns to `draft`.
