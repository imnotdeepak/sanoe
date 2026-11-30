# ADR 0007: Water vertical slice contracts and P1 acceptance checklist (P0.14, P0-A part)

- **Status:** Accepted by the owner on 2026-11-29, including all five owner decisions in §5 as proposed. The storage-specific parts wait for P0.3 (store choice) and P0.7 (widget write strategy).
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §17 (P1 and the P0-A part of P0.14), §2, §3 (#8 Water), §4, §5, §8, §9, §10, §12, §13, §14, §15, §18. Related ADRs: 0004 (minimum iOS), 0005 (backup), 0006 (water goal safety)

## Context

P1 builds water end to end before anything else (AGENTS.md rule 3). §17 lists what P1 must deliver:
- water logging and editing, and durable persistence;
- a quantity goal, roles and scoring;
- a Today card and task;
- a summary and history;
- HealthKit read and write without duplicates;
- a quick-add widget and a proactive reminder;
- an encrypted backup and restore slice;
- performance tests and sandbox entitlement states.

The P1 gate is end-to-end on a physical device, including:
- the app closed and the phone locked;
- duplicate taps and a crash;
- missing permissions and no data;
- expired access;
- a restore onto a fresh install, with correct summaries.

This ADR defines the contracts P1 builds against and the checklist that decides the gate. Tracing all 26 trackers to §3 is the P0-B part of P0.14 and isn't covered here.

## 1. Scope

**In P1:** everything in §3 #8 Water: quick-add vessel sizes; ml, L and US fl oz (ADR 0006); undo and edit; history; reminders; and the interactive widget, plus the items §17 lists above.

**Not in P1:**
- beverage-specific analytics (deferred, §3);
- insights, baselines, Progress heatmaps and the Health dashboards (P3, P8);
- Energy, streaks and levels (P7);
- multi-metric widgets and Sunday reports (P9);
- production paywall UI (P10).

The P1 UI is provisional and accessible (§2, AGENTS.md rule 9): a minimal Today screen with the water task and card, a water detail screen, and a development setup path. No final branding.

## 2. Domain contracts

These are logical contracts. Field types are canonical, and how they map onto the store waits for P0.3. Domain code is pure Swift with no SwiftUI or persistence imports (§11). It lives in `ios/Sanoe/Engines/` and in `ios/Shared/` where the widget needs it.

### 2.1 Records

| Contract | Fields and rules |
|---|---|
| `WaterTracker` | Stable `trackerID` (UUID); enabled or archived; pinned to Today; display unit; quick-add presets; source preference (§2.5); reminder rule IDs |
| `WaterEntry` | `entryID` (UUID, never reused); `trackerID`; `amountML` (Double, canonical, validated by `WaterGoalPolicy.validateEntry`); `enteredUnit` (for display only); `occurredAt` (UTC instant); `localDay` (ISO date) and `timeZoneID` taken when the drink happened (§4); `origin` (`app`, `widget`, `notification`, `restore`); `operationID` (UUID, unique); `revision` (Int, starts at 1); `createdAt`, `updatedAt`; `deletedAt` (tombstone, kept so HealthKit deletes and backup merges work) |
| `WaterGoal` + `WaterGoalRevision` | `goalID`; immutable revisions holding `targetML`, `role` (primary, supporting or observation), schedule (P1: daily or selected weekdays), `effectiveFromLocalDay`, `policyVersion` and the stored `GoalValidation` result (ADR 0006). Edits create a new revision. A role change takes effect the next local day (§4); a target or schedule change also takes effect the next local day (owner accepted, decision 5). Past days keep their original revision |
| `DailyWaterSummary` (derived) | Key `trackerID` + `localDay`. Holds `sanoeTotalML`, `importedTotalML`, `totalML` (by source policy), entry count, the goal revision used, `completion` (nil when not scoreable), task state, `algorithmVersion`, `updatedAt`. Not a source of truth: it can always be rebuilt from entries and imports |
| `HealthKitWaterSample` (cache store) | HealthKit sample UUID, source bundle ID, amount in ml, start and end instants, local day, sync identifier and version if present. Lives in the backup-excluded HealthKit cache store (ADR 0005) |
| `WaterExportLink` | `entryID`, `revision`, HealthKit sample UUID, state (`pending`, `exported`, `deletePending`, `deleted`, `failed`). Lives in the primary store and can be rebuilt from sync metadata (§8) |

### 2.2 Commands (one domain entry point for app, widget and notification)

| Command | Behavior |
|---|---|
| `logWater(operationID, amount, unit, occurredAt, origin)` | Validate with ADR 0006 → durable transaction → update summary → publish snapshot → queue HealthKit export. Returns `saved(entryID)`, `duplicate(entryID)` (the same `operationID` has already been applied), `needsConfirmation(reason)` (above 2 L) or `rejected(reason)`. Idempotent on `operationID` |
| `editWater(entryID, expectedRevision, amount?, occurredAt?)` | New revision. A stale `expectedRevision` returns `conflict`. Moving the timestamp to another day recomputes **both** days (§12) |
| `deleteWater(entryID, expectedRevision)` | Writes a tombstone, recomputes the day and queues a HealthKit delete for the Sanoe-owned sample only |
| `undo(operationID)` | Reverses that operation exactly (§4): undoing a log deletes that entry; undoing an edit restores the previous revision. It never writes a negative entry, and undoing twice is a no-op |
| `setWaterGoal(target, unit, role, schedule)` | Validate with ADR 0006 → new revision, effective as in §2.1. Non-scoreable targets are saved as observation goals, and the user is told why |

UI feedback only says "saved" after the durable commit (§15, §9). Until then, a widget or notification shows a pending state.

### 2.3 Daily task state (water, P1)

| Situation | State |
|---|---|
| Day not scheduled, or goal paused or resting | `not_scheduled` or `paused` (neutral) |
| No verified entitlement at local day close | `not_entitled` (neutral, §4) |
| Today, below target | `pending` (never a failure before day close) |
| Target met (`totalML ≥ targetML`) | `complete`, completion 1.0, no extra credit (ADR 0006) |
| After day close, 0 < total < target | `not_met`, with partial completion = total / target |
| After day close, total 0, source is Sanoe only | `not_met`, completion 0. A manual task not logged after it's due counts as a known zero (§5) |
| After day close, total 0, HealthKit-only source, and no samples (or read denied, which looks the same) | `unknown_data`. It never counts as 0 (§4, §8) |
| Target not scoreable (ADR 0006) | No scored occurrence; the goal behaves as an observation goal |

A role change takes effect the next local day. Supporting and observation goals never enter the overall score (§4, §5). P1 computes the daily score only from the water goal. Coverage, settlement and Energy come in P2 and P7, but P1 must store everything those need: revision, policy version and algorithm version.

### 2.4 Calendar

`localDay` is taken from the time zone at the moment of the drink and keeps its key when the user travels (§4). Day close is local midnight in the current reporting time zone. P1 tests:
- DST days of 23 and 25 hours;
- a drink at 23:59 and 00:00;
- travel across the date line;
- 29 February;
- editing an entry onto a different day.

### 2.5 HealthKit (water only; real-device behavior confirmed by P0.6)

- **Type:** `dietaryWater` only. Ask for read and write permission when the user turns on HealthKit for water, not at first launch (§8).
- **Export:** happens after the durable commit, from a durable outbox. Each sample carries `HKMetadataKeySyncIdentifier = entryID` and `HKMetadataKeySyncVersion = revision`, so an edit replaces the sample instead of duplicating it. A delete removes only the Sanoe-owned sample. Retries are idempotent. No export happens while access is lapsed.
- **Import:** anchored query for inserts and deletes, with the checkpoint saved only after a durable import transaction. Import only a bounded range: today plus 30 days on first enable (owner accepted), and older history on demand.
- **Duplicates:** samples from Sanoe's own bundle, or carrying a Sanoe sync identifier, are never imported as new water. Samples from other apps are added to the day. The same drink logged in two apps can't be detected, so the water detail screen shows totals per source.
- **Source preference** (per tracker; **Owner**: default): `Sanoe + other Health sources` (proposed default) or `Sanoe only`.
- **No-data handling:** separate states for available, pending, stale, unavailable and manual-only. Never claim read access was denied. After 3 scheduled days with expected but missing data, offer troubleshooting, manual entry or pausing (§8).

### 2.6 Widget (the write strategy comes from P0.7)

- **Quick-add:** buttons of +150, +250 and +500 ml by default (§9), configurable, and shown in the user's unit. Each tap creates a new `operationID` and calls `logWater` with origin `widget`, through the strategy P0.7 picks: either direct shared-store writes or a durable App Group command inbox. The widget then requests a timeline reload.
- **Snapshot:** published atomically and holding only today's total, target, completion, display unit, timestamp, entitlement display state and snapshot version.
- **Lock screen:** water values stay hidden until the user opts in per metric (owner accepted, following §9).
- **Lapsed access:** no logging, and the last snapshot is labeled historical (§13).

### 2.7 Reminder

- **Schedule:** one user-configured daily reminder, plus at most one pacing reminder per day (§10), set up ahead of time and never decided by waking the app in the background.
- **Cancel:** when the target is met, the day is paused, the target isn't scored, or the user has the fluid-restriction setting on.
- **Limits:** the copy stays inside ADR 0006 §5: no more than 500 ml, no catching up, nothing in the hour before quiet hours. Notification text is generic by default.

### 2.8 Entitlement (sandbox only in P1)

One capability contract shared by the app, widget, imports and reminders (§13). P1 uses StoreKit test or sandbox states: never subscribed, trial, active, billing grace, lapsed, refunded. When lapsed, the app:
- allows viewing history, export, restore and delete;
- blocks new logging, goal changes, widget writes and HealthKit import or export;
- pauses reminders;
- marks the day `not_entitled`.

### 2.9 Backup slice (ADR 0005)

- **In the archive:** `WaterTracker`, entries (including tombstones), goal revisions, reminder rules, preferences and export links.
- **Left out and rebuilt:** summaries and imported samples.
- **Restore:** onto a fresh install, merged by ID and revision. Export links are relinked through sync metadata, with no re-export and no duplicate samples.

## 3. P1 acceptance checklist (the gate)

Where it's verified: **U** = unit or contract test in CI, **S** = simulator UI test, **D** = physical device (the owner runs it with the exact steps the P1 agent supplies; results are only reported if observed).

| # | Case | Where |
|---|---|---|
| A1 | Log 250 ml from Today; the total, task and widget snapshot update; survives a kill and relaunch | U, S |
| A2 | Logging in ml, L and fl oz stores identical canonical ml; display round-trips | U |
| A3 | The same `operationID` applied twice (retries, rapid double tap) gives one entry | U, S |
| A4 | Ten rapid widget taps give exactly ten entries, none lost or doubled | S, D |
| A5 | Edit the amount; edit the time to the previous day (both days recomputed); delete; undo each | U, S |
| A6 | Invalid entries (0, negative, NaN) rejected; a 2.5 L entry asks for confirmation | U, S |
| A7 | Goal target validation per ADR 0006; above 6 L it becomes an observation goal with an explanation | U, S |
| A8 | Completion 0, 0.5 and 1; capped above target; a role change applies the next local day | U |
| A9 | Task states from §2.3, including `unknown_data` for HealthKit-only with no samples, and `not_entitled` | U |
| A10 | Calendar cases from §2.4 | U |
| A11 | The incrementally updated summary equals a full recompute for 1, 30 and 365 days and 100k entries | U |
| A12 | Crash during a write (process killed mid-transaction): no partial entry, no stale summary after relaunch | S, D |
| A13 | Widget write while the app is closed and the phone locked (after first unlock) | D |
| A14 | HealthKit: grant, deny and revoke; export one entry; edit replaces the sample; delete removes it; no import echo | D |
| A15 | HealthKit: water from another source is added and shown by source; no-data states are honest | D |
| A16 | Pacing reminder is scheduled, cancelled when the target is met, and suppressed when the target isn't scored | U, S |
| A17 | Lapsed sandbox entitlement: history viewable, logging and widget blocked, day marked `not_entitled` | U, S |
| A18 | Backup, then restore onto a fresh install: entries, goals and summaries match; no duplicate HealthKit samples | S, D |
| A19 | Wrong passphrase or damaged archive leaves current data unchanged | U |
| A20 | Performance: log feedback < 100 ms and durable commit timed separately; Today cold launch < 1 s; no full-history query on Today (§15) | D |
| A21 | VoiceOver labels, Dynamic Type, Reduce Motion and light and dark mode on the water screens | S |

P1 passes only when every row has recorded evidence in `docs/test-reports/`, and every **D** row was observed on a physical device.

## 4. Depends on other tickets

- **P0.3:** store choice, schema and migration; maps §2.1 onto the store.
- **P0.7:** the widget write strategy (§2.6) and the lock-state Data Protection check.
- **P0.6:** HealthKit water behavior on a device (§2.5).
- **P0.15:** device baseline numbers for A20.
- **Before P1 ships:** the qualified review of the ADR 0006 water limits.

## 5. Owner decisions (accepted 2026-11-29)

1. HealthKit first-import range: today plus 30 days.
2. Default source preference: Sanoe plus other Health sources.
3. Lock-screen widget values: hidden until the user opts in.
4. Quick-add defaults: +150, +250 and +500 ml (from §9).
5. When a target or schedule change takes effect: the next local day, like role changes, so today's progress never shifts under the user. The alternative is applying it to today when today isn't settled yet.
