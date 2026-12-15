# 0026. Expo (React Native + TypeScript) for the Mobile App Instead of Flutter

* **Status**: Accepted (by the human, 2026-12-15)
* **Date**: 2026-12-14
* **Deciders**: Project Owner / AI Architecture Advisor
* **Amends**: [ADR-0018](0018-ai-native-modular-platform-and-sdui.md) §4 "Platform Split" (Flutter → Expo); the mobile repository of [ADR-0004](0004-multi-repo-organization.md) stays `frontend-mobile/`
* **Builds on**: [ADR-0011](0011-multi-family-membership.md) (`X-Family-Id`), [ADR-0021](0021-angular-spa-architecture-and-ui-library.md) (Cognito PKCE, EN/RU), [ADR-0025](0025-api-contract-and-typescript-dto-conventions.md) (API contract, Zod at the boundary)

---

## Context and Problem Statement

[ADR-0018](0018-ai-native-modular-platform-and-sdui.md) planned the mobile app as a **Flutter**
"daily family companion": 3-second transaction entry, envelope monitoring and tapping SDUI action
cards. No mobile code exists yet, so the choice can still be changed at no cost.

Before the first line of `frontend-mobile/` is written, the constraints of the project became
clearer:

* **Development machine**: the main home computer is Windows 11 with 16 GB RAM and about 100 GB of
  free disk. A full Android toolchain (Android SDK, JDK, Gradle builds at 2–4 GB RAM, an emulator
  at another 2–4 GB) competes with the IDE, the browser and the Rust backend for those resources.
* **Platforms**: Android first, iOS "maybe later". No Mac is available at home, and Flutter
  cannot build iOS apps on Windows.
* **Audience and distribution**: the app is installed on the phones of family members, not sold.
  No Google Play Console account, Firebase project or Apple Developer account exists yet.
  Installation and updates must be easy for non-technical relatives.
* **Languages**: the project already uses Rust (backend) and TypeScript (Angular web). Flutter
  would add Dart as a third language, with no code or types shared with the web client.
* **Runtime goals**: the app must start fast, scroll smoothly and use little RAM on mid-range
  Android phones.

Which mobile technology best fits these constraints while keeping the ADR-0018 architecture
(REST + typed SDUI cards) intact?

---

## Decision Drivers

* **Light local tooling** on a resource-limited Windows PC.
* **iOS without a Mac** when iOS is needed.
* **Easy install and update** for family members, including before any store account exists.
* **Language and type reuse** with the TypeScript web client and the ADR-0025 conventions.
* **Good enough runtime performance** for a form-and-list finance app (not a game, no heavy
  animation).
* **A clear path to the Play Store** later, without rewriting the app.
* **Long-term maintenance**: a well-funded, widely used stack with a published release cadence.

---

## Considered Options

1. **Option 1: Flutter (Dart)**, as planned in ADR-0018.
2. **Option 2: Expo (React Native + TypeScript)** with EAS cloud services.
3. **Option 3: Kotlin Multiplatform / Compose Multiplatform.**
4. **Option 4: Capacitor or Tauri 2 shell around the Angular SPA.**
5. **Option 5: PWA only** (installable Angular web app, no native app).

---

## Pros and Cons of the Options

### Option 1: Flutter

* **Positive**: The best runtime performance of the cross-platform options (AOT-compiled, own
  rendering engine). Lowest RAM use (about 60–120 MB) and smallest APK (about 8–15 MB per ABI).
  One vendor (Google) owns the whole toolkit, so there is little dependency churn. A release APK can
  be built locally with no account at all.
* **Negative**: The Windows setup is heavy (Flutter SDK + Android SDK + JDK, about 10–15 GB, and
  Gradle builds use a lot of RAM). **No iOS builds on Windows**: iOS needs a Mac or a paid or
  limited cloud CI service. Adds Dart as a third language and shares nothing with the web client.
  No built-in over-the-air updates (Shorebird is a paid add-on beyond its free tier). Weaker AWS
  Cognito ecosystem.

### Option 2: Expo (React Native + TypeScript)

* **Positive**: Almost no local tooling: Node + VS Code, with development on a real phone through
  *Expo Go* or a development build. **EAS Build** produces Android APK/AAB and **iOS builds in the
  cloud, without a Mac**. **EAS Update** delivers JS-only fixes over the air, without reinstalling
  and without store review. Uses TypeScript, so the ADR-0025 conventions and Zod schemas carry over
  directly. **EAS Submit** uploads to Google Play and App Store Connect. Large ecosystem
  (`expo-auth-session`, `expo-secure-store`, `expo-notifications`, FlashList). The New
  Architecture (Fabric, JSI) and the Hermes engine are the default.
* **Negative**: React differs from Angular (hooks, a different state model), so there is a learning
  curve. Runtime is a little behind Flutter in heavy animation and very long lists, and RAM is
  somewhat higher (about 80–150 MB). The EAS free tier has limited monthly builds and a slow queue.
  Local builds (`eas build --local`) need Linux or macOS, so WSL2 on Windows. Depends on Expo's
  cloud services for convenience (leaving them is possible but takes effort). More npm
  dependencies to keep current.

### Option 3: Kotlin Multiplatform / Compose Multiplatform

* **Positive**: The best native Android performance and platform integration.
* **Negative**: Android Studio and Gradle are the heaviest toolchain of all options (8 GB+ RAM).
  iOS support is less mature, and iOS builds still need a Mac. Kotlin would be a third language.

### Option 4: Capacitor / Tauri 2 shell around the Angular SPA

* **Positive**: Reuses the whole Angular app, so a native-installable app comes fastest.
* **Negative**: Still runs in a WebView, so scrolling, startup and RAM are worse than with native
  rendering, and it falls short of the "3-second entry" goal of ADR-0018. Tauri 2 mobile also
  needs the Android NDK locally.

### Option 5: PWA only

* **Positive**: No store, no account, no install tooling. Works on iPhone today through "Add to
  Home Screen", at no cost.
* **Negative**: Browser limits on background work, notifications and secure storage. The app does
  not feel native. It is an improvement to the web client, not a mobile app.

---

## Decision Outcome

Chosen option: **Option 2 — Expo (React Native + TypeScript)**, in the `frontend-mobile/`
repository.

Flutter remains the faster runtime, but for this project the deciding constraints are outside the
phone: a resource-limited Windows PC, no Mac, no store accounts yet, and a family audience that
benefits from over-the-air updates. Expo moves builds and signing to the cloud, builds iOS without
a Mac, and keeps the project on two languages (Rust + TypeScript) instead of three. The runtime gap
to Flutter is not visible in a form-and-list finance app if lists use FlashList.

### Baseline technical choices

| Concern | Choice |
| :--- | :--- |
| Framework | Current Expo SDK (managed workflow, Continuous Native Generation), New Architecture, Hermes |
| Language | TypeScript, `strict` |
| Navigation | Expo Router (file-based) |
| API client | Hand-written typed client following [ADR-0025](0025-api-contract-and-typescript-dto-conventions.md): snake_case DTOs, decimal-string money, Zod validation at the HTTP boundary, RFC 9457 errors, keyset pagination (`{ items, next_cursor, has_more }`) |
| Money | Never converted to JS `number` for arithmetic. Amounts stay decimal strings from the API, and the server ([ADR-0005](0005-decimal-precision-money.md)) does all calculation |
| Auth | Cognito Hosted UI, OAuth 2.0 Authorization Code + PKCE via `expo-auth-session`; a **separate public Cognito app client** for mobile with a custom-scheme callback (for example `homeharmony://auth/callback`); tokens in `expo-secure-store` |
| Family context | `X-Family-Id` header on every family-scoped call ([ADR-0011](0011-multi-family-membership.md)) |
| Lists | `@shopify/flash-list` for ledger feeds |
| i18n | EN/RU, same keys as the web client where practical |
| Push (later) | `expo-notifications` with FCM on Android (needs a free Firebase project) and APNs on iOS |
| SDUI cards | A card registry mapping the ADR-0018 card `type` (`TransactionDraftCard`, `BudgetRebalanceCard`, `DebtScenarioCard`, `ApprovalRequestCard`) to React Native components. Unknown types and versions render a safe fallback |

The UI component library and the state-management approach are left to the first mobile slice.
They are recorded in a follow-up ADR if they turn out to be load-bearing.

### Distribution path

| Stage | What it needs | How the family installs |
| :--- | :--- | :--- |
| **1. Development** | expo.dev account (free) | Developer's own phone via Expo Go or a development build |
| **2. Family preview** | EAS Build `preview` profile (APK), optionally a free Firebase project for App Distribution | APK link or Firebase App Distribution invite; JS fixes through EAS Update |
| **3. Google Play** | Play Console account ($25 once, identity verification); for a personal account, a closed test with 12+ testers for 14 days before production | Play Store internal → closed → production tracks; uploads via `eas submit` |
| **4. iOS** | Apple Developer Program ($99/year) | TestFlight, then the App Store; built in the cloud by EAS |

Google is rolling out **developer verification for sideloaded apps** on certified Android devices
country by country in 2026–2027. Before relying on stage 2 for long, check whether Moldova is
covered and register in the Android Developer Console if it is required.

### Positive Consequences

* No Android SDK, emulator or Mac is needed for day-to-day work or for release builds.
* iOS becomes a matter of an Apple account, not new hardware.
* Over-the-air JS updates make bug fixes reach the family the same day.
* One client language (TypeScript) for web and mobile. ADR-0025 applies unchanged to both, and
  agents work with one set of conventions.
* The same build, sign and upload pipeline (EAS) covers the family preview, Google Play and the
  App Store.

### Negative Consequences / Trade-offs

* React is a new UI model next to Angular. Components and state code are not shared between web
  and mobile; only types, schemas and conventions are.
* Somewhat higher RAM use and a slightly larger APK than Flutter.
* EAS free-tier limits (monthly builds, queue time). Heavy release periods may need a paid plan or
  local builds in WSL2.
* Reliance on Expo's hosted services for builds, signing credentials and updates. Signing keys
  must be exportable and backed up so the project can leave EAS if needed.
* The SDUI card contracts from ADR-0018 are now rendered in Rust (data), Angular and React Native
  instead of Rust, Angular and Flutter. The number of renderers stays the same.

---

## Compliance & Invariants

1. **Repository**: the mobile app lives in `frontend-mobile/` ([ADR-0004](0004-multi-repo-organization.md))
   with its own `AGENTS.md`. Any remaining "Flutter" or "Dart" references in other documents are
   read as "Expo / React Native / TypeScript".
2. **Contract**: every response is validated with Zod at the HTTP boundary (ADR-0025 D2). Money is
   handled as decimal strings and never added, multiplied or rounded on the device.
3. **Auth**: the mobile Cognito app client has no client secret and allows only the
   Authorization Code + PKCE flow. Its client ID is added to the API Gateway JWT authorizer
   audience list, next to the web client ID. Tokens are stored only in `expo-secure-store`, never
   in `AsyncStorage`.
4. **Over-the-air updates**: EAS Update is used only for JS and asset changes that keep the app's
   purpose unchanged (Google Play and App Store policy). Any native change (new native module,
   permission, SDK upgrade) ships as a new store or APK build. `runtimeVersion` uses the
   `fingerprint` policy so an update can never reach an incompatible binary.
5. **Signing keys**: Android upload and iOS distribution credentials managed by EAS are downloaded
   and kept in the project owner's password manager.
6. **Reopening the decision** requires new evidence, for example measured performance problems on
   family devices that FlashList and profiling cannot fix, or Expo changing its licensing or free
   tier in a way that blocks the project. Preference alone is not enough.
