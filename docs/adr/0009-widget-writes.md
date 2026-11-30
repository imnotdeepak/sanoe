# ADR 0009: Widget and app writes (P0.7)

- **Status:** Proposed. Waiting for the owner's acceptance and the device steps.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §9 (widgets and App Intents), §12 (`WidgetSnapshot` and `WidgetCommand`), §14, §15, §17 (P0.7)
- **Evidence:** [P0.7 test report](../test-reports/2026-11-29-p0.7-widget-writes.md)

## Context

§9 says a widget button must create a unique operation ID and record one durable entry, either through a shared repository or through a validated durable command inbox. Concurrent widget and app writes must not lose or duplicate entries. P0 must check this with a suspended or terminated app, rapid taps, a locked device, retries and migration. A strategy, single writer or transactions, must be chosen before production. If the widget shows an action that is not yet in the store, it must show that it is pending, and never pretend it was saved.

ADR 0003 chose Core Data. Its two-process tests showed that Core Data detects cross-process races and retries them, but under stress 1–2 writes per run still ended with a conflict error and needed a replay. So a widget writing the store directly would still need a durable command to retry. ADR 0003 left the widget path to P0.7.

## Decision

**Single writer: only the app writes the store.** The widget extension never opens it.

1. **Tap.** The widget button runs `LogWaterIntent` in the widget extension. The intent creates the operation ID and entry ID once, then writes one JSON command file to the App Group inbox, named `<operationID>.json`.
   - The file write is atomic.
   - It uses `completeUntilFirstUserAuthentication` protection, so a tap after the first unlock works while the phone is locked.
   - A repeated delivery of the same operation replaces its own file, so it cannot become two commands.
   - The command carries the time zone, so the entry is filed under the local day of the tap even if the app applies it after midnight or after travel.
2. **Apply.** When the app runs, it reads the inbox and applies all waiting commands in one store transaction through the idempotent `log` path (`source = widget`). Then it publishes the widget snapshot atomically, and only then deletes the applied files.
3. **Snapshot.** The snapshot holds the stored total for one local day and the IDs of the widget operations already counted in it. The widget shows the snapshot total plus waiting commands for today that the snapshot does not include. So if the app stops between publishing and deleting, nothing is counted twice.
4. **Process death.** Each step can be cut off. The next drain repeats it, and `log` reports commands already in the store as duplicates.
5. **Unreadable files.** A file the app cannot decode, or with an unknown schema version, is moved to an `Unreadable` folder, never deleted, and does not block other commands.

Why not direct writes from the widget:

- It would put Core Data, the model and migrations in the widget extension. §9 asks the extension not to load the whole app.
- A widget-side write that hits a conflict would still need this inbox to retry.
- A store migration could run in the extension, under its memory limit, while the app also holds the store.
- The single writer avoids cross-process store races entirely.

## Consequences

- **Not in the store until the app runs.** A tap is durable at once but reaches the store, summaries, goals and HealthKit export only when the app next drains. The widget total includes it straight away and says how many taps are waiting (§9 requires a clear pending state). P1 designs the final wording.
- **When the app drains.** The spike drains when its test screen appears and when the app becomes active. P1 should drain at launch, on becoming active and in background tasks it already runs (for example HealthKit delivery). There is no polling.
- **Reload after applying.** After a drain that changed anything, the app must call `WidgetCenter.reloadTimelines`. Without it, the simulator widget kept showing applied taps as waiting until something else reloaded it.
- **Idempotency.** The store's operation-ID idempotency (ADR 0003) is what makes replay safe. P1 must keep it.
- **Schema.** Commands and snapshots carry a schema version. A newer app must still read older command files left in the inbox.
- **A bad command blocks its batch.** The spike applies the whole inbox in one transaction. If one command fails store validation (for example, an unknown tracker), none of the batch is applied. P1 should apply commands one at a time after a batch fails, and quarantine the command that still fails.

## Alternatives considered

1. **Widget writes the shared Core Data store** with merge policy `.error` and retries. Rejected for the reasons above. It is the fallback if device tests show the app drains too rarely for users.
2. **Run the intent in the app process.** An App Intent can be routed to the app, so the store write happens there at once. This was not tested in this spike. Background launch is not guaranteed, and the widget would still need a durable record if the app is not running. Worth testing in P1 as a speed-up on top of the inbox, not instead of it.
3. **A shared SQLite or file lock across processes.** Rejected: a lock held in a shared container while the process is suspended risks the `0xdead10cc` termination.

## Not verified (blocks acceptance)

- **Device:** locked-phone taps, file protection, suspended and terminated app, and which process runs the intent were not observed on a device. The steps are in the report.
- **Migration:** no test applies an older-schema command after an app update.
- **App Intents routing:** on the iOS 27 simulator, `LogWaterIntent` ran in `SanoeWidgetsExtension` (recorded in each command's `createdBy`). Not yet observed on a device.
- **Large text:** at the simulator's accessibility text size the spike widget's button labels did not render. P1's widget design must handle Dynamic Type.
