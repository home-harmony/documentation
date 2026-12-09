# 0024. Retain Angular for the Web SPA After the Svelte 5 Spike

* **Status**: Accepted
* **Date**: 2026-12-09
* **Deciders**: Project Owner / AI Architecture Advisor
* **Confirms**: [ADR-0021](0021-angular-spa-architecture-and-ui-library.md), [ADR-0022](0022-frontend-web-structure-and-styling.md)
* **Evidence**: [`frontend-web-svelte/SPIKE-REPORT.md`](../../frontend-web-svelte/SPIKE-REPORT.md)

---

## Context and Problem Statement

`frontend-web/` (Angular 22, zoneless, signals, `spartan/ui`) was the chosen Web SPA stack
([ADR-0021](0021-angular-spa-architecture-and-ui-library.md)). A time-boxed spike,
`frontend-web-svelte/`, ported one vertical slice to Svelte 5 + shadcn-svelte + Vite to find out
whether Svelte would be a better long-term base. The slice covered Cognito PKCE, the API client,
the workspace store, guards, the app shell, the accounts portfolio, create/edit/delete dialogs, and
account detail with a chart.

The question: should the Web SPA migrate to Svelte, or stay on Angular? The decision has to account
for the AI-first roadmap of [ADR-0018](0018-ai-native-modular-platform-and-sdui.md): typed SDUI
cards, AI-generated chart specs, and the Admin Control Plane.

---

## Decision Drivers

* **Long-term maintenance stability**: a multi-year personal-finance product (the "Umbrella Life OS")
  needs dependencies with an accountable owner and a published release and LTS schedule.
* **Built-in coverage of critical concerns**: routing, forms, HTTP, and output sanitization should
  come from the framework vendor, not from separate small projects.
* **Download size** over S3 + CloudFront.
* **Code volume and complexity**, which matter more because agents write most of the code.
* **AI-first UI fit**: rendering an SDUI card registry, streaming state, and safe display of
  LLM-produced text.
* **Strict CloudFront CSP** (`script-src 'self'`, no inline scripts).
* **Migration cost** relative to the features already built.

---

## Considered Options

1. **Option 1: Stay on Angular**, and take over the code-reduction lessons of the spike.
2. **Option 2: Migrate to Svelte 5** with plain Vite, `sv-router`, shadcn-svelte/bits-ui and
   LayerChart, as built in the spike.

---

## Measurements (2026-12-09, gzip -9, fresh builds)

|                                      | Angular `frontend-web`                                  | Svelte spike           |
| :----------------------------------- | ------------------------------------------------------: | ---------------------: |
| Feature coverage                     | whole app (accounts, ledger, members, settings, invites) | one slice (accounts)   |
| Initial JS                           | 101 KB                                                  | 97 KB                  |
| Total JS                             | **208 KB**                                              | **357 KB**             |
| Largest route chunk                  | ~13 KB                                                  | 130 KB (LayerChart/d3) |
| Hand-written lines, `features/accounts` | 2 207                                                | 1 272 (−42 %)          |
| Shared components used by the slice  | 1 142                                                   | 472 (−59 %)            |
| Production build time                | 2.1 s                                                   | 1.5 s                  |

Runtime speed was not profiled. Zoneless Angular signals and compiled Svelte both do fine-grained
updates, and the difference would not be visible at this app's data sizes.

---

## Decision Outcome

Chosen option: **Option 1 — stay on Angular.**

The spike showed that Svelte is technically feasible. It needs roughly half the hand-written code
and has a lighter runtime. The deciding factor is **dependency ownership**:

* In Angular, the router, forms (signal forms, stable in v22), `HttpClient`, `resource`/`httpResource`
  and `DomSanitizer` all come from one vendor with a published roadmap and LTS policy.
* A Svelte SPA under this CSP cannot use SvelteKit, because its SPA output carries an inline
  bootstrap script. It would rely on `sv-router` (pre-1.0, one maintainer) and bits-ui (one main
  maintainer), it has no first-party forms library, and it needs DOMPurify plus Trusted Types to
  render LLM output safely. Each risk can be managed on its own, but together they make a stack of
  several small projects where Angular has one owner.
* As built, Angular ships less JS: 208 KB for the whole app, against 357 KB for one Svelte slice.
* Angular already covers about three times the features, so migrating would cost a full re-port
  with no gain for users.

### Positive Consequences

* A single accountable vendor and LTS schedule for every load-bearing concern (routing, forms,
  HTTP, sanitization).
* No migration cost. ADR-0021 and ADR-0022 stay in force unchanged.
* Smallest measured bundle, with route chunks of 13 KB or less.
* Built-in sanitization of `[innerHTML]` for displaying LLM-produced markdown (ADR-0018, Phase 1.1+).

### Negative Consequences / Trade-offs

* Angular needs about 40–60 % more hand-written code than Svelte for the same screens, which means
  more agent context, larger diffs and more review effort. This is partly offset by the refactoring
  in [`frontend-web/REFACTORING-PLAN.md`](../../frontend-web/REFACTORING-PLAN.md): remove the RxJS
  glue, use `resource`/`httpResource` and signal forms.
* The SDUI card registry is more verbose in Angular (`NgComponentOutlet` with an `inputs` object)
  than Svelte's dynamic components.
* `spartan/ui` is itself a small community project. That risk is accepted, as in ADR-0021, and
  reduced by keeping the `helm` code copied into `libs/ui/`.

---

## Compliance & Invariants

1. `frontend-web-svelte/` is a **closed spike**. It is kept read-only as evidence and gets no
   further feature work. Its findings that apply to any framework (the CloudFront `connect-src`
   wildcard bug, chart-library weight, the SDUI registry pattern) are tracked separately.
2. Reopening the framework question requires **new evidence**: for example, Angular dropping LTS,
   `spartan/ui` being abandoned, or an official CSP-safe Svelte router reaching 1.0. Preference alone
   is not enough.
3. New `frontend-web/` code follows the data-loading and forms conventions in
   [`frontend-web/.ai/rules/frontend-angular.md`](../../frontend-web/.ai/rules/frontend-angular.md) §5.
   Existing code is migrated according to `frontend-web/REFACTORING-PLAN.md`.
