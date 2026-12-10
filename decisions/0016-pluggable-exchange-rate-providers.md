# 0016. Pluggable ExchangeRateProvider Trait with BNM and ECB Frankfurter Implementations

* **Status**: Accepted (2026-08-26; **amended 2026-12-10**, accepted by the human — see [Amendment 2026-12-10](#amendment-2026-12-10--rate-date-storage-key-and-lookup), which replaces the primary/fallback configuration and the `fetched_at` entry shape below)
* **Date**: 2026-08-26
* **Deciders**: Dmitri Astafiev

## Context and Problem Statement

To support multi-currency families, FamilyLedger requires daily official foreign exchange rates. 

Different target audiences and geographic regions rely on different authoritative central banks:
* For families in Moldova (or holding accounts in Moldovan Leu - MDL), the **National Bank of Moldova (BNM)** is the authoritative official source.
* For euro-denominated families in the EU, the **European Central Bank (ECB)** (accessible via the open Frankfurter API) is standard.
* Other jurisdictions may require alternative providers in future expansions.

Hard-coding a single central bank API directly into Lambda handlers violates Clean Architecture and restricts the platform to a single jurisdiction.

## Decision Drivers

* **Clean Architecture & Pluggability** — the currency fetching mechanism must be abstracted behind an asynchronous Rust trait located in the `infrastructure` crate.
* **Support for Primary Provider (BNM)** — accurately parse the official BNM daily export, including custom semicolon-delimited CSV formats, comma decimal separators, and non-unitary nominal currency multipliers.
* **Zero-Code Provider Switching** — allow switching or falling back between providers via environment variables in AWS Lambda.

## Considered Options

1. **Hardcoded API client in Lambda** — direct HTTP calls inside the handler. (Rejected: tightly couples implementation to a single provider).
2. **Pluggable `ExchangeRateProvider` Trait** — abstract provider trait in `infrastructure::db` with concrete provider implementations (`BnmProvider`, `FrankfurterProvider`). (Chosen).

## Decision Outcome

Chosen option: **Option 2 — Pluggable `ExchangeRateProvider` Trait**.

### Provider Trait Definition

```rust
// backend/infrastructure/src/exchange_rates/provider.rs
use async_trait::async_trait;
use chrono::{DateTime, Utc};
use domain::value_objects::CurrencyCode;
use rust_decimal::Decimal;

#[derive(Debug, Clone)]
pub struct ExchangeRateEntry {
    pub quote_currency: CurrencyCode,
    pub rate: Decimal, // 1 quote_currency = rate home_currency
    pub fetched_at: DateTime<Utc>,
}

#[async_trait]
pub trait ExchangeRateProvider: Send + Sync {
    /// Fetches official daily rates against the requested home currency.
    async fn fetch_rates(
        &self,
        home_currency: &CurrencyCode,
    ) -> Result<Vec<ExchangeRateEntry>, ProviderError>;
}
```

### Provider Implementations

#### 1. National Bank of Moldova (`BnmProvider`) — Default
* **URL**: `https://www.bnm.md/en/export-official-exchange-rates?date={DD.MM.YYYY}`
* **Format**: Semicolon-separated CSV with comma decimals (`20,1386`) and CRLF line endings.
* **Parsing Rule**: Each row contains `Currency;Code;Abbr;Nominal;Rate`. The actual rate per single unit of currency is:

$$\text{EffectiveRate} = \frac{\text{parse\_decimal}(\text{Rate})}{\text{parse\_decimal}(\text{Nominal})}$$

* **Example**: For `Japanese Yen;392;JPY;100;10,8418`, nominal is 100 and rate is 10.8418 MDL, yielding an effective rate of `0.108418 MDL` per 1 JPY.

#### 2. ECB Frankfurter (`FrankfurterProvider`) — Alternative / Fallback
* **URL**: `https://api.frankfurter.app/latest?from={home_currency}`
* **Format**: Standard JSON payload with floating-point/decimal `rates` map.
* **Parsing Rule**: Inverts quote rates where needed to maintain consistent `1 quote = X home` pricing.

### Provider Configuration via Environment Variables

The `exchange_rate_fetcher` Lambda selects the provider at startup:

```bash
EXCHANGE_RATE_PROVIDER=bnm           # Options: "bnm", "frankfurter"
EXCHANGE_RATE_FALLBACK=frankfurter   # Optional secondary provider if primary fails
```

### Positive Consequences

* Seamless support for the primary Moldovan Leu (MDL) market with official central bank rates.
* Instant portability to other markets (EUR, USD) by swapping environment variables.
* Clean separation of HTTP/CSV parsing logic from domain calculations.

### Negative Consequences / Trade-offs

* Maintaining custom parser logic for idiosyncratic bank export formats (e.g. semicolon-separated CSVs).

## Compliance & Invariants

* The `ExchangeRateProvider` trait **must reside in `infrastructure`**, never in `domain` (which has zero I/O).
* The `BnmProvider` parser **must explicitly handle** nominal scaling (`Nominal > 1`) and comma-to-dot decimal conversions.
* Failures in exchange rate fetching **must emit** a warning alert but not block transaction recording.

---

## Amendment 2026-12-10 — Rate date, storage key and lookup

* **Status**: Accepted (by the human on 2026-12-10)
* **Decided input**: [`sprint_5_plan.md`](../roadmap/sprint-5/sprint_5_plan.md) `S5-P0-7` A (decided 2026-12-10)
* **Rules**: `FX-01..07` in [`exchange-rates.md`](../../backend/specs/domain/exchange-rates.md) (`Draft`)

### Why

Official rates are published **per date** (BNM: one rate per official date, none on weekends and holidays; ECB: one per TARGET business day). The Sprint 1 table keys rows by `(base_currency, quote_currency, fetched_at)`, so every retry of the fetcher stores a duplicate, and no query can answer "the rate on 3 March". The `ExchangeRateEntry { fetched_at }` shape above has the same gap.

### Changes

1. **Schema (in place, `IMP-0`)** — `exchange_rates` gains `rate_date DATE NOT NULL` and `provider VARCHAR(20) NOT NULL CHECK (provider IN ('bnm','ecb'))`; the unique key becomes `(provider, base_currency, quote_currency, rate_date)`; `fetched_at` stays as an audit column. A row means **`1 quote_currency = rate base_currency`**, the convention the ledger and plan readers already use (`find_latest_rate(home_currency, foreign)`).
2. **Provider output** — `ExchangeRateEntry` carries `base_currency`, `quote_currency`, `rate`, `rate_date` (the date the provider states for the rate, not the request date). The trait stays in `infrastructure` (Compliance above); the `ExchangeRate` entity and the lookup rule live in the domain `fx` module (ADR-0023 amendment 2026-12-10).
3. **Both providers run, each for its own pairs** — instead of "primary + fallback" by environment variable: `BnmProvider` stores `base = MDL` rows for every currency BNM lists; `FrankfurterProvider` stores the ECB `base`/`quote` rows for EUR crosses (`from=EUR`). A failure of one provider does not stop the other.
4. **Idempotent store** — inserting an existing `(provider, base, quote, rate_date)` changes nothing (`ON CONFLICT DO NOTHING`), so retries and overlapping runs are safe.
5. **Lookup rule** for `(base, quote, on_date)`:
   1. direct row with the greatest `rate_date <= on_date` — `bnm` before `ecb` when both have that date;
   2. otherwise the inverse row (`base`/`quote` swapped), as `1 / rate`;
   3. otherwise a cross rate via `MDL` from `bnm` rows: `rate(base ← quote) = rate(MDL ← quote) / rate(MDL ← base)`;
   4. otherwise no rate (`422 EXCHANGE_RATE_UNAVAILABLE`, as today).
   Derived rates are rounded half-even to 8 decimal places (`NUMERIC(18,8)`). The response that uses a rate reports its `rate_date`, so a stale rate is visible to the user.
6. **Schedule** — the `exchange_rate_fetcher` Lambda runs daily on an EventBridge Scheduler rule (moved from Sprint 6 to Sprint 5), with a DLQ and an alarm on failure. A missing day is not back-filled automatically; the lookup falls back to the latest earlier date.
7. **Read API** — `GET /exchange-rates?base_currency=MDL&quote_currency=EUR&date=2026-12-10` (served by `ledger_service`, any family member) returns the looked-up rate with `rate_date` and `provider`; the SPA uses it only to pre-fill the second amount of a cross-currency payment (`S5-P0-8`).

### Compliance & Invariants (in force, in addition to the list above)

* `exchange_rates` holds at most one row per `(provider, base_currency, quote_currency, rate_date)`.
* Rate reads never use `fetched_at` for selection.
