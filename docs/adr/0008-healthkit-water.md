# ADR 0008: HealthKit water integration (P0.6, P0-A part)

- **Status:** Proposed. Simulator evidence is in; the decisions in §3 that depend on a device are provisional until the owner's iPhone 17 run (device steps D1–D12).
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §8 (HealthKit), §4 (unknown is not zero), §14 (storage split), §17 (P0.6, P0-A part). Related ADRs: 0005 (backup), 0007 §2.5 (water HealthKit contract)

## Context

Stage P0-A needs the water part of P0.6:
- water read and write;
- permissions and no-data states;
- source reconciliation, meaning no echo of Sanoe's own exports and no duplicates.

ADR 0007 §2.5 set the contract: one `dietaryWater` sample per entry, a sync identifier equal to the entry ID, a sync version equal to the revision, anchored imports, and ignoring Sanoe's own samples. This spike checks that contract against real HealthKit behavior. Background delivery, the full list of types and State of Mind are the rest of P0.6, needed for P5.

## 1. What was built

- **`WaterHealthKitMapping`** (pure): sync identifier and version, and source classification. Bundle IDs `com.lycheecorp.sanoe` and `com.lycheecorp.sanoe.*` count as Sanoe, so widget exports are recognized too.
- **`WaterHealthKitStore`:**
  - access request (water only);
  - write-access status;
  - export, the per-entry sample query and delete (Sanoe-owned samples only);
  - anchored import that skips Sanoe's own samples;
  - background delivery and the observer.
- **A debug-only test screen** (Profile → "HealthKit water test") that drives these on the simulator and on a device. It uses synthetic amounts and is removed or replaced in P1.
- **Capabilities:** a HealthKit entitlement with background delivery for the app target, plus read and write usage text. The widget extension gets no HealthKit entitlement: widget writes reach HealthKit through the app's export outbox (ADR 0007 §2.5).

## 2. Evidence (simulator, iOS 26.5)

From `docs/test-reports/2026-11-29-p0.6-healthkit-water.md`. All unit and UI tests passed.

| Behavior | Observed |
|---|---|
| Access sheet | Asks about water only. "Turn On All" then "Allow" gives write access `authorized`. Read access is never reported |
| Export | One sample with sync version 1 |
| Edit (higher sync version) | **Replaces** the sample: still one sample, now 400 ml, version 2 |
| Save with a lower sync version | **Silently ignored**: `save` succeeds, but the newer sample is kept |
| Delete by sync identifier, Sanoe source only | Removes the sample |
| Anchored import from no anchor | Reports **deletions** of samples Sanoe had already replaced or deleted (2 here), alongside no additions |
| Sheet text | Background access depends on **Background App Refresh** |

## 3. Decisions for P1

1. **Export:**
   - Sync identifier = entry ID, sync version = revision (confirmed).
   - Revisions must only ever go up. A restored or merged entry must never be exported with a lower revision than HealthKit already has: the save would succeed and change nothing.
2. **Export success is not proof.** Because a stale save reports success, the outbox records `exported` only for a revision at least as high as the last one exported. Any check against HealthKit queries by sync identifier, never by the save result.
3. **Deletes:** match the entry's sync identifier **and** Sanoe's own source. Sanoe never deletes another app's samples (§8).
4. **Imports:**
   - Anchored query; save the anchor only after the durable import transaction.
   - **Ignore deletions for sample UUIDs not in the cache.** A first import, or a reimport after the cache is lost (ADR 0005), reports old deletions too.
   - Skip samples whose source is Sanoe or one of its extensions.
5. **Read access is never shown as denied.** With no samples, the state is "no data" or `unknown_data` (ADR 0007 §2.3), and the troubleshooting text names both possible causes.
6. **Write access** is the only status shown. When it's `denied`, exports pause with a clear "not saving to Apple Health" state. Local logging keeps working, and the outbox keeps the entries for when access returns.
7. **Background delivery:**
   - Requested with `.immediate` for water; the observer starts at launch and always calls its completion handler.
   - Setup text tells the user that background updates need Background App Refresh.
   - **Provisional:** whether `.immediate` is honored for water, and the actual delay, come from device step D11.

## 4. Open items

- **Device run D1–D12 on the iPhone 17** (owner): real sheets, denied states, export and import with the Health app, background delivery timing and the lock-state check. Results go in the test report only as observed.
- **Multi-device overlap:** water from an Apple Watch app or a second iPhone. The Series 7 has no built-in water logging, so this needs a third-party Watch app or a second device. Deferred to P5 unless the owner wants it sooner.
- **Imports while the phone is locked:** HealthKit data is unavailable while the device is locked. The import has to handle this, and the store's Data Protection class comes from P0.3 and P0.7.
- **Merging this branch:** `ios/Sanoe/App/SanoeApp.swift` gets an `init()` from both this branch and P0.3. Merging means keeping both calls.

## Sources

- `HKMetadataKeySyncIdentifier` and `HKMetadataKeySyncVersion`: https://developer.apple.com/documentation/healthkit/hkmetadatakeysyncidentifier
- `enableBackgroundDelivery(for:frequency:withCompletion:)`: https://developer.apple.com/documentation/healthkit/hkhealthstore/enablebackgrounddelivery(for:frequency:withcompletion:)
- `HKAnchoredObjectQueryDescriptor`: https://developer.apple.com/documentation/healthkit/hkanchoredobjectquerydescriptor
