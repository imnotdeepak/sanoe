# ADR 0001: App and store identifiers

- **Status:** Accepted on 2026-11-29; the owner confirmed the `com.lycheecorp` prefix.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §9 (widgets), §11 (architecture), §13 and §16 (subscriptions), §17 (P0.2, P0.5)

## Context

The app is named Sanoe. Several Apple identifiers are effectively permanent: a bundle ID is fixed once its App Store Connect record exists, changing the App Group after release cuts the widget off from its shared snapshots and command inbox, and an in-app purchase product ID can never be reused, even after the product is deleted. They must be settled before P0.2.

## Decision

| Identifier | Value | Can it change later? |
|---|---|---|
| Reverse-DNS prefix | `com.lycheecorp` | No; confirmed by the owner |
| App bundle ID | `com.lycheecorp.sanoe` | No, once the App Store Connect record exists |
| Widget extension bundle ID | `com.lycheecorp.sanoe.widgets` | No, after release; must stay prefixed by the app bundle ID |
| App Group | `group.com.lycheecorp.sanoe` | No, after release |
| Subscription group reference name | `Sanoe` | Yes |
| Monthly subscription product ID | `com.lycheecorp.sanoe.subscription.monthly` | No; product IDs can never be reused |
| Yearly subscription product ID | `com.lycheecorp.sanoe.subscription.yearly` | No; product IDs can never be reused |
| Deep-link URL scheme | `sanoe` (`sanoe://…`) | Avoid; shipped widgets and notifications depend on it |
| Unit and UI test bundle IDs | `com.lycheecorp.sanoe.tests`, `com.lycheecorp.sanoe.uitests` | Yes |
| iCloud / CloudKit container | None | Not used; §14 rules out automatic personal health cloud sync |

Capabilities: the app ID gets HealthKit, App Groups and App Attest; the widget extension gets App Groups. Add any other capability only when a phase needs it.

## Owner steps

1. Done: prefix confirmed and ADR accepted on 2026-11-29.
2. Register the app ID, widget extension ID and App Group in the Apple Developer portal.
3. Create the App Store Connect record to reserve the name. "Sanoe" may already be taken, and the store title "Sanoe: Health & Habits" is still a working title; name and trademark clearance remain open in §19.
4. Create the subscription products in App Store Connect only after P0.5 approves the subscription structure. Until then, P0.5 uses a local StoreKit configuration file with these product IDs.

## Consequences

Every target, entitlement file, StoreKit configuration and backend product mapping uses these values. Any later change is a migration with its own ADR, not a rename.
