# MVP Business Plan — FamilyLedger

*Last updated 2026-12-14. Delivery status per feature is in [`sprint-roadmap.md`](./sprint-roadmap.md).*

## 1. Problem statement
Modern families face compound financial challenges:
- **Fragmented liabilities**: several loans, mortgages and credit cards with different interest rates, due dates and hidden borrowing costs.
- **Multi-currency complexity**: income, savings and expenses often span currencies (for example a salary in MDL, savings in EUR, online spending in USD), and bank exchange spreads make balances drift.
- **No unified household view**: tracking is split across cards, cash, bank accounts and obligations to other households (for example supporting elderly parents).
- **Wrong surplus figures**: families struggle to work out their true disposable surplus, because fixed recurring obligations (utilities, rent, subscriptions) and mandatory loan-bound insurance (PMI, homeowners, comprehensive auto) are rarely part of debt payoff planning.
- **Result**: chronic financial stress, missed chances to pay debt faster, and no basis for planning savings goals.

---

## 2. Solution overview
**FamilyLedger** is a private, family-shared financial hub that:
1. **Tracks multi-currency finances**: records income, expenses and cross-currency transfers (both amounts) across payment accounts (cards, cash, bank accounts), and converts to the family's home currency with daily official rates (National Bank of Moldova - BNM / European Central Bank - ECB).
2. **Keeps an honest ledger**: transactions are never edited in place; corrections are amendments or reversals, and rows created by loan payments, bill payments or goal contributions can only be corrected at their source.
3. **Keeps account balance history**: monthly closing-balance snapshots show balance trends over time.
4. **Supports several family workspaces**: one user can belong to several families (for example their own household and their parents'), with fixed roles and Owner-granted permissions for guests.
5. **Calculates the True Disposable Surplus**: the month's expected income minus unlinked recurring obligations, discretionary budget limits and every loan's debt service cost (minimum payment plus linked insurance).
6. **Optimises debt repayment**: a loan registry (standard and custom loan kinds, credit cards linked to their card account) with Avalanche and Snowball payoff plans that use the surplus as the default extra payment.
7. **Enforces household budget governance**: each month's budget starts as a draft that the Family Owner reviews, adjusts and approves before the limits are locked.
8. **Projects savings timelines**: tracks contributions to family goals and shows whether each goal is on track for its target date.

---

## 3. Target audience
Households of 2–10 members (adults, children, extended family, caretakers) that share finances, hold $\ge 2$ active loans or credit lines, use accounts in more than one currency, and manage several payment instruments.

---

## 4. MVP feature priority matrix

| Feature area | Description | Priority | Delivery |
| :--- | :--- | :--- | :--- |
| **Family workspace & multi-tenant auth** | Multi-family membership, `X-Family-Id` header, roles `Owner`, `Member`, `Child`, `Guest`, and Owner-assigned `GuestPermission` flags for extended family and caretakers (ADR-0011). | **P0** | ✅ Sprint 2 |
| **Payment accounts & snapshots** | Credit cards, debit cards, cash and bank accounts per member (`payment_accounts`); monthly closing-balance snapshots for balance history (ADR-0006). | **P0** | ✅ Sprint 3 |
| **Ledger core & immutability** | Immutable double-entry transactions (`Income`, `Expense`, `Transfer`, `CashWithdrawal`, `LoanPayment`, `Reversal`), two-amount cross-currency transfers, amendments via `POST /transactions/{id}/amend` (ADR-0012, ADR-0015). Rows created from other contexts are corrected only at their source. | **P0** | ✅ Sprint 3 (source protection Sprint 6) |
| **Debt planner & optimiser** | Loan registry with system and custom loan kinds (ADR-0007), `LoanPayment` with its split invariant (ADR-0008), event-driven ledger rows and reversal (ADR-0009), credit-card loans derived from the linked card's balance (ADR-0014), Avalanche/Snowball plans, stored plans with staleness, chart, cross-currency payments. | **P0** | ✅ Sprints 4–5 |
| **Recurring payments & loan insurance** | Registry of bills and subscriptions with schedules; paying one writes a ledger expense; loan-bound insurance linked by `linked_loan_id` feeds the loan's debt service cost (ADR-0010). | **P0** | 🔄 Sprint 6 |
| **Currency & exchange rates** | Pluggable `ExchangeRateProvider` fetching daily official rates from BNM / ECB Frankfurter; conversion to the family's home currency (ADR-0015, ADR-0016). | **P1** | ✅ Sprint 5 |
| **Monthly budget & governance** | Monthly budget lifecycle: draft created by the Owner (automatically on the 1st of the month from Sprint 7), committed envelopes seeded from recurring payments and loan minimums, Owner review and approval before limits lock; spending tracked in the home currency (ADR-0013). | **P1** | 🔄 Sprint 6 (scheduler Sprint 7) |
| **True Disposable Surplus** | Computed from the current month's budget and the debt service costs; the planner's default extra payment. | **P1** | 🔄 Sprint 6 |
| **Future planning & goals** | Savings goals with optional target dates, contributions (a ledger transfer when money moves between accounts), on-track / behind pace; children can contribute from their own accounts. | **P1** | 🔄 Sprint 6 backend; UI Sprint 6 or 7 |
| **Analytics** | Surplus over a trailing average of real income, balance history views, category spending reports in the home currency. | **P2** | ⏳ After MVP (needs income classification) |
| **Notifications & reminders** | Bill reminders, budget threshold alerts (> 80 %), loan payoff celebrations, linked-insurance review on payoff (in-app prompt from Sprint 6). | **P2** | ⏳ Sprint 7 |

---

## 5. Cost projections (family scale)

| AWS service | Cost model | Estimated monthly cost |
| :--- | :--- | :--- |
| **Amazon Aurora DSQL** | Scales to zero; 100k DPUs + 1 GB free tier | **$0.00** |
| **AWS Lambda** | First 1M requests free (seven service Lambdas after Sprint 6, plus event consumers, exchange-rate fetcher, snapshot worker, migration runner) | **$0.00** |
| **Amazon SQS** | First 1M requests free (ledger, snapshot and consumer queues with DLQs) | **$0.00** |
| **API Gateway** | First 1M HTTP API requests free | **$0.00** |
| **AWS Cognito** | First 50k MAU free | **$0.00** |
| **CloudFront + S3** | Static web hosting and CDN transfer | ~\$0.50 |
| **EventBridge & Scheduler** | Domain event bus (no Kinesis, \$0 idle), daily rate fetch, nightly and month-end snapshot schedules, month-start budget draft (Sprint 7) | ~\$0.10 |
| **Total estimated footprint** | No idle compute; fully serverless | **~\$0.60 / month** |
