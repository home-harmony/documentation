# 0023. Domain Crate Organized as Bounded-Context Modules

* **Status**: Accepted (2026-12-04, option A, decided by the human in Sprint 4 Phase 0 — [`sprint_4_decisions.md`](../roadmap/sprint-4/sprint_4_decisions.md)); amended 2026-12-09 and [2026-12-10](#amendment-2026-12-10--fx-module-for-exchange-rates) (both accepted by the human); [amendment 2026-12-14](#amendment-2026-12-14--recurring-budget-planning-modules-errors-and-events-per-context) accepted by the human 2026-12-14
* **Date**: 2026-12-04
* **Deciders**: Project Owner / HomeHarmony Engineering Team
* **Related**: [ADR-0003](0003-rust-ddd-clean-architecture.md), [ADR-0020](0020-atomic-aggregate-update-port.md), [`bounded-contexts.md`](../domain/bounded-contexts.md), [refactoring plan](../roadmap/refactoring/domain_bounded_context_modules_plan.md)

---

## Context and Problem Statement

The `backend/domain` crate was layered by technical type (`entities/`, `value_objects/`, `ports.rs`). After Sprint 3 it held Family, Accounts and Ledger together (~8,400 lines), with one 500-line `ports.rs`, one `DomainError` and one `DomainEvent`. Sprint 4 adds a Debt context. The layout no longer matched [`bounded-contexts.md`](../domain/bounded-contexts.md), and nothing in the compiler or CI stopped one context from reaching into another.

## Considered Options

* **A. Bounded-context modules in one crate** (chosen).
* B. One crate per context.
* C. Keep the layered layout.
* D. Hybrid: kernel crate plus one crate for all contexts.

## Decision Outcome

Chosen: **A**, written so that B stays a mechanical follow-up.

`domain/src/` holds `shared_kernel`, `family`, `accounts`, `ledger` and (from Sprint 4) `debt`, each with its entities, `value_objects/` and `ports.rs`. Context roots re-export their public items flat (`domain::family::Family`). The old `domain::{entities, value_objects, ports}` paths are removed.

Dependency rule (acyclic):

| Module | May import |
| :--- | :--- |
| `shared_kernel` | nothing |
| `family` | `shared_kernel` |
| `accounts` | `shared_kernel` |
| `ledger` | `shared_kernel`, `accounts` |
| `debt` | `shared_kernel`, `accounts`, `ledger` |
| `debt::repayment` (sub-module) | `shared_kernel` only *(+ crate-root `errors`, [amendment 2026-12-09](#amendment-2026-12-09--debtrepayment-may-use-the-root-errors-module))* |

Cycle-breaking: `LedgerMovement` is owned by `accounts::ports` (the producer of the data); `AccountAccess` / `AccountAccessReader` are owned by `ledger::ports` (the consumer). `DomainError` and `DomainEvent` stay at the crate root for now; splitting them per context is a separate, optional change.

Debt rules (Sprint 4, [`S4-P0-16`](../roadmap/sprint-4/sprint_4_plan.md)):

* `debt` reuses `ledger::{AccountAccessReader, ExchangeRateReader, FamilyCurrencyReader}` and `accounts::AccountKind` rather than owning copies. The ledger-rights check (`LD-21`) is a public `ledger` function that `debt` calls.
* `ledger` never imports `debt`. Ledger constructors for loan payments (`Transaction::record_loan_payment_at`, `reverse_loan_payment_at`) take `LoanPaymentId` (a `shared_kernel` id) and ledger/kernel values; Debt events are variants of the root `DomainEvent`.
* `debt::repayment` (the payoff engine) is pure computation and imports only `shared_kernel` *(and the crate-root `errors` module — amendment 2026-12-09)*, so it can be tested and later moved on its own.
* Debt-owned ports (`LoanKindRepository`, `LoanRepository`, `LinkedObligationsReader`, later `RepaymentPlanRepository`, `LinkedAccountBalanceReader`) live in `debt::ports`.

### Positive Consequences
* Code layout mirrors the bounded-context map; Debt can be added as a sibling module.
* A new context can be reviewed and later extracted to its own crate by following the import rule.
* No behaviour or wire change: event JSON, HTTP API and the frontend are unaffected.

### Negative Consequences / Trade-offs
* One crate still means one compile unit and a shared `DomainError` / `DomainEvent`.
* Consumers had a one-time import rewrite.

## Compliance & Invariants

* `domain/tests/module_boundaries.rs` fails CI if a context imports a module outside the table above, or if the table gains a cycle. It also enforces the `debt::repayment` sub-module row (added in Sprint 4 B0).
* `domain/tests/event_wire_format.rs` pins the serialized form of every `DomainEvent` (golden JSON, `event_type` tag, snake_case).
* `cargo clippy --workspace --all-targets -- -D warnings` and `cargo test --workspace` must stay green with identical test counts across the refactor.

---

## Amendment 2026-12-09 — `debt::repayment` may use the root `errors` module

* **Context**: the payoff engine returns `Result<_, DomainError>` (overflow and validation errors), and `DomainError` stays at the crate root (see above). Sprint 4 B7 therefore implemented the sub-module rule as "`shared_kernel` and the crate-root `errors` module".
* **Rule as enforced** (`domain/tests/module_boundaries.rs`, `debt_repayment_only_imports_shared_kernel`): files under `domain/src/debt/repayment/` may import `crate::shared_kernel` and `crate::errors` only, and may not use `super::`. The table row `debt::repayment | shared_kernel only` and the Debt rule "imports only `shared_kernel`" above are read with this addition. `errors` is not a bounded context and imports no context module, so the engine stays pure and movable.

---

## Amendment 2026-12-10 — `fx` module for exchange rates

* **Status**: Accepted (by the human on 2026-12-10, including the reading below that the `ExchangeRateProvider` trait stays in `infrastructure`)
* **Decided input**: [`sprint_5_plan.md`](../roadmap/sprint-5/sprint_5_plan.md) `S5-P0-9` A (decided 2026-12-10): a new `fx` module that imports only `shared_kernel`; rows for `recurring`, `budget` and `planning` are added in the sprint that builds them.
* **New table row**:

  | Module | May import |
  | :--- | :--- |
  | `fx` | `shared_kernel` (+ crate-root `errors`) |

* **What `fx` owns**: the `ExchangeRate` entity (`provider`, `base_currency`, `quote_currency`, `rate > 0`, `rate_date`; meaning `1 quote_currency = rate base_currency`), the `RateProvider` enum (`bnm`, `ecb`), the pure lookup rule (direct → inverse → cross via `MDL`, `FX-04`), and the port `fx::ports::ExchangeRateRepository` used by the fetcher to store rates.
* **What `fx` does not own**:
  * The HTTP **`ExchangeRateProvider` trait stays in `infrastructure`**, as [ADR-0016](0016-pluggable-exchange-rate-providers.md) requires ("must reside in `infrastructure`, never in `domain`"). `S5-P0-9` was worded "owning `ExchangeRate`, `ExchangeRateProvider`"; this amendment keeps the trait where ADR-0016 puts it and moves only the I/O-free parts into `fx`. *(Reading confirmed by the human on acceptance, 2026-12-10.)*
  * `ledger::ports::ExchangeRateReader` stays in `ledger` (consumer-owned, ADR-0023 cycle-breaking rule); its DSQL implementation calls the `fx` lookup rule. `debt` keeps reusing it through `ledger`. No context imports `fx` in Sprint 5, so the new row adds no edge to the existing graph.
* **Errors and events**: `fx` errors are added to the root `DomainError` (`S5-P0-10` A). The fetcher emits no domain events.
* **Enforcement**: `domain/tests/module_boundaries.rs` gains the `fx` row in Sprint 5 B0.

---

## Amendment 2026-12-14 — `recurring`, `budget`, `planning` modules; errors and events per context

* **Status**: Accepted (drafted and accepted by the human 2026-12-14)
* **Decided input**: [`sprint_6_plan.md`](../roadmap/sprint-6/sprint_6_plan.md) `S6-P0-2` A (three services), `S6-P0-3` A (ledger rows through `ledger_events`), `S6-P0-4` A (split errors and events per context), `S6-P0-5` A (`DebtServiceCost` through a read port), all decided by the human 2026-12-14.
* **New table rows**:

  | Module | May import |
  | :--- | :--- |
  | `recurring` | `shared_kernel`, `accounts`, `ledger` |
  | `budget` | `shared_kernel`, `ledger`, `recurring`, `debt` |
  | `planning` | `shared_kernel`, `accounts`, `ledger` |

  The graph stays acyclic: no existing module imports the three new ones, and `debt` never imports `recurring`.

* **What each module owns**:
  * `recurring`: `RecurringPayment` (kind, amount, schedule, `next_due_date`, insurance link), `RecurringPaymentRecord`, the schedule and monthly-share rules (`RC-*`), and ports `RecurringPaymentRepository` and `LoanLinkReader` (reads the loan's family, status and currency for the insurance link, so `recurring` does not import `debt`).
  * `budget`: `MonthlyBudget`, `BudgetEnvelope`, the draft-seeding service (`seed_draft`, reused by the Sprint 7 scheduler), `spent` and TDS computation (`BG-*`), and ports for what it reads from other contexts (expense totals per category, active loans' monthly payments) where reusing the other context's types is not enough.
  * `planning`: `SavingsGoal`, `GoalContribution`, pace and status computation (`SG-*`), port `SavingsGoalRepository`.
* **Cross-context reads**:
  * `debt::ports::LinkedObligationsReader` stays in `debt` (consumer-owned) and changes to one call per family (`obligations_by_loan`). Its DSQL implementation in `infrastructure` reads `recurring_payments` directly and uses `recurring`'s monthly-share rule; `debt` itself gains no import.
  * `debt::ports::SurplusReader` (new, consumer-owned) gives the planner the current month's TDS (`current_month_surplus(family_id, today)`); its `infrastructure` implementation calls `budget`'s computation, so `debt` does not import `budget`.
  * `recurring::ports::LoanLinkReader` returns a `LinkedLoanView` (family, currency, status, deleted) for the insurance link. `recurring` raises its own `RecurringError` variants for link failures, with the same wire codes as the Debt ones (`LOAN_NOT_FOUND`, `LOAN_DELETED`, `LOAN_NOT_ACTIVE`, `CURRENCY_MISMATCH`).
  * `budget` reuses `recurring`'s monthly share and `debt`'s `DebtServiceCost` instead of copying their formulas.
* **Ledger rows**: `ledger` never imports `recurring` or `planning`. Ledger constructors for the new rows (`Transaction::record_recurring_expense_at`, `reverse_recurring_expense_at`, `record_goal_contribution_at`, `reverse_goal_contribution_at`) take `shared_kernel` ids (`RecurringPaymentRecordId`, new; `GoalContributionId`, exists) and ledger/kernel values, as the loan-payment constructors do. The row keeps them as `ledger::TransactionSource` (`RecurringRecord(id)` / `GoalContribution(id)`), and the ledger refuses direct amend / delete of rows that have a source (human decision 2026-12-14, `LD-48`–`LD-50`).
* **Errors and events per context** (`S6-P0-4` A, ADR phases 6–7, deferred by `S4-P0-17` and `S5-P0-10`):
  * Each context module owns `errors.rs` (`FamilyError`, `AccountsError`, `LedgerError`, `DebtError`, `FxError`, `RecurringError`, `BudgetError`, `PlanningError`) and, where it emits events, `events.rs`.
  * The crate-root `DomainError` and `DomainEvent` become wrappers with one variant per context. Their serialized forms do not change: the event goldens (`event_wire_format`) and the API error codes stay byte-for-byte the same, which is the acceptance test of the split.
  * `debt::repayment` gets its own `RepaymentError`, so the sub-module imports `shared_kernel` only and the 2026-12-09 exception for the root `errors` module is no longer needed.
* **Enforcement**: `domain/tests/module_boundaries.rs` gains the three rows, and the root `errors` / `events` modules may import context modules only for the wrapper variants, in Sprint 6 B0.
