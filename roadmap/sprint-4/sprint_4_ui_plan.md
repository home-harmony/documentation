# Sprint 4 — Phase 2 UI Plan (`frontend-web/features/debt-planner/`)

> **Folder name**: ADR-0022, `.ai/rules/frontend-angular.md` §1 and the ESLint boundary config name the slice `features/debt-planner/`; the sprint plan's `features/debt/` is shorthand for it.

- **Status**: ✅ Done (2026-12-10). U0–U4 shipped and Gate 3 signed off by the human. Decided 2026-12-10; refines [`sprint_4_plan.md`](./sprint_4_plan.md) §6 (U0–U4). The human approved every recommended option in §3 (`UI-1`…`UI-5`) on 2026-12-10.
- **Starts from**: Gate 2 met (2026-12-10); `frontend-web` `feature/sprint-4` at `ac7a5f2` (ADR-0024 refactor merged, Angular 22.3.3).
- **Contract**: [`api-design.md` §2.5](../../architecture/api-design.md#25-debt-planner--repayment-optimizer-debt_planner_service) is the wire truth; where §6 of the sprint plan differs, this file and the API doc win.

---

## 1. What changed since §6 was written

| Change | Source | Effect on the UI |
| :--- | :--- | :--- |
| ADR-0024 refactor merged | `frontend-web` PR #3 | New code follows rules §5 from the start: `httpResource` for reads, `async` Promise writes in `services/`, signal forms, no `rxjs` in pages/components/stores (ESLint **error**). Reuse `shared/components/dialog-shell` and `cursor-pagination`. |
| `payment_due_day` (1..31) on loans | `IMP-3`, `LN-49` | Register/Edit dialog gets a due-day field (defaults to the day of `next_payment_date`); `422 INVALID_PAYMENT_DUE_DAY`. Detail shows it. |
| Payment `purpose: installment \| extra` (required) | `IMP-4`, `LN-18` | Record-payment dialog gets a purpose control. Installment moves the schedule one month; extra never does. |
| `paid_at` window | `IMP-7`, `LN-50` | Date picker limited to `max(opened_at, latest non-reversed paid_at)` … tomorrow; `422 INVALID_PAYMENT_DATE` still mapped. |
| `ledger_status: "failed"` | `IMP-12`, `LN-51` | Third badge state next to `pending` / `ledgerized`. |
| `PLAN_HORIZON_EXCEEDED` removed | `IMP-15`, `LN-38` | Planner shows unpaid loans (`payoff_month: null`) as "not paid off within 50 years", not as an error. |
| B6 reversal shipped | 2026-12-09 | Reverse dialog is buildable now (decision **UI-1**). |
| Bundle metric | `REFACTORING-PLAN.md` §5 | The `≤ 215 KB` total-JS figure was a no-regression check for the refactor. A new lazy route adds to total JS by design; see **UI-3**. |

## 2. Slices (refined)

Every screen and dialog passes the **UI mock approval gate** first (§4). Each slice is one PR to `feature/sprint-4` and passes `pnpm lint && pnpm test && pnpm build`.

### U0 — Foundation (1 d)

- Lazy `/workspace/loans` child route (`features/debt-planner/debt-planner.routes.ts`); `AppShell` placeholder (`showDebtPlaceholder`) becomes a live nav link gated by `canViewLoans`.
- `WorkspaceStore`: `canManageLoans` (Owner/Member). Payments are gated per payer account (see U2), not by a store flag.
- `shared/models/financial.ts`: `NonNegativeMoneyDto`; `features/debt-planner/models/`: `LoanKindResponse`, `LoanResponse` (incl. `payment_due_day`, `balance_source`), `LoanPaymentResponse` (incl. `purpose`, `ledger_status` with `failed`), `RepaymentPlanResponse`, request types.
- `features/debt-planner/services/debt-api.ts`: request builders for `GET /loan-kinds`, `/loans`, `/loans/{id}`, `/loans/{id}/payments`; `async` writes for the 9 mutations and `generatePlan`.
- i18n EN/RU: the **22 codes not yet localized** — `INVALID_LOAN_KIND_ID`, `INVALID_LOAN_ID`, `INVALID_LOAN_PAYMENT_ID`, `LOAN_KIND_NOT_FOUND`, `LOAN_NOT_FOUND`, `LOAN_PAYMENT_NOT_FOUND`, `LOAN_NOT_ACTIVE`, `INVALID_STATUS_TRANSITION`, `CANNOT_MODIFY_SYSTEM_LOAN_KIND`, `PAYMENT_NOT_LATEST`, `PAYMENT_ALREADY_REVERSED`, `LOAN_DELETED`, `LOAN_KIND_DELETED`, `NEGATIVE_AMOUNT`, `LOAN_OVERPAYMENT`, `INVALID_PAYMENT_DUE_DAY`, `INVALID_PAYMENT_DATE`, `EXCHANGE_RATE_UNAVAILABLE`, `INVALID_LOAN_NAME`, `INVALID_LENDER_NAME`, `INVALID_LOAN_KIND_NAME`, `INVALID_INTEREST_RATE` — plus the 11 system loan-kind names by `code`.
- Shared `PercentDisplay` (formats the `annual_interest_rate_percent` string; no JS math).
- Ledger feed (`U0-A`): `loan_payment` rows get a "Loan payment" badge linking to `/workspace/loans` when `canViewLoans()`, plain badge otherwise; no import of `features/debt-planner`.
- **Tests**: RBAC selectors for 4 roles + Guest with `view_loans` vs `view_all_transactions` only; ESLint boundary (`features/debt-planner` ↛ `features/accounts|ledger`); EN/RU parity.

### U1 — Portfolio, loan dialogs, loan kinds (1.5 d)

- **Portfolio** `/workspace/loans`: loans grouped by kind; per loan: name, lender, balance (`MoneyDisplay`), rate (`PercentDisplay`), monthly payment, next payment date + due day, status badge; totals **per currency** (no cross-currency sum). Toggle "show deleted". Empty state with "Register a loan".
- **Register / Edit dialog** (signal form): kind combobox (system + custom, deleted kinds hidden for new choices but shown for a loan that already has one, `LN-05`), name, lender, principal, current balance, monthly payment (one currency, chosen once), rate as percent string, next payment date, due day, opened at, expected payoff. On edit: principal, currency and `opened_at` read-only; status `active ↔ paused` only; `paid_off` shown read-only. Help text: credit-card debt is entered as a fixed-balance loan until Sprint 5.
- **Delete loan** confirm dialog.
- **Loan kinds dialog**: system kinds read-only; family kinds create / rename / delete.
- **Tests**: 4-role visibility (Child no route; Guest read-only), immutable fields, `409`/`410`/`422` mapping, due-day default.

### U2 — Loan detail, payments, reversal (1.75 d + 0.25 d reversal)

- **Detail** `/workspace/loans/:id`: metadata, suggested next payment, payment history via `cursor-pagination` (keyset), ledger badge `pending` / `ledgerized` / `failed`, reversed rows struck through with the reversal date. `410 LOAN_DELETED` → "loan deleted" state.
- **Record payment** dialog (signal form, decimal strings only): purpose (`installment` pre-filled from `suggested_next_payment`; `extra` pre-filled as principal = amount, interest = `0.00`; see **UI-4**), amount / principal / interest with `principal + interest == amount` checked on decimal strings, `paid_at` within the `LN-50` window, payer account picker (see **UI-2**), **idempotency key generated once per dialog open and reused on retry**, confirm step showing split + payer + purpose.
- **Reverse latest payment** confirm dialog (if **UI-1** = must-have): only on the latest non-reversed row; shows the balance and next payment date that will be restored; `409 PAYMENT_NOT_LATEST` / `PAYMENT_ALREADY_REVERSED` mapped.
- **Tests**: split validation without floats, key reuse on retry, `409`/`410`/`422`, Guest payer filtering, reverse only on latest.

### U3 — Repayment planner (1 d)

- `/workspace/loans/plan` (declared **before** `:id`). Extra-budget input (home currency, decimal string) → two calls (`avalanche`, `snowball`), each returning its own baseline.
- Summary table: baseline vs Avalanche vs Snowball — months, payoff month, total interest, interest saved, months saved.
- Per-loan payoff-order table; `negative_amortization` warning; loans with `payoff_month: null` shown as "not paid off within 50 years" (`LN-38`); `excluded_loans` listed with their status.
- Monthly balance table (up to 600 months; see **UI-5**).
- `422 EXCHANGE_RATE_UNAVAILABLE`: message listing `missing_pairs`, with the hint that Sprint 4 has no stored rates, so loans in another currency must be paused to plan.
- No chart (Sprint 5).
- **Tests**: tables render server strings unchanged, error states, route order.

### U4 — Hardening (0.25 d)

Production budgets, CSP check (no inline scripts/styles beyond the policy), basic a11y (labels, focus trap in dialogs, keyboard on tables), 2-axis code review, debt-chunk size recorded (**UI-3**).

**Result (2026-12-10):**

- **Budgets.** `angular.json` keeps the `initial` budget (500 kB warning / 1 MB error) and adds a `bundle` budget per debt chunk: 60 kB warning / 100 kB error, raw size. Angular measures raw bytes, and 100 kB raw is about 25 kB gzip at the ratio these chunks show, so the error stays under the UI-3 target.
- **Debt chunk sizes (UI-3, target ≤ 30 KB gzip each):**

  | Chunk | Raw | Gzip |
  | :--- | ---: | ---: |
  | `loans-portfolio` | 25.66 kB | 6.71 kB |
  | `loan-detail` (incl. both payment dialogs) | 41.70 kB | 9.68 kB |
  | `repayment-planner` | 22.45 kB | 6.29 kB |
  | Initial total (all features) | 463.87 kB | 112.32 kB |

- **CSP.** No inline scripts and no `style=` attributes in `features/debt-planner`; no external hosts. The only style binding is the existing `[style.max-width]` in `dialog-shell`, which `style-src 'unsafe-inline'` allows.
- **Money.** No float arithmetic on money or rates in `features/debt-planner`: sums and differences use `bigint` units (`addDecimals`, `isDecimalGreater`); `Number()` parses only day and month integers.
- **Accessibility.**
  - `dialog-shell` now traps focus (`cdkTrapFocus` with auto-capture). Focus moves into the dialog when it opens and returns to the opener when it closes, so every dialog in the app gets this.
  - The scrollable debt tables (payment history, and the planner's summary, payoff and month tables) are focusable regions labelled by their headings, so they scroll from the keyboard.
  - Planner year rows open and close with a `<button>` that carries `aria-expanded`.
  - The purpose and strategy radios are one tab stop each and move with the arrow keys.
  - Every input has a `<label>`; the Reverse button names the payment it reverses.
- **Error codes.** The existing parity spec covers all 88 `API_ERROR_CODES` in EN and RU, the Sprint 4 debt codes included.
- **Two-axis review** (standards and spec) of U1–U3, done by an independent reviewer. Fixed:
  - **Reversal on a deleted account.** Reverse was hidden when the payment's account had been deleted since, although api-design §2.5 authorizes it. Reversal now checks recording rights only; the payer picker still lists live accounts only.
  - **UI-4 split.** The extra-payment split was read-only; UI-4 says both portions are editable. Principal now follows the amount until the user edits the split.
  - **Date window with a reversed first page.** When every loaded payment is reversed, the `LN-50` lower bound now uses the newest loaded date, which is never earlier than the real bound.
  - **Stale record dialog.** `LOAN_NOT_ACTIVE`, `LOAN_DELETED` and `ACCOUNT_DELETED` now block a retry and reload the page when the dialog closes.
  - **Planner.** "Balance today" shows each loan's own currency, and a workspace switch during a calculation (even A → B → A) drops the answer.
  - **Accessibility.** The status label in the loan dialog no longer points at a missing element, and the split-mismatch message is polite instead of an alert.
- **Left open.** The record dialog's date window is computed when it opens, so a dialog left open past UTC midnight keeps the previous day's maximum; the server still checks the date.


**Total ≈ 6 d** (5.5 d from §6 + 0.25 d B10 fields + 0.25 d reversal dialog).

## 3. Decisions (human, 2026-12-10)

| ID | Question | Options | Decision |
| :--- | :--- | :--- | :--- |
| **UI-1** | Is the U2 **reverse-payment dialog** must-have? | **A.** Must-have in Sprint 4 (+0.25 d). **B.** Sprint 5. | ✅ **A** — the backend shipped, the risk row in §7 assumed it was missing, and without it a wrong payment cannot be fixed from the UI. |
| **UI-2** | **Payer account picker** for members/guests with only `record_own_transactions` | **A.** Show only accounts the caller may record on (all with `record_any_transaction`, own accounts otherwise), in the loan currency. **B.** Show all accounts and let the server answer `403`. | ✅ **A**, still mapping `403 INSUFFICIENT_ROLE`. |
| **UI-3** | **Bundle metric** after the refactor | **A.** Keep Angular `initial` budgets unchanged and add a target for the lazy debt chunk (≤ 30 KB gzip), recorded in U4. **B.** Keep `≤ 215 KB` total JS (would need cuts elsewhere). | ✅ **A** — the 215 KB was the refactor's no-regression check, not a product budget. |
| **UI-4** | **Extra payment** pre-fill | **A.** principal = amount, interest = `0.00`, both editable. **B.** Same suggested split as an installment. | ✅ **A** — an extra payment normally goes all to principal. |
| **UI-5** | **Monthly balance table** size (up to 600 rows × loans) | **A.** Year rows, expandable to months. **B.** First 24 months + "show all". **C.** Full table. | ✅ **A** — readable for 30-year mortgages; the layout is confirmed at mock M7. |

## 4. Mock approval gate

Mocks use the OKLCH tokens in `frontend-web/src/styles.css`, are interactive, and are approved one slice at a time before templates are written:

| Mock | Slice | Approval |
| :--- | :--- | :--- |
| M1 Loans portfolio (incl. empty state, Guest read-only) | U1 | ✅ 2026-12-10 |
| M2 Register / Edit loan dialog | U1 | ✅ 2026-12-10 |
| M3 Loan kinds dialog | U1 | ✅ 2026-12-10 |
| M4 Loan detail with payment history and ledger badges | U2 | ✅ 2026-12-10 |
| M5 Record payment dialog (form → confirm) | U2 | ✅ 2026-12-10 |
| M6 Reverse payment dialog | U2 (if UI-1 = A) | ✅ 2026-12-10 |
| M7 Repayment planner | U3 | ✅ 2026-12-10 |

M1–M3 were approved as drawn on the design canvas "Sprint 4 Debt Planner — mocks M1–M3" (cards grouped by kind, per-currency totals, a numeric due-day field that falls back to the next payment date's day when blank). U1 follows them with one deliberate gap: the "Repayment planner" header button from M1 arrives with U3, and loan names link to the detail page from U2.

M4–M6 were approved as drawn on the same canvas (row 2). U2 follows them. The reverse dialog shows the restored next payment date as one anchored month back for an installment, because the stored previous date is not in the payment DTO; the server still restores the stored value.

M7 was approved as drawn (row 3). UI-5 is settled as year rows that open to months, with totals only: payments, interest, principal (payment minus interest), left to pay and the loans paid off in that period. Per-loan balances per month stay out of the table. Month counts read "14 mo." because the i18n layer has no plural forms yet.

Delete-loan uses the existing confirm pattern (`delete-account-dialog`) and needs no separate mock.

## 5. Order of work

1. ~~Human decides UI-1 … UI-5.~~ Done 2026-12-10 (all A).
2. U0 (no mock needed: route, models, API service, i18n, badge).
3. ~~Mocks M1–M3 → approval → U1.~~ Mocks approved and U1 implemented 2026-12-10.
4. ~~Mocks M4–M6 → approval → U2.~~ Mocks approved and U2 implemented 2026-12-10.
5. ~~Mock M7 → approval → U3.~~ Mock approved and U3 implemented 2026-12-10.
6. ~~U4~~ done 2026-12-10, then Gate 3 (sprint plan §6). Gate 3 evidence is in U4's result above: mocks approved, no float arithmetic on money, EN/RU parity, `pnpm lint`, `pnpm test` (213 tests) and `pnpm build` green with production budgets, review done. **Gate 3 signed off by the human 2026-12-10.**
