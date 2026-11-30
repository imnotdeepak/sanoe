# ADR 0003: Local persistence framework (P0.3)

- **Status:** Accepted by the owner on 2026-11-29.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §12 (persistence contracts and the SwiftData vs Core Data gate), §14 (two stores, backup exclusion), §15 (performance), §9 and §17 (P0.3, P0.7)
- **Evidence:** [P0.3 test report](../test-reports/2026-11-29-p0.3-persistence-benchmark.md), raw results in [`2026-11-29-p0.3-raw/`](../test-reports/2026-11-29-p0.3-raw/)

## Context

§12 requires P0 to compare SwiftData and Core Data on identical synthetic workloads:

- app and widget writing concurrently
- lock and protected-data behavior
- process death
- migration from a prior version
- 100k+ entries
- launch
- p50/p95 write and query latency
- memory
- correctness

§12 also says: "choose the simpler reliable candidate meeting gates; use Core Data if SwiftData cannot reliably meet them". The store must have:

- two local stores: primary, and a HealthKit cache excluded from backup
- stable IDs and canonical units
- revision and operation IDs
- versioned migrations with no destructive fallback
- indexes aligned with the queries
- derived summaries that a crash cannot leave stale

§9 and P0.7 need durable writes from the widget process. §15 targets <100 ms for a local log and forbids unbounded queries on launch and UI paths.

P0.3 built the same prototype schema and write rules in both frameworks (`ios/Shared/PersistencePrototype/`). It then ran them through contract, migration, characterization, two-process and kill tests, and 100k-entry benchmarks on the iOS 27 simulator.

## Findings

| | Core Data | SwiftData |
|---|---|---|
| Single-process correctness: idempotency, atomicity, tombstones, summaries equal to a full recompute, health cache | Pass | Pass |
| v1→v2 migration at 2k and 100k entries; failed backfill recovers on next open | Pass | Pass |
| Stale write from another context or process | Save fails (`NSManagedObjectMergeError`); retried from fresh data | **Silently overwrites** the newer committed value |
| Insert that violates a unique key | Save fails (`NSManagedObjectConstraintMergeError`) | **Silently replaces** the existing row |
| Two processes, 650 writes per run with 50 shared operations | Exact in 5 of 5 runs with jittered retry and an outbox replay. Under stress, 1–2 writes per run end with a retryable conflict error, which the replay then applies exactly once | Entries and end-of-run summaries exact in 9 of 9 runs, but **an operation was reported as applied by both processes in 7 of 9 runs** (once 15 operations) |
| SIGKILL mid-transaction | Integrity `ok`, all-or-nothing batches, 6 of 6 | Same, 6 of 6 |
| Single log write on a 100k store, p50 / p95 (simulator, Release) | 1.5–1.8 / 3.1–9.4 ms | 2.7 / 3.4–3.5 ms |
| 30-day / 365-day raw-entry range, p50 | 2.5–3.0 / 21–23 ms | 13 / 155–157 ms |
| Today (all trackers' summaries) plus HealthKit cache totals, p50 | 0.20–0.24 ms | 0.66–0.80 ms |
| Whole-history recompute (repair only) | 0.19–0.26 s | 2.1 s |
| 100k import in 1,000-entry transactions | 15.0–15.8 s | 42.2 s |
| Peak memory: workload / migration of a 100k store | 78 / 79–81 MB; the optional `NSBatchInsertRequest` phase peaked higher, at 149.9–151.3 MB | **292–293 / 299–303 MB** |
| v1→v2 migration of 100k entries, p50 | 12.8–14.5 s | 15.8–17.9 s |
| Store file protection class | Per store (`NSPersistentStoreFileProtectionKey`) | No API; only a directory-level workaround |
| SQL aggregation (SUM/COUNT GROUP BY) | Yes (4.5–6.3 ms for 365 days) | No; fetches rows and sums in Swift |
| Code size of the prototype stores | Larger: the model is defined in code, with KVC in migration handlers | Smaller: `@Model` macros |

Both are well under the §15 100 ms log target on the simulator. Neither has been measured on a device.

## Decision

Use **Core Data** for both local stores, recommended under the §12 rule. SwiftData cannot reliably meet the app/widget concurrent-write gate:

- It has no merge policy, so a cross-process race is neither prevented nor reported.
- A stale summary write silently replaces a newer one.
- Two processes can both report the same operation as applied.

SwiftData's code is simpler, but the gate asks for the simpler *reliable* candidate. SwiftData also had about 3.7 times Core Data's peak memory at 100k entries, and was slower on median writes and on every range, import, aggregation and repair path measured. Its single-write p95 was lower in one of two runs.

How P1 uses Core Data, carried over from what the prototype proved:

- **Model:**
  - A versioned `NSManagedObjectModel` (a `.xcdatamodeld` in P1, or code as in the prototype).
  - Staged migrations (`NSStagedMigrationManager`) with custom stages for backfills.
  - Post-migration work must be idempotent. A failed custom stage was observed to leave the store at the new schema without its derived data, so the derived-data marker, not the migration, guarantees that summaries get rebuilt.
- **Writes:**
  - One background context per operation.
  - `NSMergePolicy.error`.
  - Retry on conflict codes 133020, 133021 and 134050 with jittered exponential backoff.
  - Idempotency by operation ID, unique constraints on stable IDs, tombstones for deletes, and summaries recomputed for the affected tracker-days in the same transaction.
- **Cross-process writes:**
  - A write that still fails is reported, never swallowed.
  - The widget path must keep a durable command with its operation ID and retry until it has an outcome (the §12 `WidgetCommand`; designed in P0.7).
  - Persistent history tracking and remote-change notifications are on, for refresh across processes.
- **Two stores:** separate files for the primary store and the HealthKit cache, with the cache directory excluded from backup and references by stable ID only. Backup policy for the primary store belongs to the P0.4 ADR.
- **Queries:**
  - Use the measured indexes: entry (tracker, local day), summary (local day), goal revision (goal, effective day), health sample (type, local day).
  - Today reads materialized summaries.
  - Ranges use day bounds. Aggregates use dictionary or GROUP BY fetches rather than loading model objects.
- **File protection:** `completeUntilFirstUserAuthentication` is the proposed starting class. Whether it fits locked-device widget writes is decided in P0.7 on a device.

## Alternatives considered

1. **SwiftData**, rejected for the reasons above. Making it safe across processes would need extra machinery: a cross-process write lock (with its own `0xdead10cc` risk in a shared container) or a single-writer design. That removes its simplicity advantage.
2. **SwiftData for app reads and Core Data for writes on the same store.** Rejected: two models of one schema to keep in sync, with no measured benefit.
3. **Raw SQLite or a third-party database.** Not benchmarked. It would add a dependency or a custom persistence layer that AGENTS.md rule 2 and §15 discourage, and Core Data meets the gates measured so far.

## Not verified (blocks acceptance or later gates)

- **No physical-device numbers.** The latency, memory, launch, lock-state and file-protection behavior must be run by the owner on the §15 baseline devices. The steps are in the report.
- **iOS 26:** every run used iOS 27.0, but ADR 0004 sets iOS 26.0 as the minimum. Repeat the contract and two-process tests on an iOS 26 simulator and device.
- **Real widget extension:** the widget extension as the second writer in the App Group container is P0.7. This ADR used the app and the UI-test runner as the two processes.
- **Simulator conditions:** the benchmark runs were on a busy Mac (high load average). Rankings were consistent across two runs; absolute times are indicative.

## Consequences

- P1 builds the water slice on Core Data. The prototype is a benchmark harness, not P1 code. Its SwiftData half stays only as long as the characterization tests are useful, and can be removed once this ADR is accepted.
- The programmatic model showed a Core Data pitfall: assigning `properties` after `indexes` silently drops the indexes. The P1 model must keep the index regression test (`storesHaveTheIndexesTheQueriesUse`).
- If device runs show Core Data missing a §15 budget, that is reported and approval is sought (§15). It is not a reason to switch silently.
